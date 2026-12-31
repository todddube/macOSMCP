//
//  ToolMetadata.swift
//  MacBridgeKit · MacBridge
//
//  Display titles, the always-ask marker and output schemas layered onto the tool definitions.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// What a client's tool list shows beyond names and input schemas.
///
/// Kept apart from the definitions so those stay readable as a spec of the inputs,
/// and applied once by ``ToolRegistry``.
enum ToolMetadata {

    /// The `_meta` key that makes Claude Code prompt for a tool even in permissive modes.
    static let requiresUserInteractionKey = "anthropic/requiresUserInteraction"

    /// Human-readable names, shown in place of the snake_case identifier.
    static let titles: [String: String] = [
        "calendar_list_calendars": "List Calendars",
        "calendar_search_events": "Search Events",
        "calendar_create_event": "Create Event",
        "calendar_update_event": "Update Event",
        "calendar_reschedule_event": "Reschedule Event",
        "calendar_cancel_event": "Cancel Event",
        "calendar_open_event": "Open Event",
        "calendar_find_available_times": "Find Available Times",
        "calendar_check_conflicts": "Check Conflicts",
        "calendar_summarize_time": "Summarize Busy Time",
        "calendar_create_calendar": "Create Calendar",
        "calendar_update_calendar": "Update Calendar",
        "calendar_delete_calendar": "Delete Calendar",
        "reminders_list_lists": "List Reminder Lists",
        "reminders_search_reminders": "Search Reminders",
        "reminders_create_reminder": "Create Reminder",
        "reminders_update_reminder": "Update Reminder",
        "reminders_bulk_update": "Update Several Reminders",
        "reminders_complete_reminder": "Complete Reminder",
        "reminders_delete_reminder": "Delete Reminder",
        "reminders_open_reminder": "Open Reminder",
        "reminders_create_list": "Create Reminder List",
        "reminders_update_list": "Update Reminder List",
        "reminders_delete_list": "Delete Reminder List",
        "contacts_search_contacts": "Search Contacts",
        "contacts_create_contact": "Create Contact",
        "contacts_update_contact": "Update Contact",
        "contacts_add_to_group": "Add to Contact List",
        "contacts_remove_from_group": "Remove from Contact List",
        "contacts_count": "Count Contacts",
        "contacts_find_issues": "Find Contact Problems",
        "contacts_find_duplicates": "Find Duplicate Contacts",
        "contacts_list_groups": "List Contact Groups",
        "contacts_list_birthdays": "List Birthdays",
    ]

    /// `tool` with its title, always-ask marker and output schema filled in.
    ///
    /// The marker follows `destructiveHint`, the same flag ``AccessPolicy``'s
    /// confirmation set is read from, so the two cannot disagree.
    static func decorated(_ tool: Tool) -> Tool {
        var annotations = tool.annotations
        let title = titles[tool.name] ?? tool.title
        annotations.title = title

        var meta = tool._meta
        if tool.annotations.destructiveHint == true {
            var fields = meta?.fields ?? [:]
            fields[requiresUserInteractionKey] = .bool(true)
            meta = Metadata(additionalFields: fields)
        }

        return Tool(
            name: tool.name,
            title: title,
            description: tool.description,
            inputSchema: tool.inputSchema,
            annotations: annotations,
            outputSchema: tool.outputSchema ?? outputSchemas[tool.name],
            icons: tool.icons,
            _meta: meta
        )
    }

    // MARK: Output schemas

