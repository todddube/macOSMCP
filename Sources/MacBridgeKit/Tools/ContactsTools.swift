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

/// The Contacts tool definitions: looking people up, adding and changing them, and
/// list membership. None deletes or merges.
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
                    At least one of the three is needed. Looking one up by contact_id gives the whole \
                    card: every field, the accounts it is in, and its note. Share only the details the user asked for.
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

            Tool(
                name: "contacts_create_contact",
                description: """
                    Add a new contact. Needs a first_name, last_name or company. Search first: a \
                    name that already exists is refused unless allow_duplicate is true. Saved to the \
                    default account unless account or group says otherwise. Contacts can't be \
                    deleted or merged here.
                    """,
                inputSchema: Schema.object(properties: [
                    "first_name": Schema.string("Given name."),
                    "last_name": Schema.string("Family name."),
                    "nickname": Schema.string("Nickname."),
                    "company": Schema.string("Company or organisation."),
                    "job_title": Schema.string("Job title."),
                    "department": Schema.string("Department."),
                    "birthday": Schema.string("YYYY-MM-DD, or --MM-DD when the year isn't known."),
                    "add_phones": Schema.array(
                        "Phone numbers to add.", items: Schema.object(
                            properties: ["value": Schema.string("The number."), "label": Schema.string("home, work, mobile, iphone, main, other or your own.")],
                            required: ["value"]
                        )),
                    "add_emails": Schema.array(
                        "Email addresses to add.", items: Schema.object(
                            properties: ["value": Schema.string("The address."), "label": Schema.string("home, work, school, other or your own.")],
                            required: ["value"]
                        )),
                    "add_addresses": Schema.array(
                        "Postal addresses to add.", items: Schema.object(
                            properties: [
                                "street": Schema.string("Street."), "city": Schema.string("City."),
                                "state": Schema.string("State or county."), "postal_code": Schema.string("Postal or ZIP code."),
                                "country": Schema.string("Country."), "label": Schema.string("home, work, other or your own."),
                            ])),
                    "group": Schema.string("Also put them in this list, by name or id from contacts_list_groups."),
                    "account": Schema.string("Which account to save in, as named by contacts_count."),
                    "allow_duplicate": Schema.boolean("Add even though someone of that name exists.", default: false),
                ]),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
            ),

            Tool(
                name: "contacts_update_contact",
                description: """
                    Change an existing contact: names, company, job title, birthday, and adding or \
                    removing phones, emails and addresses (to replace one, remove it and add the \
                    new one). Text fields replace what was there; an empty string clears one. The \
                    user approves each change in MacBridge before it is saved. Look the contact up \
                    first and change only what was asked for. Notes can't be changed, and Contacts may refuse to \
                    save a card that has one.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "contact_id": Schema.string("The contact's id, from contacts_search_contacts."),
                        "account": Schema.string("Which account's card to change; needed when the contact is in more than one."),
                    "first_name": Schema.string("Given name."),
                    "last_name": Schema.string("Family name."),
                    "nickname": Schema.string("Nickname."),
                    "company": Schema.string("Company or organisation."),
                    "job_title": Schema.string("Job title."),
                    "department": Schema.string("Department."),
                    "birthday": Schema.string("YYYY-MM-DD, or --MM-DD when the year isn't known."),
                    "add_phones": Schema.array(
                        "Phone numbers to add.", items: Schema.object(
                            properties: ["value": Schema.string("The number."), "label": Schema.string("home, work, mobile, iphone, main, other or your own.")],
                            required: ["value"]
                        )),
                    "add_emails": Schema.array(
                        "Email addresses to add.", items: Schema.object(
                            properties: ["value": Schema.string("The address."), "label": Schema.string("home, work, school, other or your own.")],
                            required: ["value"]
                        )),
                    "add_addresses": Schema.array(
                        "Postal addresses to add.", items: Schema.object(
                            properties: [
                                "street": Schema.string("Street."), "city": Schema.string("City."),
                                "state": Schema.string("State or county."), "postal_code": Schema.string("Postal or ZIP code."),
                                "country": Schema.string("Country."), "label": Schema.string("home, work, other or your own."),
                            ])),
                    "remove_phones": Schema.stringList("Phone numbers to remove, as the contact has them."),
                    "remove_emails": Schema.stringList("Email addresses to remove."),
                    "remove_addresses": Schema.stringList("Addresses to remove, written as contacts_search_contacts returns them."),
                    ],
                    required: ["contact_id"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "contacts_add_to_group",
                description: """
                    Put a contact in a list. The list and the contact must be in the same account. \
                    The user approves it in MacBridge first.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "contact_id": Schema.string("The contact's id."),
                        "group": Schema.string("The list, by name or id from contacts_list_groups."),
                    ],
                    required: ["contact_id", "group"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),

            Tool(
                name: "contacts_remove_from_group",
                description: """
                    Take a contact out of a list. The contact itself is kept. The user approves it \
                    in MacBridge first.
                    """,
                inputSchema: Schema.object(
                    properties: [
                        "contact_id": Schema.string("The contact's id."),
                        "group": Schema.string("The list, by name or id from contacts_list_groups."),
                    ],
                    required: ["contact_id", "group"]
                ),
                annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
            ),
        ]
    }
}
