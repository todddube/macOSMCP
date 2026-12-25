//
//  MenuContent.swift
//  MacBridge (app) · MacBridge
//
//  The menu-bar panel: live activity, access, clients and permissions.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import MacBridgeKit
import SwiftUI

/// The menu-bar panel: whether the bridge is up, whether clients may write, what is
/// granted, who is connected, and what they just did. Read-only is switchable here;
/// the rest of the policy, launch at login and diagnostics live in Settings.
struct MenuContent: View {
    @ObservedObject var model: AppModel
    /// Observed separately: `AppModel.log` is itself an ObservableObject, and a
    /// nested one does not republish through its parent, so watching only `model`
    /// would leave the activity list frozen.
    @ObservedObject var log: ActivityLog
    /// Not observed: it ticks 30 times a second while busy, and only
    /// ``BridgeTrafficView`` draws from it. Observing it here re-ran this whole
    /// panel every frame, open or closed, at about 40% CPU.
    let traffic: BridgeTraffic
    let settings: SettingsOpener

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The content's natural height, so the scroll view can be exactly as tall as
    /// the content until it hits the cap.
    @State private var contentHeight: CGFloat = 0

    /// The tallest the panel may be: the menu-bar screen's usable height, less room
    /// for the menu bar's shadow and a margin, so it never runs off a small display.
    private var maxHeight: CGFloat {
        let screen = NSScreen.screens.first ?? NSScreen.main
        return (screen?.visibleFrame.height ?? 800) - 80
    }

    var body: some View {
        ScrollView {
            content
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
        }
        .frame(width: 380, height: contentHeight > 0 ? min(contentHeight, maxHeight) : nil)
        .frame(maxHeight: maxHeight)
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        // Permissions can change in System Settings while the panel is closed, so
        // each opening re-reads them. The read is cheap.
        .onAppear { model.refreshPermissions() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let other = model.runningCopyMismatch {
                copyMismatchWarning(other)
            }
            liveCard
            accessRow
            clients
            permissions
            footer
        }
        .padding(14)
        .frame(width: 380)
    }