    /// Schemas for the read tools.
    ///
    /// Clients may validate `structuredContent` against these, so each is
    /// deliberately permissive: top-level keys and item shapes are described, only
    /// keys present on every successful result are required, and nothing sets
    /// `additionalProperties: false`. Every tool returns an object, so each result
    /// goes out as `structuredContent` as an outputSchema needs.
    static let outputSchemas: [String: Value] = [
        "calendar_list_calendars": Schema.object(
            properties: [
                "calendars": Schema.array("Every calendar.", items: calendarItem),
                "count": Schema.integer("How many calendars."),
                "default": Schema.typed("string", "null", description: "Title of the calendar new events go on, if there is one."),
            ],
            required: ["calendars", "count"]
        ),
        "calendar_search_events": Schema.object(
            properties: [
                "events": Schema.array("Matching events, soonest first.", items: eventItem),
                "count": Schema.integer("How many events are in this result."),
                "start": Schema.string("Start of the range searched."),
                "end": Schema.string("End of the range searched."),
                "query": Schema.string("The text filter, when one was given."),
                "calendars_searched": Schema.array("Calendars searched, when some were named.", items: .object(["type": .string("string")])),
                "truncated": Schema.boolean("True when more events matched than this result holds; page with offset."),
                "total_matched": Schema.integer("How many events matched before limit and offset applied."),
                "offset": Schema.integer("The offset applied, when not zero."),
                "warning": Schema.string("A note about the result, such as a narrowed range."),
            ],
            required: ["events", "count"]
        ),
        "calendar_find_available_times": Schema.object(
            properties: [
                "slots": Schema.array("Free gaps within working hours, soonest first.", items: Schema.object(
                    properties: [
                        "start": Schema.string("When the gap starts."),
                        "end": Schema.string("When the gap ends."),
                        "duration_minutes": Schema.integer("Length of the gap."),
                    ],
                    required: ["start", "end", "duration_minutes"]
                )),
                "count": Schema.integer("How many slots."),
                "requested_duration_minutes": Schema.integer("The duration asked for."),
                "searched_from": Schema.string("Start of the range searched."),
                "searched_to": Schema.string("End of the range searched."),
                "working_hours": Schema.string("The working day applied, such as 09:00–17:00."),
                "ignored": Schema.string("Which subscribed calendars' all-day events were not counted as busy."),
                "warning": Schema.string("A note about the result, such as a narrowed range."),
            ],
            required: ["slots", "count"]
        ),
        "calendar_check_conflicts": Schema.object(
            properties: [
                "conflict": Schema.boolean("True when anything overlaps the proposed time."),
                "conflicts": Schema.array("The overlapping events, soonest first.", items: eventItem),
                "count": Schema.integer("How many events overlap."),
                "start": Schema.string("Start of the time checked."),
                "end": Schema.string("End of the time checked."),
                "ignored": Schema.string("Which subscribed calendars' all-day events were not counted."),
            ],
            required: ["conflict", "conflicts", "count"]
        ),
        "calendar_summarize_time": Schema.object(
            properties: [
                "busy_minutes": Schema.integer("Busy minutes in the range, with overlapping events counted once."),
                "meeting_minutes": Schema.integer("The part of that spent in events with other people invited."),
                "event_count": Schema.integer("How many timed events made up the total."),
                "all_day_count": Schema.integer("All-day events in the range, which are not in the minutes."),
                "days": Schema.array("Each day that has timed events.", items: Schema.object(
                    properties: [
                        "date": Schema.string("The day."),
                        "busy_minutes": Schema.integer("Busy minutes that day, overlaps counted once."),
                        "first_start": Schema.string("When the first busy time starts."),
                        "last_end": Schema.string("When the last busy time ends."),
                    ],
                    required: ["date", "busy_minutes"]
                )),
                "calendars": Schema.array("Busy minutes by calendar, most first.", items: Schema.object(
                    properties: [
                        "calendar": Schema.string("The calendar's name."),
                        "busy_minutes": Schema.integer("Busy minutes from that calendar."),
                    ],
                    required: ["calendar", "busy_minutes"]
                )),
                "start": Schema.string("Start of the range."),
                "end": Schema.string("End of the range."),
                "ignored": Schema.string("Which subscribed calendars' all-day events were not counted."),
            ],
            required: ["busy_minutes", "event_count", "days", "calendars"]
        ),
        "contacts_search_contacts": Schema.object(
            properties: [
                "contacts": Schema.array("Matching contacts, in the user's own sort order.", items: contactItem),
                "count": Schema.integer("How many contacts are in this result."),
                "total_matched": Schema.integer("How many matched before limit and offset applied."),
                "offset": Schema.integer("The offset applied, when not zero."),
                "query": Schema.string("The text filter, when one was given."),
                "group": Schema.string("The group searched, when one was given."),
                "truncated": Schema.boolean("True when more contacts matched than this result holds; page with offset."),
                "account": Schema.string("The account filtered to, when one was given."),
            ],
            required: ["contacts", "count"]
        ),
        "contacts_find_issues": Schema.object(
            properties: [
                "accounts": Schema.array("Counts per account, when no issue was named.", items: Schema.object(
                    properties: [
                        "account": Schema.string("The account's name."),
                        "cards": Schema.integer("Cards in that account."),
                        "issues": Schema.object(properties: Dictionary(uniqueKeysWithValues: ContactAnalysis.Issue.allCases.map {
                            ($0.rawValue, Schema.integer("Cards with this problem."))
                        })),
                    ],
                    required: ["account", "cards", "issues"]
                )),
                "issue": Schema.string("The problem listed."),
                "cards": Schema.array("Cards with that problem.", items: cardRow),
                "count": Schema.integer("How many cards are in this result."),
                "total_matched": Schema.integer("How many have the problem."),
                "offset": Schema.integer("The offset applied, when not zero."),
                "truncated": Schema.boolean("True when there are more; page with offset."),
            ],
            required: []
        ),
        "contacts_find_duplicates": Schema.object(
            properties: [
                "groups": Schema.array("Cards that go together.", items: Schema.object(
                    properties: [
                        "cards": Schema.array("The cards, fullest first.", items: cardRow),
                        "reasons": Schema.stringList("same_name, shared_phone or shared_email."),
                        "linked": Schema.boolean("True when Contacts already shows them as one."),
                        "suggested_keep": Schema.string("Id of the card to keep, for unlinked duplicates."),
                    ],
                    required: ["cards", "reasons", "linked"]
                )),
                "count": Schema.integer("How many groups are in this result."),
                "total_matched": Schema.integer("How many groups there are."),
                "notes_compared": Schema.boolean("Always false: notes aren't read."),
                "linked_groups_left_out": Schema.integer("Groups already linked, left out unless include_linked."),
                "offset": Schema.integer("The offset applied, when not zero."),
                "truncated": Schema.boolean("True when there are more; page with offset."),
            ],
            required: ["groups", "count", "total_matched"]
        ),
        "contacts_count": Schema.object(
            properties: [
                "total_contacts": Schema.integer("People and companies, with linked cards counted once."),
                "total_cards": Schema.integer("Cards across every account, before merging."),
                "accounts": Schema.array("Each account, including any with no cards.", items: Schema.object(
                    properties: [
                        "name": Schema.string("The account's name."),
                        "cards": Schema.integer("Cards in that account."),
                    ],
                    required: ["name", "cards"]
                )),
            ],
            required: ["total_contacts", "total_cards", "accounts"]
        ),
        "contacts_list_groups": Schema.object(
            properties: [
                "groups": Schema.array("Every contact group.", items: Schema.object(
                    properties: [
                        "id": Schema.string("The group's id."),
                        "name": Schema.string("The group's name."),
                        "source": Schema.string("The account the group belongs to."),
                        "member_count": Schema.integer("How many contacts are in it."),
                    ],
                    required: ["id", "name"]
                )),
                "count": Schema.integer("How many groups."),
            ],
            required: ["groups", "count"]
        ),
        "contacts_list_birthdays": Schema.object(
            properties: [
                "birthdays": Schema.array("Upcoming birthdays, soonest first.", items: Schema.object(
                    properties: [
                        "id": Schema.string("The contact's id."),
                        "name": Schema.string("Whose birthday it is."),
                        "date": Schema.string("The day it falls on next."),
                        "days_away": Schema.integer("Days from today; 0 is today."),
                        "turning": Schema.integer("The age they turn, when the birth year is recorded."),
                    ],
                    required: ["id", "name", "date", "days_away"]
                )),
                "count": Schema.integer("How many birthdays."),
                "within_days": Schema.integer("How many days ahead were searched."),
            ],
            required: ["birthdays", "count"]
        ),
        "reminders_list_lists": Schema.object(
            properties: [
                "lists": Schema.array("Every reminder list.", items: reminderListItem),
                "count": Schema.integer("How many lists."),
                "default": Schema.string("Title of the list new reminders go on, when there is one."),
            ],
            required: ["lists", "count"]
        ),
        "reminders_search_reminders": Schema.object(
            properties: [
                "reminders": Schema.array("Matching reminders, in sort_by order (soonest due first by default).", items: reminderItem),
                "count": Schema.integer("How many reminders are in this result."),
                "total_matched": Schema.integer("How many reminders matched before limit and offset applied."),
                "offset": Schema.integer("The offset applied, when not zero."),
                "query": Schema.string("The text filter, when one was given."),
                "lists_searched": Schema.array("Lists searched, when some were named.", items: .object(["type": .string("string")])),
                "truncated": Schema.boolean("True when more reminders matched than this result holds."),
                "warning": Schema.string("A note about the result."),
            ],
            required: ["reminders", "count"]
        ),
    ]

