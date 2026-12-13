//
//  CLI.swift
//  macbridge · MacBridge
//
//  The command-line face: mcp, doctor and tools.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import EventKit
import Foundation
import MCP
import MacBridgeKit

// The command-line face of MacBridge.
//
// Shared by two entry points: App/main.swift (inside MacBridge.app, which runs the
// menu-bar app when launched with no subcommand) and Sources/macbridge/main.swift
// (the package executable, for terminal use and CI).
//
// `macbridge mcp` is what MCP clients run. By default it is a thin shim: it
// connects to MacBridge.app over a Unix socket, launching the app if it is not
// yet running, and forwards tool calls to it. The app owns EventKit, so TCC is
// granted once to the app rather than to whatever spawned this process, and the
// user can see every call from the menu bar and gate it with the app's access
// policy (Read-only, confirm before deleting).
//
// `macbridge mcp --direct` runs EventKit in this process with no app required,
// which is how the tools are exercised in tests.

/// Nothing may reach stdout except MCP protocol frames, or the client's parser
/// desynchronises and the connection dies with no useful error.
///
/// - Parameter persisted: what to write to os_log and the log file instead of
///   `message`, when `message` holds calendar or reminder contents. stderr goes to
///   the AI client's own log, which already records every call in full.
func log(_ message: String, isError: Bool = false, persisted: String? = nil) {
    // stderr is what the AI client captures into its own MCP log, which is the first
    // place anyone looks; BridgeLog adds os_log and the persistent file.
    FileHandle.standardError.write(Data(("macbridge: " + message + "\n").utf8))
    let stored = persisted ?? message
    if isError {
        BridgeLog.error(stored, category: .cli)
    } else {
        BridgeLog.info(stored, category: .cli)
    }
}

/// Print `--help`, including the license and credits footer, to stdout.
func printUsage() {
    print("""
        macbridge \(MacBridge.version) — bridge AI clients to macOS Calendar & Reminders

        USAGE
          macbridge mcp                Serve MCP over stdio, via MacBridge.app (what clients run)
          macbridge mcp --direct       Serve MCP over stdio with EventKit in this process
          macbridge mcp --client NAME  Label this connection as NAME in the app's menu
          macbridge doctor             Report permissions, bridge status and tool inventory
          macbridge doctor --request   Same, but prompt for any access not yet decided
          macbridge tools [--schemas]  List the tools this server exposes
          macbridge status [--wait S]  Is the running app this build? (waits up to S seconds)
          macbridge --version          Print the version and build
          macbridge --help             Show this message

        CLIENT SETUP
          Claude Code:     claude mcp add --scope user macbridge -- /Applications/MacBridge.app/Contents/MacOS/macbridge mcp
          Claude Desktop:  add to claude_desktop_config.json:
            { "mcpServers": { "macbridge": {
                "command": "/Applications/MacBridge.app/Contents/MacOS/macbridge", "args": ["mcp"] } } }

        ABOUT
          \(Credits.copyright). Free and open source under the \(Credits.license).
          \(Credits.repositoryURL.absoluteString)
          Built with \(Credits.components.map(\.name).joined(separator: ", ")).
          Third-party licenses: THIRD_PARTY_NOTICES.md, in the repository and the app's Resources.
        """)
}

// MARK: - doctor

