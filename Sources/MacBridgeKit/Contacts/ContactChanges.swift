//
//  ContactChanges.swift
//  MacBridgeKit · MacBridge
//
//  What a contact create or update asks for, and how it changes a card.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP

/// The edits one call makes to a card, parsed and checked before any store is touched.
///
/// Phones, emails and addresses are added and removed one by one rather than replaced
/// as a list, so a caller that leaves one out can't lose it. Nothing here reads or
/// writes notes, so a card's notes survive every change.
struct ContactChanges {

    /// A phone number or email address to add, with the label word the caller gave.
    struct Labelled: Equatable {
        var label: String?
        var value: String
    }

    /// A postal address to add; blank fields are left blank on the card.
    struct Address: Equatable {
        var label: String?
        var street = "", city = "", state = "", postalCode = "", country = ""

        var postal: CNPostalAddress {
            let address = CNMutablePostalAddress()
            address.street = street
            address.city = city
            address.state = state
            address.postalCode = postalCode
            address.country = country
            return address
        }
    }

    /// Longest a value or label may be, and most phones, emails and addresses one call
    /// may add or remove: enough for any real card, and the prompt stays readable.
    static let maximumLength = 120, maximumEntries = 10

    /// The plain text fields: argument name, name shown to people, and the property.
    private static let textFields: [(key: String, title: String, path: ReferenceWritableKeyPath<CNMutableContact, String>)] = [
        ("first_name", "First name", \.givenName),
        ("last_name", "Last name", \.familyName),
        ("nickname", "Nickname", \.nickname),
        ("company", "Company", \.organizationName),
        ("job_title", "Job title", \.jobTitle),
        ("department", "Department", \.departmentName),
    ]

    var text: [String: String] = [:]
    /// Nil leaves the birthday alone; `.some(nil)` removes it.
    var birthday: DateComponents??
    var addPhones: [Labelled] = [], addEmails: [Labelled] = []
    var removePhones: [String] = [], removeEmails: [String] = [], removeAddresses: [String] = []
    var addAddresses: [Address] = []

    var isEmpty: Bool {
        text.isEmpty && birthday == nil && addPhones.isEmpty && addEmails.isEmpty && addAddresses.isEmpty
            && removePhones.isEmpty && removeEmails.isEmpty && removeAddresses.isEmpty
    }

    init(_ args: Arguments) throws {
        for field in Self.textFields where args.contains(field.key) {
            guard let value = args.clearableString(field.key) else {
                throw MacBridgeError.invalidArgument(name: field.key, reason: "expected a string")
            }
            text[field.key] = value
        }
        if args.contains("birthday") {
            guard let value = args.clearableString("birthday") else {
                throw MacBridgeError.invalidArgument(name: "birthday", reason: "expected a string")
            }
            birthday = .some(value.isEmpty ? nil : try Self.parseBirthday(value))
        }
        addPhones = try Self.labelled(args, "add_phones")
        addEmails = try Self.labelled(args, "add_emails")
        for email in addEmails where !email.value.contains("@") {
            throw MacBridgeError.invalidArgument(name: "add_emails", reason: "'\(email.value)' is not an email address")
        }
        removePhones = try args.clearableStringList("remove_phones") ?? []
        removeEmails = try args.clearableStringList("remove_emails") ?? []
        removeAddresses = try args.clearableStringList("remove_addresses") ?? []
        addAddresses = try args.values("add_addresses").map(Self.address)

        let entries = addPhones.count + addEmails.count + addAddresses.count
            + removePhones.count + removeEmails.count + removeAddresses.count
        guard entries <= Self.maximumEntries else {
            throw MacBridgeError.invalidArgument(
                name: "contact_id", reason: "change at most \(Self.maximumEntries) phones, emails and addresses at once"
            )
        }
        for (key, value) in text { try Self.check(value, key) }
        for entry in addPhones { try Self.check(entry.value, "add_phones"); try Self.check(entry.label, "add_phones") }
        for entry in addEmails { try Self.check(entry.value, "add_emails"); try Self.check(entry.label, "add_emails") }
        for a in addAddresses {
            for part in [a.label, a.street, a.city, a.state, a.postalCode, a.country] { try Self.check(part, "add_addresses") }
        }
    }