    /// One account's card as the finders list it.
    private static var cardRow: Value {
        Schema.object(
            properties: [
                "id": Schema.string("The card's id."),
                "account": Schema.string("The account it is in."),
                "name": Schema.string("The person's name, or the company's."),
                "organization": Schema.string("Where they work."),
                "phones": Schema.stringList("Phone numbers."),
                "emails": Schema.stringList("Email addresses."),
            ],
            required: ["id", "account", "name"]
        )
    }

    private static func labelledValues(_ description: String) -> Value {
        Schema.array(description, items: Schema.object(
            properties: [
                "label": Schema.string("What kind it is, such as work or home."),
                "value": Schema.string("The value itself."),
            ],
            required: ["value"]
        ))
    }

    /// A contact as search returns it; everything from `department` on appears only
    /// with details, and `accounts` and the notes only for one looked up by id.
    static let contactItem = Schema.object(
        properties: [
            "id": Schema.string("The contact's id."),
            "name": Schema.string("The person's name, or the company's."),
            "is_company": Schema.boolean("True for a company card."),
            "nickname": Schema.string("Their nickname."),
            "organization": Schema.string("Where they work."),
            "job_title": Schema.string("What they do there."),
            "emails": labelledValues("Email addresses."),
            "phones": labelledValues("Phone numbers."),
            "department": Schema.string("Their department."),
            "birthday": Schema.string("YYYY-MM-DD, or --MM-DD when the year isn't recorded."),
            "addresses": labelledValues("Postal addresses."),
            "urls": labelledValues("Web pages."),
            "dates": labelledValues("Other dates, such as an anniversary."),
            "relations": labelledValues("Related people, such as a partner or manager."),
            "name_prefix": Schema.string("The name prefix."),
            "first_name": Schema.string("The first name."),
            "middle_name": Schema.string("The middle name."),
            "last_name": Schema.string("The last name."),
            "name_suffix": Schema.string("The name suffix."),
            "previous_last_name": Schema.string("The previous last name."),
            "phonetic_first_name": Schema.string("The phonetic first name."),
            "phonetic_middle_name": Schema.string("The phonetic middle name."),
            "phonetic_last_name": Schema.string("The phonetic last name."),
            "phonetic_company": Schema.string("The phonetic company."),
            "social_profiles": labelledValues("Social network accounts."),
            "instant_messages": labelledValues("Messaging accounts."),
            "has_photo": Schema.boolean("True when the card has a picture."),
            "accounts": Schema.stringList("The accounts this contact is kept in."),
            "note": Schema.string("The note on the card."),
            "note_unavailable": Schema.string("Why the note couldn't be read."),
        ],
        required: ["id", "name"]
    )

