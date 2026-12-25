//
//  ActivityTimeline.swift
//  MacBridgeKit · MacBridge
//
//  Counts recent calls into equal slices of time, for the panel's activity chart.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// Recent tool calls grouped into equal slices of time, oldest first, and by tool.
///
/// Pure, so the arithmetic is testable; the panel only draws the result.
public enum ActivityTimeline {

    /// One call: when it finished, which tool it was and what came of it.
    public struct Mark: Sendable, Equatable {
        public let at: Date
        public let tool: String
        /// The app whose data the tool is about; nil for an unknown tool name.
        public let domain: MacDomain?
        public let ok: Bool
        /// True when the call changed something: a write that worked.
        public let isChange: Bool

        public init(at: Date, tool: String, ok: Bool) {
            self.at = at
            self.tool = tool
            self.ok = ok
            domain = ToolRegistry.domain(of: tool)
            isChange = ok && ToolRegistry.changesData(tool)
        }
    }

    /// The calls in one slice. Changes and failures are also counted under their app.
    public struct Slice: Sendable, Equatable {
        /// When the slice begins.
        public let start: Date
        public private(set) var total = 0
        public private(set) var changes = 0
        public private(set) var failures = 0
        private var byDomain: [MacDomain?: Int] = [:]

        init(start: Date) { self.start = start }

        /// Calls about one app; nil counts calls to unknown tools.
        public func count(_ domain: MacDomain?) -> Int { byDomain[domain] ?? 0 }

        mutating func add(_ mark: Mark) {
            total += 1
            byDomain[mark.domain, default: 0] += 1
            if mark.isChange { changes += 1 }
            if !mark.ok { failures += 1 }
        }
    }

    /// How often one tool was called.
    public struct ToolCount: Sendable, Equatable, Identifiable {
        public let tool: String
        public let domain: MacDomain?
        public var calls = 0
        public var failures = 0
        public var id: String { tool }
    }

    /// The end of the clock minute `date` is in. Slices that end here cover whole clock
    /// minutes, so a finished one keeps its calls as time passes.
    public static func endOfMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60)
    }

    /// The `window` seconds before `end` in `count` slices; calls outside it are left out.
    public static func slices(of marks: [Mark], endingAt end: Date, window: TimeInterval, count: Int) -> [Slice] {
        guard count > 0, window > 0 else { return [] }
        let start = end.addingTimeInterval(-window)
        let length = window / Double(count)
        var slices = (0..<count).map { Slice(start: start.addingTimeInterval(Double($0) * length)) }
        for mark in marks where mark.at >= start && mark.at < end {
            slices[min(Int(mark.at.timeIntervalSince(start) / length), count - 1)].add(mark)
        }
        return slices
    }

    /// The tools called in the `window` seconds before `end`, busiest first and then by
    /// name, so equal ones keep their places.
    public static func tools(in marks: [Mark], endingAt end: Date, window: TimeInterval) -> [ToolCount] {
        var byTool: [String: ToolCount] = [:]
        let start = end.addingTimeInterval(-window)
        for mark in marks where mark.at >= start && mark.at < end {
            byTool[mark.tool, default: ToolCount(tool: mark.tool, domain: mark.domain)].calls += 1
            if !mark.ok { byTool[mark.tool]?.failures += 1 }
        }
        return byTool.values.sorted { $0.calls != $1.calls ? $0.calls > $1.calls : $0.tool < $1.tool }
    }
}
