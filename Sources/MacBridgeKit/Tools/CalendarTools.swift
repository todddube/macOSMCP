//
//  CalendarTools.swift
//  MacBridgeKit · MacBridge
//
//  The Calendar tool definitions and their JSON schemas.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// The Calendar tool definitions.
///
/// Names follow a `domain_verb_object` convention: the domain prefix lets the
/// registry route by name and lets a client see at a glance which macOS app a
/// tool reaches into.
enum CalendarTools {

    static let calendarParameter = Schema.string(
        "Calendar name or id. Omit to use every calendar."
    )

    static let occurrenceParameter = Schema.string(
        "For a repeating event: the occurrence_date of the occurrence to change, exactly as "
            + "calendar_search_events returned it. Required for a repeating event unless span is all_events."
    )

    static let timeZoneParameter = Schema.string(
        "IANA time zone for a timed event, e.g. America/New_York. start and end without an offset are "
            + "wall-clock times there; an offset or Z is taken as given. Ignored for all-day events."
    )

    static let availabilityParameter = Schema.string(
        "Whether the event shows as busy to people checking the user's free time.",
        options: ["busy", "free", "tentative", "unavailable"]
    )

    /// Every Calendar tool, in the order `tools/list` returns them.
    static func definitions() -> [Tool] {
        [
            Tool(
                name: "calendar_list_calendars",
                description: """
                    List every calendar with its id, title, account and whether it is writable. \
                    Call this first when the user names a calendar, so later tools get a real id. \
                    Reminders with due dates are not calendar events — use reminders_search_reminders for those.
                    """,
                inputSchema: Schema.object(properties: [:]),
                annotations: .init(readOnlyHint: true, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_search_events",
                description: """
                    Read calendar events in a date range, optionally filtered by text. \
                    This is the only read tool needed: for today's schedule pass start_date and end_date \
                    as "today"; for a search pass a query with a wide range. \
                    Every event includes an "id" required by the update, reschedule and cancel tools. \
                    A repeating event's occurrences all share one id and differ by "occurrence_date", \
                    which those tools also need to act on one occurrence. \
                    Pass event_id for one event in full: attendees and their replies, alerts, and availability.
                    """,
                inputSchema: Schema.object(properties: [
                    "event_id": Schema.string("Return just this event, with attendees and alerts. Pass occurrence_date too for one occurrence of a repeating event."),
                    "occurrence_date": Schema.string("With event_id: the occurrence of a repeating event to return, as search returned it."),
                    "include_details": Schema.boolean("Include attendees, alerts and availability for every event.", default: false),
                    "query": Schema.string("Case-insensitive text matched against title, location, notes, and the names and addresses of attendees and the organizer (\"meetings with Sarah\")."),
                    "start_date": Schema.string("Start of the range, inclusive. Defaults to today. \(Schema.dateFormats)"),
                    "end_date": Schema.string("End of the range, inclusive. Defaults to the end of the 7th day, counting start_date's day as the first. \(Schema.dateFormats)"),
                    "calendars": Schema.stringList("Restrict to these calendar names or ids."),
                    "changed_after": Schema.string("Only events in the range created or changed at or after this point (\"what moved since yesterday\"). \(Schema.dateFormats)"),
                    "include_all_day": Schema.boolean("Include all-day events.", default: true),
                    "limit": Schema.integer("Maximum events to return.", default: 50, minimum: 1, maximum: 500),
                    "offset": Schema.integer("Skip this many results, for paging when truncated is true.", default: 0, minimum: 0),
                ]),
                annotations: .init(readOnlyHint: true, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_create_event",
                description: """
                    Create a calendar event. Only title and start are required: end defaults to one hour \
                    after start for timed events, or the same day when all_day is set.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "title": Schema.string("The event title."),
                        "start": Schema.string("When the event starts. \(Schema.dateFormats)"),
                        "end": Schema.string("When the event ends. Defaults to one hour after start. \(Schema.dateFormats)"),
                        "duration_minutes": Schema.integer("Length in minutes, as an alternative to end.", minimum: 1),
                        "all_day": Schema.boolean("Make this an all-day event."),
                        "calendar": calendarParameter,
                        "location": Schema.string("Where the event takes place."),
                        "notes": Schema.string("Free-text notes on the event."),
                        "url": Schema.string("A URL to attach, such as a meeting link."),
                        "time_zone": timeZoneParameter,
                        "alarm_minutes_before": Schema.integer("Add an alert this many minutes before the start. For several, use alarms_minutes_before instead.", minimum: 0),
                        "alarms_minutes_before": Schema.array(
                            "Alerts, each this many minutes before the start, e.g. [10, 60]; at most 5. "
                                + "[] means no alerts, not even Calendar's default one.",
                            items: .object(["type": .string("integer"), "minimum": .int(0)])
                        ),
                        "availability": availabilityParameter,
                        "recurrence": Schema.string("Repeat frequency.", options: ["daily", "weekly", "monthly", "yearly", "none"]),
                        "recurrence_interval": Schema.integer("Repeat every N periods, e.g. 2 with weekly means fortnightly.", default: 1, minimum: 1),
                        "recurrence_count": Schema.integer("Stop after this many occurrences.", minimum: 1),
                        "recurrence_until": Schema.string("Stop repeating after this date. \(Schema.dateFormats)"),
                        "recurrence_days": Schema.recurrenceDays,
                        "recurrence_position": Schema.recurrencePosition,
                        "recurrence_month_days": Schema.recurrenceMonthDays,
                    ],
                    required: ["title", "start"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
            ),

            Tool(
                name: "calendar_update_event",
                description: """
                    Change fields on an existing event, including its alerts and how it repeats. Omitted \
                    fields are left alone; passing an empty string or null for location, notes or url clears it. \
                    To move an event in time prefer calendar_reschedule_event, which preserves its duration.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "event_id": Schema.string("The event's id, from calendar_search_events."),
                        "title": Schema.string("A new title."),
                        "start": Schema.string("A new start. \(Schema.dateFormats)"),
                        "end": Schema.string("A new end. \(Schema.dateFormats)"),
                        "all_day": Schema.boolean("Switch the event between all-day and timed. Making it timed needs start."),
                        "calendar": Schema.string("Move the event to this calendar, by name or id."),
                        "location": Schema.string("A new location; empty string clears it."),
                        "notes": Schema.string("New notes; empty string clears them."),
                        "url": Schema.string("A new URL; empty string clears it."),
                        "time_zone": Schema.string(
                            "Move a timed event to this IANA time zone, e.g. America/New_York, keeping its wall-clock "
                                + "times (9:00 stays 9:00 there). start and end without an offset are read in it. "
                                + "Ignored for all-day events."
                        ),
                        "availability": availabilityParameter,
                        "alarm_minutes_before": Schema.integer(
                            "Replace the event's alerts before the start with one this many minutes before; null removes them.",
                            minimum: 0
                        ),
                        "alarms_minutes_before": Schema.array(
                            "Replace the event's alerts before the start with these, e.g. [10, 60]; at most 5. Null or [] "
                                + "removes them. Alerts at a fixed time or place are kept. Not with alarm_minutes_before.",
                            items: .object(["type": .string("integer"), "minimum": .int(0)])
                        ),
                        "recurrence": Schema.string(
                            "Make the event repeat, change how often, or stop it with none. Removes occurrences that no "
                                + "longer fit, so for a repeating event it needs span future_events or all_events.",
                            options: ["daily", "weekly", "monthly", "yearly", "none"]
                        ),
                        "recurrence_interval": Schema.integer("Repeat every N periods; the rest of the repeat is kept.", minimum: 1),
                        "recurrence_count": Schema.integer("End the repeat after this many occurrences; null repeats forever.", minimum: 1),
                        "recurrence_until": Schema.string("End the repeat on this date; null repeats forever. \(Schema.dateFormats)"),
                        "recurrence_days": Schema.recurrenceDays,
                        "recurrence_position": Schema.recurrencePosition,
                        "recurrence_month_days": Schema.recurrenceMonthDays,
                        "occurrence_date": occurrenceParameter,
                        "span": Schema.string(
                            "For a repeating event: this occurrence only, this and all later ones, or the whole series "
                                + "(all_events cannot change start, end or all_day).",
                            options: ["this_event", "future_events", "all_events"]
                        ),
                    ],
                    required: ["event_id"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_reschedule_event",
                description: """
                    Move an event to a new time, keeping its length unless new_end is given. \
                    Use this for "push my 3pm back an hour" rather than calendar_update_event.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "event_id": Schema.string("The event's id, from calendar_search_events."),
                        "new_start": Schema.string("The new start time. \(Schema.dateFormats)"),
                        "new_end": Schema.string("An explicit new end. Omit to keep the current duration. \(Schema.dateFormats)"),
                        "occurrence_date": occurrenceParameter,
                        "span": Schema.string(
                            "For a repeating event, whether to move this occurrence only or this and all later ones.",
                            options: ["this_event", "future_events"]
                        ),
                    ],
                    required: ["event_id", "new_start"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_cancel_event",
                description: """
                    Delete an event from the calendar. This cannot be undone, so confirm with the user \
                    before calling it on anything you did not just create.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "event_id": Schema.string("The event's id, from calendar_search_events."),
                        "occurrence_date": occurrenceParameter,
                        "span": Schema.string(
                            "For a repeating event: delete this occurrence only, this and all later ones, or the whole series.",
                            options: ["this_event", "future_events", "all_events"]
                        ),
                    ],
                    required: ["event_id"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_open_event",
                description: "Reveal an event in Calendar.app on screen, for when the user wants to see or edit it themselves.",
                inputSchema: Schema.object(
                    properties: ["event_id": Schema.string("The event's id, from calendar_search_events.")],
                    required: ["event_id"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_find_available_times",
                description: """
                    Find free gaps of at least duration_minutes within working hours, across the given \
                    calendars. Use this before proposing a meeting time instead of reading events and \
                    reasoning about gaps. Events marked "free", cancelled events and invitations the user declined do not block; \
                    all-day events block their whole span. Birthdays, and all-day events on subscribed \
                    calendars such as public holidays, don't block unless include_subscribed is true or \
                    calendars names them.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "duration_minutes": Schema.integer("How long the slot needs to be.", default: 30, minimum: 1, maximum: 1440),
                        "start_date": Schema.string("Earliest date to consider; times already past are never offered. Defaults to now. \(Schema.dateFormats)"),
                        "end_date": Schema.string("Latest date to consider. Defaults to the end of the 7th day, counting start_date's day as the first. \(Schema.dateFormats)"),
                        "day_start_hour": Schema.integer("First hour of the working day, 0–23.", default: 9, minimum: 0, maximum: 23),
                        "day_end_hour": Schema.integer("Last hour of the working day, 1–24.", default: 17, minimum: 1, maximum: 24),
                        "calendars": Schema.stringList("Only treat these calendars as blocking."),
                        "include_subscribed": Schema.boolean("Let birthdays and all-day events on subscribed calendars, such as holidays, block time too.", default: false),
                        "limit": Schema.integer("Maximum slots to return.", default: 20, minimum: 1, maximum: 200),
                    ]
                ),
                annotations: .init(readOnlyHint: true, idempotentHint: true, openWorldHint: false)
            ),
            Tool(
                name: "calendar_check_conflicts",
                description: """
                    Check whether a proposed time clashes with anything on the calendar, and list what \
                    it overlaps. Use it before creating or moving an event to a time the user named. \
                    It counts busy time the same way calendar_find_available_times does: free, \
                    cancelled and declined events don't clash, nor do birthdays and all-day events on \
                    subscribed calendars unless include_subscribed is true. Back-to-back is not a clash.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "start": Schema.string("When the proposed event starts; needs a time of day. \(Schema.dateFormats)"),
                        "end": Schema.string("When it ends, with a time of day. Give this or duration_minutes. \(Schema.dateFormats)"),
                        "duration_minutes": Schema.integer("Length, when end is not given. Defaults to 60, as calendar_create_event does.", default: 60, minimum: 1, maximum: 1440),
                        "calendars": Schema.stringList("Only check these calendars. Defaults to all."),
                        "include_subscribed": Schema.boolean("Count birthdays and all-day events on subscribed calendars too.", default: false),
                        "ignore_event_id": Schema.string("An event to leave out, such as the one being moved."),
                    ],
                    required: ["start"]
                ),
                annotations: .init(readOnlyHint: true, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_summarize_time",
                description: """
                    Add up how busy a range is: total hours, hours in meetings with other people, each \
                    day's load and each calendar's share. Use it for "how much time am I in meetings \
                    this week" or "which day is lightest" instead of adding up events yourself; \
                    overlapping events count once. Busy time is counted as \
                    calendar_find_available_times does, and all-day events are counted apart.
                    """,
                inputSchema: Schema.object(properties: [
                    "start_date": Schema.string("Start of the range, inclusive. Defaults to today. \(Schema.dateFormats)"),
                    "end_date": Schema.string("End of the range, inclusive, at most 92 days on. Defaults to the 7th day, counting start_date's as the first. \(Schema.dateFormats)"),
                    "calendars": Schema.stringList("Only count these calendars. Defaults to all."),
                    "include_subscribed": Schema.boolean("Count birthdays and all-day events on subscribed calendars in all_day_count too.", default: false),
                ]),
                annotations: .init(readOnlyHint: true, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_create_calendar",
                description: """
                    Create a new calendar for events. It is placed in the same account as the user's \
                    default calendar unless source names another.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "title": Schema.string("The calendar name."),
                        "source": Schema.string("Account to create it in, e.g. iCloud. Omit for the default account."),
                        "color": Schema.string(Schema.colorHelp),
                    ],
                    required: ["title"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
            ),

            Tool(
                name: "calendar_update_calendar",
                description: """
                    Rename or recolour a calendar. Its events are untouched, and their ids stay valid. \
                    Pass title, color, or both.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "calendar": Schema.string("The calendar to change, by current name or id."),
                        "title": Schema.string("The new name."),
                        "color": Schema.string(Schema.colorHelp),
                    ],
                    required: ["calendar"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "calendar_delete_calendar",
                description: """
                    Delete a calendar and every event on it (and its reminders, for an account that keeps \
                    both in one calendar). This cannot be undone — always confirm the calendar name with \
                    the user first. The default calendar for new events can't be deleted. When two \
                    accounts have a calendar with the same name, pass its id.
                    """,
                inputSchema: Schema.object(
                    properties: ["calendar": Schema.string("The calendar to delete, by name or id.")],
                    required: ["calendar"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
            ),
        ]
    }
}
