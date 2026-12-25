//
//  ActivityGraph.swift
//  MacBridge (app) · MacBridge
//
//  The panel's graph of recent calls by app, with changes, failures and top tools.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import AppKit
import Charts
import MacBridgeKit
import SwiftUI

/// The last fifteen minutes of calls, a bar per minute stacked by app, with a line for
/// how many of them changed something and a mark over any minute with a failure.
/// Under it, the busiest tools.
///
/// Everything shares one scale, calls per minute: the line counts calls that are also
/// in the bars, so it can never rise above them.
struct ActivityGraph: View {
    @ObservedObject var log: ActivityLog
    /// The bar under the pointer, counted from the left. An index rather than a time, so
    /// moving within a bar redraws nothing.
    @State private var hovered: Int?

    private static let minutes = 15
    private static let maxTools = 4

    var body: some View {
        // Moves along each minute even when nothing is called.
        TimelineView(.everyMinute) { context in
            // A call can land after the timeline's own date; never drop the newest.
            let end = ActivityTimeline.endOfMinute(max(context.date, log.marks.last?.at ?? context.date))
            let slices = ActivityTimeline.slices(
                of: log.marks, endingAt: end, window: ActivityLog.chartWindow, count: Self.minutes)
            let total = slices.reduce(0) { $0 + $1.total }
            let selected = hovered.flatMap { slices.indices.contains($0) ? slices[$0] : nil }

            VStack(alignment: .leading, spacing: 8) {
                heading(total: total, selected: selected)
                chart(slices, selected: selected, end: end)
                if total == 0 {
                    Text(log.totalCalls == 0
                         ? "Nothing yet. Ask your assistant what\u{2019}s on your calendar."
                         : "No calls in the last 15 minutes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    legend(slices)
                    ToolBars(
                        tools: ActivityTimeline.tools(in: log.marks, endingAt: end, window: ActivityLog.chartWindow),
                        limit: Self.maxTools)
                }
            }
        }
    }

    // MARK: Heading

    /// The title and total, or the minute under the pointer in words.
    private func heading(total: Int, selected: ActivityTimeline.Slice?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Activity")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text(selected.map(Self.describe) ?? (total == 0 ? "Quiet" : Self.calls(total) + " in 15 min"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    fileprivate static func calls(_ count: Int) -> String { "\(count) call\(count == 1 ? "" : "s")" }

    /// "9:41 AM: 3 calls, 1 change, 1 failed".
    private static func describe(_ slice: ActivityTimeline.Slice) -> String {
        var parts = [calls(slice.total)]
        if slice.changes > 0 { parts.append("\(slice.changes) change\(slice.changes == 1 ? "" : "s")") }
        if slice.failures > 0 { parts.append("\(slice.failures) failed") }
        return slice.start.formatted(date: .omitted, time: .shortened) + ": " + parts.joined(separator: ", ")
    }

    // MARK: Chart

    private func chart(
        _ slices: [ActivityTimeline.Slice], selected: ActivityTimeline.Slice?, end: Date
    ) -> some View {
        let peak = slices.map(\.total).max() ?? 0
        // At least four calls tall, so one call isn't a skyscraper, and with headroom
        // for a failure mark over the tallest bar.
        let top = Double(max(peak, 4)) * 1.2
        let step = ActivityLog.chartWindow / Double(Self.minutes)
        // Centred by hand: a date bar otherwise sits on the edge of its minute.
        func middle(_ slice: ActivityTimeline.Slice) -> Date { slice.start.addingTimeInterval(step / 2) }

        return Chart {
            ForEach(slices, id: \.start) { slice in
                ForEach(Self.series(in: slices), id: \.self) { domain in
                    if slice.count(domain) > 0 {
                        BarMark(x: .value("Time", middle(slice)), y: .value("Calls", slice.count(domain)), width: 13)
                            .foregroundStyle(domain.color)
                            .cornerRadius(2)
                            .opacity(selected == nil || selected?.start == slice.start ? 1 : 0.45)
                    }
                }
            }
            if slices.contains(where: { $0.changes > 0 }) {
                ForEach(slices, id: \.start) { slice in
                    LineMark(x: .value("Time", middle(slice)), y: .value("Changes", slice.changes))
                        .foregroundStyle(Color.primary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
            ForEach(slices.filter { $0.failures > 0 }, id: \.start) { slice in
                PointMark(x: .value("Time", middle(slice)), y: .value("Failed", Double(slice.total) + top * 0.08))
                    .symbol { FailureMark() }
            }
        }
        .chartXScale(domain: end.addingTimeInterval(-ActivityLog.chartWindow)...end)
        .chartYScale(domain: 0...top)
        .chartXAxis {
            AxisMarks(values: [-15, -10, -5, 0].map { end.addingTimeInterval($0 * 60) }) { value in
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == 3 ? .topTrailing : .top) {
                    Text(["15 min ago", "10", "5", "Now"][value.index])
                }
            }
        }
        .chartYAxis {
            // Whole calls only: nobody makes half a call.
            AxisMarks(position: .leading, values: [0, max(peak, 4) / 2, max(peak, 4)]) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        var bar: Int?
                        if case .active(let point) = phase, let plot = proxy.plotFrame {
                            let position = (point.x - geometry[plot].minX) / max(geometry[plot].width, 1)
                            if (0..<1).contains(position) { bar = Int(position * CGFloat(Self.minutes)) }
                        }
                        if bar != hovered { hovered = bar }
                    }
            }
        }
        .frame(height: 96)
        // One element per minute with calls, saying what pointing at it shows.
        .accessibilityChildren {
            HStack {
                ForEach(slices.filter { $0.total > 0 }, id: \.start) { slice in
                    Rectangle().accessibilityLabel(Self.describe(slice))
                }
            }
        }
        .accessibilityLabel("Calls in the last 15 minutes")
        .accessibilityValue(Self.spokenSummary(slices))
    }

    /// The apps to stack, always in the same order; calls to unknown tools come last
    /// and only when there are any.
    private static func series(in slices: [ActivityTimeline.Slice]) -> [MacDomain?] {
        MacDomain.allCases + (slices.contains { $0.count(nil) > 0 } ? [nil] : [])
    }

    private static func spokenSummary(_ slices: [ActivityTimeline.Slice]) -> String {
        let total = slices.reduce(0) { $0 + $1.total }
        guard total > 0 else { return "None" }
        let apps = series(in: slices).compactMap { domain -> String? in
            let count = slices.reduce(0) { $0 + $1.count(domain) }
            return count > 0 ? "\(domain.name) \(count)" : nil
        }
        return ([calls(total)] + apps + [
            "changes \(slices.reduce(0) { $0 + $1.changes })", "failed \(slices.reduce(0) { $0 + $1.failures })",
        ]).joined(separator: ", ")
    }

    // MARK: Legend

    /// What each colour and mark means, with its count, so nothing rests on colour.
    private func legend(_ slices: [ActivityTimeline.Slice]) -> some View {
        let changes = slices.reduce(0) { $0 + $1.changes }
        let failures = slices.reduce(0) { $0 + $1.failures }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                ForEach(Self.series(in: slices), id: \.self) { domain in
                    key(domain.name, slices.reduce(0) { $0 + $1.count(domain) }) {
                        RoundedRectangle(cornerRadius: 2).fill(domain.color).frame(width: 8, height: 8)
                    }
                }
            }
            HStack(spacing: 12) {
                key("Changes made", changes) {
                    Capsule().fill(.primary).frame(width: 12, height: 1.5)
                }
                key("Failed", failures) { FailureMark() }
            }
        }
        // The chart's own description already says all of this.
        .accessibilityHidden(true)
    }

