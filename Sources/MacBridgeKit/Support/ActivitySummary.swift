//
//  ActivitySummary.swift
//  MacBridgeKit · MacBridge
//
//  Turns a tool result into a few words for the activity list.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// A short description of what a tool call actually did.
///
/// Without this the activity list shows only a tool name, so a search that found
/// fourteen lists looks identical to one that found nothing — which defeats the
/// point of showing the call at all.
public enum ActivitySummary {

    /// Result keys that carry a collection, and the noun to report them as.
    private static let collections: [(key: String, singular: String, plural: String)] = [
        ("calendars", "calendar", "calendars"),
        ("events", "event", "events"),
        ("lists", "list", "lists"),
        ("reminders", "reminder", "reminders"),
        ("slots", "slot", "slots"),
        ("contacts", "contact", "contacts"),
        ("groups", "group", "groups"),
        ("birthdays", "birthday", "birthdays"),
    ]

    /// Verbs a write tool reports, in the order they should be preferred.
    private static let verbs = [
        "created", "updated", "deleted", "cancelled", "rescheduled", "opened", "completed",
    ]

    /// A few words describing `result`, or nil when nothing useful can be said.
    ///
    /// - Parameter includeTitles: false for anything persisted — the log file and
    ///   the unified log — which must not hold calendar or reminder contents. The
    ///   menu-bar list, which lives in memory on the user's own screen, keeps them.
    public static func summarize(_ result: Value, includeTitles: Bool = true) -> String? {
        guard let fields = result.objectValue else { return nil }

        // A bulk update has no single title; say how many went through.
        if let updated = fields["updated_count"]?.intValue {
            let failed = fields["failed"]?.arrayValue?.count ?? 0
            return "updated \(updated)" + (failed > 0 ? ", \(failed) failed" : "")
        }
        if let total = fields["total_contacts"]?.intValue {
            return "\(total) contact\(total == 1 ? "" : "s")"
        }
        // A time summary holds a list of calendars too, which isn't what it's about.
        if let minutes = fields["busy_minutes"]?.intValue {
            return "\(minutes / 60)h \(minutes % 60)m busy"
        }

        // Writes: say what happened to what, which is the part worth seeing.
        for verb in verbs where fields[verb]?.boolValue == true {
            if includeTitles, let title = title(in: fields) {
                return "\(verb) \u{201C}\(title)\u{201D}"
            }
            return verb
        }

        // `completed` is a Bool on the complete tool rather than a flag, so it needs
        // reading rather than testing for truth.
        if let completed = fields["completed"]?.boolValue, fields["reminder"] != nil {
            let action = completed ? "completed" : "reopened"
            if includeTitles, let title = title(in: fields) { return "\(action) \u{201C}\(title)\u{201D}" }
            return action
        }

        // Reads: the count, and what of.
        for collection in collections {
            guard let items = fields[collection.key]?.arrayValue else { continue }
            let total = fields["total_matched"]?.intValue
            let noun = items.count == 1 ? collection.singular : collection.plural

            if let total, total > items.count {
                return "\(items.count) of \(total) \(collection.plural)"
            }
            return "\(items.count) \(noun)"
        }

        return nil
    }

    /// The title of whatever the result is about, from the result or its payload.
    private static func title(in fields: [String: Value]) -> String? {
        if let direct = fields["title"]?.stringValue { return direct }
        for key in ["event", "reminder", "list"] {
            if let title = fields[key]?.objectValue?["title"]?.stringValue { return title }
        }
        return nil
    }

    // MARK: Wording for people

    /// First words of tool titles, in the past tense the activity list speaks in.
    private static let pastTense: [String: String] = [
        "List": "Listed", "Search": "Searched", "Create": "Created", "Update": "Updated",
        "Reschedule": "Rescheduled", "Cancel": "Cancelled", "Open": "Opened", "Find": "Found",
        "Check": "Checked", "Count": "Counted", "Add": "Added", "Remove": "Removed", "Summarize": "Summarized", "Complete": "Completed", "Delete": "Deleted",
    ]

    /// What a call did, for a person rather than a model: `calendar_search_events`
    /// reads "Searched events", or "Couldn't search events" when it failed.
    public static func phrase(tool: String, ok: Bool) -> String {
        let title = ToolRegistry.title(of: tool)
        guard title != tool, let verb = title.split(separator: " ").first.map(String.init) else { return tool }
        let rest = title.dropFirst(verb.count).lowercased()
        return ok ? (pastTense[verb] ?? verb) + rest : "Couldn\u{2019}t " + verb.lowercased() + rest
    }

    /// `1.2s` / `340ms`, or nil when the call was too quick to be interesting.
    public static func describe(duration: TimeInterval) -> String? {
        guard duration >= 0.1 else { return nil }
        if duration >= 1 { return String(format: "%.1fs", duration) }
        return "\(Int(duration * 1000))ms"
    }
}
