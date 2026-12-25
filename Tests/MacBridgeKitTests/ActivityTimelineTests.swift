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

    private func mark(_ secondsAgo: TimeInterval, _ tool: String, ok: Bool = true) -> ActivityTimeline.Mark {
        .init(at: now.addingTimeInterval(-secondsAgo), tool: tool, ok: ok)
    }

    @Test("Calls land in their slice, newest last; older and future ones are dropped")
    func slicing() {
        let marks = [
            mark(1, "calendar_search_events"), mark(5, "reminders_create_reminder", ok: false),
            mark(60, "reminders_create_reminder"),
            mark(61, "calendar_search_events"), mark(0, "calendar_search_events"),
        ]
        let slices = ActivityTimeline.slices(of: marks, endingAt: now, window: 60, count: 6)
        #expect(slices.map(\.total) == [1, 0, 0, 0, 0, 2])
        #expect(slices[0].count(.reminders) == 1)
        #expect(slices[0].changes == 1)
        #expect(slices[0].start == now.addingTimeInterval(-60))
        #expect(slices[5].count(.calendar) == 1)
        #expect(slices[5].failures == 1)
        #expect(slices[5].changes == 0, "a failed write changed nothing")
    }

    @Test("A finished minute keeps its calls as time passes")
    func finishedMinutesAreStable() {
        let marks = [mark(0, "calendar_search_events"), mark(30, "calendar_search_events"), mark(70, "reminders_list_lists")]
        func counts(at date: Date) -> [Date: Int] {
            let end = ActivityTimeline.endOfMinute(date)
            #expect(end > date && end.timeIntervalSince(date) <= 60)
            let slices = ActivityTimeline.slices(of: marks, endingAt: end, window: 900, count: 15)
            return Dictionary(uniqueKeysWithValues: slices.filter { $0.total > 0 }.map { ($0.start, $0.total) })
        }
        let first = counts(at: now)
        #expect(first.values.reduce(0, +) == 3)
        for later in [1.0, 25, 59, 61, 200] { #expect(counts(at: now.addingTimeInterval(later)) == first) }
    }

    @Test("Only a write that can change data is a change, and an unknown tool still counts")
    func classification() {
        #expect(!mark(0, "calendar_open_event").isChange)
        #expect(!mark(0, "contacts_search_contacts").isChange)
        #expect(mark(0, "calendar_cancel_event").isChange)
        let slices = ActivityTimeline.slices(of: [mark(1, "mystery", ok: false)], endingAt: now, window: 60, count: 1)
        #expect(slices[0].count(nil) == 1)
    }

    @Test("Tools are ranked by calls, ties by name, within the window")
    func toolRanking() {
        let tools = ActivityTimeline.tools(in: [
            mark(1, "reminders_list_lists"), mark(2, "calendar_search_events"),
            mark(3, "contacts_list_groups"), mark(4, "contacts_list_groups", ok: false),
            mark(90, "calendar_search_events"),
        ], endingAt: now, window: 60)
        #expect(tools.map(\.tool) == ["contacts_list_groups", "calendar_search_events", "reminders_list_lists"])
        #expect(tools[0].calls == 2)
        #expect(tools[0].failures == 1)
        #expect(tools[1].calls == 1)
    }

    @Test("Degenerate sizes give nothing rather than trapping")
    func degenerate() {
        #expect(ActivityTimeline.slices(of: [], endingAt: now, window: 60, count: 0).isEmpty)
        #expect(ActivityTimeline.slices(of: [], endingAt: now, window: 0, count: 5).isEmpty)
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
