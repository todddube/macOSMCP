//
//  ContactEditTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Contact changes applied to unsaved cards, and which calls must be approved.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP
import Testing

@testable import MacBridgeKit

/// Invented, unsaved cards only; nothing here reads or writes the address book.
@Suite("Contact changes")
struct ContactChangeTests {

    private func card() -> CNMutableContact {
        ContactFixture.full().mutableCopy() as! CNMutableContact
    }

    private func changes(_ raw: [String: Value]) throws -> ContactChanges {
        try ContactChanges(Arguments(raw))
    }

    @Test("Text fields are replaced or cleared, and said in words")
    func textFields() throws {
        let contact = card()
        let lines = try changes(["company": "New Co", "job_title": ""]).apply(to: contact)
        #expect(contact.organizationName == "New Co")
        #expect(contact.jobTitle.isEmpty)
        #expect(lines == ["Company: “Acme Widgets” → “New Co”", "Job title: “Engineer” → (none)"])
    }

    @Test("Line breaks and long lists are refused, so the prompt can't be shaped")
    func promptShaping() {
        #expect(throws: MacBridgeError.self) { try changes(["company": "A\n\n(nothing else changes)"]) }
        #expect(throws: MacBridgeError.self) { try changes(["company": .string(String(repeating: "a", count: 121))]) }
        let many = Value.array((0..<11).map { .string("80455501\(10 + $0)") })
        #expect(throws: MacBridgeError.self) { try changes(["add_phones": many]) }
        #expect(ContactChanges.flat("one\ntwo") == "one two")
    }

    @Test("Numbers with different country codes are different numbers")
    func countryCodes() {
        #expect(ContactChanges.samePhone("+1 804 555 0100", "(804) 555-0100"))
        #expect(!ContactChanges.samePhone("+1 804 555 0100", "+44 804 555 0100"))
    }

    @Test("A card that already reads that way has nothing to change")
    func noChange() throws {
        let lines = try changes([
            "company": "Acme Widgets", "birthday": "1990-03-04",
            "add_emails": .array(["ZOE@example.com"]), "add_phones": .array([.object(["value": "1 555 010 0199"])]),
        ]).apply(to: card())
        #expect(lines.isEmpty)
    }

    @Test("Adding keeps what is there; removing takes only the match")
    func phonesAndEmails() throws {
        let contact = card()
        try changes([
            "add_phones": .array([.object(["value": "804-555-0100", "label": "mobile"])]),
            "remove_emails": .array(["zoe@EXAMPLE.com"]),
        ]).apply(to: contact)
        #expect(contact.phoneNumbers.count == 2)
        #expect(contact.phoneNumbers.last?.label == CNLabelPhoneNumberMobile)
        #expect(contact.emailAddresses.isEmpty)
        try changes(["remove_phones": .array(["(804) 555-0100"])]).apply(to: contact)
        #expect(contact.phoneNumbers.count == 1)
    }

    @Test("Removing something the card doesn't have is refused")
    func removeMissing() {
        #expect(throws: MacBridgeError.self) {
            try changes(["remove_phones": .array(["999-999-9999"])]).apply(to: card())
        }
    }

    @Test("Addresses are added once and removed by the way they read")
    func addresses() throws {
        let contact = card()
        let added: Value = .array([.object(["street": "2 Test Ave", "city": "Springfield", "label": "work"])])
        #expect(try changes(["add_addresses": added]).apply(to: contact).count == 1)
        #expect(try changes(["add_addresses": added]).apply(to: contact).isEmpty)
        let text = ContactChanges.oneLine(contact.postalAddresses[1].value)
        try changes(["remove_addresses": .array([.string(text)])]).apply(to: contact)
        #expect(contact.postalAddresses.count == 1)
    }

    @Test("Birthdays take a date with or without a year, and can be cleared")
    func birthdays() throws {
        let contact = card()
        try changes(["birthday": "--02-29"]).apply(to: contact)
        #expect(contact.birthday?.year == nil)
        #expect(contact.birthday?.day == 29)
        try changes(["birthday": ""]).apply(to: contact)
        #expect(contact.birthday == nil)
    }

    @Test("Bad input is refused", arguments: [
        ["birthday": Value.string("2027-02-29")], ["birthday": .string("March 4")], ["birthday": .int(1990)],
        ["add_emails": .array(["not-an-address"])], ["add_phones": .array([.object(["label": "home"])])],
        ["add_addresses": .array([.object(["label": "home"])])], ["add_phones": .string("555")], ["company": .int(3)],
    ])
    func badInput(raw: [String: Value]) {
        #expect(throws: MacBridgeError.self) { try changes(raw) }
    }
}

