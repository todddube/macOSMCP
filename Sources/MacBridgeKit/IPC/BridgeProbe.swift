//
//  BridgeProbe.swift
//  MacBridgeKit · MacBridge
//
//  Asks the running app which build it is, without becoming a client.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Darwin
import Foundation

/// One handshake marked `probe`, one welcome back, then the socket is closed.
///
/// For `macbridge status`. A ``BridgeClient`` connection would show in the app as
/// a connected client, with a pulse and two activity entries, and has no public
/// way to close; a probe is answered and dropped without any of that.
public enum BridgeProbe {

    /// What a probe found.
    public enum Outcome: Sendable {
        /// The app answered.
        case answered(BridgeWelcome)
        /// Nothing is listening on the socket.
        case notRunning
        /// Something listened but didn't answer with a welcome in time.
        case noAnswer(String)
    }

    /// Probe the app at `socketURL`, waiting at most `timeout` seconds for the welcome.
    public static func probe(socketURL: URL, timeout: TimeInterval = 2) -> Outcome {
        guard let fd = try? SocketEndpoint.makeSocket() else { return .noAnswer("could not create a socket") }
        defer { Darwin.close(fd) }
        guard var addr = try? SocketEndpoint.address(for: socketURL.path) else { return .notRunning }

        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return .notRunning }

        // Zero would mean "wait forever" to SO_RCVTIMEO. The limit is per read, so a
        // peer trickling bytes could take longer; only MacBridge listens here.
        let seconds = max(timeout, 0.001)
        var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        do {
            var hello = BridgeHello(clientName: "macbridge status")
            hello.probe = true
            try SocketEndpoint.writeAll(fd, try BridgeCodec.line(hello))

            var framer = LineFramer()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while let chunk = try SocketEndpoint.read(fd, into: &buffer) {
                if let line = try framer.append(chunk).first {
                    return .answered(try BridgeCodec.decode(BridgeWelcome.self, from: line))
                }
            }
            return .noAnswer("the app closed the connection without answering")
        } catch {
            if let socketError = error as? SocketEndpoint.SocketError, BridgeClient.isTimeout(socketError) {
                return .noAnswer("no answer within \(seconds.formatted()) s")
            }
            return .noAnswer(error.localizedDescription)
        }
    }
}