    private func key(_ name: String, _ count: Int, @ViewBuilder swatch: () -> some View) -> some View {
        HStack(spacing: 4) {
            swatch()
            Text(name).foregroundStyle(.secondary)
            Text("\(count)").monospacedDigit()
        }
        .font(.caption)
    }
}

/// The busiest tools, each with a bar for its share of the busiest one's calls.
private struct ToolBars: View {
    let tools: [ActivityTimeline.ToolCount]
    let limit: Int

    var body: some View {
        let most = max(tools.first?.calls ?? 0, 1)
        VStack(alignment: .leading, spacing: 4) {
            Text("Top tools")
                .font(.caption.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(tools.prefix(limit)) { tool in
                HStack(spacing: 8) {
                    Text(ToolRegistry.title(of: tool.tool))
                        .lineLimit(1)
                        .frame(width: 140, alignment: .leading)
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(tool.domain.color)
                            .frame(width: max(geometry.size.width * CGFloat(tool.calls) / CGFloat(most), 3))
                    }
                    .frame(height: 8)
                    // Always takes its space, or a failure would shorten the bar beside it.
                    FailureMark().opacity(tool.failures > 0 ? 1 : 0)
                    Text("\(tool.calls)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 18, alignment: .trailing)
                }
                .font(.caption)
                .help(tool.tool + (tool.failures > 0 ? " · \(tool.failures) failed" : ""))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ToolRegistry.title(of: tool.tool))
                .accessibilityValue(ActivityGraph.calls(tool.calls) + (tool.failures > 0 ? ", \(tool.failures) failed" : ""))
            }
            if tools.count > limit {
                Text("and \(tools.count - limit) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A small red cross: a shape as well as a colour, so a failure shows without either.
private struct FailureMark: View {
    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 8, weight: .heavy))
            .foregroundStyle(.red)
    }
}

extension MacDomain {
    /// The app's symbol in the panel.
    var symbol: String {
        switch self {
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .contacts: return "person.crop.circle"
        }
    }

    /// The app's colour in the graph and the activity list. Checked as a set, in light
    /// and dark, for telling apart with any kind of colour vision; change them together.
    var color: Color {
        switch self {
        case .calendar: return Self.adaptive(light: 0x257DE0, dark: 0x338CED)
        case .reminders: return Self.adaptive(light: 0xF47230, dark: 0xE76624)
        case .contacts: return Self.adaptive(light: 0x00B894, dark: 0x00A888)
        }
    }

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

private extension MacDomain? {
    var color: Color { self?.color ?? .gray }
    var name: String { self?.displayName ?? "Other" }
}