    /// A section's title, read by VoiceOver as a heading so the panel can be
    /// navigated section by section.
    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    /// A status symbol that cross-fades when it changes, unless Reduce Motion is on.
    private func statusSymbol(_ name: String, tint: Color) -> some View {
        Image(systemName: name)
            .foregroundStyle(tint)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("MacBridge")
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Text("\(model.toolCount) tools")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Access

    /// Whether clients may write, always shown and switchable here: the menu-bar
    /// icon's corner badge says the same thing, and Read-only's refusal tells the
    /// model the user can turn it off in this panel.
    ///
    /// Both modes are named, rather than a switch labelled with one of them, which
    /// left "off" to mean "clients may write".
    private var accessRow: some View {
        let readOnly = model.policy.readOnly
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: readOnly ? "lock.circle.fill" : "pencil.circle.fill")
                    .font(.title3)
                    // White glyph on a tinted disc in both modes; grey on grey hid the lock.
                    .foregroundStyle(.white, readOnly ? Color.secondary : .orange)
                    .symbolRenderingMode(.palette)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
                sectionTitle("Clients can")
                Spacer()
                Picker("Clients can", selection: $model.policy.readOnly) {
                    Text("Read only").tag(true)
                    Text("Read & write").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Text(readOnly
                 ? "See your calendars, reminders and contacts, and change nothing."
                 : "Also add, change and complete events and reminders. Contacts are never changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .panelCard(tint: readOnly ? nil : .orange)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: readOnly)
    }

    /// The failure that is otherwise invisible: this app running while the clients
    /// are configured for a different copy, so calls go to whichever grabbed the
    /// socket — possibly one with no permissions.
    @ViewBuilder
    private func copyMismatchWarning(_ otherPath: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Another copy is configured")
                    .font(.caption.weight(.semibold))
            }
            Text("Your client points at a different MacBridge, so this one will not serve it:")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(otherPath)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard(tint: .orange)
    }

    private var statusColor: Color {
        switch model.state {
        case .listening: return .green
        case .stopped: return .secondary
        case .failed: return .red
        }
    }

    private var statusText: String {
        switch model.state {
        case .listening:
            let calls = log.totalCalls
            guard calls > 0 else { return "Listening — no calls yet" }
            return "Listening — \(calls) call\(calls == 1 ? "" : "s")"
                + (log.failedCalls > 0 ? ", \(log.failedCalls) failed" : "")
        case .stopped:
            return "Not listening"
        case .failed(let message):
            return message
        }
    }

    // MARK: Permissions

    /// What macOS lets MacBridge read. One line of ticks once everything is granted;
    /// a row with a button for anything that isn't.
    private var permissions: some View {
        let granted = MacDomain.allCases.filter(model.hasAccess)
        let missing = MacDomain.allCases.filter { !model.hasAccess($0) }
        return VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Mac Access")

            if !granted.isEmpty {
                HStack(spacing: 14) {
                    ForEach(granted, id: \.self) { domain in
                        HStack(spacing: 4) {
                            statusSymbol("checkmark.circle.fill", tint: .green)
                            Text(domain.displayName)
                        }
                        .font(.callout)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(domain.displayName), granted")
                    }
                }
            }
            ForEach(missing, id: \.self) { domain in
                HStack(spacing: 6) {
                    // An HStack, not a Group: a Group's modifiers apply to each child
                    // separately, so .combine on it would merge nothing.
                    HStack(spacing: 6) {
                        statusSymbol(domain.isRequired ? "exclamationmark.circle" : "plus.circle",
                                     tint: domain.isRequired ? .orange : .secondary)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(domain.displayName)
                                .font(.callout)
                            Text(missingText(domain))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer()
                    // A restricted domain can't be granted here or in System Settings,
                    // so a Grant button would lead nowhere.
                    if !model.isRestricted(domain) {
                        Button("Grant…") { model.requestAccess(to: domain) }
                            .controlSize(.small)
                            .accessibilityLabel("Grant access to \(domain.displayName)")
                    }
                }
            }
        }
    }

    private func missingText(_ domain: MacDomain) -> String {
        if model.isRestricted(domain) { return "Managed by your organization" }
        let status = model.statusText(domain)
        return domain.isRequired ? status.prefix(1).uppercased() + status.dropFirst()
            : "Optional: look up people, never change them"
    }

    // MARK: Clients

    /// Every AI client MacBridge knows, with its setup and its connection in one row.
    ///
    /// MacBridge is only half of the setup: a client has to be told to run
    /// `macbridge mcp`. Nothing errors if that never happens — the app just sits
    /// here with no clients — so this section says so in as many words.
    private var clients: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Clients")
                Spacer()
                Button("Check Again") { model.refreshClientSetup() }
                    .buttonStyle(.link)
                    .font(.caption)
            }

            if !model.hasConfiguredClient, log.clients.isEmpty {
                StatusNote(symbol: "exclamationmark.triangle.fill", tint: .orange, font: .caption,
                           text: "No AI client is pointed at MacBridge yet, so nothing can use it. Connect one below.")
            }

