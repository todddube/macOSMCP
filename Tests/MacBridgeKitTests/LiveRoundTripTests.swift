//
//  LiveRoundTripTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Opt-in tests against real Calendar and Reminders data.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP
import Testing

@testable import MacBridgeKit

/// True when live tests are requested *and* the domain is actually granted, so a
/// missing permission skips the suite rather than failing it.
func liveTestsEnabled(_ domain: EventKitDomain) -> Bool {
    guard ProcessInfo.processInfo.environment["MACBRIDGE_LIVE"] != nil else { return false }
    return EventKitAuthorization.hasFullAccess(EventKitAuthorization.status(for: domain))
}

/// Live round-trip against real EventKit data.
///
/// Opt-in, because these tests need Calendar and Reminders permission and they
/// write to the user's actual Reminders database. `make test` leaves them off;
/// `make verify` sets MACBRIDGE_LIVE=1 to run them.
///
/// Everything happens inside a list the suite creates and deletes, so the user's
/// own reminders are never touched. `.serialized` because every test here shares
/// that one list.
@Suite(
    "Live Reminders round-trip",
    .enabled(if: liveTestsEnabled(.reminders),
             "set MACBRIDGE_LIVE=1 and grant Reminders access to run"),
    .serialized
)
struct LiveRoundTripTests {

    static let listName = "MacBridge Test"

    /// Create the scratch list, run `body`, then delete the list whatever happens.
    private func withScratchList(
        _ body: (RemindersService, String) async throws -> Void
    ) async throws {
        let service = RemindersService()

        // A leftover list from an aborted run would make the create fail, so clear
        // it first rather than depending on the previous run having tidied up.
        _ = try? await service.deleteList(Arguments(["list": .string(Self.listName)]))

        let created = try await service.createList(Arguments(["title": .string(Self.listName)]))
        #expect(created.objectValue?["created"]?.boolValue == true)

        do {
            try await body(service, Self.listName)
        } catch {
            _ = try? await service.deleteList(Arguments(["list": .string(Self.listName)]))
            throw error
        }

        let deleted = try await service.deleteList(Arguments(["list": .string(Self.listName)]))
        #expect(deleted.objectValue?["deleted"]?.boolValue == true)
    }