/// `macbridge doctor`: permissions, the bridge socket, client setup and tool
/// counts. With `requestAccess`, prompts for any undecided grant.
func runDoctor(requestAccess: Bool) async {
    print("MacBridge \(MacBridge.version)" + (BuildInfo.current.summary.isEmpty ? "" : " (\(BuildInfo.current.summary))"))

    print("\nPermissions")
    // A fresh store per domain: requesting access mutates the store's state, and
    // doctor should not leave a half-authorised store behind.
    for domain in EventKitDomain.allCases {
        let store = EKEventStore()
        var status = EventKitAuthorization.status(for: domain)

        if requestAccess, EventKitAuthorization.canPrompt(status) {
            try? await EventKitAuthorization.ensureAccess(to: domain, store: store)
            status = EventKitAuthorization.status(for: domain)
        }

        let mark = EventKitAuthorization.hasFullAccess(status) ? "ok  " : "--  "
        let label = domain.displayName.padding(toLength: 12, withPad: " ", startingAt: 0)
        print("  \(mark)\(label) \(EventKitAuthorization.statusDescription(status))")

        if EventKitAuthorization.canPrompt(status) && !requestAccess {
            print("      run `macbridge doctor --request` to prompt for access")
        }
        if status == .denied || status == .restricted {
            print("      System Settings → Privacy & Security → \(domain.displayName)")
        }
    }
    if requestAccess {
        print("\n  Note: these grants belong to whichever process asked. Once MacBridge.app")
        print("  is installed, grant them to the app instead — that is the supported path.")
    }

    print("\nBridge")
    if let socketURL = try? BridgeProtocol.socketURL() {
        let exists = FileManager.default.fileExists(atPath: socketURL.path)
        print("  socket   \(socketURL.path)")
        print("  status   \(exists ? "present" : "not listening — the app is not running")")
        if let bundle = AppLauncher.containingAppBundleForDiagnostics() {
            print("  app      \(bundle.path)")
        } else {
            print("  app      this binary is not inside a MacBridge.app bundle")
            print("           `macbridge mcp` will need --direct until it is")
        }
    }

    print("\nClient setup")
    let shimPath = AppLauncher.containingAppBundleForDiagnostics()
        .map { $0.appendingPathComponent("Contents/MacOS/macbridge").path }
        ?? CommandLine.arguments[0]

    for client in ClientSetup.detect(shimPath: shimPath) {
        let mark: String
        let detail: String
        switch client.status {
        case .ready:
            mark = "ok  "
            detail = "configured for this app"
        case .pointsElsewhere(let command):
            mark = "--  "
            detail = "points at \(command)"
        case .notConfigured:
            mark = "--  "
            detail = "not set up — \(client.configPath)"
        case .notInstalled:
            mark = "    "
            detail = "not installed"
        }
        print("  \(mark)\(client.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \(detail)")
    }
    if ClientSetup.detect(shimPath: shimPath).allSatisfy({ !$0.isReady }) {
        print("")
        print("  No client is pointed at MacBridge, so nothing can use it yet. Add it with:")
        print("    claude mcp add --scope user macbridge -- \(shimPath) mcp")
    }

    let definitions = ToolRegistry.definitions()
    print("\nTools")
    for domain in EventKitDomain.allCases {
        print("  \(definitions.filter { $0.name.hasPrefix(domain.toolPrefix) }.count) \(domain.rawValue)")
    }
    print("  \(definitions.count) total, \(ToolRegistry.destructiveToolNames.count) destructive")
}

// MARK: - tools

/// `macbridge tools`: the tool list with read/write/destructive flags, or the full
/// definitions as JSON with `showSchemas`.
func runTools(showSchemas: Bool) {
    let definitions = ToolRegistry.definitions()

    if showSchemas {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(definitions), let text = String(data: data, encoding: .utf8) else {
            log("could not encode tool definitions")
            exit(1)
        }
        print(text)
        return
    }

    let destructive = ToolRegistry.destructiveToolNames
    for tool in definitions {
        let flag = destructive.contains(tool.name)
            ? "[destructive]"
            : (tool.annotations.readOnlyHint == true ? "[read-only]" : "[write]")
        print("\(tool.name)  \(flag)")
    }
    print("\n\(definitions.count) tools")
}

// MARK: - mcp

/// Serve MCP over stdio until the client disconnects, answering from `backend`.
func runMCPServer(backend: ToolBackend) async throws {
    let server = Server(
        name: MacBridge.serverName,
        version: MacBridge.version,
        instructions: MacBridge.instructions,
        capabilities: .init(
            prompts: .init(listChanged: false),
            resources: .init(subscribe: false, listChanged: false),
            tools: .init(listChanged: false)
        )
    )

    // Resources are read by running the read tools through `backend`, so they get
    // the bridge's access checks and activity log without anything new in the app.
    let callTool: ResourceCatalog.CallTool = { try await backend.callTool($0, arguments: $1) }

    await server.withMethodHandler(ListResources.self) { _ in
        ListResources.Result(resources: ResourceCatalog.resources)
    }

    await server.withMethodHandler(ListResourceTemplates.self) { _ in
        ListResourceTemplates.Result(templates: ResourceCatalog.templates)
    }

    await server.withMethodHandler(ReadResource.self) { params in
        do {
            return ReadResource.Result(contents: [try await ResourceCatalog.read(params.uri, call: callTool)])
        } catch let error as ResourceCatalog.ResourceError {
            throw MCPError.serverError(code: ResourceCatalog.ResourceError.code,
                                       message: error.errorDescription ?? "Resource not found")
        } catch {
            // The client and stderr get the message, which can echo list names; the
            // persisted log gets the redacted form, as for a failed tool call.
            let message = (error as? MacBridgeError)?.errorDescription
                ?? (error as? BridgeClient.ClientError)?.errorDescription
                ?? error.localizedDescription
            let logged = (error as? MacBridgeError)?.logDescription
                ?? (error as? BridgeClient.ClientError)?.logDescription
                ?? "details withheld from the log"
            log("reading \(params.uri) failed: \(message)", isError: true,
                persisted: "reading a resource failed: \(logged)")
            throw MCPError.internalError(message)
        }
    }

    // Prompts are fixed text, so they are answered here rather than by the app:
    // they work before the app is running, and the calls they lead to go through
    // the bridge and its policy like any other.
    await server.withMethodHandler(ListPrompts.self) { _ in
        ListPrompts.Result(prompts: PromptCatalog.definitions)
    }

    await server.withMethodHandler(GetPrompt.self) { params in
        do {
            return try PromptCatalog.messages(for: params.name, arguments: params.arguments)
        } catch {
            throw MCPError.invalidParams(error.localizedDescription)
        }
    }

    await server.withMethodHandler(ListTools.self) { _ in
        ListTools.Result(tools: try await backend.listTools())
    }

    await server.withMethodHandler(CallTool.self) { params in
        do {
            let result = try await backend.callTool(params.name, arguments: params.arguments)
            return CallTool.Result(
                content: [.text(text: JSONText.encode(result), annotations: nil, _meta: nil)],
                structuredContent: Value?.some(result)
            )
        } catch {
            // Tool failures come back as an error *result*, not a protocol error:
            // the model should read what went wrong and correct itself, which a
            // JSON-RPC error would deny it.
            let message = (error as? MacBridgeError)?.errorDescription
                ?? (error as? BridgeClient.ClientError)?.errorDescription
                ?? error.localizedDescription
            // A bridged failure arrives as a ClientError carrying only the app's
            // redacted text for the log; its message can echo titles and names.
            let logged = (error as? MacBridgeError)?.logDescription
                ?? (error as? BridgeClient.ClientError)?.logDescription
                ?? "the tool failed (details withheld from the log)"
            log("\(params.name) failed: \(message)", isError: true,
                persisted: "\(params.name) failed: \(logged)")
            return CallTool.Result(
                content: [.text(text: message, annotations: nil, _meta: nil)],
                isError: true
            )
        }
    }

    log("serving over stdio — \(backend.describe)")
    try await server.start(transport: StdioTransport())
    await server.waitUntilCompleted()
}