            ForEach(model.clientHealth, id: \.client.id) { entry in
                clientRow(entry.client, health: entry.health)
            }
            // Clients with no setup row of their own, such as Cursor.
            ForEach(otherClients) { group in
                HStack(spacing: 8) {
                    healthDot(.good)
                    Text(group.name)
                    Spacer()
                    Text(connectedText(group))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var otherClients: [ActivityLog.ClientGroup] {
        log.clientGroups.filter { group in !model.clientSetup.contains { $0.name == group.name } }
    }

    private func connectedText(_ group: ActivityLog.ClientGroup) -> String {
        group.sessions.count > 1 ? "Connected · \(group.sessions.count) sessions" : "Connected"
    }

    /// The same colour as the client's dot under the menu-bar icon.
    private func healthDot(_ level: ClientHealth.Level) -> some View {
        Circle()
            .fill(Color(nsColor: StatusDots.color(for: level)))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func clientRow(_ client: ClientSetup, health: ClientHealth) -> some View {
        let group = log.clientGroups.first { $0.name == client.name }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    healthDot(health.level)
                    Text(client.name)
                    Spacer()
                    Text(health.level == .good ? group.map(connectedText) ?? health.reason : health.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

                if client.isReady {
                    if model.connectingClientID == client.id {
                        ProgressView().controlSize(.mini)
                    }
                    Menu {
                        Button("Disconnect \(client.name)") { model.disconnect(client) }
                        Button("Reveal Config File") { model.revealConfig(at: client.configPath) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(model.connectingClientID == client.id)
                    .help("Options for \(client.name)")
                    .accessibilityLabel("Options for \(client.name)")
                }
            }

            switch client.status {
            case .ready:
                // Keep the "restart Claude Desktop" reminder visible after Connect,
                // since the row flips to ready the moment the config is written.
                if let result = model.setupResult, result.clientID == client.id {
                    StatusNote(symbol: result.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                               tint: result.isError ? .orange : .green, text: result.message)
                }

            case .notInstalled:
                EmptyView()

            case .pointsElsewhere(let command):
                // Almost always a config left over from a DerivedData build, which
                // fails only when the user next tries to use it.
                Text(command)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(command)
                setupActions(for: client)

            case .notConfigured:
                setupActions(for: client)
            }
        }
    }

    /// One click to connect a client, with the copy-and-paste routes kept as a
    /// fallback for when the click can't do it (no `claude` CLI, unreadable config).
    @ViewBuilder
    private func setupActions(for client: ClientSetup) -> some View {
        let isRepair = client.status != .notConfigured
        let isConnecting = model.connectingClientID == client.id
        HStack(spacing: 6) {
            Button(isRepair ? "Fix Connection" : "Connect \(client.name)") { model.connect(client) }
                .controlSize(.small)
                .panelButton(prominent: true)
                .disabled(isConnecting)
            if isConnecting {
                ProgressView().controlSize(.mini)
            }
            Spacer()
            Menu("Manual Setup") {
                if client.id == "claude-code" {
                    Button("Copy Terminal Command") { model.copyClaudeCodeCommand() }
                }
                Button("Copy JSON") { model.copyClientConfiguration() }
                Button("Reveal Config File") { model.revealConfig(at: client.configPath) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.caption2)
        }

        if let result = model.setupResult, result.clientID == client.id {
            StatusNote(symbol: result.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                       tint: result.isError ? .orange : .green, text: result.message)
                .textSelection(.enabled)
        }
    }

    // MARK: Activity

    /// What is happening and what just happened: calls crossing the bridge, the last
    /// fifteen minutes as a chart, and the latest few calls in words.
    ///
    /// A status view, not a log: the durable record is `BridgeLog`'s file, reachable
    /// from Settings.
    private var liveCard: some View {
        let rows = log.recent
        return VStack(alignment: .leading, spacing: 10) {
            BridgeTrafficView(
                traffic: traffic,
                alert: !model.state.isListening,
                client: log.trafficLabel,
                available: Set(MacDomain.allCases.filter(model.hasAccess))
            )
            ActivityChart(log: log)

            if rows.isEmpty {
                Text("Nothing yet. Ask your assistant what\u{2019}s on your calendar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(rows) { entry in activityRow(entry) }
                }
            }
        }
        .panelCard()
    }

    private func activityRow(_ entry: ActivityLog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.ok ? entry.domain?.symbol ?? "circle" : "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(entry.ok ? AnyShapeStyle(entry.kind.tint) : AnyShapeStyle(.red))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(entry.phrase)
                        .font(.callout)
                        .lineLimit(1)
                    if entry.repeatCount > 1 {
                        Text("×\(entry.repeatCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                // Why it failed, or what came back; the whole message is a hover away.
                if let line = entry.ok ? entry.summary : entry.detail {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            Text(entry.at, format: .dateTime.hour().minute())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help(entry.ok ? "\(entry.tool) · \(entry.client)" : entry.detail ?? entry.tool)
        // Red is the only sign of a failure on screen; say it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activityLabel(entry))
    }

    /// One activity row in words: the time, the tool, whether it failed and why.
    private func activityLabel(_ entry: ActivityLog.Entry) -> String {
        var parts = [entry.timeText, entry.phrase]
        if entry.repeatCount > 1 { parts.append("\(entry.repeatCount) times") }
        if entry.ok {
            if let summary = entry.summary { parts.append(summary) }
        } else {
            parts.append("failed")
            if let detail = entry.detail { parts.append(detail) }
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Footer

    private var buildLine: String {
        let build = BuildInfo.current
        // An unstamped build's line already opens with the version.
        return build.number == nil ? build.displayLine : "\(MacBridge.version) · \(build.displayLine)"
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Button("Settings…") { settings.open() }
                Button("About") { AboutWindow.show() }
                    .accessibilityLabel("About MacBridge")
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .accessibilityLabel("Quit MacBridge")
            }
            .controlSize(.small)
            .panelButton()
            // Which build is running, in plain sight: after an install, this is
            // how to tell the new copy from an old one still in the menu bar.
            Text(buildLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .textSelection(.enabled)
        }
    }
}

/// The last fifteen minutes of calls as stacked bars, oldest on the left, in the same
/// colours as the cars: blue reads, orange changes, red deletes and failures.
private struct ActivityChart: View {
    @ObservedObject var log: ActivityLog

    private static let bars = 45
    private static let height: CGFloat = 22

    var body: some View {
        // Slides along while the panel is open even when nothing is called.
        TimelineView(.periodic(from: .now, by: 10)) { context in
            // A call can land after the timeline's own date; never drop the newest.
            let now = max(context.date, log.marks.last?.at ?? context.date)
            let slices = ActivityTimeline.slices(
                of: log.marks, now: now, window: ActivityLog.chartWindow, count: Self.bars)
            let total = slices.reduce(0) { $0 + $1.total }
            VStack(spacing: 3) {
                Canvas { canvas, size in draw(slices, in: canvas, size: size) }
                    .frame(height: Self.height)
                HStack {
                    Text("15 min ago")
                    Spacer()
                    Text(total == 0 ? "Quiet" : "\(total) call\(total == 1 ? "" : "s")")
                    Spacer()
                    Text("Now")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last 15 minutes")
            .accessibilityValue(total == 1 ? "1 call" : "\(total) calls")
        }
    }

    private func draw(_ slices: [ActivityTimeline.Slice], in canvas: GraphicsContext, size: CGSize) {
        let step = size.width / CGFloat(Self.bars)
        let width = step * 0.6
        // At least four calls to the full height, so one call isn't a skyscraper.
        let peak = CGFloat(max(slices.map(\.total).max() ?? 0, 4))
        for (index, slice) in slices.enumerated() {
            let x = CGFloat(index) * step + (step - width) / 2
            // A quiet slice keeps a dot on the baseline, so the axis is always visible.
            guard slice.total > 0 else {
                let dot = CGRect(x: x, y: size.height - 2, width: width, height: 2)
                canvas.fill(Path(roundedRect: dot, cornerRadius: 1), with: .style(.quaternary))
                continue
            }
            var column = canvas
            let full = max(CGFloat(slice.total) / peak * size.height, 4)
            column.clip(to: Path(roundedRect: CGRect(x: x, y: size.height - full, width: width, height: full),
                                 cornerRadius: width / 3))
            var y = size.height
            for kind in ActivityTimeline.Kind.allCases where slice.count(kind) > 0 {
                let part = full * CGFloat(slice.count(kind)) / CGFloat(slice.total)
                y -= part
                column.fill(Path(CGRect(x: x, y: y, width: width, height: part)), with: .color(kind.color))
            }
        }
    }
}

private extension ActivityTimeline.Kind {
    var color: Color {
        switch self {
        case .read: return .blue
        case .write: return .orange
        case .destructive, .failed: return .red
        }
    }
}

private extension ActivityLog.Kind {
    /// The colour of this kind of call, as its car on the bridge has.
    var tint: Color {
        switch self {
        case .read: return .blue
        case .write: return .orange
        case .destructive: return .red
        case .connection: return .secondary
        }
    }
}

private extension View {
    /// A section set apart on a plain fill. Not glass: the panel is already a glass
    /// surface on macOS 26 and later, and content on it takes fills, not more glass.
    func panelCard(tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return padding(10)
            .background(tint.map { AnyShapeStyle($0.opacity(0.12)) } ?? AnyShapeStyle(.quaternary.opacity(0.5)), in: shape)
            .overlay(shape.strokeBorder(tint.map { AnyShapeStyle($0.opacity(0.45)) } ?? AnyShapeStyle(.separator), lineWidth: 0.5))
    }

    /// The system's glass buttons on macOS 26 and later, bordered ones before.
    @ViewBuilder
    func panelButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

/// An icon and a note: the colour is on the symbol, and the text stays in a
/// legible label colour.
struct StatusNote: View {
    let symbol: String
    let tint: Color
    var font: Font = .caption2
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(font)
                .accessibilityHidden(true)
            Text(text)
                .font(font)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The panel content's height, reported up so the scroll view can size to it.
private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