    // MARK: Parsing

    /// One short line: a line break could pass itself off as part of the prompt.
    private static func check(_ value: String?, _ key: String) throws {
        guard let value else { return }
        guard value.count <= maximumLength,
              value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil else {
            throw MacBridgeError.invalidArgument(
                name: key, reason: "must be one line of at most \(maximumLength) characters"
            )
        }
    }

    /// Text already on a card, on one line and cut short, for the prompt.
    static func flat(_ text: String) -> String {
        let line = text.components(separatedBy: CharacterSet.controlCharacters.union(.newlines))
            .filter { !$0.isEmpty }.joined(separator: " ")
        return line.count > maximumLength ? String(line.prefix(maximumLength)) + "…" : line
    }

    /// `YYYY-MM-DD`, or `--MM-DD` when the year isn't known.
    static func parseBirthday(_ text: String) throws -> DateComponents {
        let invalid = MacBridgeError.invalidArgument(name: "birthday", reason: "use YYYY-MM-DD, or --MM-DD without a year")
        let yearless = text.hasPrefix("--")
        let parts = text.dropFirst(yearless ? 2 : 0).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == (yearless ? 2 : 3), parts.allSatisfy({ $0 != nil }) else { throw invalid }
        let numbers = parts.compactMap { $0 }
        var components = DateComponents(month: numbers[numbers.count - 2], day: numbers[numbers.count - 1])
        if !yearless { components.year = numbers[0] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        // A leap year stands in when there is none, so 29 February is accepted.
        var check = components
        check.year = components.year ?? 2000
        guard check.isValidDate(in: calendar) else { throw invalid }
        return components
    }

    /// Entries given as `{"value": …, "label": …}` or as a bare string.
    private static func labelled(_ args: Arguments, _ key: String) throws -> [Labelled] {
        try args.values(key).map { entry in
            let object = entry.objectValue
            let value = (object?["value"]?.stringValue ?? entry.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                throw MacBridgeError.invalidArgument(name: key, reason: "each entry needs a value")
            }
            return Labelled(label: object?["label"]?.stringValue, value: value)
        }
    }

    private static func address(_ entry: Value) throws -> Address {
        func field(_ name: String) -> String {
            (entry.objectValue?[name]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let address = Address(
            label: entry.objectValue?["label"]?.stringValue, street: field("street"), city: field("city"),
            state: field("state"), postalCode: field("postal_code"), country: field("country")
        )
        guard [address.street, address.city, address.state, address.postalCode, address.country]
            .contains(where: { !$0.isEmpty }) else {
            throw MacBridgeError.invalidArgument(
                name: "add_addresses", reason: "each entry needs a street, city, state, postal_code or country"
            )
        }
        return address
    }

    /// Contacts' constant for a common label word; anything else is a custom label.
    static func label(_ word: String?) -> String? {
        guard let word = word?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty else { return nil }
        switch word.lowercased() {
        case "home": return CNLabelHome
        case "work": return CNLabelWork
        case "school": return CNLabelSchool
        case "other": return CNLabelOther
        case "mobile", "cell": return CNLabelPhoneNumberMobile
        case "iphone": return CNLabelPhoneNumberiPhone
        case "main": return CNLabelPhoneNumberMain
        default: return word
        }
    }

    // MARK: Applying

    /// Change `contact` and say what changed, a line each, in words for the
    /// confirmation prompt. Empty when the card already reads that way. Throws when
    /// asked to remove something the card doesn't have.
    @discardableResult
    func apply(to contact: CNMutableContact) throws -> [String] {
        var lines: [String] = []
        for field in Self.textFields {
            guard let new = text[field.key], contact[keyPath: field.path] != new else { continue }
            lines.append("\(field.title): \(Self.quoted(contact[keyPath: field.path])) → \(Self.quoted(new))")
            contact[keyPath: field.path] = new
        }
        if let birthday {
            let old = contact.birthday.flatMap(ContactMapping.birthdayText) ?? ""
            let new = birthday.flatMap(ContactMapping.birthdayText) ?? ""
            if old != new {
                lines.append("Birthday: \(Self.quoted(old)) → \(Self.quoted(new))")
                contact.birthday = birthday
            }
        }

        try Self.remove(removePhones, from: &contact.phoneNumbers, key: "remove_phones", title: "phone", into: &lines,
                        show: { $0.stringValue }, matches: { Self.samePhone($0.stringValue, $1) })
        for phone in addPhones where !contact.phoneNumbers.contains(where: { Self.samePhone($0.value.stringValue, phone.value) }) {
            contact.phoneNumbers.append(CNLabeledValue(label: Self.label(phone.label), value: CNPhoneNumber(stringValue: phone.value)))
            lines.append("Add phone \(phone.value)\(Self.suffix(phone.label))")
        }

        try Self.remove(removeEmails, from: &contact.emailAddresses, key: "remove_emails", title: "email", into: &lines,
                        show: { $0 as String }, matches: { ($0 as String).caseInsensitiveCompare($1) == .orderedSame })
        for email in addEmails where !contact.emailAddresses.contains(where: {
            ($0.value as String).caseInsensitiveCompare(email.value) == .orderedSame
        }) {
            contact.emailAddresses.append(CNLabeledValue(label: Self.label(email.label), value: email.value as NSString))
            lines.append("Add email \(email.value)\(Self.suffix(email.label))")
        }

        try Self.remove(removeAddresses, from: &contact.postalAddresses, key: "remove_addresses", title: "address",
                        into: &lines, show: Self.oneLine, matches: { Self.fold(Self.oneLine($0)) == Self.fold($1) })
        for address in addAddresses {
            let text = Self.oneLine(address.postal)
            guard !contact.postalAddresses.contains(where: { Self.fold(Self.oneLine($0.value)) == Self.fold(text) })
            else { continue }
            contact.postalAddresses.append(CNLabeledValue(label: Self.label(address.label), value: address.postal))
            lines.append("Add address \(text)\(Self.suffix(address.label))")
        }
        return lines
    }

    private static func remove<T>(
        _ wanted: [String], from values: inout [CNLabeledValue<T>], key: String, title: String,
        into lines: inout [String], show: (T) -> String, matches: (T, String) -> Bool
    ) throws {
        for text in wanted {
            let found = values.filter { matches($0.value, text) }
            guard !found.isEmpty else {
                throw MacBridgeError.invalidArgument(
                    name: key, reason: "this card has no \(title) '\(text)'; look the contact up for what it has"
                )
            }
            for entry in found { lines.append("Remove \(title) \(flat(show(entry.value)))") }
            values.removeAll { matches($0.value, text) }
        }
    }

    private static func quoted(_ text: String) -> String { text.isEmpty ? "(none)" : "“\(flat(text))”" }

    private static func suffix(_ label: String?) -> String {
        label.map { " (\($0))" } ?? ""
    }

    /// The same number however it is punctuated, with or without a country code.
    static func samePhone(_ first: String, _ second: String) -> Bool {
        let a = first.filter(\.isWholeNumber), b = second.filter(\.isWholeNumber)
        if a == b { return !a.isEmpty }
        // A country code on one side only; two different codes are two numbers.
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return short.count >= 10 && long.hasSuffix(short)
    }

    /// An address as search results write it, so removal matches what the caller saw.
    static func oneLine(_ address: CNPostalAddress) -> String {
        CNPostalAddressFormatter.string(from: address, style: .mailingAddress)
            .replacingOccurrences(of: "\n", with: ", ")
    }

    private static func fold(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