/// The in-process backend for `--direct`, otherwise a connection to MacBridge.app,
/// made lazily (launching the app if needed) so the MCP server starts at once.
/// Throws only when the socket path can't be worked out.
func makeBackend(arguments: [String]) async throws -> ToolBackend {
    if arguments.contains("--direct") {
        return DirectBackend(registry: ToolRegistry())
    }

    let bridge = LazyBridge(
        clientName: ClientDetection.detect(arguments: arguments),
        socketURL: try BridgeProtocol.socketURL()
    )
    // Warm up in the background so the first tool call doesn't pay for launching
    // the app; a failure here is logged and retried by that call.
    Task { _ = try? await bridge.client() }
    return BridgeBackend(bridge: bridge)
}

// MARK: - Entry point

/// Subcommands the CLI answers to. Anything else — in particular an empty
/// argument list, which is how LaunchServices starts an app — is not ours, and
/// tells the single binary to run the GUI instead.
enum CLI {

    static let subcommands: Set<String> = ["mcp", "doctor", "tools", "status", "--help", "-h", "help", "--version", "version"]

    /// True when this process was invoked as a command-line tool rather than
    /// double-clicked or launched by an MCP client's `open`.
    ///
    /// An unknown `--flag` counts too, so it gets an error rather than silently
    /// starting a second copy of the app (as `--version` did before it existed).
    /// Single-dash arguments are left to the app: LaunchServices passes `-psn_…`
    /// and Xcode passes `-NSDocumentRevisionsDebugMode YES`.
    static func isCommandLineInvocation(_ arguments: [String]) -> Bool {
        guard let first = arguments.first else { return false }
        return subcommands.contains(first) || first.hasPrefix("--")
    }

    /// Run a subcommand. Returns normally so callers can exit as they see fit.
    static func run(_ arguments: [String]) async {
        switch arguments.first {
        case "mcp":
            do {
                try await runMCPServer(backend: try await makeBackend(arguments: arguments))
            } catch {
                let detail = (error as? BridgeClient.ClientError)?.errorDescription ?? error.localizedDescription
                log(detail)
                log("hint: `macbridge mcp --direct` serves the tools without the app")
                exit(1)
            }

        case "doctor":
            await runDoctor(requestAccess: arguments.contains("--request"))

        case "tools":
            runTools(showSchemas: arguments.contains("--schemas"))

        case "--help", "-h", "help":
            printUsage()

        case "status":
            var wait = 0.0
            if let flag = arguments.firstIndex(of: "--wait") {
                guard arguments.indices.contains(flag + 1), let seconds = Double(arguments[flag + 1]), seconds >= 0 else {
                    log("--wait needs a number of seconds, e.g. macbridge status --wait 20")
                    exit(2)
                }
                wait = seconds
            }
            exit(await runStatus(waitSeconds: wait))

        case "--version", "version":
            // One date: when this copy was built; the release date only for a
            // build outside make, which has no build date.
            let build = BuildInfo.current
            print("macbridge \(MacBridge.version), "
                + (build.isStamped ? build.summary : "\(MacBridge.releaseDate) (not stamped)"))

        case nil:
            printUsage()
            exit(1)

        case .some(let unknown):
            log("unknown command '\(unknown)'")
            printUsage()
            exit(1)
        }
    }
}