    @Test("A reminder survives create, read, update, complete, reopen and delete")
    func fullLifecycle() async throws {
        try await withScratchList { service, list in
            let due = DateParsing.dateOnly.string(
                from: Calendar.current.date(byAdding: .day, value: 3, to: Date())!
            )

            // Create, with every optional field set.
            let created = try await service.createReminder(Arguments([
                "title": .string("Round-trip probe"),
                "list": .string(list),
                "due": .string("\(due)T14:30:00"),
                "notes": .string("written by the live test suite"),
                "priority": .string("high"),
            ]))
            let reminder = try #require(created.objectValue?["reminder"]?.objectValue)
            let id = try #require(reminder["id"]?.stringValue)

            #expect(reminder["list"]?.stringValue == list)
            #expect(reminder["priority"]?.stringValue == "high")
            #expect(reminder["due_has_time"]?.boolValue == true, "a due time must survive as timed")
            #expect(reminder["completed"]?.boolValue == false)

            // A date-only due must stay all-day rather than acquiring midnight.
            let allDay = try await service.createReminder(Arguments([
                "title": .string("All-day probe"), "list": .string(list), "due": .string(due),
            ]))
            let allDayFields = try #require(allDay.objectValue?["reminder"]?.objectValue)
            #expect(allDayFields["due_has_time"]?.boolValue == false)
            #expect(allDayFields["due"]?.stringValue == due)

            // Read back: by list, by query, by id.
            let all = try await service.searchReminders(Arguments(["list": .string(list)]))
            #expect(all.objectValue?["count"]?.intValue == 2)

            let byQuery = try await service.searchReminders(
                Arguments(["list": .string(list), "query": .string("round-trip")])
            )
            #expect(byQuery.objectValue?["count"]?.intValue == 1, "query is case-insensitive")

            let byID = try await service.searchReminders(Arguments(["reminder_id": .string(id)]))
            let found = try #require(byID.objectValue?["reminders"]?.arrayValue?.first?.objectValue)
            #expect(found["notes"]?.stringValue == "written by the live test suite")

            // Update, including clearing a field with an empty string.
            let updated = try await service.updateReminder(Arguments([
                "reminder_id": .string(id),
                "title": .string("Round-trip probe (edited)"),
                "priority": .string("low"),
                "notes": .string(""),
            ]))
            let updatedFields = try #require(updated.objectValue?["reminder"]?.objectValue)
            #expect(updatedFields["title"]?.stringValue == "Round-trip probe (edited)")
            #expect(updatedFields["priority"]?.stringValue == "low")
            #expect(updatedFields["notes"] == nil, "an empty string clears the notes")

            // Clearing the due date must remove it entirely, not zero it.
            let cleared = try await service.updateReminder(
                Arguments(["reminder_id": .string(id), "due": .string("")])
            )
            #expect(cleared.objectValue?["reminder"]?.objectValue?["due"] == nil)

            // Complete, and confirm it drops out of the default read.
            let completed = try await service.completeReminder(Arguments(["reminder_id": .string(id)]))
            #expect(completed.objectValue?["completed"]?.boolValue == true)
            #expect(completed.objectValue?["changed"]?.boolValue == true)
            #expect(completed.objectValue?["reminder"]?.objectValue?["completed_at"] != nil)

            let visible = try await service.searchReminders(Arguments(["list": .string(list)]))
            #expect(visible.objectValue?["count"]?.intValue == 1, "completed items are hidden by default")

            let including = try await service.searchReminders(
                Arguments(["list": .string(list), "include_completed": .bool(true)])
            )
            #expect(including.objectValue?["count"]?.intValue == 2)

            // Reopening must clear the completion date, not leave it stale.
            let reopened = try await service.completeReminder(
                Arguments(["reminder_id": .string(id), "completed": .bool(false)])
            )
            #expect(reopened.objectValue?["completed"]?.boolValue == false)
            #expect(reopened.objectValue?["reminder"]?.objectValue?["completed_at"] == nil)

            // Delete one, leaving the other for the list teardown to report.
            let deleted = try await service.deleteReminder(Arguments(["reminder_id": .string(id)]))
            #expect(deleted.objectValue?["deleted"]?.boolValue == true)
        }
    }

