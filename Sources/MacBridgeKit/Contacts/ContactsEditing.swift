//
//  ContactsEditing.swift
//  MacBridgeKit · MacBridge
//
//  Every Contacts write: new cards, changes to a card, and list membership.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP

/// The writes. There is no delete and no merge: notes can be read only through the
/// Contacts app and never saved back, so removing a card could lose them for good.
///
/// Writes go to one account's card, never to the merged view search returns. Every
/// change to an existing contact is confirmed by the user first; see
/// ``ToolRegistry/alwaysConfirmedToolNames``.
extension ContactsService {

    // MARK: - contacts_create_contact

    /// `contacts_create_contact`: a new card, optionally in a list. Refused when
    /// someone of that name exists, unless `allow_duplicate`.
    public func createContact(_ args: Arguments) async throws -> Value {
        let changes = try ContactChanges(args)
        let groupName = args.optionalString("group")
        let accountName = args.optionalString("account")
        let allowDuplicate = try args.bool("allow_duplicate", default: false)

        let contact = CNMutableContact()
        try changes.apply(to: contact)
        let isCompany = contact.givenName.isEmpty && contact.familyName.isEmpty
        guard !isCompany || !contact.organizationName.isEmpty else {
            throw MacBridgeError.invalidArgument(name: "first_name", reason: "pass a first_name, last_name or company")
        }
        if isCompany { contact.contactType = .organization }

        let store = try await openStore()
        let name = ContactMapping.displayName(contact)
        if !allowDuplicate, let existing = try Self.contactID(named: name, in: store) {
            throw MacBridgeError.invalidArgument(
                name: "allow_duplicate",
                reason: "a contact with that name already exists (id \(existing)). Update it instead, "
                    + "or pass allow_duplicate true if this is someone else"
            )
        }

        let group = try groupName.map { try Self.resolveGroup($0, in: store) }
        var container: (CNContainer, String)?
        if let group {
            container = try Self.account(ofGroup: group, in: store)
            if let accountName, accountName.caseInsensitiveCompare(container?.1 ?? "") != .orderedSame {
                throw MacBridgeError.invalidArgument(name: "account", reason: "that list is in \(container?.1 ?? "another account")")
            }
        } else if let accountName {
            container = try Self.account(named: accountName, in: store)
        }

        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: container?.0.identifier)
        if let group { request.addMember(contact, to: group) }
        try Self.execute(request, in: store)

