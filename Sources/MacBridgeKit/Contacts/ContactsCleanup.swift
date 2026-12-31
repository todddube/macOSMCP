//
//  ContactsCleanup.swift
//  MacBridgeKit · MacBridge
//
//  The read-only finders for problem cards and duplicates.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP

extension ContactsService {

    // MARK: - contacts_find_issues

    /// `contacts_find_issues`: how many cards have each kind of problem, or the cards
    /// with one of them.
    public func findIssues(_ args: Arguments) async throws -> Value {
        let issue = try Self.choice(args, "issue", of: ContactAnalysis.Issue.self)
        let limit = try args.int("limit", default: 25, in: 1...100)
        let offset = try args.int("offset", default: 0, in: 0...100_000)
        let store = try await openStore()
        let (cards, accounts) = try Self.snapshot(in: store, account: args.optionalString("account"))

        guard let issue else {
            let summary = accounts.map { account in
                let own = cards.filter { $0.account == account }
                var counts: [String: Value] = [:]
                for found in own.flatMap({ ContactAnalysis.issues(of: $0) }) {
                    counts[found.rawValue] = .int((counts[found.rawValue]?.intValue ?? 0) + 1)
                }
                return Value.object(["account": .string(account), "cards": .int(own.count), "issues": .object(counts)])
            }
            return .object(["accounts": .array(summary)])
        }

        let matched = cards.filter { ContactAnalysis.issues(of: $0).contains(issue) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        let page = matched.dropFirst(offset).prefix(limit)
        var out: [String: Value] = [
            "issue": .string(issue.rawValue), "cards": .array(page.map(Self.row)),
            "count": .int(page.count), "total_matched": .int(matched.count),
        ]
        if offset > 0 { out["offset"] = .int(offset) }
        if offset + page.count < matched.count { out["truncated"] = .bool(true) }
        return .object(out)
    }

    // MARK: - contacts_find_duplicates

    /// `contacts_find_duplicates`: cards that look like one person, or different
    /// names sharing a number or address. Proposes only; nothing is changed.
    public func findDuplicates(_ args: Arguments) async throws -> Value {
        let scope = try Self.choice(args, "scope", of: ContactAnalysis.Scope.self) ?? .all
        let shared = try args.bool("shared_details", default: false)
        let includeLinked = try args.bool("include_linked", default: false)
        let limit = try args.int("limit", default: 20, in: 1...50)
        let offset = try args.int("offset", default: 0, in: 0...100_000)
        let store = try await openStore()
        // Every account is read even when one is named: a card's duplicate may be elsewhere.
        let (cards, _) = try Self.snapshot(in: store, account: nil)
        let wanted = try args.optionalString("account").map { try Self.account(named: $0, in: store).1 }

        var clusters = shared
            ? ContactAnalysis.sharedDetails(in: cards, scope: scope)
            : ContactAnalysis.duplicates(in: cards, scope: scope)
        if let wanted { clusters = clusters.filter { $0.cards.contains { $0.account == wanted } } }

        // Settled before paging: with two synced accounts, groups that already show as
        // one would otherwise bury the ones that need attention.
        let found = try Self.marking(clusters, in: store)
        let listed = includeLinked ? found : found.filter { !$0.linked }

        let groups = listed.dropFirst(offset).prefix(limit).map { cluster, linked in
            var group: [String: Value] = [
                "cards": .array(cluster.cards.map(Self.row)),
                "reasons": .array(cluster.reasons.map { .string($0.rawValue) }),
                "linked": .bool(linked),
            ]
            // Not for linked cards, shared details, or a match on the name alone.
            if !linked, !shared, cluster.reasons != [.sameName] { group["suggested_keep"] = .string(cluster.keep.id) }
            return Value.object(group)
        }
        var out: [String: Value] = [
            "groups": .array(groups), "count": .int(groups.count), "total_matched": .int(listed.count),
            "notes_compared": .bool(false),
        ]
        if offset > 0 { out["offset"] = .int(offset) }
        if listed.count < found.count { out["linked_groups_left_out"] = .int(found.count - listed.count) }
        if offset + groups.count < listed.count { out["truncated"] = .bool(true) }
        return .object(out)
    }

    // MARK: - Reading

    /// Every card, one per account it is in, and the accounts read.
    private static func snapshot(
        in store: CNContactStore, account: String?
    ) throws -> (cards: [ContactCard], accounts: [String]) {
        let chosen = try account.map { [try self.account(named: $0, in: store)] }
        var cards: [ContactCard] = []
        var names: [String] = []
        do {
            for (container, name) in try chosen ?? accounts(in: store) {
                names.append(name)
                let request = CNContactFetchRequest(keysToFetch: ContactMapping.detailKeys)
                request.unifyResults = false
                request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                try store.enumerateContacts(with: request) { contact, _ in
                    cards.append(card(contact, account: name))
                }
            }
        } catch {
            throw readFailed(error)
        }
        return (cards, names)
    }

    /// The finders' copy of one card. Needs a contact fetched with ``ContactMapping/detailKeys``.
    static func card(_ contact: CNContact, account: String) -> ContactCard {
        let others = contact.postalAddresses.count + contact.urlAddresses.count + contact.dates.count
            + contact.contactRelations.count + contact.socialProfiles.count + contact.instantMessageAddresses.count
            + [contact.birthday != nil, contact.imageDataAvailable, !contact.jobTitle.isEmpty,
               !contact.departmentName.isEmpty, !contact.middleName.isEmpty, !contact.namePrefix.isEmpty]
            .filter { $0 }.count
        return ContactCard(
            id: contact.identifier, account: account, first: contact.givenName, last: contact.familyName,
            suffix: contact.nameSuffix, nickname: contact.nickname, company: contact.organizationName,
            isCompany: contact.contactType == .organization,
            phones: contact.phoneNumbers.map { $0.value.stringValue },
            emails: contact.emailAddresses.map { $0.value as String },
            otherDetails: others
        )
    }

    /// Each group with whether Contacts already shows its cards as one person.
    private static func marking(
        _ clusters: [ContactAnalysis.Cluster], in store: CNContactStore
    ) throws -> [(cluster: ContactAnalysis.Cluster, linked: Bool)] {
        let keys = [CNContactIdentifierKey as NSString]
        do {
            return try clusters.map { cluster in
                let merged = try cluster.cards.map {
                    try store.unifiedContact(withIdentifier: $0.id, keysToFetch: keys).identifier
                }
                return (cluster, Set(merged).count == 1)
            }
        } catch {
            throw readFailed(error)
        }
    }

    /// Enough of a card to recognise it; `contacts_search_contacts` gives the rest.
    private static func row(_ card: ContactCard) -> Value {
        var out: [String: Value] = [
            "id": .string(card.id), "account": .string(card.account),
            "name": .string(card.name.isEmpty ? "(no name)" : card.name),
        ]
        if !card.company.isEmpty, card.company != card.name { out["organization"] = .string(card.company) }
        if !card.phones.isEmpty { out["phones"] = .array(card.phones.map { .string($0) }) }
        if !card.emails.isEmpty { out["emails"] = .array(card.emails.map { .string($0) }) }
        return .object(out)
    }

    /// An argument that names one case of `type`, or nil when it was left out.
    private static func choice<Choice: RawRepresentable & CaseIterable>(
        _ args: Arguments, _ name: String, of type: Choice.Type
    ) throws -> Choice? where Choice.RawValue == String {
        guard let text = args.optionalString(name) else { return nil }
        guard let value = Choice(rawValue: text) else {
            throw MacBridgeError.invalidArgument(
                name: name, reason: "must be one of \(Choice.allCases.map(\.rawValue).joined(separator: ", "))"
            )
        }
        return value
    }
}