    @Test("Renaming a list keeps its reminders")
    func renameList() async throws {
        let service = RemindersService()
        let original = "MacBridge Rename Test"
        let renamed = original + " 2"

        _ = try? await service.deleteList(Arguments(["list": .string(original)]))
        _ = try? await service.deleteList(Arguments(["list": .string(renamed)]))

        _ = try await service.createList(Arguments(["title": .string(original)]))

        do {
            _ = try await service.createReminder(
                Arguments(["title": .string("Survivor"), "list": .string(original)])
            )

            let result = try await service.updateList(
                Arguments(["list": .string(original), "title": .string(renamed)])
            )
            #expect(result.objectValue?["renamed_from"]?.stringValue == original)

            let after = try await service.searchReminders(Arguments(["list": .string(renamed)]))
            #expect(after.objectValue?["count"]?.intValue == 1, "reminders follow the rename")

            let removed = try await service.deleteList(Arguments(["list": .string(renamed)]))
            #expect(removed.objectValue?["reminders_deleted"]?.intValue == 1,
                    "the destroyed reminder count is reported")
        } catch {
            _ = try? await service.deleteList(Arguments(["list": .string(renamed)]))
            _ = try? await service.deleteList(Arguments(["list": .string(original)]))
            throw error
        }
    }

    @Test("Completed reminders can be found by when they were finished, and filtered by priority")
    func completedWindowAndPriority() async throws {
        try await withScratchList { service, list in
            let urgent = try await service.createReminder(Arguments([
                "title": .string("Urgent"), "list": .string(list), "priority": .string("high"),
            ]))
            _ = try await service.createReminder(Arguments([
                "title": .string("Someday"), "list": .string(list), "priority": .string("low"),
            ]))
            let urgentID = try #require(urgent.objectValue?["reminder"]?.objectValue?["id"]?.stringValue)

            let high = try await service.searchReminders(Arguments([
                "list": .string(list), "priority": .string("high"),
            ]))
            #expect(high.objectValue?["count"]?.intValue == 1)

            let byPriority = try await service.searchReminders(Arguments([
                "list": .string(list), "sort_by": .string("priority"),
            ]))
            let first = byPriority.objectValue?["reminders"]?.arrayValue?.first
            #expect(first?.objectValue?["title"]?.stringValue == "Urgent")

            _ = try await service.completeReminder(Arguments(["reminder_id": .string(urgentID)]))
            let done = try await service.searchReminders(Arguments([
                "list": .string(list), "completed_after": .string("today"),
            ]))
            let titles = done.objectValue?["reminders"]?.arrayValue?.compactMap { $0.objectValue?["title"]?.stringValue }
            #expect(titles == ["Urgent"], "only what was completed today, and nothing still open")

            let lookup = try await service.searchReminders(Arguments(["reminder_id": .string(urgentID)]))
            #expect(lookup.objectValue?["count"]?.intValue == 1)
        }
    }

    @Test("Bad input is refused with a message that names the problem")
    func errorMessages() async throws {
        let service = RemindersService()

        await #expect(throws: MacBridgeError.self) {
            _ = try await service.updateReminder(
                Arguments(["reminder_id": .string("not-a-real-id"), "title": .string("x")])
            )
        }

        do {
            _ = try await service.createReminder(Arguments(["list": .string(Self.listName)]))
            Issue.record("a reminder with no title should be refused")
        } catch let error as MacBridgeError {
            #expect(error == .missingArgument("title"))
        }
    }

    @Test("Moving a timed due date replaces its alarm rather than adding a second")
    func movingDueMovesAlarm() async throws {
        try await withScratchList { service, list in
            let day = DateParsing.dateOnly.string(
                from: Calendar.current.date(byAdding: .day, value: 3, to: Date())!
            )
            let created = try await service.createReminder(Arguments([
                "title": .string("Alarm probe"),
                "list": .string(list),
                "due": .string("\(day)T14:00"),
            ]))
            let id = try #require(created.objectValue?["reminder"]?.objectValue?["id"]?.stringValue)
            #expect(created.objectValue?["reminder"]?.objectValue?["alarm_count"]?.intValue == 1)

            let moved = try await service.updateReminder(Arguments([
                "reminder_id": .string(id),
                "due": .string("\(day)T17:00"),
            ]))
            let fields = try #require(moved.objectValue?["reminder"]?.objectValue)
            #expect(fields["alarm_count"]?.intValue == 1, "the 2pm alarm goes, the 5pm one arrives")
        }
    }

    @Test("A start date, early alerts and the due time all survive a save and a bulk move")
    func startAlertsAndBulkMove() async throws {
        try await withScratchList { service, list in
            func day(_ offset: Int) -> String {
                DateParsing.dateOnly.string(from: Calendar.current.date(byAdding: .day, value: offset, to: Date())!)
            }
            let created = try await service.createReminder(Arguments([
                "title": .string("Start probe"), "list": .string(list), "due": .string("\(day(5))T14:00"),
                "start": .string(day(3)), "alarms_minutes_before": .array([.int(0), .int(60)]),
            ]))
            let id = try #require(created.objectValue?["reminder"]?.objectValue?["id"]?.stringValue)

            func reread() async throws -> [String: Value] {
                let found = try await RemindersService().searchReminders(Arguments(["reminder_id": .string(id)]))
                return try #require(found.objectValue?["reminders"]?.arrayValue?.first?.objectValue)
            }
            var saved = try await reread()
            #expect(saved["due"]?.stringValue?.contains("T14:00") == true, "the date-only start must not erase the due time")
            #expect(saved["start"]?.stringValue?.hasPrefix(day(3)) == true)
            #expect(saved["alarm_count"]?.intValue == 2)

            let moved = try await service.bulkUpdate(Arguments([
                "reminder_ids": .array([.string(id), .string("no-such-reminder")]), "due": .string(day(6)),
            ]))
            #expect(moved.objectValue?["updated_count"]?.intValue == 1)
            #expect(moved.objectValue?["failed"]?.arrayValue?.count == 1)
            saved = try await reread()
            #expect(saved["due"]?.stringValue?.hasPrefix("\(day(6))T14:00") == true)
            #expect(saved["alarm_count"]?.intValue == 2)

            await #expect(throws: MacBridgeError.self, "nothing changed is a failure") {
                _ = try await service.bulkUpdate(Arguments([
                    "reminder_ids": .array([.string("no-such-reminder")]), "completed": .bool(true),
                ]))
            }

            _ = try await service.updateReminder(Arguments(["reminder_id": .string(id), "start": .string(""), "due": .string("")]))
            saved = try await reread()
            #expect(saved["due"] == nil || saved["due"] == .null)
            #expect(saved["start"] == nil)
        }
    }

    @Test("Listing reminder lists reports a default")
    func enumeration() async throws {
        let reminders = try await RemindersService().listLists(Arguments([:]))
        #expect((reminders.objectValue?["count"]?.intValue ?? 0) > 0)
        #expect(reminders.objectValue?["default"] != nil)
    }

    @Test("A reminder due today with no time is not yet reported overdue")
    func overdueAgreesWithTheFilter() async throws {
        try await withScratchList { service, list in
            let today = DateParsing.dateOnly.string(from: Date())

            let created = try await service.createReminder(Arguments([
                "title": .string("Due today, no time"),
                "list": .string(list),
                "due": .string(today),
            ]))
            let fields = try #require(created.objectValue?["reminder"]?.objectValue)

            // The payload flag and the overdue filter must agree: a date-only due is
            // not late until the day is over. These disagreed, so a model reading
            // both got contradictory answers about the same reminder.
            let flaggedOverdue = fields["overdue"]?.boolValue ?? false

            let filtered = try await service.searchReminders(
                Arguments(["list": .string(list), "overdue": .bool(true)])
            )
            let matchedFilter = (filtered.objectValue?["count"]?.intValue ?? 0) > 0

            #expect(flaggedOverdue == matchedFilter,
                    "the overdue flag and the overdue filter must agree")
            #expect(flaggedOverdue == false, "not overdue until the day is over")
        }
    }
}

