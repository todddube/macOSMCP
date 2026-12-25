//
//  ActivityTimelineTests.swift
//  MacBridgeKitTests · MacBridge
//
//  The panel's chart slices, activity wording and busy-time totals.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import Testing

@testable import MacBridgeKit

@Suite("Activity timeline")
struct ActivityTimelineTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Calls land in their slice, newest last; older and future ones are dropped")
    func slicing() {
        let marks: [ActivityTimeline.Mark] = [
            .init(at: now, kind: .read), .init(at: now.addingTimeInterval(-5), kind: .failed),
            .init(at: now.addingTimeInterval(-59), kind: .write),
            .init(at: now.addingTimeInterval(-60), kind: .read), .init(at: now.addingTimeInterval(1), kind: .read),
        ]
        let slices = ActivityTimeline.slices(of: marks, now: now, window: 60, count: 6)
        #expect(slices.map(\.total) == [1, 0, 0, 0, 0, 2])
        #expect(slices[0].count(.write) == 1)
        #expect(slices[5].count(.failed) == 1)
    }

    @Test("Degenerate sizes give nothing rather than trapping")
    func degenerate() {
        #expect(ActivityTimeline.slices(of: [], now: now, window: 60, count: 0).isEmpty)
        #expect(ActivityTimeline.slices(of: [], now: now, window: 0, count: 5).isEmpty)
    }

    @Test("Calls are described in words", arguments: [
        ("calendar_search_events", true, "Searched events"),
        ("reminders_bulk_update", true, "Updated several reminders"),
        ("calendar_cancel_event", false, "Couldn\u{2019}t cancel event"),
        ("mystery_tool", true, "mystery_tool"),
    ])
    func phrases(tool: String, ok: Bool, expected: String) {
        #expect(ActivitySummary.phrase(tool: tool, ok: ok) == expected)
    }

    @Test("Every tool's title starts with a verb the list can put in the past tense")
    func everyToolHasAPastTense() {
        for tool in ToolRegistry.definitions() {
            let verb = ToolRegistry.title(of: tool.name).split(separator: " ").first.map(String.init) ?? ""
            #expect(!ActivitySummary.phrase(tool: tool.name, ok: true).hasPrefix(verb + " "), "\(tool.name)")
        }
    }
}

@Suite("Busy time")
struct BusyTimeTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func span(_ day: Int, _ hour: Int, hours: Double) -> DateInterval {
        DateInterval(start: calendar.date(from: DateComponents(year: 2027, month: 6, day: day, hour: hour))!,
                     duration: hours * 3600)
    }

    @Test("Overlapping events count once")
    func overlaps() {
        #expect(FreeBusy.minutes(in: [span(1, 9, hours: 2), span(1, 10, hours: 2), span(1, 15, hours: 1)]) == 240)
        #expect(FreeBusy.minutes(in: []) == 0)
    }

    @Test("An event past midnight is split between its days")
    func midnight() {
        let days = FreeBusy.busyDays([span(1, 23, hours: 3), span(4, 9, hours: 1)], calendar: calendar)
        #expect(days.map(\.minutes) == [60, 120, 60])
        #expect(days.first?.first == span(1, 23, hours: 1).start)
    }
}
