//
//  ContactsTools.swift
//  MacBridgeKit · MacBridge
//
//  The Contacts tool definitions and their JSON schemas.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// The Contacts tool definitions. All of them only read.
enum ContactsTools {

    private static let readOnly = Tool.Annotations(readOnlyHint: true, idempotentHint: true, openWorldHint: false)

    /// Every Contacts tool, in the order `tools/list` returns them.
    static func definitions() -> [Tool] {
        [
            Tool(
                name: "contacts_search_contacts",
                description: """
                    Look up people and companies in the user's Contacts: a phone number, an email \
                    address, who works somewhere. Pass query with a name, company, job title, email or \
                    phone number (every word must match), group for the members of one group, or \
                    contact_id for one person in full, with addresses, birthday and relations. \
                    At least one of the three is needed. Contacts can be read but not changed, and \
                    their notes are not available. Share only the details the user asked for.
                    """,
                inputSchema: Schema.object(properties: [
                    "query": Schema.string("Text matched against name, nickname, company, department, job title and email, ignoring case and accents; or a phone number in any format."),
                    "group": Schema.string("Only members of this group, by name or id from contacts_list_groups."),
                    "contact_id": Schema.string("Return just this contact, in full."),
                    "include_details": Schema.boolean("Include addresses, birthday, web pages, dates and relations for every result.", default: false),
                    "limit": Schema.integer("Maximum contacts to return.", default: 25, minimum: 1, maximum: 100),
                    "offset": Schema.integer("Skip this many results, for paging when truncated is true.", default: 0, minimum: 0),
                ]),
                annotations: readOnly
            ),

            Tool(
                name: "contacts_count",
                description: """
                    Say how many contacts the user has: total_contacts counts each person once, \
                    and accounts lists how many cards each account holds. \
                    Cards for one person in several accounts are merged in the total, so the \
                    accounts can add up to more. Use it for "how many contacts do I have".
                    """,
                inputSchema: Schema.object(properties: [:]),
                annotations: readOnly
            ),

            Tool(
                name: "contacts_list_groups",
                description: """
                    List the user's contact groups with their account and number of members. \
                    Use a group's id or name with contacts_search_contacts to see who is in it.
                    """,
                inputSchema: Schema.object(properties: [:]),
                annotations: readOnly
            ),

            Tool(
                name: "contacts_list_birthdays",
                description: """
                    List whose birthday is coming up, soonest first, with the age they turn when the \
                    year is recorded. Reads the birthdays saved in Contacts.
                    """,
                inputSchema: Schema.object(properties: [
                    "within_days": Schema.integer("How many days ahead to look; 0 is today only.", default: 30, minimum: 0, maximum: 366),
                ]),
                annotations: readOnly
            ),
        ]
    }
}
