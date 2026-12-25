//
//  RemindersService.swift
//  MacBridgeKit · MacBridge
//
//  Every Reminders operation, backed by EventKit.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import EventKit
import Foundation
import MCP

/// Every Reminders operation, backed by EventKit.
///
/// An actor for the same reason as `CalendarService`: `EKEventStore` is neither
/// thread-safe nor Sendable, and no EventKit object escapes these methods.
public actor RemindersService {

    private let store = EKEventStore()
    private let domain = EventKitDomain.reminders

    /// Creates a service with its own `EKEventStore`; access is requested on first use.
    public init() {}

    private func ensureAccess(timeout: TimeInterval = EventKitAuthorization.requestTimeout) async throws {
        try await EventKitAuthorization.ensureAccess(to: domain, store: store, timeout: timeout)
    }

    /// `fetchReminders` is the one callback-based EventKit API in use; everything
    /// downstream is ordinary async.
    private func fetch(_ predicate: NSPredicate) async -> [EKReminder] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders ?? [])
            }
        }
    }

    // MARK: - reminders_list_lists

    /// `reminders_list_lists`: every reminder list, with incomplete counts by default.
    public func listLists(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        // Not cached: incomplete counts are the default and go stale the moment a
        // reminder is completed — including by a tool call in the same conversation.
        let includeCounts = try args.bool("include_counts", default: true)
        let calendars = CalendarResolution.reminderCalendars(in: store)

        var mapped: [Value] = []
        if includeCounts {
            // One fetch across every list, then tallied locally — far cheaper than
            // a predicate per list, which gets slow on accounts with many lists.
            let incomplete = await fetch(
                store.predicateForIncompleteReminders(
                    withDueDateStarting: nil, ending: nil, calendars: calendars
                )
            )
            var counts: [String: Int] = [:]
            for reminder in incomplete {
                guard let id = reminder.calendar?.calendarIdentifier else { continue }
                counts[id, default: 0] += 1
            }
            mapped = calendars.map {
                ReminderMapping.list($0, incompleteCount: counts[$0.calendarIdentifier] ?? 0)
            }
        } else {
            mapped = calendars.map { ReminderMapping.list($0) }
        }

        var out: [String: Value] = [
            "lists": .array(mapped),
            "count": .int(mapped.count),
        ]
        if let defaultList = store.defaultCalendarForNewReminders()?.title {
            out["default"] = .string(defaultList)
        }
        return .object(out)
    }

    // MARK: - reminders_search_reminders

    /// One query tool covering every read: all reminders on a list, a text search,
    /// what is overdue, what is coming up, and the full detail of a single item.
    /// A model picks parameters more reliably than it picks between five
    /// near-identical tools.
    public func searchReminders(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let now = Date()

        // An explicit id is one lookup, not a filter over the whole store, and it
        // returns the alert details a list row leaves out.
        if let id = args.optionalString("reminder_id") {
            guard let match = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw MacBridgeError.notFound(kind: "reminder", identifier: id)
            }
            return .object([
                "reminders": .array([ReminderMapping.reminder(match, now: now, details: true)]),
                "count": .int(1),
            ])
        }

        // A completion window means "what got done": completed reminders only,
        // fetched by EventKit's own completion-date predicate.
        let completedAfter = try args.optionalDate("completed_after")
        let completedBefore = try args.optionalDate("completed_before")
        let completedWindow = completedAfter != nil || completedBefore != nil
        let includeCompleted = try completedWindow || args.bool("include_completed", default: false)
        let priorityFilter = try Self.parsePriorityFilter(args)
        let sortBy = try args.optionalString("sort_by").map { raw -> String in
            let value = raw.lowercased()
            guard ["due", "priority", "completed"].contains(value) else {
                throw MacBridgeError.invalidArgument(name: "sort_by", reason: "expected due, priority or completed")
            }
            return value
        } ?? (completedWindow ? "completed" : "due")

        let names = args.optionalStringArray("lists") ?? args.optionalStringArray("list")
        let calendars = try CalendarResolution.resolveSubset(
            names: names,
            among: CalendarResolution.reminderCalendars(in: store),
            kind: "reminder list"
        )
        guard !calendars.isEmpty else {
            return .object(["reminders": .array([]), "count": .int(0),
                            "warning": .string("No reminder lists available to search.")])
        }

        let predicate: NSPredicate
        if completedWindow {
            // Date-only bounds cover whole days: after = from the start of that day,
            // before = through its end.
            let start = completedAfter.map { $0.hasTime ? $0.date : Calendar.current.startOfDay(for: $0.date) }
            let end = completedBefore.map { $0.hasTime ? $0.date : DateParsing.endOfDay($0.date) }
            if let start, let end, start > end {
                throw MacBridgeError.invalidArgument(name: "completed_after", reason: "must be before completed_before")
            }
            predicate = store.predicateForCompletedReminders(
                withCompletionDateStarting: start, ending: end, calendars: calendars
            )
        } else if includeCompleted {
            predicate = store.predicateForReminders(in: calendars)
        } else {
            predicate = store.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: nil, calendars: calendars
            )
        }

        var reminders = await fetch(predicate)

        if let query = args.optionalString("query") {
            let needle = query.lowercased()
            reminders = reminders.filter {
                ($0.title?.lowercased().contains(needle) ?? false)
                    || ($0.notes?.lowercased().contains(needle) ?? false)
            }
        }

        if try args.bool("overdue", default: false) {
            reminders = reminders.filter { !$0.isCompleted && isOverdue($0, now: now) }
        }
        if let hasDue = try args.optionalBool("has_due_date") {
            reminders = reminders.filter { ($0.dueDateComponents != nil) == hasDue }
        }
        if let before = try args.optionalDate("due_before") {
            // A date-only bound reads as "through the end of that day".
            let bound = before.hasTime ? before.date : DateParsing.endOfDay(before.date)
            reminders = reminders.filter { dueDate($0).map { $0 <= bound } ?? false }
        }
        if let after = try args.optionalDate("due_after") {
            let bound = after.hasTime ? after.date : Calendar.current.startOfDay(for: after.date)
            reminders = reminders.filter { dueDate($0).map { $0 >= bound } ?? false }
        }
        if let days = try args.optionalInt("due_within_days") {
            guard days >= 0 else {
                throw MacBridgeError.invalidArgument(name: "due_within_days", reason: "must not be negative")
            }
            let horizon = DateParsing.endOfDay(
                Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
            )
            reminders = reminders.filter { dueDate($0).map { $0 <= horizon } ?? false }
        }

        if let priorityFilter {
            reminders = reminders.filter { priorityFilter.contains(ReminderMapping.priorityLabel($0.priority)) }
        }

        let changedAfter = try args.optionalDate("changed_after").map(DateParsing.lowerBound)
        if let changedAfter {
            reminders = reminders.filter { ($0.lastModifiedDate ?? $0.creationDate).map { $0 >= changedAfter } ?? false }
        }

        reminders.sort { lhs, rhs in
            switch sortBy {
            case "priority":
                // Most urgent first; no priority (0) after low (9).
                let l = lhs.priority == 0 ? 10 : lhs.priority
                let r = rhs.priority == 0 ? 10 : rhs.priority
                if l != r { return l < r }
            case "completed":
                // Most recently finished first.
                let l = lhs.completionDate ?? .distantPast
                let r = rhs.completionDate ?? .distantPast
                if l != r { return l > r }
            default:
                break
            }
            // Undated reminders sort last rather than first: "what's next" should
            // not open with everything that has no date.
            let l = dueDate(lhs) ?? .distantFuture
            let r = dueDate(rhs) ?? .distantFuture
            if l != r { return l < r }
            return (lhs.title ?? "").localizedCaseInsensitiveCompare(rhs.title ?? "") == .orderedAscending
        }

        let total = reminders.count
        let offset = try args.int("offset", default: 0, in: 0...100_000)
        let limit = try args.int("limit", default: 50, in: 1...500)
        let page = reminders.dropFirst(offset).prefix(limit)

        var out: [String: Value] = [
            "reminders": .array(page.map { ReminderMapping.reminder($0, now: now, showsModified: changedAfter != nil) }),
            "count": .int(page.count),
            "total_matched": .int(total),
        ]
        if offset > 0 { out["offset"] = .int(offset) }
        if let query = args.optionalString("query") { out["query"] = .string(query) }
        if names != nil { out["lists_searched"] = .array(calendars.map { .string($0.title) }) }
        if offset + page.count < total { out["truncated"] = .bool(true) }
        return .object(out)
    }

    /// The `priority` filter: one level or several, as the labels
    /// ``ReminderMapping/priorityLabel(_:)`` returns. Nil when not given.
    static func parsePriorityFilter(_ args: Arguments) throws -> Set<String>? {
        guard let raw = args.optionalStringArray("priority"), !raw.isEmpty else { return nil }
        let allowed: Set<String> = ["high", "medium", "low", "none"]
        let levels = Set(raw.map { $0.lowercased() == "med" ? "medium" : $0.lowercased() })
        guard levels.isSubset(of: allowed) else {
            throw MacBridgeError.invalidArgument(name: "priority", reason: "expected high, medium, low or none")
        }
        return levels
    }

    private func dueDate(_ reminder: EKReminder) -> Date? {
        guard let components = reminder.dueDateComponents else { return nil }
        return Calendar.current.date(from: components)
    }

    private func isOverdue(_ reminder: EKReminder, now: Date) -> Bool {
        guard let due = dueDate(reminder) else { return false }
        // A date-only due is not late until the day is over.
        let deadline = reminder.dueDateComponents?.hour == nil ? DateParsing.endOfDay(due) : due
        return deadline < now
    }

    // MARK: - reminders_create_reminder

    /// `reminders_create_reminder`: a new reminder on the named or default list. A
    /// timed due date also gets an alarm unless `alarm` is false.
    public func createReminder(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let alerts = try CalendarService.requestedAlarmMinutes(args, creating: true)
        let reminder = EKReminder(eventStore: store)
        reminder.title = try args.requiredString("title")

        let calendars = CalendarResolution.reminderCalendars(in: store)
        if let requested = args.optionalString("list") {
            let cal = try CalendarResolution.resolve(identifier: requested, among: calendars, kind: "reminder list")
            try CalendarResolution.requireWritable(cal, kind: "reminder list")
            reminder.calendar = cal
        } else if let fallback = store.defaultCalendarForNewReminders() {
            reminder.calendar = fallback
        } else {
            guard let firstWritable = calendars.first(where: { $0.allowsContentModifications }) else {
                throw MacBridgeError.notFound(kind: "reminder list", identifier: "any writable list")
            }
            reminder.calendar = firstWritable
        }

        if let due = try args.optionalDate("due") {
            setDue(due, on: reminder)
            // Without an alarm a timed reminder never actually notifies, which is
            // almost never what someone asking for a due time wants.
            if alerts == nil, due.hasTime, try args.bool("alarm", default: true) {
                reminder.addAlarm(EKAlarm(absoluteDate: due.date))
            }
        }
        if let start = try args.optionalDate("start") {
            Self.setStart(start, on: reminder)
            try requireStartBeforeDue(reminder)
        }
        if let alerts { try Self.setAlerts(minutesBefore: alerts, on: reminder) }
        if let notes = args.optionalString("notes") { reminder.notes = notes }
        if let url = try args.optionalURL("url") { reminder.url = url }
        if let priority = try ReminderMapping.parsePriority(args) { reminder.priority = priority }
        if let rule = try Recurrence.rule(from: args, start: dueDate(reminder)) {
            try requireDueForRepeat(reminder)
            reminder.addRecurrenceRule(rule)
        }

        try save(reminder)

        return .object([
            "created": .bool(true),
            "reminder": ReminderMapping.reminder(reminder),
        ])
    }

    // MARK: - reminders_update_reminder

    /// `reminders_update_reminder`: patches a reminder. Absent keys are left alone;
    /// an explicit null or empty string clears a clearable field.
    public func updateReminder(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let reminder = try fetchReminder(args)
        do {
            try applyUpdate(args, to: reminder)
            try save(reminder)
        } catch {
            // Drop the unsaved change, or a later save could carry it along.
            reminder.reset()
            throw error
        }

        return .object([
            "updated": .bool(true),
            "reminder": ReminderMapping.reminder(reminder),
        ])
    }

    /// Everything `reminders_update_reminder` changes, short of saving it. Can throw
    /// partway, so the caller resets the reminder on failure.
    private func applyUpdate(_ args: Arguments, to reminder: EKReminder) throws {
        let alerts = try CalendarService.requestedAlarmMinutes(args)

        if let title = args.optionalString("title") { reminder.title = title }

        if let requestedDue = try args.clearableDate("due") {
            Self.moveDue(to: requestedDue, on: reminder, alarmAtDue: try args.bool("alarm", default: true))
        }
        if let start = try args.clearableDate("start") {
            Self.setStart(start, on: reminder)
            try requireStartBeforeDue(reminder)
        }
        if let alerts { try Self.setAlerts(minutesBefore: alerts, on: reminder) }
        if let notes = args.clearableString("notes") {
            reminder.notes = notes.isEmpty ? nil : notes
        }
        if let url = try args.clearableURL("url") { reminder.url = url }
        if let priority = try ReminderMapping.parsePriority(args) {
            reminder.priority = priority
        }
        if let completed = try args.optionalBool("completed") {
            setCompleted(completed, on: reminder)
        }
        if args.contains("list"), let requested = args.optionalString("list") {
            let cal = try CalendarResolution.resolve(
                identifier: requested,
                among: CalendarResolution.reminderCalendars(in: store),
                kind: "reminder list"
            )
            try CalendarResolution.requireWritable(cal, kind: "reminder list")
            reminder.calendar = cal
        }

        // Unlike an event's, a reminder's repeat removes nothing: the next one is
        // only made when this one is completed.
        switch try Recurrence.change(from: args, existing: reminder.recurrenceRules?.first, start: dueDate(reminder)) {
        case .remove:
            for rule in reminder.recurrenceRules ?? [] { reminder.removeRecurrenceRule(rule) }
        case .set(let rule):
            try requireDueForRepeat(reminder)
            reminder.recurrenceRules = [rule]
        case nil:
            // Only when this call removed the due date; an unrelated edit to one
            // already in that state isn't refused.
            if args.contains("due"), reminder.hasRecurrenceRules { try requireDueForRepeat(reminder) }
        }
    }

    // MARK: - reminders_bulk_update

    /// The most reminders one `reminders_bulk_update` call changes.
    static let maxBulk = 100

    /// `reminders_bulk_update`: the same change to several reminders, saved one by one
    /// so one that can't be changed doesn't undo the rest. Reports each failure, and
    /// throws the first when nothing could be changed at all.
    public func bulkUpdate(_ args: Arguments) async throws -> Value {
        // Everything is checked before the first save: a typo must not leave half the
        // reminders changed.
        guard let given = try args.clearableStringList("reminder_ids"), !given.isEmpty else {
            throw MacBridgeError.missingArgument("reminder_ids")
        }
        var seen = Set<String>()
        let ids = given.filter { seen.insert($0).inserted }
        guard ids.count <= Self.maxBulk else {
            throw MacBridgeError.invalidArgument(name: "reminder_ids", reason: "at most \(Self.maxBulk) at a time")
        }
        let due = try args.clearableDate("due")
        let priority = try ReminderMapping.parsePriority(args)
        let completed = try args.optionalBool("completed")
        let listName = args.optionalString("list")
        guard due != nil || priority != nil || completed != nil || listName != nil else {
            throw MacBridgeError.invalidArgument(
                name: "reminder_ids", reason: "say what to change: pass due, list, priority or completed"
            )
        }

        try await ensureAccess()
        let list = try listName.map { name -> EKCalendar in
            let found = try CalendarResolution.resolve(
                identifier: name, among: CalendarResolution.reminderCalendars(in: store), kind: "reminder list"
            )
            try CalendarResolution.requireWritable(found, kind: "reminder list")
            return found
        }

        var updated: [Value] = []
        var failed: [Value] = []
        var firstError: Error?
        for id in ids {
            do {
                let reminder = try fetchReminder(Arguments(["reminder_id": .string(id)]))
                do {
                    if let due {
                        let alarmAtDue = Self.wantsAlertAtNewDue(reminder)
                        Self.moveDue(to: due.map { Self.keepingTime($0, of: reminder) }, on: reminder, alarmAtDue: alarmAtDue)
                        if reminder.hasRecurrenceRules { try requireDueForRepeat(reminder) }
                    }
                    if let priority { reminder.priority = priority }
                    if let list { reminder.calendar = list }
                    if let completed { setCompleted(completed, on: reminder) }
                    try save(reminder)
                } catch {
                    // Drop the unsaved change, or a later save could carry it along.
                    reminder.reset()
                    throw error
                }
                updated.append(ReminderMapping.reminder(reminder))
            } catch {
                firstError = firstError ?? error
                failed.append(.object([
                    "id": .string(id),
                    "error": .string((error as? MacBridgeError)?.errorDescription ?? error.localizedDescription),
                ]))
            }
        }

        // A call that did nothing is a failure, in the panel as well as to the model.
        if updated.isEmpty, let firstError { throw firstError }

        var out: [String: Value] = [
            "updated_count": .int(updated.count),
            "reminders": .array(updated),
        ]
        if !failed.isEmpty { out["failed"] = .array(failed) }
        return .object(out)
    }

    /// `due` with a reminder's own time of day when `due` is only a date, so "move
    /// everything to Monday" keeps the 9:00 one at 9:00.
    static func keepingTime(_ due: (date: Date, hasTime: Bool), of reminder: EKReminder) -> (date: Date, hasTime: Bool) {
        // By way of the instant: the stored parts can be in another time zone.
        guard !due.hasTime, let old = reminder.dueDateComponents, old.hour != nil,
              let oldDue = Calendar.current.date(from: old)
        else { return due }
        return (keepingClock(of: oldDue, on: due), true)
    }

    /// Whether a bulk move should alert at the new due time: only when the reminder
    /// alerted at the old one, or had no due time and is being given its first.
    /// Otherwise "push everything to Monday" would switch on alerts nobody asked for.
    static func wantsAlertAtNewDue(_ reminder: EKReminder) -> Bool {
        guard let old = reminder.dueDateComponents, old.hour != nil,
              let oldDue = Calendar.current.date(from: old) else { return true }
        return (reminder.alarms ?? []).contains { alarm in
            alarm.structuredLocation == nil
                && alarm.absoluteDate.map { abs($0.timeIntervalSince(oldDue)) < 1 } ?? false
        }
    }

    // MARK: - reminders_complete_reminder

    /// Completing and un-completing share a tool because "actually, not done"
    /// is a normal correction and should not need a different verb.
    public func completeReminder(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let reminder = try fetchReminder(args)
        let completed = try args.bool("completed", default: true)

        let wasCompleted = reminder.isCompleted
        setCompleted(completed, on: reminder)
        try save(reminder)

        return .object([
            "completed": .bool(completed),
            "changed": .bool(wasCompleted != completed),
            "reminder": ReminderMapping.reminder(reminder),
        ])
    }

    // MARK: - reminders_delete_reminder

    /// `reminders_delete_reminder`: removes a reminder for good. Irreversible; the
    /// result echoes what was removed.
    public func deleteReminder(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let reminder = try fetchReminder(args)
        let summary = ReminderMapping.reminder(reminder)
        let title = reminder.title ?? "(no title)"

        do {
            try store.remove(reminder, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }

        return .object([
            "deleted": .bool(true),
            "title": .string(title),
            "reminder": summary,
        ])
    }

    /// What a delete would remove, in words for the confirmation prompt; nil when
    /// it can't be found (the call itself will then fail with the reason).
    public func confirmationTarget(_ tool: String, _ args: Arguments) async -> String? {
        guard (try? await ensureAccess(timeout: EventKitAuthorization.lookupTimeout)) != nil else { return nil }
        switch tool {
        case "reminders_delete_reminder":
            guard let reminder = try? fetchReminder(args, requireWritable: false) else { return nil }
            var text = "the reminder \u{201C}\(reminder.title ?? "(no title)")\u{201D}"
            if let list = reminder.calendar?.title { text += " in \(list)" }
            return text
        case "reminders_delete_list":
            guard let list = try? fetchList(args) else { return nil }
            let count = await fetch(store.predicateForReminders(in: [list])).count
            let noun = count == 1 ? "reminder" : "reminders"
            return "the list \u{201C}\(list.title)\u{201D} and the \(count) \(noun) on it"
        default:
            return nil
        }
    }

    // MARK: - reminders_open_reminder

    /// `reminders_open_reminder`: reveals a reminder in Reminders.app. Works on read-only lists.
    public func openReminder(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let reminder = try fetchReminder(args, requireWritable: false)
        try Reveal.open(Reveal.reminderURL(identifier: reminder.calendarItemIdentifier))

        return .object([
            "opened": .bool(true),
            "title": .string(reminder.title ?? "(no title)"),
        ])
    }

    // MARK: - reminders_create_list

    /// `reminders_create_list`: a new list, in the named account or the default list's.
    public func createList(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let title = try args.requiredString("title")
        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.title = title
        if let color = try CalendarMapping.colorArgument(args) {
            calendar.cgColor = color
        }

        // A new calendar must be attached to a source that accepts reminders.
        // Preferring the default list's source puts it where the existing lists
        // live (iCloud for most people) rather than local-only.
        if let requested = args.optionalString("source") {
            guard let source = store.sources.first(where: {
                $0.title.caseInsensitiveCompare(requested) == .orderedSame
            }) else {
                throw MacBridgeError.notFound(kind: "source", identifier: requested)
            }
            calendar.source = source
        } else if let source = store.defaultCalendarForNewReminders()?.source {
            calendar.source = source
        } else if let source = store.sources.first(where: { $0.sourceType == .calDAV })
            ?? store.sources.first(where: { $0.sourceType == .local }) {
            calendar.source = source
        } else {
            throw MacBridgeError.saveFailed(underlying: "no account is available to hold a new list")
        }

        do {
            try store.saveCalendar(calendar, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }

        return .object([
            "created": .bool(true),
            "list": ReminderMapping.list(calendar, incompleteCount: 0),
        ])
    }

    // MARK: - reminders_update_list

    /// `reminders_update_list`: renames or recolours a list.
    public func updateList(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let calendar = try fetchList(args)
        let newTitle = args.optionalString("title")
        let newColor = try CalendarMapping.colorArgument(args)
        guard newTitle != nil || newColor != nil else {
            throw MacBridgeError.invalidArgument(name: "title", reason: "pass title, color, or both")
        }
        let oldTitle = calendar.title
        if let newTitle { calendar.title = newTitle }
        if let newColor { calendar.cgColor = newColor }

        do {
            try store.saveCalendar(calendar, commit: true)
        } catch {
            calendar.reset()
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }

        var out: [String: Value] = [
            "updated": .bool(true),
            "list": ReminderMapping.list(calendar),
        ]
        if newTitle != nil, oldTitle != calendar.title { out["renamed_from"] = .string(oldTitle) }
        return .object(out)
    }

    // MARK: - reminders_delete_list

    /// `reminders_delete_list`: removes a list and every reminder on it. Irreversible;
    /// the result reports how many reminders went with it.
    public func deleteList(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let calendar = try fetchList(args)
        let title = calendar.title

        // Deleting a list takes its reminders with it, so the count goes in the
        // result — and will go into the confirmation sheet.
        let contained = await fetch(store.predicateForReminders(in: [calendar])).count

        do {
            try store.removeCalendar(calendar, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }

        return .object([
            "deleted": .bool(true),
            "title": .string(title),
            "reminders_deleted": .int(contained),
        ])
    }

    // MARK: - Shared helpers

    private func fetchReminder(_ args: Arguments, requireWritable: Bool = true) throws -> EKReminder {
        let identifier = try args.contains("reminder_id")
            ? args.requiredString("reminder_id")
            : args.requiredString("id")

        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw MacBridgeError.notFound(kind: "reminder", identifier: identifier)
        }
        if requireWritable, let cal = reminder.calendar {
            try CalendarResolution.requireWritable(cal, kind: "reminder list")
        }
        return reminder
    }

    private func fetchList(_ args: Arguments) throws -> EKCalendar {
        let identifier = try args.contains("list_id")
            ? args.requiredString("list_id")
            : args.requiredString("list")

        let calendar = try CalendarResolution.resolve(
            identifier: identifier,
            among: CalendarResolution.reminderCalendars(in: store),
            kind: "reminder list"
        )
        try CalendarResolution.requireWritable(calendar, kind: "reminder list")
        return calendar
    }

    /// Reminders store their due date as components, not an instant: omitting the
    /// time fields is what makes a reminder all-day in Reminders.app.
    private func setDue(_ due: (date: Date, hasTime: Bool), on reminder: EKReminder) {
        reminder.dueDateComponents = Self.components(due)
    }

    private static func components(_ input: (date: Date, hasTime: Bool)) -> DateComponents {
        let units: Set<Calendar.Component> = input.hasTime
            ? [.year, .month, .day, .hour, .minute, .second]
            : [.year, .month, .day]
        return Calendar.current.dateComponents(units, from: input.date)
    }

    /// Set or, with nil, clear the start date, leaving the due date as it was.
    ///
    /// EventKit treats a reminder as all-day as soon as its start has no time, and
    /// drops the due time with it. So a date-only start on a reminder due at a time is
    /// stored as the beginning of that day.
    static func setStart(_ start: (date: Date, hasTime: Bool)?, on reminder: EKReminder) {
        let due = reminder.dueDateComponents
        guard let start else {
            reminder.startDateComponents = nil
            reminder.dueDateComponents = due
            return
        }
        let timed = start.hasTime || due?.hour != nil
        let date = start.hasTime ? start.date : Calendar.current.startOfDay(for: start.date)
        reminder.startDateComponents = components((date, timed))
        if let due { reminder.dueDateComponents = due }
    }

    /// The last moment that counts as "by the due date": the end of the day for a due
    /// date with no time.
    private static func deadline(_ due: Date, hasTime: Bool) -> Date {
        hasTime ? due : DateParsing.endOfDay(due)
    }

    /// Move or, with nil, remove a reminder's due date, and take its alerts along.
    /// Touches no store.
    ///
    /// The alert at the old due time is replaced by one at the new time, or "move my
    /// 2pm reminder to 5pm" would still notify at 2pm. Alerts before the old due time
    /// keep their distance from it. Alerts after it, and at a place, are left alone.
    static func moveDue(to due: (date: Date, hasTime: Bool)?, on reminder: EKReminder, alarmAtDue: Bool) {
        let calendar = Calendar.current
        let oldParts = reminder.dueDateComponents
        let oldDue = oldParts.flatMap(calendar.date(from:))
        // Read before the due date changes: EventKit may keep the two in step itself.
        let oldStart = reminder.startDateComponents.flatMap(calendar.date(from:))
        guard let due else {
            reminder.dueDateComponents = nil
            // EventKit copies the due date into an empty start; the copy goes too.
            if oldStart == oldDue { reminder.startDateComponents = nil }
            removeDueAlarms(from: reminder, oldDue: oldDue, includingRelative: true)
            return
        }
        reminder.dueDateComponents = components(due)
        // A start that only mirrored the due date, or would now fall after it, follows it.
        if let oldStart, oldStart == oldDue || oldStart > deadline(due.date, hasTime: due.hasTime) {
            reminder.startDateComponents = components(due)
        } else if let oldStart, due.hasTime, reminder.startDateComponents?.hour == nil {
            // A start with no time could cost the new due time; see setStart.
            setStart((oldStart, false), on: reminder)
        }

        removeDueAlarms(from: reminder, oldDue: oldDue, includingRelative: false)
        if let oldDue {
            let oldHasTime = oldParts?.hour != nil
            let cutoff = deadline(oldDue, hasTime: oldHasTime)
            // Without a time on both sides there is only a day to move by, and an
            // alert keeps its time of day.
            let days = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: oldDue), to: calendar.startOfDay(for: due.date)
            ).day ?? 0
            for alarm in reminder.alarms ?? [] where alarm.structuredLocation == nil {
                guard let at = alarm.absoluteDate, at < cutoff else { continue }
                let moved = oldHasTime && due.hasTime
                    ? at.addingTimeInterval(due.date.timeIntervalSince(oldDue))
                    : calendar.date(byAdding: .day, value: days, to: at) ?? at
                reminder.removeAlarm(alarm)
                reminder.addAlarm(EKAlarm(absoluteDate: moved))
            }
        }
        if due.hasTime, alarmAtDue, !(reminder.alarms ?? []).contains(where: { $0.absoluteDate == due.date }) {
            reminder.addAlarm(EKAlarm(absoluteDate: due.date))
        }
    }

    private static func keepingClock(of old: Date, on due: (date: Date, hasTime: Bool)) -> Date {
        guard !due.hasTime else { return due.date }
        let clock = Calendar.current.dateComponents([.hour, .minute, .second], from: old)
        return Calendar.current.date(
            bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: clock.second ?? 0, of: due.date
        ) ?? due.date
    }

    /// Replace a reminder's alerts up to its due time with ones this many minutes
    /// before it; an empty list removes them. Alerts after it, or at a place, are kept.
    ///
    /// Stored as fixed times, as Reminders.app stores its own, rather than offsets,
    /// which EventKit counts from the start date.
    static func setAlerts(minutesBefore: [Int], on reminder: EKReminder) throws {
        let parts = reminder.dueDateComponents
        let due = parts.flatMap(Calendar.current.date(from:))
        if !minutesBefore.isEmpty, parts?.hour == nil {
            throw MacBridgeError.invalidArgument(
                name: "alarms_minutes_before", reason: "needs a due date with a time of day to count back from"
            )
        }
        for alarm in reminder.alarms ?? [] where alarm.structuredLocation == nil {
            if let at = alarm.absoluteDate, let due,
               at > deadline(due, hasTime: parts?.hour != nil) { continue }
            reminder.removeAlarm(alarm)
        }
        guard let due else { return }
        for minutes in minutesBefore {
            reminder.addAlarm(EKAlarm(absoluteDate: due.addingTimeInterval(TimeInterval(-minutes * 60))))
        }
    }

    /// Refuse a start after the due date, which Reminders shows as nonsense.
    private func requireStartBeforeDue(_ reminder: EKReminder) throws {
        guard let parts = reminder.startDateComponents, let start = Calendar.current.date(from: parts),
              let due = dueDate(reminder) else { return }
        guard start > Self.deadline(due, hasTime: reminder.dueDateComponents?.hour != nil) else { return }
        throw MacBridgeError.invalidArgument(name: "start", reason: "must not be after the due date")
    }

    /// Remove the alarm that belonged to the old due date: an absolute alarm at
    /// exactly that time, which is what both this tool and Reminders.app create for
    /// a timed due date.
    ///
    /// Everything else stays here. Removing every alarm, as this used to, also threw
    /// away location alarms ("remind me when I get home") and extra alerts set in
    /// Reminders.app. Alerts relative to the due date move with it, so they go only
    /// when the due date itself is removed and they would have nothing to follow.
    private static func removeDueAlarms(from reminder: EKReminder, oldDue: Date?, includingRelative: Bool) {
        for alarm in reminder.alarms ?? [] where alarm.structuredLocation == nil {
            if let absolute = alarm.absoluteDate {
                if let oldDue, abs(absolute.timeIntervalSince(oldDue)) < 1 {
                    reminder.removeAlarm(alarm)
                }
            } else if includingRelative {
                reminder.removeAlarm(alarm)
            }
        }
    }

    /// Refuse a repeat on a reminder with no due date.
    ///
    /// A repeat counts from the due date, so Reminders won't keep one without it.
    private func requireDueForRepeat(_ reminder: EKReminder) throws {
        guard reminder.dueDateComponents == nil else { return }
        throw MacBridgeError.invalidArgument(
            name: "due",
            reason: "a repeating reminder needs a due date; pass due, or recurrence 'none' to stop it repeating"
        )
    }

    /// `isCompleted` and `completionDate` must move together; setting only the
    /// flag leaves a stale date behind that Reminders.app displays.
    private func setCompleted(_ completed: Bool, on reminder: EKReminder) {
        if completed {
            reminder.isCompleted = true
            if reminder.completionDate == nil { reminder.completionDate = Date() }
        } else {
            reminder.completionDate = nil
            reminder.isCompleted = false
        }
    }

    private func save(_ reminder: EKReminder) throws {
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }
    }
}