/// Calendar is granted separately from Reminders, so it gets its own gate.
@Suite(
    "Live Calendar round-trip",
    .enabled(if: liveTestsEnabled(.calendar),
             "set MACBRIDGE_LIVE=1 and grant Calendar access to run"),
    .serialized
)
struct LiveCalendarTests {

    @Test("Listing calendars reports a default and excludes Scheduled Reminders")
    func listCalendars() async throws {
        let result = try await CalendarService().listCalendars()
        let calendars = try #require(result.objectValue?["calendars"]?.arrayValue)
        #expect(!calendars.isEmpty)

        let titles = calendars.compactMap { $0.objectValue?["title"]?.stringValue }
        // A guard, not a filter test: EventKit itself omits Calendar.app's virtual
        // view of dated reminders, so they are never double-reported as events.
        #expect(!titles.contains("Scheduled Reminders"),
                "the virtual reminders calendar must not appear as an event calendar")
    }

    @Test("The cached and uncached responses have the same shape")
    func cacheShapeIsStable() async throws {
        // Two calls inside the 30s TTL: the second is served from cache, and used to
        // drop the "default" key, so a model saw the field vanish.
        let service = CalendarService()
        let first = try await service.listCalendars()
        let second = try await service.listCalendars()

        #expect(first.objectValue?.keys.sorted() == second.objectValue?.keys.sorted())
        #expect(second.objectValue?["default"] != nil)
    }

    @Test("A date-only range creates an all-day event, not a midnight-to-midnight one")
    func allDayRange() async throws {
        let service = CalendarService()
        let calendars = try await service.listCalendars()
        let writable = calendars.objectValue?["calendars"]?.arrayValue?
            .first { $0.objectValue?["writable"]?.boolValue == true }
        let calendarName = try #require(writable?.objectValue?["title"]?.stringValue)

        let start = DateParsing.dateOnly.string(
            from: Calendar.current.date(byAdding: .day, value: 400, to: Date())!
        )
        let end = DateParsing.dateOnly.string(
            from: Calendar.current.date(byAdding: .day, value: 402, to: Date())!
        )

        let created = try await service.createEvent(Arguments([
            "title": .string("MacBridge all-day probe"),
            "calendar": .string(calendarName),
            "start": .string(start),
            "end": .string(end),
        ]))
        let event = try #require(created.objectValue?["event"]?.objectValue)
        let id = try #require(event["id"]?.stringValue)

        defer {
            Task { _ = try? await service.cancelEvent(Arguments(["event_id": .string(id)])) }
        }

        #expect(event["all_day"]?.boolValue == true,
                "two date-only endpoints mean an all-day event")
        #expect(event["start"]?.stringValue == start, "an all-day start formats as a bare date")
    }

    @Test("A repeating event's occurrences are edited and cancelled one at a time")
    func repeatingOccurrences() async throws {
        let service = CalendarService()
        let calendars = try await service.listCalendars()
        let writable = calendars.objectValue?["calendars"]?.arrayValue?
            .first { $0.objectValue?["writable"]?.boolValue == true }
        let calendarName = try #require(writable?.objectValue?["title"]?.stringValue)

        let firstDay = Calendar.current.date(byAdding: .day, value: 500, to: Date())!
        let first = DateParsing.dateOnly.string(from: firstDay)
        let last = DateParsing.dateOnly.string(
            from: Calendar.current.date(byAdding: .day, value: 6, to: firstDay)!
        )
        let title = "MacBridge repeat probe \(UUID().uuidString.prefix(8))"

        let created = try await service.createEvent(Arguments([
            "title": .string(title),
            "calendar": .string(calendarName),
            "start": .string("\(first)T10:00:00"),
            "duration_minutes": .int(30),
            "recurrence": .string("daily"),
            "recurrence_count": .int(5),
        ]))
        let id = try #require(created.objectValue?["event"]?.objectValue?["id"]?.stringValue)

        func occurrences() async throws -> [[String: Value]] {
            let found = try await service.searchEvents(Arguments([
                "query": .string(title), "start_date": .string(first), "end_date": .string(last),
            ]))
            return (found.objectValue?["events"]?.arrayValue ?? []).compactMap(\.objectValue)
        }

        do {
            let all = try await occurrences()
            #expect(all.count == 5)
            #expect(Set(all.compactMap { $0["id"]?.stringValue }) == [id], "occurrences share one id")
            let dates = all.compactMap { $0["occurrence_date"]?.stringValue }
            #expect(Set(dates).count == 5, "each occurrence has its own occurrence_date")
            try #require(dates.count == 5)

            // Without occurrence_date the target is ambiguous, so nothing happens.
            await #expect(throws: MacBridgeError.self) {
                _ = try await service.cancelEvent(Arguments(["event_id": .string(id)]))
            }

            // Cancel the third occurrence only.
            _ = try await service.cancelEvent(Arguments([
                "event_id": .string(id), "occurrence_date": .string(dates[2]), "span": .string("this_event"),
            ]))
            let afterCancel = try await occurrences()
            #expect(afterCancel.count == 4)
            #expect(!afterCancel.contains { $0["occurrence_date"]?.stringValue == dates[2] },
                    "the chosen occurrence is the one that went")

            // Move the second occurrence only.
            let secondDay = String(dates[1].prefix(10))
            _ = try await service.rescheduleEvent(Arguments([
                "event_id": .string(id), "occurrence_date": .string(dates[1]),
                "new_start": .string("\(secondDay)T15:00:00"),
            ]))
            let afterMove = try await occurrences()
            let moved = afterMove.filter { $0["start"]?.stringValue?.contains("T15:00:00") == true }
            #expect(moved.count == 1, "only the chosen occurrence moved")
            #expect(moved.first?["start"]?.stringValue?.hasPrefix(secondDay) == true)
            #expect(moved.first?["occurrence_date"]?.stringValue == dates[1],
                    "a moved occurrence keeps its original occurrence_date")
            // EventKit gives a moved occurrence an id of its own; search returns it.
            let movedID = try #require(moved.first?["id"]?.stringValue)

            // Move it again, two days later, by the series id and original date: out
            // of the narrow lookup window and under a different id, so this only
            // works if the moved occurrence is still found through the series.
            let laterDay = String(dates[3].prefix(10))
            _ = try await service.rescheduleEvent(Arguments([
                "event_id": .string(id), "occurrence_date": .string(dates[1]),
                "new_start": .string("\(laterDay)T16:00:00"),
            ]))
            let afterSecondMove = try await occurrences()
            #expect(afterSecondMove.contains {
                $0["occurrence_date"]?.stringValue == dates[1]
                    && $0["start"]?.stringValue?.hasPrefix("\(laterDay)T16:00:00") == true
            }, "the moved occurrence was found again and moved a second time")

            // And by its own id alone, which needs no occurrence_date.
            _ = try await service.rescheduleEvent(Arguments([
                "event_id": .string(movedID), "new_start": .string("\(laterDay)T17:00:00"),
            ]))
            #expect(try await occurrences().contains {
                $0["start"]?.stringValue?.hasPrefix("\(laterDay)T17:00:00") == true
            })
        } catch {
            _ = try? await service.cancelEvent(Arguments(["event_id": .string(id), "span": .string("all_events")]))
            throw error
        }

        _ = try await service.cancelEvent(Arguments(["event_id": .string(id), "span": .string("all_events")]))
        #expect(try await occurrences().isEmpty, "all_events removes the whole series")
    }

    @Test("A scratch calendar is created, recoloured, checked for conflicts and deleted")
    func calendarLifecycle() async throws {
        let service = CalendarService()
        let name = "MacBridge Calendar Probe \(UUID().uuidString.prefix(8))"
        let created = try await service.createCalendar(Arguments([
            "title": .string(name), "color": .string("teal"),
        ]))
        #expect(created.objectValue?["calendar"]?.objectValue?["color"]?.stringValue == "#30B0C7")

        do {
            let renamed = name + " 2"
            let updated = try await service.updateCalendar(Arguments([
                "calendar": .string(name), "title": .string(renamed), "color": .string("#112233"),
            ]))
            #expect(updated.objectValue?["renamed_from"]?.stringValue == name)
            #expect(updated.objectValue?["calendar"]?.objectValue?["color"]?.stringValue == "#112233")

            let day = DateParsing.dateOnly.string(
                from: Calendar.current.date(byAdding: .day, value: 600, to: Date())!)
            let event = try await service.createEvent(Arguments([
                "title": .string("Probe"), "calendar": .string(renamed),
                "start": .string("\(day)T10:00:00"), "duration_minutes": .int(60),
            ]))
            let eventID = try #require(event.objectValue?["event"]?.objectValue?["id"]?.stringValue)

            let clash = try await service.checkConflicts(Arguments([
                "start": .string("\(day)T10:30:00"), "duration_minutes": .int(30), "calendars": .string(renamed),
            ]))
            #expect(clash.objectValue?["conflict"]?.boolValue == true)

            let backToBack = try await service.checkConflicts(Arguments([
                "start": .string("\(day)T11:00:00"), "duration_minutes": .int(30), "calendars": .string(renamed),
            ]))
            #expect(backToBack.objectValue?["conflict"]?.boolValue == false, "back to back is not a clash")

            // No length given: the 60-minute default create_event also uses, so a
            // 9:30 check sees the 10:00 event it would run into.
            let defaultLength = try await service.checkConflicts(Arguments([
                "start": .string("\(day)T09:30:00"), "calendars": .string(renamed),
            ]))
            #expect(defaultLength.objectValue?["conflict"]?.boolValue == true)

            let ignoring = try await service.checkConflicts(Arguments([
                "start": .string("\(day)T10:30:00"), "duration_minutes": .int(30), "calendars": .string(renamed),
                "ignore_event_id": .string(eventID),
            ]))
            #expect(ignoring.objectValue?["conflict"]?.boolValue == false)

            let deleted = try await service.deleteCalendar(Arguments(["calendar": .string(renamed)]))
            #expect(deleted.objectValue?["deleted"]?.boolValue == true)
        } catch {
            _ = try? await service.deleteCalendar(Arguments(["calendar": .string(name)]))
            _ = try? await service.deleteCalendar(Arguments(["calendar": .string(name + " 2")]))
            throw error
        }
    }

    @Test("Free/busy search returns slots inside the requested working hours")
    func availability() async throws {
        let result = try await CalendarService().findAvailableTimes(Arguments([
            "duration_minutes": .int(30),
            "start_date": .string("today"),
            "end_date": .string("+5d"),
            "day_start_hour": .int(9),
            "day_end_hour": .int(17),
        ]))

        let slots = try #require(result.objectValue?["slots"]?.arrayValue)
        #expect(result.objectValue?["requested_duration_minutes"]?.intValue == 30)

        for slot in slots {
            let fields = try #require(slot.objectValue)
            let start = try #require(fields["start"]?.stringValue)
            let parsed = try #require(DateParsing.parse(start))
            let hour = Calendar.current.component(.hour, from: parsed.date)
            #expect(hour >= 9 && hour < 17, "slot at \(start) falls outside working hours")
            #expect((fields["duration_minutes"]?.intValue ?? 0) >= 30)
        }
    }
}
