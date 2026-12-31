//
//  ContactsService.swift
//  MacBridgeKit · MacBridge
//
//  The Contacts reads, and what the writes share with them.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP

/// Every Contacts operation, backed by the Contacts framework on this Mac.
///
/// The reads are here and the writes in `ContactsEditing.swift`. An actor, like the
/// other services, to keep the blocking fetches off everyone else's threads; no
/// `CNContact` leaves it.
public actor ContactsService {

    /// What the user has been asked to approve and not yet been used.
    var approvals = ContactApprovals()

    /// Creates a service; access is requested on first use.
    public init() {}

    /// A fresh store per call. They are cheap, and one made before access was granted
    /// can go on answering as if it hadn't been.
    func openStore() async throws -> CNContactStore {
        try await ContactsAuthorization.ensureAccess()
        return CNContactStore()
    }

    // MARK: - contacts_search_contacts

    /// `contacts_search_contacts`: people by text, phone number or group, or one by id.
    public func searchContacts(_ args: Arguments) async throws -> Value {
        let id = args.optionalString("contact_id")
        let query = args.optionalString("query")
        let groupName = args.optionalString("group")
        let accountName = args.optionalString("account")
        if groupName != nil, accountName != nil {
            throw MacBridgeError.invalidArgument(name: "account", reason: "a group is already in one account; leave it out")
        }
        // Asked for before access, so a bare call costs no permission prompt.
        guard id != nil || query != nil || groupName != nil || accountName != nil else {
            throw MacBridgeError.invalidArgument(
                name: "query",
                reason: "pass a name, company, email or phone number to look for, or a group, account or contact_id; "
                    + "the whole address book isn't returned at once"
            )
        }
        let store = try await openStore()

        if let id {
            do {
                let match = try store.unifiedContact(withIdentifier: id, keysToFetch: ContactMapping.detailKeys)
                return .object(["contacts": .array([await Self.wholeCard(match, in: store)]), "count": .int(1)])
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw MacBridgeError.notFound(kind: "contact", identifier: id)
            } catch {
                throw Self.readFailed(error)
            }
        }

        let includeDetails = try args.bool("include_details", default: false)
        let limit = try args.int("limit", default: 25, in: 1...100)
        let offset = try args.int("offset", default: 0, in: 0...100_000)

        let request = CNContactFetchRequest(
            keysToFetch: includeDetails ? ContactMapping.detailKeys : ContactMapping.summaryKeys
        )
        request.sortOrder = .userDefault
        var group: CNGroup?
        if let groupName {
            let found = try Self.resolveGroup(groupName, in: store)
            request.predicate = CNContact.predicateForContactsInGroup(withIdentifier: found.identifier)
            group = found
        }

        var account: String?
        if let accountName {
            let (container, name) = try Self.account(named: accountName, in: store)
            // That account's own cards, so an id here is one card and not the merged contact.
            request.unifyResults = false
            request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
            account = name
        }

        // Matched here rather than with predicateForContacts(matchingName:), which
        // sees names only: "who do I know at Acme" and a phone number would find nobody.
        // Only the page asked for is mapped; the rest are just counted.
        var total = 0
        var page: [(contact: CNContact, value: Value)] = []
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                if let query, !ContactMapping.matches(contact, query: query) { return }
                if total >= offset, page.count < limit {
                    page.append((contact, includeDetails ? ContactMapping.details(contact) : ContactMapping.contact(contact)))
                }
                total += 1
            }
        } catch {
            throw Self.readFailed(error)
        }

        let found = try Self.naming(accountsOf: page, only: account, in: store)
        var out: [String: Value] = [
            "contacts": .array(found), "count": .int(found.count), "total_matched": .int(total),
        ]
        if let account { out["account"] = .string(account) }
        if let query { out["query"] = .string(query) }
        if let group { out["group"] = .string(group.name) }
        if offset > 0 { out["offset"] = .int(offset) }
        if offset + page.count < total { out["truncated"] = .bool(true) }
        return .object(out)
    }

    /// Each result with the accounts it is kept in.
    private static func naming(
        accountsOf page: [(contact: CNContact, value: Value)], only account: String?, in store: CNContactStore
    ) throws -> [Value] {
        var cards: [(id: String, account: String)] = []
        if account == nil, !page.isEmpty {
            do {
                for (container, name) in try accounts(in: store) {
                    let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as NSString])
                    request.unifyResults = false
                    request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                    try store.enumerateContacts(with: request) { card, _ in cards.append((card.identifier, name)) }
                }
            } catch {
                throw readFailed(error)
            }
        }
        return page.map { contact, value in
            guard case .object(var out) = value else { return value }
            let names = account.map { [$0] } ?? cards
                .filter { $0.id == contact.identifier || contact.isUnifiedWithContact(withIdentifier: $0.id) }
                .map(\.account)
            // Two linked cards in one account name it once.
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            if !names.isEmpty { out["accounts"] = .array(names.map { .string($0) }) }
            return .object(out)
        }
    }

    // MARK: - contacts_list_groups

    /// `contacts_list_groups`: every contact group, its account and how many are in it.
    public func listGroups() async throws -> Value {
        let store = try await openStore()
        do {
            var mapped: [Value] = []
            for (container, account) in try Self.accounts(in: store) {
                let groups = try store.groups(
                    matching: CNGroup.predicateForGroupsInContainer(withIdentifier: container.identifier)
                )
                for group in groups {
                    let members = try store.unifiedContacts(
                        matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier),
                        keysToFetch: [CNContactIdentifierKey as NSString]
                    )
                    var out: [String: Value] = [
                        "id": .string(group.identifier), "name": .string(group.name), "member_count": .int(members.count),
                    ]
                    out["source"] = .string(account)
                    mapped.append(.object(out))
                }
            }
            return .object(["groups": .array(mapped), "count": .int(mapped.count)])
        } catch {
            throw Self.readFailed(error)
        }
    }

    // MARK: - contacts_count

    /// `contacts_count`: how many contacts there are, and how many cards each account holds.
    ///
    /// Two different numbers: the total counts a person once, with linked cards merged
    /// as search returns them, while an account's figure counts its own cards. So the
    /// accounts can add up to more than the total.
    public func countContacts() async throws -> Value {
        let store = try await openStore()
        do {
            var accounts: [Value] = []
            var cards = 0
            for (container, account) in try Self.accounts(in: store) {
                let count = try Self.count(
                    in: store, unified: false,
                    matching: CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                )
                cards += count
                accounts.append(.object([
                    "name": .string(account),
                    "cards": .int(count),
                ]))
            }
            return .object([
                "total_contacts": .int(try Self.count(in: store, unified: true)),
                "total_cards": .int(cards),
                "accounts": .array(accounts),
            ])
        } catch {
            throw Self.readFailed(error)
        }
    }

    /// Every account with the name it is shown by, the same in each tool's results.
    static func accounts(in store: CNContactStore) throws -> [(CNContainer, String)] {
        // By identifier, so accounts sharing a name are numbered the same every time.
        let containers = try store.containers(matching: nil).sorted { $0.identifier < $1.identifier }
        let names = ContactMapping.accountNames(containers.map { ($0.name, $0.type) })
        return Array(zip(containers, names))
    }

    /// Counts by fetching identifiers only; Contacts has no count of its own.
    private static func count(
        in store: CNContactStore, unified: Bool, matching predicate: NSPredicate? = nil
    ) throws -> Int {
        let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as NSString])
        request.unifyResults = unified
        request.predicate = predicate
        var total = 0
        try store.enumerateContacts(with: request) { _, _ in total += 1 }
        return total
    }

    /// Everything about one contact: its fields, the accounts it is kept in and the
    /// notes on those cards. Only for one contact at a time, asked for by id.
    private static func wholeCard(_ contact: CNContact, in store: CNContactStore) async -> Value {
        guard case .object(var out) = ContactMapping.details(contact) else { return ContactMapping.details(contact) }
        let cards = (try? cards(of: contact.identifier, in: store)) ?? []
        if !cards.isEmpty { out["accounts"] = .array(cards.map { .string($0.account) }) }
        let ids = cards.isEmpty ? [contact.identifier] : cards.map(\.card.identifier)
        if let notes = await ContactNotes.read(cardIDs: ids) {
            if !notes.isEmpty { out["note"] = .string(notes.joined(separator: "\n\n")) }
        } else {
            out["note_unavailable"] = .string(
                "The Contacts app didn't give the note, so there may be one. The user can check it "
                    + "there, and check that System Settings › Privacy & Security › Automation lets "
                    + "MacBridge (or the app running it) control Contacts."
            )
        }
        return .object(out)
    }

    // MARK: - contacts_list_birthdays

    /// `contacts_list_birthdays`: whose birthday falls in the next `within_days`, soonest first.
    public func listBirthdays(_ args: Arguments) async throws -> Value {
        let days = try args.optionalInt("within_days", in: 0...366) ?? 30
        let store = try await openStore()

        // Contacts keeps birthdays in the Gregorian calendar whatever the Mac uses.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: Date())
        guard let horizon = calendar.date(byAdding: .day, value: days, to: today) else {
            throw MacBridgeError.invalidArgument(name: "within_days", reason: "is too large")
        }

        var found: [(date: Date, name: String, value: Value)] = []
        let request = CNContactFetchRequest(
            keysToFetch: ContactMapping.summaryKeys + [CNContactBirthdayKey as NSString]
        )
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                guard let birthday = contact.birthday,
                      let next = ContactMapping.nextBirthday(birthday, from: today, calendar: calendar),
                      next.date <= horizon
                else { return }
                let name = ContactMapping.displayName(contact)
                var out: [String: Value] = [
                    "id": .string(contact.identifier), "name": .string(name),
                    "date": .string(DateParsing.format(next.date, allDay: true)),
                    "days_away": .int(calendar.dateComponents([.day], from: today, to: next.date).day ?? 0),
                ]
                if let turning = next.turning { out["turning"] = .int(turning) }
                found.append((next.date, name, .object(out)))
            }
        } catch {
            throw Self.readFailed(error)
        }
        found.sort { $0.date != $1.date ? $0.date < $1.date : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return .object([
            "birthdays": .array(found.map(\.value)), "count": .int(found.count), "within_days": .int(days),
        ])
    }

    // MARK: - Shared helpers

    /// The group with this id, or this name in any letter case.
    static func resolveGroup(_ text: String, in store: CNContactStore) throws -> CNGroup {
        let groups: [CNGroup]
        do { groups = try store.groups(matching: nil) } catch { throw readFailed(error) }
        if let byID = groups.first(where: { $0.identifier == text }) { return byID }
        let named = groups.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        guard let match = named.first else { throw MacBridgeError.notFound(kind: "contact group", identifier: text) }
        guard named.count == 1 else {
            throw MacBridgeError.invalidArgument(
                name: "group", reason: "more than one group has that name; pass its id from contacts_list_groups"
            )
        }
        return match
    }

    static func readFailed(_ error: Error) -> MacBridgeError {
        .readFailed(domain: .contacts, underlying: error.localizedDescription)
    }
}
