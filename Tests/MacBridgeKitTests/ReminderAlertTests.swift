//
//  ReminderAlertTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Reminder alerts, start dates and due-date moves, on unsaved reminders.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import EventKit
import Foundation
import Testing

@testable import MacBridgeKit

/// Unsaved reminders only, so nothing here needs access or touches real data.
@Suite("Reminder alerts")
struct ReminderAlertTests {

    private let store = EKEventStore()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 6, day: day, hour: hour, minute: minute))!
    }

    private func reminder(due: Date?, hasTime: Bool = true) -> EKReminder {
        let reminder = EKReminder(eventStore: store)
        if let due { RemindersService.moveDue(to: (due, hasTime), on: reminder, alarmAtDue: false) }
        return reminder
    }

    private func alerts(_ reminder: EKReminder) -> [Date] {
        (reminder.alarms ?? []).compactMap(\.absoluteDate).sorted()
    }

    @Test("Alerts are set at fixed times before the due time")
    func setsAlerts() throws {
        let item = reminder(due: at(10, 14))
        try RemindersService.setAlerts(minutesBefore: [0, 60], on: item)
        #expect(alerts(item) == [at(10, 13), at(10, 14)])
    }

    @Test("New alerts replace earlier ones but keep one after the due time")
    func replacesAlerts() throws {
        let item = reminder(due: at(10, 14))
        item.addAlarm(EKAlarm(absoluteDate: at(10, 9)))
        item.addAlarm(EKAlarm(absoluteDate: at(11, 9)))
        try RemindersService.setAlerts(minutesBefore: [30], on: item)
        #expect(alerts(item) == [at(10, 13, 30), at(11, 9)])
        try RemindersService.setAlerts(minutesBefore: [], on: item)
        #expect(alerts(item) == [at(11, 9)])
    }

    @Test("Alerts before due need a time of day to count from")
    func needsTime() {
        #expect(throws: MacBridgeError.self) {
            try RemindersService.setAlerts(minutesBefore: [10], on: reminder(due: at(10, 0), hasTime: false))
        }
        #expect(throws: MacBridgeError.self) {
            try RemindersService.setAlerts(minutesBefore: [10], on: reminder(due: nil))
        }
    }

    @Test("Moving due carries early alerts along and replaces the one at the due time")
    func moveCarriesAlerts() throws {
        let item = reminder(due: at(10, 14))
        try RemindersService.setAlerts(minutesBefore: [0, 60], on: item)
        RemindersService.moveDue(to: (at(12, 17), true), on: item, alarmAtDue: true)
        #expect(alerts(item) == [at(12, 16), at(12, 17)])
    }

    @Test("A new date without a time keeps each reminder's own time in a bulk move")
    func bulkKeepsTime() {
        let timed = RemindersService.keepingTime((at(20, 0), false), of: reminder(due: at(10, 9, 30)))
        #expect(timed.date == at(20, 9, 30))
        #expect(timed.hasTime)
        let dateOnly = RemindersService.keepingTime((at(20, 0), false), of: reminder(due: at(10, 0), hasTime: false))
        #expect(!dateOnly.hasTime)
    }

    @Test("A start date after the new due date moves back with it")
    func startFollowsDue() {
        let item = reminder(due: at(20, 9))
        item.startDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at(18, 9))
        RemindersService.moveDue(to: (at(10, 9), true), on: item, alarmAtDue: false)
        #expect(item.startDateComponents?.day == 10)
    }

    @Test("A date-only start leaves the due time alone")
    func startKeepsDueTime() throws {
        let item = reminder(due: at(10, 14))
        RemindersService.setStart((at(8, 0), false), on: item)
        #expect(item.dueDateComponents?.hour == 14)
        #expect(item.startDateComponents?.day == 8)
        try RemindersService.setAlerts(minutesBefore: [60], on: item)
        #expect(alerts(item) == [at(10, 13)])
        RemindersService.setStart(nil, on: item)
        #expect(item.dueDateComponents?.hour == 14)
    }

    @Test("Giving a date-only reminder a due time gives its date-only start one too")
    func newDueTimeKeepsStartDay() {
        let item = reminder(due: at(10, 0), hasTime: false)
        RemindersService.setStart((at(8, 0), false), on: item)
        #expect(item.startDateComponents?.hour == nil)
        RemindersService.moveDue(to: (at(12, 15), true), on: item, alarmAtDue: false)
        #expect(item.dueDateComponents?.hour == 15)
        #expect(item.startDateComponents?.day == 8)
        #expect(item.startDateComponents?.hour == 0)
    }

    @Test("Removing the due date takes EventKit's copy of it out of the start, but not a real start")
    func removingDueClearsMirroredStart() {
        let mirrored = reminder(due: at(10, 14))
        RemindersService.moveDue(to: nil, on: mirrored, alarmAtDue: false)
        #expect(mirrored.dueDateComponents == nil)
        #expect(mirrored.startDateComponents == nil)

        let own = reminder(due: at(10, 14))
        RemindersService.setStart((at(8, 9), true), on: own)
        RemindersService.moveDue(to: nil, on: own, alarmAtDue: false)
        #expect(own.startDateComponents?.day == 8)
    }

    @Test("A start earlier on a date-only due day is kept")
    func startOnDueDay() {
        let item = reminder(due: at(20, 9))
        RemindersService.setStart((at(10, 9), true), on: item)
        RemindersService.moveDue(to: (at(10, 0), false), on: item, alarmAtDue: false)
        #expect(item.startDateComponents?.day == 10)
        #expect(item.dueDateComponents?.day == 10)
    }

    @Test("Alerts on a date-only reminder move with it, and can be removed")
    func dateOnlyAlerts() throws {
        let item = reminder(due: at(10, 14))
        try RemindersService.setAlerts(minutesBefore: [60], on: item)
        RemindersService.moveDue(to: (at(12, 0), false), on: item, alarmAtDue: false)
        #expect(alerts(item) == [at(12, 13)])
        RemindersService.moveDue(to: (at(20, 0), false), on: item, alarmAtDue: false)
        #expect(alerts(item) == [at(20, 13)])
        try RemindersService.setAlerts(minutesBefore: [], on: item)
        #expect(alerts(item).isEmpty)
    }

    @Test("A bulk move alerts at the new time only where the old time alerted")
    func bulkAddsNoAlerts() throws {
        let silent = reminder(due: at(10, 9))
        #expect(!RemindersService.wantsAlertAtNewDue(silent))
        try RemindersService.setAlerts(minutesBefore: [60], on: silent)
        #expect(!RemindersService.wantsAlertAtNewDue(silent))
        try RemindersService.setAlerts(minutesBefore: [0], on: silent)
        #expect(RemindersService.wantsAlertAtNewDue(silent))
        #expect(RemindersService.wantsAlertAtNewDue(reminder(due: nil)))
    }

    @Test("A due time stored in another zone keeps its local time of day")
    func bulkKeepsLocalTime() throws {
        let item = EKReminder(eventStore: store)
        var parts = DateComponents(year: 2027, month: 6, day: 10, hour: 9)
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone(identifier: "Asia/Tokyo")
        item.dueDateComponents = parts
        let stored = try #require(item.dueDateComponents.flatMap(Calendar.current.date(from:)))
        let moved = RemindersService.keepingTime((at(14, 0), false), of: item).date
        let clock: Set<Calendar.Component> = [.hour, .minute]
        #expect(Calendar.current.dateComponents(clock, from: moved) == Calendar.current.dateComponents(clock, from: stored))
        #expect(Calendar.current.component(.day, from: moved) == 14)
    }

    @Test("Bulk update checks everything before asking for access")
    func bulkValidation() async {
        let service = RemindersService()
        await #expect(throws: MacBridgeError.missingArgument("reminder_ids")) {
            _ = try await service.bulkUpdate(Arguments(["completed": .bool(true)]))
        }
        await #expect(throws: MacBridgeError.self, "nothing to change") {
            _ = try await service.bulkUpdate(Arguments(["reminder_ids": .array([.string("a")])]))
        }
    }
}