    static let calendarItem = Schema.object(
        properties: [
            "id": Schema.string("The calendar's id."),
            "title": Schema.string("The calendar's name."),
            "writable": Schema.boolean("Whether events can be added or changed."),
            "type": Schema.string("local, caldav, exchange, subscription, birthday or unknown."),
            "source": Schema.string("The account the calendar belongs to."),
            "subscribed": Schema.boolean("True for a subscribed calendar."),
            "color": Schema.string("The calendar's colour as #RRGGBB."),
        ],
        required: ["id", "title", "writable", "type"]
    )

    /// An event as search returns it; the `attendees`, `alarms` and similar keys
    /// appear only with details.
    static let eventItem = Schema.object(
        properties: [
            "id": Schema.typed("string", "null", description: "The id the write tools take; null when the event has none."),
            "title": Schema.string("The event title."),
            "all_day": Schema.boolean("Whether the event is all-day."),
            "occurrence_date": Schema.string("Which occurrence of a repeating event this is."),
            "start": Schema.string("When the event starts."),
            "end": Schema.string("When the event ends."),
            "calendar": Schema.string("Name of the calendar the event is on."),
            "calendar_id": Schema.string("Id of that calendar."),
            "location": Schema.string("Where the event takes place."),
            "notes": Schema.string("The event's notes."),
            "url": Schema.string("The attached URL."),
            "recurring": Schema.boolean("True when the event repeats."),
            "repeats": Schema.string("How the event repeats."),
            "detached": Schema.boolean("True for an occurrence changed apart from its series."),
            "status": Schema.string("none, confirmed, tentative, canceled or unknown."),
            "availability": Schema.string("busy, free, tentative, unavailable or not_supported."),
            "organizer": Schema.string("Who organized the event."),
            "attendee_count": Schema.integer("How many people are invited."),
            "my_response": Schema.string("The user's reply to the invitation."),
            "warning": Schema.string("A note about the event."),
            "organizer_email": Schema.string("The organizer's address, with details."),
            "organizer_is_me": Schema.boolean("True when the user organized it, with details."),
            "attendees": Schema.array("Who is invited, with details.", items: .object(["type": .string("object")])),
            "alarms": Schema.array("The event's alerts, with details.", items: .object(["type": .string("object")])),
            "created_at": Schema.string("When the event was created, with details."),
            "modified_at": Schema.string("When the event last changed: with details or changed_after."),
            "time_zone": Schema.string("The event's time zone: with details, or whenever it isn't the Mac's."),
        ],
        required: ["id", "title", "all_day"]
    )

