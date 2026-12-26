//
//  CalendarManagement.swift
//  MacBridgeKit · MacBridge
//
//  Conflict checks, and creating, renaming, recolouring and deleting calendars.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import EventKit
import Foundation
import MCP

extension CalendarService {

    // MARK: - calendar_check_conflicts

    /// `calendar_check_conflicts`: what overlaps a proposed time, by the same rules
    /// `calendar_find_available_times` uses for busy time.
    public func checkConflicts(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let startInput = try args.requiredDate("start")
        guard startInput.hasTime else {
            throw MacBridgeError.invalidArgument(name: "start", reason: "needs a time of day, e.g. 2026-12-15T14:00")
        }
        let start = startInput.date
        let end: Date
        if let endInput = try args.optionalDate("end") {
            guard endInput.hasTime else {
                throw MacBridgeError.invalidArgument(name: "end", reason: "needs a time of day, or pass duration_minutes")
            }
            end = endInput.date
        } else {
            // 60, the same default calendar_create_event uses, so "check, then book"
            // checks the time that will actually be booked.
            let minutes = try args.int("duration_minutes", default: 60, in: 1...(60 * 24))
            end = start.addingTimeInterval(TimeInterval(minutes * 60))
        }
        guard end > start else {
            throw MacBridgeError.invalidArgument(name: "end", reason: "must be after start")
        }
        guard end.timeIntervalSince(start) <= TimeInterval(Self.maxSpanDays) * 86_400 else {
            throw MacBridgeError.invalidArgument(name: "end", reason: "the range can be at most four years")
        }

        let names = args.optionalStringArray("calendars")
        let calendars = try CalendarResolution.resolveSubset(
            names: names,
            among: CalendarResolution.eventCalendars(in: store),
            kind: "calendar"
        )
        let skipBackground = try names == nil && !args.bool("include_subscribed", default: false)
        let (blocking, ignored) = blockingEvents(
            from: start, to: end, in: calendars, skipBackground: skipBackground,
            excluding: args.optionalString("ignore_event_id")
        )
        // predicateForEvents matches events touching the range; one ending exactly
        // at `start` or beginning exactly at `end` is back to back, not a clash.
        let overlapping = blocking
            .filter { ($0.startDate ?? .distantFuture) < end && ($0.endDate ?? .distantPast) > start }
            .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }

        var out: [String: Value] = [
            "conflict": .bool(!overlapping.isEmpty),
            "conflicts": .array(overlapping.map { CalendarMapping.event($0) }),
            "count": .int(overlapping.count),
            "start": .string(DateParsing.offsetDateTime.string(from: start)),
            "end": .string(DateParsing.offsetDateTime.string(from: end)),
        ]
        if !ignored.isEmpty {
            out["ignored"] = .string(
                "Birthdays and all-day events on subscribed calendars (\(ignored.sorted().joined(separator: ", "))) "
                    + "were not counted. Pass include_subscribed to count them."
            )
        }
        return .object(out)
    }

    // MARK: - calendar_create_calendar

    /// `calendar_create_calendar`: a new event calendar, in the named account or the
    /// default calendar's.
    public func createCalendar(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = try args.requiredString("title")
        if let color = try CalendarMapping.colorArgument(args) {
            calendar.cgColor = color
        }

        // Preferring the default calendar's account puts it beside the user's
        // existing calendars (iCloud, usually) rather than On My Mac.
        if let requested = args.optionalString("source") {
            guard let source = store.sources.first(where: {
                $0.title.caseInsensitiveCompare(requested) == .orderedSame
            }) else {
                throw MacBridgeError.notFound(kind: "source", identifier: requested)
            }
            calendar.source = source
        } else if let source = store.defaultCalendarForNewEvents?.source {
            calendar.source = source
        } else if let source = store.sources.first(where: { $0.sourceType == .calDAV })
            ?? store.sources.first(where: { $0.sourceType == .local }) {
            calendar.source = source
        } else {
            throw MacBridgeError.saveFailed(underlying: "no account is available to hold a new calendar")
        }

        do {
            try store.saveCalendar(calendar, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }
        calendarCache = nil

        return .object([
            "created": .bool(true),
            "calendar": CalendarMapping.calendar(calendar),
        ])
    }

    // MARK: - calendar_update_calendar

    /// `calendar_update_calendar`: renames or recolours a calendar. Its events, and
    /// their ids, are untouched.
    public func updateCalendar(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let calendar = try managedCalendar(args)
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
        calendarCache = nil

        var out: [String: Value] = [
            "updated": .bool(true),
            "calendar": CalendarMapping.calendar(calendar),
        ]
        if newTitle != nil, oldTitle != calendar.title { out["renamed_from"] = .string(oldTitle) }
        return .object(out)
    }

    // MARK: - calendar_delete_calendar

    /// `calendar_delete_calendar`: removes a calendar and every event on it.
    /// Irreversible; Ask before deleting holds it for the user.
    public func deleteCalendar(_ args: Arguments) async throws -> Value {
        try await ensureAccess()

        let calendar = try deletableCalendar(args)
        let title = calendar.title
        let holdsReminders = calendar.allowedEntityTypes.contains(.reminder)

        do {
            try store.removeCalendar(calendar, commit: true)
        } catch {
            throw MacBridgeError.saveFailed(underlying: error.localizedDescription)
        }
        calendarCache = nil

        var out: [String: Value] = [
            "deleted": .bool(true),
            "title": .string(title),
        ]
        if holdsReminders { out["reminders_deleted"] = .bool(true) }
        return .object(out)
    }

    /// Whether `calendar_delete_calendar` needs asking about, and what it would
    /// remove, for the confirmation prompt.
    ///
    /// `needed` is false only when the call is certain to be refused (no such
    /// calendar, an ambiguous name, a system calendar, the default), so the user
    /// isn't asked to approve something that then fails. Unknown access still asks.
    func deleteCalendarConfirmation(_ args: Arguments) async -> (needed: Bool, target: String?) {
        guard (try? await ensureAccess(timeout: EventKitAuthorization.lookupTimeout)) != nil else { return (true, nil) }
        guard let calendar = try? deletableCalendar(args) else { return (false, nil) }
        // Counted over the next year only: EventKit can't query all time in one
        // call, and "every event on it" carries the rest. A repeating series
        // counts once, not once per occurrence.
        let now = Date()
        let yearOut = Calendar.current.date(byAdding: .year, value: 1, to: now) ?? now
        let events = store.events(matching: store.predicateForEvents(withStart: now, end: yearOut, calendars: [calendar]))
        let upcoming = Set(events.map { $0.eventIdentifier ?? $0.calendarItemIdentifier }).count
        let noun = upcoming == 1 ? "event" : "events"
        var text = "the calendar \u{201C}\(calendar.title)\u{201D}"
        if let source = calendar.source?.title { text += " (\(source))" }
        text += " and every event on it (\(upcoming) upcoming \(noun) in the next year)"
        // EventKit removes a calendar's reminders with it when it holds both.
        if calendar.allowedEntityTypes.contains(.reminder) { text += ", and every reminder on it" }
        return (true, text)
    }

    /// The calendar `calendar_delete_calendar` would remove, or the refusal it
    /// would give: everything ``managedCalendar(_:)`` refuses, plus the default
    /// calendar for new events.
    private func deletableCalendar(_ args: Arguments) throws -> EKCalendar {
        let calendar = try managedCalendar(args)
        if calendar.calendarIdentifier == store.defaultCalendarForNewEvents?.calendarIdentifier {
            throw MacBridgeError.invalidArgument(
                name: "calendar",
                reason: "'\(calendar.title)' is the default calendar for new events; choose another default in Calendar's settings first"
            )
        }
        return calendar
    }

    /// The calendar named by `calendar`, refusing ones whose settings can't change
    /// (birthdays, and other calendars the system manages), and a name that more
    /// than one account uses, since changing or deleting the wrong one can't be undone.
    private func managedCalendar(_ args: Arguments) throws -> EKCalendar {
        let identifier = try args.requiredString("calendar")
        let candidates = CalendarResolution.eventCalendars(in: store)
        if !candidates.contains(where: { $0.calendarIdentifier == identifier }) {
            let sameName = candidates.filter { $0.title.caseInsensitiveCompare(identifier) == .orderedSame }
            if sameName.count > 1 {
                let options = sameName.map { "\($0.source?.title ?? "unknown account"): \($0.calendarIdentifier)" }
                throw MacBridgeError.invalidArgument(
                    name: "calendar",
                    reason: "more than one calendar is named '\(identifier)'; pass its id instead ("
                        + options.joined(separator: "; ") + ")"
                )
            }
        }
        let calendar = try CalendarResolution.resolve(identifier: identifier, among: candidates, kind: "calendar")
        if calendar.isImmutable || calendar.type == .birthday {
            throw MacBridgeError.notWritable(kind: "calendar", identifier: calendar.title)
        }
        // A calendar that also holds reminders takes them with it when it is renamed or
        // deleted, so Reminders being read-only covers it too.
        if calendar.allowedEntityTypes.contains(.reminder), AccessPolicy.load()[readOnly: .reminders] {
            throw MacBridgeError.invalidArgument(
                name: "calendar",
                reason: "'\(calendar.title)' also holds reminders, and Reminders is set to Read only in MacBridge, "
                    + "so nothing was changed. The user can switch Reminders to Read & write"
            )
        }
        return calendar
    }
}
