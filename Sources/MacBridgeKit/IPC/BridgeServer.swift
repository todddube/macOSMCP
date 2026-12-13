//
//  BridgeServer.swift
//  MacBridgeKit · MacBridge
//
//  Listens on the Unix socket and serves tool calls to connected shims.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Darwin
import Foundation
import MCP

/// Listens on the Unix socket and serves tool calls to connected shims.
///
/// Lives in the app, which is what keeps TCC, the activity log and the access
/// policy in one place the user can see, rather than in whichever CLI process a
/// client happened to spawn.
public final class BridgeServer: @unchecked Sendable {

    /// Asked to approve each call before it runs, returning a refusal message or
    /// nil to allow. The app applies its ``AccessPolicy`` here (Read-only, and the
    /// confirmation before deleting), so the server itself never has to learn
    /// about policy. It may take as long as a person takes to answer, and is
    /// cancelled if the client hangs up meanwhile, so a long wait should end then.
    public typealias Authorizer = @Sendable (BridgeRequest, ClientIdentity) async -> String?

    /// Called on connect, disconnect and each completed call, for the menu bar.
    public typealias Observer = @Sendable (Event) -> Void

    /// What the server reports to its ``Observer``.
    public enum Event: Sendable {
        case connected(ClientIdentity)
        case disconnected(ClientIdentity)
        case call(
            ClientIdentity,
            tool: String,
            ok: Bool,
            detail: String?,
            /// A few words on what the call did, for the activity list.
            summary: String? = nil,
            duration: TimeInterval = 0
        )
        /// One connection went wrong. The server is still listening.
        case connectionError(String)
        /// The listener itself died. The server is no longer usable.
        case serverError(String)
    }

    private let registry: ToolRegistry
    private let socketURL: URL
    private let authorize: Authorizer
    private let observe: Observer

    private let acceptQueue = DispatchQueue(label: "com.thedubes.macbridge.accept")
    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    /// Every open connection, so ``stop()`` can end them; guarded by `stateLock`.
    private var connectionFDs: Set<Int32> = []
    /// Signalled when the accept loop returns, so ``stop()`` can wait for it.
    private let acceptLoopExited = DispatchSemaphore(value: 0)

    /// How long a new connection has to send its handshake line.
    private let handshakeTimeout: TimeInterval

    /// Configures the server without touching the socket; call ``start()`` to listen.
    /// Omitting `authorize` allows every call. `handshakeTimeout` is how long a new
    /// connection may take to send its handshake before it's closed.
    public init(
        registry: ToolRegistry,
        socketURL: URL,
        authorize: Authorizer? = nil,
        observe: Observer? = nil,
        handshakeTimeout: TimeInterval = 10
    ) {
        self.handshakeTimeout = handshakeTimeout
        self.registry = registry
        self.socketURL = socketURL
        self.authorize = authorize ?? { _, _ in nil }
        self.observe = observe ?? { _ in }
    }

    // MARK: Lifecycle

    /// Bind and listen on the socket, then accept clients on a background queue.
    ///
    /// - Throws: `SocketError.alreadyRunning` when another instance is listening on
    ///   the path, or a `syscall` error if the socket can't be created or bound.
    public func start() throws {
        let path = socketURL.path

        // A socket file left behind by a crash would make bind fail with EADDRINUSE
        // forever, so a stale one is removed — but only after checking that nothing
        // is actually accepting on it. Removing a live socket would let a second
        // instance steal the path while the first kept listening on an orphaned
        // inode, receiving nothing and still reporting itself healthy.
        if SocketEndpoint.isLive(path: path) {
            throw SocketEndpoint.SocketError.alreadyRunning(path)
        }
        try? FileManager.default.removeItem(at: socketURL)

        // Also sweep sockets other instances left behind — a killed or crashed copy
        // never runs its own cleanup, and the pre-per-bundle "bridge.sock" has no
        // owner at all now, so nothing else would ever remove them.
        sweepStaleSockets(besides: socketURL)

        // The folder is what keeps other users off the socket: the socket's own
        // mode is set only after bind. Enforced on every start, because creating
        // the folder 0700 does nothing for one an older version left more open.
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: socketURL.deletingLastPathComponent().path
        )