        var out: [String: Value] = ["created": .bool(true), "contact": ContactMapping.details(contact)]
        if let container { out["account"] = .string(container.1) }
        if let group { out["group"] = .string(group.name) }
        return .object(out)
    }

    // MARK: - contacts_update_contact

    /// `contacts_update_contact`: change one account's card for this contact.
    public func updateContact(_ args: Arguments) async throws -> Value {
        let plan = try await planUpdate(args)
        var out: [String: Value] = [
            "updated": .bool(!plan.lines.isEmpty),
            "account": .string(plan.account),
            "contact": ContactMapping.details(plan.card),
        ]
        if !plan.lines.isEmpty {
            try approvals.consume(plan.summary, for: .init(tool: "contacts_update_contact", arguments: args.raw))
            let request = CNSaveRequest()
            request.update(plan.card)
            try Self.execute(request, in: plan.store)
            out["changes"] = .array(plan.lines.map { .string($0) })
            // What it said before, so a mistake can be put back.
            out["previous"] = ContactMapping.details(plan.previous)
        }
        return .object(out)
    }

    private struct UpdatePlan {
        let store: CNContactStore
        let previous: CNContact
        let card: CNMutableContact
        let account: String
        let lines: [String]

        /// What the user is asked to approve.
        var summary: String {
            "“\(ContactChanges.flat(ContactMapping.displayName(previous)))” in \(account):\n"
                + lines.map { "• \($0)" }.joined(separator: "\n")
        }
    }

    /// The card an update would save and what would change, without saving.
    private func planUpdate(_ args: Arguments) async throws -> UpdatePlan {
        let id = try args.requiredString("contact_id")
        let changes = try ContactChanges(args)
        guard !changes.isEmpty else {
            throw MacBridgeError.invalidArgument(name: "contact_id", reason: "say what to change")
        }
        let store = try await openStore()
        let cards = try Self.cards(of: id, in: store)
        let chosen = try Self.choose(cards, account: args.optionalString("account"))
        guard let card = chosen.card.mutableCopy() as? CNMutableContact else {
            throw MacBridgeError.saveFailed(underlying: "the card could not be copied for editing")
        }
        let lines = try changes.apply(to: card)
        // Refused here, before the user is asked to approve what macOS won't save.
        if !lines.isEmpty, await ContactNotes.read(cardIDs: [card.identifier])?.isEmpty == false {
            throw MacBridgeError.invalidArgument(
                name: "contact_id",
                reason: "this card has a note, and macOS won't let MacBridge save a card with one. "
                    + "Nothing was changed; edit it in the Contacts app"
            )
        }
        return UpdatePlan(store: store, previous: chosen.card, card: card, account: chosen.account, lines: lines)
    }

    // MARK: - contacts_add_to_group and contacts_remove_from_group

    /// `contacts_add_to_group` and `contacts_remove_from_group`.
    public func setMembership(_ args: Arguments, member: Bool) async throws -> Value {
        let plan = try await planMembership(args, member: member)
        if plan.changes {
            let tool = member ? "contacts_add_to_group" : "contacts_remove_from_group"
            try approvals.consume(plan.summary(member: member), for: .init(tool: tool, arguments: args.raw))
            let request = CNSaveRequest()
            if member {
                request.addMember(plan.card, to: plan.group)
            } else {
                request.removeMember(plan.card, from: plan.group)
            }
            try Self.execute(request, in: plan.store)
            // Contacts has been known to report success and change nothing, as removal
            // does on macOS; the Contacts app is asked to do that one instead.
            var done = try Self.isMember(plan.card, of: plan.group, in: plan.store) == member
            if !done, !member, await ContactNotes.remove(cardID: plan.card.identifier, fromGroupID: plan.group.identifier) {
                done = try !Self.isMember(plan.card, of: plan.group, in: CNContactStore())
            }
            guard done else {
                throw MacBridgeError.saveFailed(underlying: "Contacts did not change the list; change it in the Contacts app")
            }
        }
        return .object([
            "updated": .bool(plan.changes),
            "group": .string(plan.group.name),
            "contact": ContactMapping.contact(plan.card),
            "member": .bool(member),
        ])
    }

    private struct MembershipPlan {
        let store: CNContactStore
        let card: CNContact
        let group: CNGroup
        /// False when the contact is already in, or out of, the list.
        let changes: Bool

        /// What the user is asked to approve.
        func summary(member: Bool) -> String {
            let name = ContactChanges.flat(ContactMapping.displayName(card))
            return "\(member ? "Add" : "Remove") “\(name)” \(member ? "to" : "from") the list “\(ContactChanges.flat(group.name))”."
        }
    }

    private func planMembership(_ args: Arguments, member: Bool) async throws -> MembershipPlan {
        let id = try args.requiredString("contact_id")
        let groupName = try args.requiredString("group")
        let store = try await openStore()
        let group = try Self.resolveGroup(groupName, in: store)
        let account = try Self.account(ofGroup: group, in: store).1
        // A list holds cards from its own account only.
        let inAccount = try Self.cards(of: id, in: store).filter { $0.account == account }
        guard let card = inAccount.first?.card, inAccount.count == 1 else {
            throw MacBridgeError.invalidArgument(
                name: "group",
                reason: inAccount.isEmpty
                    ? "this contact has no card in \(account), where that list is"
                    : "this contact has two cards in \(account); change the list in the Contacts app"
            )
        }
        let isMember = try Self.isMember(card, of: group, in: store)
        return MembershipPlan(store: store, card: card, group: group, changes: isMember != member)
    }

    // MARK: - Confirmation

    /// Whether a call that changes an existing contact needs asking about, and what it
    /// would change, in words.
    ///
    /// Not needed only when the call is certain to change nothing: refused arguments,
    /// no access, or a card that already reads that way. Anything unexpected still asks.
    func confirmation(_ tool: String, _ args: Arguments) async -> (needed: Bool, target: String?) {
        let call = ContactApprovals.Call(tool: tool, arguments: args.raw)
        let (needed, summary) = await question(tool, args)
        approvals.record(summary, for: call)
        return (needed, summary)
    }

    private func question(_ tool: String, _ args: Arguments) async -> (needed: Bool, target: String?) {
        // Planning asks for access first if it has never been asked for, so the
        // prompt can show what would change.
        do {
            if tool == "contacts_update_contact" {
                let plan = try await planUpdate(args)
                guard !plan.lines.isEmpty else { return (false, nil) }
                return (true, plan.summary)
            }
            let member = tool == "contacts_add_to_group"
            let plan = try await planMembership(args, member: member)
            guard plan.changes else { return (false, nil) }
            return (true, plan.summary(member: member))
        } catch MacBridgeError.invalidArgument, MacBridgeError.missingArgument, MacBridgeError.notFound,
                  MacBridgeError.accessDenied, MacBridgeError.accessPending {
            return (false, nil)
        } catch {
            return (true, nil)
        }
    }

    // MARK: - Helpers

    /// The cards behind a contact id, one per account it is kept in.
    static func cards(of id: String, in store: CNContactStore) throws -> [(card: CNContact, account: String)] {
        let unified: CNContact
        do {
            unified = try store.unifiedContact(withIdentifier: id, keysToFetch: ContactMapping.detailKeys)
        } catch let error as CNError where error.code == .recordDoesNotExist {
            throw MacBridgeError.notFound(kind: "contact", identifier: id)
        } catch {
            throw readFailed(error)
        }
        var found: [(card: CNContact, account: String)] = []
        do {
            for (container, account) in try accounts(in: store) {
                let request = CNContactFetchRequest(keysToFetch: ContactMapping.detailKeys)
                request.unifyResults = false
                request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                try store.enumerateContacts(with: request) { card, _ in
                    if card.identifier == unified.identifier || unified.isUnifiedWithContact(withIdentifier: card.identifier) {
                        found.append((card, account))
                    }
                }
            }
        } catch {
            throw readFailed(error)
        }
        guard !found.isEmpty else { throw MacBridgeError.notFound(kind: "contact", identifier: id) }
        return found
    }

    /// The one card to change. Several accounts need naming: changing one of them
    /// unasked would leave the old value showing from the other.
    static func choose(
        _ cards: [(card: CNContact, account: String)], account: String?
    ) throws -> (card: CNContact, account: String) {
        let names = cards.map(\.account).joined(separator: ", ")
        let matching = account.map { wanted in cards.filter { $0.account.caseInsensitiveCompare(wanted) == .orderedSame } }
            ?? cards
        guard let first = matching.first, matching.count == 1 else {
            throw MacBridgeError.invalidArgument(
                name: "account",
                reason: matching.count > 1 && account != nil
                    ? "this contact has two cards in that account; edit it in the Contacts app"
                    : "this contact's cards are in: \(names). Pass one as account"
            )
        }
        return first
    }

    private static func contactID(named name: String, in store: CNContactStore) throws -> String? {
        do {
            let matches = try store.unifiedContacts(
                matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: ContactMapping.summaryKeys
            )
            return matches.first { ContactMapping.displayName($0).caseInsensitiveCompare(name) == .orderedSame }?.identifier
        } catch {
            throw readFailed(error)
        }
    }

    private static func isMember(_ card: CNContact, of group: CNGroup, in store: CNContactStore) throws -> Bool {
        let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as NSString])
        request.unifyResults = false
        request.predicate = CNContact.predicateForContactsInGroup(withIdentifier: group.identifier)
        var found = false
        do {
            try store.enumerateContacts(with: request) { member, _ in
                if member.identifier == card.identifier { found = true }
            }
        } catch {
            throw readFailed(error)
        }
        return found
    }

    private static func account(named name: String, in store: CNContactStore) throws -> (CNContainer, String) {
        let all: [(CNContainer, String)]
        do { all = try accounts(in: store) } catch { throw readFailed(error) }
        guard let match = all.first(where: { $0.1.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MacBridgeError.invalidArgument(
                name: "account", reason: "no such account. There are: \(all.map(\.1).joined(separator: ", "))"
            )
        }
        return match
    }

    private static func account(ofGroup group: CNGroup, in store: CNContactStore) throws -> (CNContainer, String) {
        do {
            let owner = try store.containers(matching: CNContainer.predicateForContainerOfGroup(withIdentifier: group.identifier))
            if let match = try accounts(in: store).first(where: { $0.0.identifier == owner.first?.identifier }) {
                return match
            }
        } catch {
            throw readFailed(error)
        }
        throw MacBridgeError.notFound(kind: "contact group", identifier: group.name)
    }

    /// Contacts refuses to save a card with a note unless the app holds Apple's notes
    /// entitlement, and says only "error 134092". The framework can't read the note, so
    /// this isn't known before trying.
    static func saveFailure(_ error: any Error) -> String {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain, error.code == 134092 else { return error.localizedDescription }
        return "Contacts would not save this card, most likely because it has a note, which MacBridge "
            + "isn't allowed to touch. Nothing was changed; edit it in the Contacts app"
    }

    private static func execute(_ request: CNSaveRequest, in store: CNContactStore) throws {
        do {
            try store.execute(request)
        } catch {
            throw MacBridgeError.saveFailed(underlying: saveFailure(error))
        }
    }
}