    static let reminderListItem = Schema.object(
        properties: [
            "id": Schema.string("The list's id."),
            "title": Schema.string("The list's name."),
            "writable": Schema.boolean("Whether reminders can be added or changed."),
            "source": Schema.string("The account the list belongs to."),
            "color": Schema.string("The list's colour as #RRGGBB."),
            "incomplete_count": Schema.integer("How many reminders are not completed."),
        ],
        required: ["id", "title", "writable"]
    )

    static let reminderItem = Schema.object(
        properties: [
            "id": Schema.string("The id the write tools take."),
            "title": Schema.string("The reminder title."),
            "completed": Schema.boolean("Whether the reminder is done."),
            "list": Schema.string("Name of the list it is on."),
            "list_id": Schema.string("Id of that list."),
            "due": Schema.string("When it is due."),
            "due_has_time": Schema.boolean("False when the due date has no time of day."),
            "overdue": Schema.boolean("True when it is past due and not completed."),
            "completed_at": Schema.string("When it was completed."),
            "priority": Schema.string("none, high, medium or low."),
            "priority_value": Schema.integer("EventKit's 0 to 9 priority."),
            "notes": Schema.string("The reminder's notes."),
            "url": Schema.string("The attached URL."),
            "recurring": Schema.boolean("True when it repeats."),
            "repeats": Schema.string("How it repeats."),
            "start": Schema.string("When to start on it, if set."),
            "created_at": Schema.string("When it was created, for a reminder_id lookup."),
            "modified_at": Schema.string("When it last changed: for a reminder_id lookup or changed_after."),
            "alarm_count": Schema.integer("How many alerts it has."),
            "alarms": Schema.array("Each alert, when one reminder is looked up by reminder_id.", items: .object(["type": .string("object")])),
        ],
        required: ["id", "title", "completed"]
    )
}