        let fd = try SocketEndpoint.makeSocket()
        var addr = try SocketEndpoint.address(for: path)

        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw SocketEndpoint.SocketError.syscall("bind", errno: errno)
        }

        // Only this user may connect. The socket carries full access to the user's
        // calendar and reminders, so the permission bits are part of the security
        // story, not housekeeping.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)

        // The system maximum: several clients often start together (Claude Desktop opens
        // two at once), and a full backlog refuses the rest outright.
        guard Darwin.listen(fd, SOMAXCONN) == 0 else {
            close(fd)
            throw SocketEndpoint.SocketError.syscall("listen", errno: errno)
        }

        stateLock.lock()
        listenFD = fd
        running = true
        stateLock.unlock()

        BridgeLog.info("listening on \(path)", category: .bridge)
        acceptQueue.async { [weak self] in self?.acceptLoop(fd) }
    }

    /// Remove socket files in our directory that nothing is listening on.
    private func sweepStaleSockets(besides current: URL) {
        let directory = current.deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }

        for entry in entries where entry.pathExtension == "sock" && entry != current {
            guard !SocketEndpoint.isLive(path: entry.path) else { continue }
            try? FileManager.default.removeItem(at: entry)
            BridgeLog.info("removed stale socket \(entry.lastPathComponent)", category: .bridge)
        }
    }

    /// Stop accepting, end every open connection and remove the socket file.
    ///
    /// Closing only the listening socket, as this used to, left two things running:
    /// each connection's read loop, so a wedged connection survived Restart Bridge;
    /// and the accept loop, which closing a socket from another thread doesn't
    /// reliably wake on Darwin, and which could then accept on a reused fd number
    /// belonging to the next server.
    public func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        // Wake each blocked read with end-of-stream; its loop then closes the fd
        // and reports the disconnect. The shim reconnects on its next call. Done
        // under the lock: `serve` removes its fd under it before closing, so none
        // of these can have been closed and reused for another socket meanwhile.
        for connection in connectionFDs { shutdown(connection, SHUT_RDWR) }
        stateLock.unlock()

        // Wake the blocked accept with a connection of our own, wait for the loop
        // to see it is no longer running, and only then free the fd. If the wake
        // can't connect (socket file gone, backlog full), closing the fd ends the
        // loop instead, so there is nothing to wait for.
        if wasRunning, fd >= 0, SocketEndpoint.isLive(path: socketURL.path) {
            _ = acceptLoopExited.wait(timeout: .now() + 1)
        }
        if fd >= 0 { close(fd) }
        // Only a server that was listening owns the path; another instance may.
        guard wasRunning else { return }
        try? FileManager.default.removeItem(at: socketURL)
        BridgeLog.info("stopped listening", category: .bridge)
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    // MARK: Accept

    private func acceptLoop(_ listenFD: Int32) {
        defer { acceptLoopExited.signal() }
        // Only touched on the accept queue.
        var acceptStalled = false
        while isRunning {
            let fd = Darwin.accept(listenFD, nil, nil)
            guard isRunning else {
                // stop()'s wake-up connection, or one that raced it.
                if fd >= 0 { close(fd) }
                return
            }
            guard fd >= 0 else {
                let error = errno
                if error == EINTR { continue }
                // Out of descriptors or buffers, or a client gave up mid-connect: all
                // pass once something closes, so wait a moment and keep listening
                // rather than leave the bridge dead until the user restarts it.
                if error == ECONNABORTED { continue }
                if [EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(error) {
                    // Logged once per stretch, not every retry: it can last as long as
                    // the connected clients that hold the descriptors.
                    if !acceptStalled {
                        BridgeLog.warning("accept: \(String(cString: strerror(error))); retrying", category: .bridge)
                        acceptStalled = true
                    }
                    usleep(100_000)
                    continue
                }
                // A closed listening socket is the normal shutdown path, not a fault.
                if isRunning {
                    observe(.serverError("accept failed: \(String(cString: strerror(error)))"))
                }
                return
            }

            if acceptStalled {
                BridgeLog.info("accepting connections again", category: .bridge)
                acceptStalled = false
            }

            // Only this user's processes. The private folder and socket mode
            // already ensure it; checking the kernel's answer as well means a
            // permissions slip can't hand someone else the calendar.
            guard SocketEndpoint.peerUID(fd) == getuid() else {
                BridgeLog.warning("refused a connection from another user", category: .bridge)
                close(fd)
                continue
            }

            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

            // One queue per connection: reads block, and a slow client must not
            // stall the others or the accept loop.
            DispatchQueue(label: "com.thedubes.macbridge.conn.\(fd)").async { [weak self] in
                self?.serve(fd)
            }
        }
    }

    // MARK: Per-connection

    private func serve(_ fd: Int32) {
        stateLock.lock()
        // Accepted just before stop() swept the connections: end it here instead.
        let stillRunning = running
        if stillRunning { connectionFDs.insert(fd) }
        stateLock.unlock()
        guard stillRunning else {
            close(fd)
            return
        }
        defer {
            stateLock.lock()
            connectionFDs.remove(fd)
            stateLock.unlock()
            close(fd)
        }

        var framer = LineFramer()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var identity: ClientIdentity?

        // Each connection holds a thread while it reads, so one that never says
        // hello would hold it for good. The shim sends its handshake at once. The
        // read timeout covers silence; the deadline covers a trickle of bytes with
        // no newline.
        let handshakeDeadline = Date().addingTimeInterval(handshakeTimeout)

        do {
            try Self.setReadTimeout(fd, seconds: handshakeTimeout)
            while let chunk = try SocketEndpoint.read(fd, into: &buffer) {
                if identity == nil, Date() > handshakeDeadline {
                    throw SocketEndpoint.SocketError.syscall("read", errno: EAGAIN)
                }
                for line in try framer.append(chunk) {
                    if identity == nil {
                        identity = try handleHandshake(line, fd: fd)
                        // Connected clients idle between calls for as long as they like.
                        try Self.setReadTimeout(fd, seconds: 0)
                        continue
                    }
                    guard let identity else { continue }
                    try handleRequest(line, fd: fd, identity: identity)
                }
            }
        } catch let error as SocketEndpoint.SocketError where identity == nil && BridgeClient.isTimeout(error) {
            BridgeLog.info("closed a connection that sent no handshake", category: .bridge)
        } catch is PeerHungUp {
            // Already logged; reported below as an ordinary disconnect.
        } catch {
            if let identity {
                observe(.call(identity, tool: "(connection)", ok: false, detail: error.localizedDescription))
            } else {
                // A malformed handshake or a stale shim is one bad connection, not a
                // dead listener — reporting it as a server error left the menu bar
                // permanently showing a failure it could never recover from.
                BridgeLog.warning("connection failed: \(error.localizedDescription)", category: .bridge)
                observe(.connectionError(error.localizedDescription))
            }
        }

        if let identity {
            BridgeLog.info("client disconnected: \(identity.displayName)", category: .bridge)
            observe(.disconnected(identity))
        }
    }

    /// `SO_RCVTIMEO` on `fd`; zero means wait forever.
    ///
    /// - Throws: `SocketError.syscall` if it can't be set, which ends the connection
    ///   rather than leave a client to be cut off mid-session by a stale timeout.
    private static func setReadTimeout(_ fd: Int32, seconds: TimeInterval) throws {
        let whole = seconds.rounded(.down)
        var timeout = timeval(tv_sec: Int(whole), tv_usec: Int32((seconds - whole) * 1_000_000))
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw SocketEndpoint.SocketError.syscall("setsockopt", errno: errno)
        }
    }

    private func handleHandshake(_ line: Data, fd: Int32) throws -> ClientIdentity {
        let hello = try BridgeCodec.decode(BridgeHello.self, from: line)

        // The pid and the client's identity come from the kernel and the process
        // tree, never from the handshake: `hello.pid` and `hello.clientExecutable`
        // are ignored. Without a peer pid there is nothing to attribute the
        // connection to, so it is refused.
        guard let pid = SocketEndpoint.peerPID(fd) else {
            BridgeLog.warning("refused a connection whose peer pid could not be read", category: .bridge)
            throw SocketEndpoint.SocketError.closed
        }
        // A macbridge peer is our shim and the client is somewhere up its process
        // tree; anything else connected to the socket directly and is the client.
        let peerPath = ClientIdentity.executablePath(forPID: pid)
        let derived = ClientNaming.identify(
            claimedName: hello.clientName,
            peerExecutable: peerPath,
            ancestors: ClientNaming.isShim(executablePath: peerPath)
                ? ClientNaming.ancestorExecutables(ofShimPID: pid) : []
        )
        let identity = ClientIdentity(
            name: derived.name,
            claimedName: derived.disagreeingClaim,
            version: hello.clientVersion,
            pid: pid,
            executablePath: derived.executable
        )

        var refusal: String?
        if hello.protocolVersion != BridgeProtocol.version {
            refusal = """
                Bridge protocol mismatch: the client speaks v\(hello.protocolVersion), \
                this app speaks v\(BridgeProtocol.version). A stale macbridge process is \
                probably still running — quit and reopen the AI client.
                """
        }

        let welcome = BridgeWelcome(
            appVersion: MacBridge.version,
            toolCount: ToolRegistry.definitions().count,
            bundlePath: BridgeProtocol.owningBundlePath(),
            refusal: refusal,
            appBuild: BuildInfo.current
        )
        try SocketEndpoint.writeAll(fd, try BridgeCodec.line(welcome))

        if let refusal {
            // A status probe gets the refusal in its welcome and goes quietly; it
            // retries, and each try must not land in the activity log.
            if hello.probe == true {
                BridgeLog.info("answered a status probe with a refusal: \(refusal)", category: .bridge)
                throw PeerHungUp()
            }
            BridgeLog.warning("refused \(hello.clientName): \(refusal)", category: .bridge)
            throw SocketEndpoint.SocketError.closed
        }
        // `macbridge status` only wants the welcome: no client entry, no pulse,
        // no activity line. Closed quietly, like a hangup.
        if hello.probe == true {
            throw PeerHungUp()
        }

        BridgeLog.info(
            "client connected: \(identity.displayName) "
                + "(\(identity.executablePath ?? "unknown path")) via macbridge pid \(identity.pid)"
                + (identity.claimedName.map { " — shim reported itself as '\($0)'" } ?? ""),
            category: .bridge
        )
        observe(.connected(identity))

        return identity
    }

    private func handleRequest(_ line: Data, fd: Int32, identity: ClientIdentity) throws {
        let request: BridgeRequest
        do {
            request = try BridgeCodec.decode(BridgeRequest.self, from: line)
        } catch {
            // Malformed input gets a reply rather than a dropped connection, so the
            // shim can surface something the model can read.
            let response = BridgeResponse.failure(id: 0, "Unreadable bridge request: \(error.localizedDescription)")
            try SocketEndpoint.writeAll(fd, try BridgeCodec.line(response))
            return
        }

        // Bridge the blocking read loop into async work, then write the reply here.
        let semaphore = DispatchSemaphore(value: 0)
        var response = BridgeResponse.failure(id: request.id, "No response produced.")

        let task = Task { [registry, authorize, observe] in
            defer { semaphore.signal() }

            switch request.op {
            case .ping:
                response = BridgeResponse(id: request.id, ok: true)

            case .list:
                response = BridgeResponse(id: request.id, ok: true, tools: ToolRegistry.definitions())

            case .call:
                guard let name = request.name else {
                    response = .failure(id: request.id, "A call request carried no tool name.")
                    return
                }
                if let refusal = await authorize(request, identity) {
                    response = .failure(id: request.id, refusal)
                    observe(.call(identity, tool: name, ok: false, detail: refusal))
                    return
                }
                let started = Date()
                do {
                    let value = try await registry.call(name, arguments: request.arguments)
                    let elapsed = Date().timeIntervalSince(started)
                    response = BridgeResponse(id: request.id, ok: true, result: value)

                    let summary = ActivitySummary.summarize(value)
                    let loggedSummary = ActivitySummary.summarize(value, includeTitles: false)
                    let timing = ActivitySummary.describe(duration: elapsed).map { " in \($0)" } ?? ""
                    BridgeLog.info(
                        "\(name) ok — \(identity.displayName)"
                            + (loggedSummary.map { " — \($0)" } ?? "") + timing,
                        category: .tools
                    )
                    observe(.call(identity, tool: name, ok: true, detail: nil,
                                  summary: summary, duration: elapsed))
                } catch {
                    let elapsed = Date().timeIntervalSince(started)
                    let message = (error as? MacBridgeError)?.errorDescription ?? error.localizedDescription
                    let logged = (error as? MacBridgeError)?.logDescription ?? error.localizedDescription
                    // Redacted text for the shim's own log; the message is for the model.
                    response = .failure(id: request.id, message, logError: (error as? MacBridgeError)?.logDescription)
                    BridgeLog.error("\(name) failed — \(identity.displayName): \(logged)", category: .tools)
                    observe(.call(identity, tool: name, ok: false, detail: message,
                                  summary: nil, duration: elapsed))
                }
            }
        }

        // A call can wait a long time on the user (the delete confirmation), and
        // nothing reads the socket meanwhile, so a client that quit would leave its
        // prompt up and still approvable. Check for the hangup while waiting and
        // cancel the call's task; the confirmation closes on cancellation.
        while semaphore.wait(timeout: .now() + Self.hangupCheckInterval) == .timedOut {
            guard Self.peerHasHungUp(fd) else { continue }
            BridgeLog.info(
                "\(request.name ?? request.op.rawValue) abandoned — \(identity.displayName) disconnected",
                category: .bridge
            )
            task.cancel()
            semaphore.wait()
            throw PeerHungUp()
        }
        try SocketEndpoint.writeAll(fd, try BridgeCodec.line(response))
    }

    /// How often a pending call checks whether its client is still there.
    private static let hangupCheckInterval: DispatchTimeInterval = .milliseconds(500)

    /// Thrown when a client closed its connection while a call was pending; ends
    /// the connection as an ordinary disconnect rather than a failed call.
    private struct PeerHungUp: Error {}

    /// Whether the client at the other end of `fd` has closed its connection.
    ///
    /// Peeks rather than reads, so a request already sent is left for the read
    /// loop. The shim sends one request at a time, so while a call is pending,
    /// end-of-stream is the only thing expected here. Darwin sets `POLLHUP` once the
    /// peer's write side is shut, even with unread data queued, so data followed by
    /// a close still counts; so does a half-close (`shutdown(SHUT_WR)`). The socket
    /// therefore needs a full-duplex client: a script that half-closes after its
    /// request loses the reply to any call slower than ``hangupCheckInterval``.
    static func peerHasHungUp(_ fd: Int32) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 0) > 0 else { return false }
        if descriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return true }
        var byte: UInt8 = 0
        let peeked = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        if peeked == 0 { return true }
        return peeked < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR
    }
}
