//
//  ContactsTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Contact mapping, search matching and birthday arithmetic, without a contact store.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP
import Testing

@testable import MacBridgeKit

/// Invented contacts, never read from the Mac.
enum ContactFixture {
    static func full() -> CNContact {
        let contact = CNMutableContact()
        contact.givenName = "Zoë"
        contact.familyName = "Example"
        contact.organizationName = "Acme Widgets"
        contact.jobTitle = "Engineer"
        contact.emailAddresses = [CNLabeledValue(label: CNLabelWork, value: "zoe@example.com")]
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelHome, value: CNPhoneNumber(stringValue: "+1 (555) 010-0199"))]
        contact.birthday = DateComponents(year: 1990, month: 3, day: 4)
        let address = CNMutablePostalAddress()
        address.street = "1 Test St"
        address.city = "Springfield"
        contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        return contact
    }
}

@Suite("Contact mapping")
struct ContactMappingTests {

    @Test("Labels are words, and empty fields are left out")
    func mapping() throws {
        let fields = try #require(ContactMapping.contact(ContactFixture.full()).objectValue)
        #expect(fields["name"]?.stringValue?.contains("Example") == true)
        #expect(fields["nickname"] == nil)
        #expect(fields["birthday"] == nil, "a search row carries no birthday")
        let label = fields["emails"]?.arrayValue?.first?.objectValue?["label"]?.stringValue
        #expect(label?.contains("$") == false, "not the raw _$!<Work>!$_")
    }

    @Test("Details add the birthday and a one-line address")
    func details() throws {
        let fields = try #require(ContactMapping.details(ContactFixture.full()).objectValue)
        #expect(fields["birthday"]?.stringValue == "1990-03-04")
        let address = fields["addresses"]?.arrayValue?.first?.objectValue?["value"]?.stringValue
        #expect(address?.contains("1 Test St") == true)
        #expect(address?.contains("\n") == false)
    }

    @Test("A company card is named after the company, and an empty one still has a name")
    func fallbackNames() {
        let company = CNMutableContact()
        company.organizationName = "Acme"
        #expect(ContactMapping.displayName(company) == "Acme")
        #expect(ContactMapping.displayName(CNContact()) == "(no name)")
    }

    @Test("An account with no real name of its own is named by its kind")
    func accountNames() {
        #expect(ContactMapping.accountName("iCloud", type: .cardDAV) == "iCloud")
        #expect(ContactMapping.accountName("", type: .local) == "On My Mac")
        #expect(ContactMapping.accountName("Card", type: .cardDAV) == "CardDAV account")
        #expect(ContactMapping.accountNames([("Card", .cardDAV), ("iCloud", .cardDAV), ("Card", .cardDAV)])
                == ["CardDAV account", "iCloud", "CardDAV account 2"])
    }

    @Test("Notes are never fetched: asking without Apple's entitlement fails the whole read")
    func notesAreNotRequested() {
        #expect(!ContactMapping.detailKeys.contains { ($0 as? NSString) == CNContactNoteKey as NSString })
    }

    @Test("Search finds people by name, accent-free, company, email and phone", arguments: [
        ("zoe", true), ("example zoe", true), ("ACME", true), ("engineer acme", true), ("zoe@example", true),
        ("555 010", true), ("(555) 010-0199", true), ("+1 555 010 0199", true),
        ("zoe smith", false), ("555 999", false), ("   ", false),
    ])
    func matching(query: String, expected: Bool) {
        #expect(ContactMapping.matches(ContactFixture.full(), query: query) == expected)
    }

    @Test("A name made of digits is still found")
    func numericName() {
        let shop = CNMutableContact()
        shop.organizationName = "7-11 Example"
        #expect(ContactMapping.matches(shop, query: "7-11"))
        shop.organizationName = "1-800-555 Example"
        #expect(ContactMapping.matches(shop, query: "1-800-555"))
    }

    @Test("A saved local number matches a query with its country code; a short one doesn't match everything")
    func phoneSuffix() {
        let local = CNMutableContact()
        local.phoneNumbers = [CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: "555-0100"))]
        #expect(ContactMapping.matches(local, query: "+1 212 555 0100"))
        local.phoneNumbers = [CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: "+44 20 7946 0958"))]
        #expect(ContactMapping.matches(local, query: "020 7946 0958"), "the national form")
        #expect(!ContactMapping.matches(local, query: "020 7946 0959"))
        local.phoneNumbers = [CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: "0100"))]
        #expect(!ContactMapping.matches(local, query: "+1 212 555 0100"))
    }
}

@Suite("Birthdays")
struct BirthdayTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test("Today counts, even late in the day; yesterday rolls to next year")
    func rollsOver() {
        let birthday = DateComponents(year: 1990, month: 12, day: 25)
        let today = ContactMapping.nextBirthday(birthday, from: day(2026, 12, 25, hour: 23), calendar: calendar)
        #expect(today?.date == day(2026, 12, 25))
        #expect(today?.turning == 36)
        let next = ContactMapping.nextBirthday(birthday, from: day(2026, 12, 26), calendar: calendar)
        #expect(next?.date == day(2027, 12, 25))
        #expect(next?.turning == 37)
    }

    @Test("29 February falls on the 28th outside leap years")
    func leapDay() {
        let birthday = DateComponents(year: 2000, month: 2, day: 29)
        #expect(ContactMapping.nextBirthday(birthday, from: day(2027, 1, 1), calendar: calendar)?.date == day(2027, 2, 28))
        #expect(ContactMapping.nextBirthday(birthday, from: day(2028, 1, 1), calendar: calendar)?.date == day(2028, 2, 29))
    }

    @Test("A placeholder or future year gives no age", arguments: [1900, 2026, 2030])
    func implausibleYear(year: Int) {
        let birthday = DateComponents(year: year, month: 5, day: 6)
        #expect(ContactMapping.nextBirthday(birthday, from: day(2026, 1, 1), calendar: calendar)?.turning == nil)
    }

    @Test("No year, or Apple's 1604 stand-in, gives no age", arguments: [nil, 1604])
    func yearless(year: Int?) {
        let birthday = DateComponents(year: year, month: 5, day: 6)
        #expect(ContactMapping.birthdayText(birthday) == "--05-06")
        let next = ContactMapping.nextBirthday(birthday, from: day(2026, 1, 1), calendar: calendar)
        #expect(next?.date == day(2026, 5, 6))
        #expect(next?.turning == nil)
    }
}

@Suite("Domains")
struct MacDomainTests {

    @Test("Contacts is served but optional")
    func contactsIsOptional() {
        #expect(MacDomain.required == [.calendar, .reminders])
        #expect(ToolRegistry.domain(of: "contacts_list_groups") == .contacts)
    }

    @Test("A search with nothing to look for is refused before asking for access")
    func bareSearch() async {
        await #expect(throws: MacBridgeError.self) {
            _ = try await ContactsService().searchContacts(Arguments([:]))
        }
    }
}