@Suite("Contact notes")
struct ContactNoteTests {

    @Test("Notes keep their line breaks, and linked cards' copies are said once")
    func parse() {
        #expect(ContactNotes.parse("one\ntwo\u{1E}one\ntwo\u{1E}three\u{1E}\n") == ["one\ntwo", "three"])
        #expect(ContactNotes.parse("") == [])
        #expect(ContactNotes.parse("\u{1D}") == nil)
        #expect(ContactNotes.parse("\u{1D}one\u{1E}") == ["one"])
    }

    @Test("The rest of the card is in the details")
    func everyField() {
        let card = ContactFixture.full().mutableCopy() as! CNMutableContact
        card.middleName = "Q"
        card.instantMessageAddresses = [
            CNLabeledValue(label: nil, value: CNInstantMessageAddress(username: "zq", service: "Skype"))
        ]
        let details = ContactMapping.details(card).objectValue
        #expect(details?["middle_name"]?.stringValue == "Q")
        #expect(details?["instant_messages"]?.arrayValue?.count == 1)
    }
}

@Suite("Contact approval")
struct ContactApprovalTests {

    private let call = ContactApprovals.Call(tool: "contacts_update_contact", arguments: ["contact_id": "1"])

    @Test("Only what was shown is saved, and only once")
    func approvedOnly() throws {
        var approvals = ContactApprovals()
        #expect(throws: MacBridgeError.self) { try approvals.consume("a", for: call) }
        approvals.record("a", for: call)
        #expect(throws: MacBridgeError.self) { try approvals.consume("b", for: call) }
        approvals.record("a", for: call)
        try approvals.consume("a", for: call)
        #expect(throws: MacBridgeError.self) { try approvals.consume("a", for: call) }
        approvals.record("a", for: call)
        approvals.record(nil, for: call)
        #expect(throws: MacBridgeError.self) { try approvals.consume("a", for: call) }
    }

    @Test("A contact in two accounts needs the account named")
    func chooseAccount() throws {
        let card = ContactFixture.full()
        let cards: [(card: CNContact, account: String)] = [(card, "iCloud"), (card, "Google")]
        #expect(throws: MacBridgeError.self) { try ContactsService.choose(cards, account: nil) }
        #expect(throws: MacBridgeError.self) { try ContactsService.choose(cards, account: "Work") }
        #expect(try ContactsService.choose(cards, account: "google").account == "Google")
    }

    @Test("The notes refusal is explained")
    func notesFailure() {
        let error = NSError(domain: NSCocoaErrorDomain, code: 134092)
        #expect(ContactsService.saveFailure(error).contains("note"))
    }

    @Test("Changing an existing contact always asks, even with Ask before deleting off")
    func alwaysAsks() {
        let policy = AccessPolicy(readOnly: false, confirmDestructive: false)
        for tool in ToolRegistry.alwaysConfirmedToolNames {
            #expect(policy.decision(for: tool, arguments: [:]) == .confirm, "\(tool)")
        }
        #expect(policy.decision(for: "contacts_create_contact", arguments: [:]) == .allow)
    }

    @Test("Read-only refuses every contact write")
    func readOnly() {
        let policy = AccessPolicy(readOnly: true, confirmDestructive: true)
        for tool in ToolRegistry.alwaysConfirmedToolNames.union(["contacts_create_contact"]) {
            guard case .refuse = policy.decision(for: tool, arguments: [:]) else {
                Issue.record("\(tool) was not refused")
                continue
            }
        }
    }

    @Test("A misspelt argument is refused without asking")
    func misspelt() async {
        let asked = await ToolRegistry().confirmation("contacts_update_contact", arguments: ["phone": "1"])
        #expect(!asked.needed)
    }

    @Test("A contact with no name or company is refused before asking for access")
    func nameless() async {
        await #expect(throws: MacBridgeError.self) {
            _ = try await ContactsService().createContact(Arguments(["job_title": "Plumber"]))
        }
    }
}
