//
//  ContactMapping.swift
//  MacBridgeKit · MacBridge
//
//  Converts contacts into tool results, and matches them against a search.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation
import MCP

/// Converts `CNContact` into tool result values, and holds the matching and birthday
/// arithmetic. Touches no store, so all of it is directly testable.
enum ContactMapping {

    /// What a search row needs, and what the text search reads.
    static var summaryKeys: [CNKeyDescriptor] {
        [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)] + [
            CNContactNicknameKey, CNContactOrganizationNameKey, CNContactDepartmentNameKey,
            CNContactJobTitleKey, CNContactEmailAddressesKey, CNContactPhoneNumbersKey, CNContactTypeKey,
        ].map { $0 as NSString }
    }

    /// Everything a detailed result shows from the framework. Notes are deliberately
    /// absent: a fetch that asks for them without Apple's entitlement fails outright,
    /// so ``ContactNotes`` reads them another way.
    static var detailKeys: [CNKeyDescriptor] {
        summaryKeys + [
            CNContactPostalAddressesKey, CNContactUrlAddressesKey, CNContactBirthdayKey,
            CNContactDatesKey, CNContactRelationsKey, CNContactNamePrefixKey, CNContactMiddleNameKey,
            CNContactNameSuffixKey, CNContactPreviousFamilyNameKey, CNContactPhoneticGivenNameKey,
            CNContactPhoneticMiddleNameKey, CNContactPhoneticFamilyNameKey,
            CNContactPhoneticOrganizationNameKey, CNContactSocialProfilesKey,
            CNContactInstantMessageAddressesKey, CNContactImageDataAvailableKey,
        ].map { $0 as NSString }
    }

    // MARK: Results

    /// The name to show: the person's, else the company's, else an address.
    static func displayName(_ contact: CNContact) -> String {
        if let name = CNContactFormatter.string(from: contact, style: .fullName), !name.isEmpty { return name }
        return [contact.nickname, contact.organizationName, contact.emailAddresses.first.map { $0.value as String } ?? "",
                contact.phoneNumbers.first?.value.stringValue ?? ""]
            .first { !$0.isEmpty } ?? "(no name)"
    }

    /// One contact as search returns it. Empty fields are left out.
    static func contact(_ contact: CNContact) -> Value {
        var out: [String: Value] = [
            "id": .string(contact.identifier),
            "name": .string(displayName(contact)),
        ]
        if contact.contactType == .organization { out["is_company"] = .bool(true) }
        put(contact.nickname, "nickname", in: &out)
        put(contact.organizationName, "organization", in: &out)
        put(contact.jobTitle, "job_title", in: &out)
        let emails = contact.emailAddresses.map { labelled($0.label, $0.value as String) }
        if !emails.isEmpty { out["emails"] = .array(emails) }
        let phones = contact.phoneNumbers.map { labelled($0.label, $0.value.stringValue) }
        if !phones.isEmpty { out["phones"] = .array(phones) }
        return .object(out)
    }

    /// ``contact(_:)`` plus the rest of the card except its note.
    /// Needs a contact fetched with ``detailKeys``.
    static func details(_ contact: CNContact) -> Value {
        guard case .object(var out) = Self.contact(contact) else { return Self.contact(contact) }
        for (value, key) in [
            (contact.namePrefix, "name_prefix"), (contact.givenName, "first_name"),
            (contact.middleName, "middle_name"), (contact.familyName, "last_name"),
            (contact.nameSuffix, "name_suffix"), (contact.previousFamilyName, "previous_last_name"),
            (contact.phoneticGivenName, "phonetic_first_name"), (contact.phoneticMiddleName, "phonetic_middle_name"),
            (contact.phoneticFamilyName, "phonetic_last_name"), (contact.phoneticOrganizationName, "phonetic_company"),
            (contact.departmentName, "department"),
        ] {
            put(value, key, in: &out)
        }
        let profiles = contact.socialProfiles.map { entry in
            let profile = entry.value
            return labelled(entry.label, [profile.service, profile.username.isEmpty ? profile.urlString : profile.username]
                .filter { !$0.isEmpty }.joined(separator: ": "))
        }
        if !profiles.isEmpty { out["social_profiles"] = .array(profiles) }
        let messaging = contact.instantMessageAddresses.map { entry in
            labelled(entry.label, [entry.value.service, entry.value.username].filter { !$0.isEmpty }.joined(separator: ": "))
        }
        if !messaging.isEmpty { out["instant_messages"] = .array(messaging) }
        if contact.imageDataAvailable { out["has_photo"] = .bool(true) }
        if let birthday = contact.birthday.flatMap(birthdayText) { out["birthday"] = .string(birthday) }
        let addresses = contact.postalAddresses.map { address in
            labelled(address.label, CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress)
                .replacingOccurrences(of: "\n", with: ", "))
        }
        if !addresses.isEmpty { out["addresses"] = .array(addresses) }
        let urls = contact.urlAddresses.map { labelled($0.label, $0.value as String) }
        if !urls.isEmpty { out["urls"] = .array(urls) }
        let dates = contact.dates.compactMap { entry in
            birthdayText(entry.value as DateComponents).map { labelled(entry.label, $0) }
        }
        if !dates.isEmpty { out["dates"] = .array(dates) }
        let relations = contact.contactRelations.map { labelled($0.label, $0.value.name) }
        if !relations.isEmpty { out["relations"] = .array(relations) }
        return .object(out)
    }

    private static func put(_ text: String, _ key: String, in out: inout [String: Value]) {
        if !text.isEmpty { out[key] = .string(text) }
    }

    /// A value with its label in words ("work"), not Contacts' raw `_$!<Work>!$_`.
    private static func labelled(_ label: String?, _ value: String) -> Value {
        var out: [String: Value] = ["value": .string(value)]
        if let label, !label.isEmpty {
            out["label"] = .string(CNLabeledValue<NSString>.localizedString(forLabel: label))
        }
        return .object(out)
    }

    /// An account's name for people. The one on this Mac often has none, and some
    /// servers call theirs just "Card".
    static func accountName(_ name: String, type: CNContainerType) -> String {
        if !name.isEmpty, name != "Card" { return name }
        switch type {
        case .local: return "On My Mac"
        case .exchange: return "Exchange"
        case .cardDAV: return "CardDAV account"
        default: return "Other account"
        }
    }

    /// ``accountName(_:type:)`` for each account in order, numbering any that would
    /// otherwise read the same.
    static func accountNames(_ accounts: [(name: String, type: CNContainerType)]) -> [String] {
        var seen: [String: Int] = [:]
        return accounts.map { account in
            let name = accountName(account.name, type: account.type)
            let number = seen[name, default: 0] + 1
            seen[name] = number
            return number == 1 ? name : "\(name) \(number)"
        }
    }

    // MARK: Search

    /// Whether every word of `query` appears in the contact's name, nickname, company,
    /// department, job title or email addresses, ignoring case and accents; or, for a
    /// query that is a phone number, whether one of theirs contains its digits.
    static func matches(_ contact: CNContact, query: String) -> Bool {
        if let digits = phoneDigits(query), contact.phoneNumbers.contains(where: {
            sameNumber($0.value.stringValue.filter(\.isWholeNumber), digits)
        }) { return true }
        // Digits can be a name as well ("7-11"), so a query with no number to match
        // still goes on to the text.
        let fields = [
            displayName(contact), contact.nickname, contact.organizationName,
            contact.departmentName, contact.jobTitle,
        ] + contact.emailAddresses.map { $0.value as String }
        let haystack = fold(fields.joined(separator: "\n"))
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
    }

    /// Whether a saved number and the digits searched for are the same one, or the
    /// search is part of it. Either may carry a country code, and either may have the
    /// leading zero a country code replaces (020 7946 0958 is +44 20 7946 0958).
    private static func sameNumber(_ saved: String, _ wanted: String) -> Bool {
        if saved.contains(wanted) { return true }
        let savedCore = saved.drop { $0 == "0" }, wantedCore = wanted.drop { $0 == "0" }
        // Never let a stub such as an extension match every long number.
        guard savedCore.count >= 7, wantedCore.count >= 7 else { return false }
        return savedCore.hasSuffix(wantedCore) || wantedCore.hasSuffix(savedCore)
    }

    /// The digits of a query that is written as a phone number; nil for anything else.
    static func phoneDigits(_ query: String) -> String? {
        let allowed = CharacterSet(charactersIn: "0123456789+-(). ")
        guard query.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        let digits = query.filter(\.isWholeNumber)
        return digits.count >= 3 ? digits : nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: Birthdays

    /// `YYYY-MM-DD`, or `--MM-DD` (ISO 8601's form) when the year isn't recorded.
    static func birthdayText(_ parts: DateComponents) -> String? {
        guard let month = parts.month, let day = parts.day else { return nil }
        if let year = realYear(parts) { return String(format: "%04d-%02d-%02d", year, month, day) }
        return String(format: "--%02d-%02d", month, day)
    }

    /// The year, unless it is missing or 1604, which Apple stores for "no year".
    private static func realYear(_ parts: DateComponents) -> Int? {
        parts.year.flatMap { $0 > 1604 ? $0 : nil }
    }

    /// Ages worth reporting. Outside them the year is a placeholder, as some accounts
    /// use 1900 or so for "no year", or it isn't a birthday at all.
    private static let plausibleAges = 1...120

    /// The next time a birthday falls on or after `today`'s day, and the age reached
    /// then when the year is known. 29 February is kept on 28 February in other years.
    static func nextBirthday(
        _ parts: DateComponents, from today: Date, calendar: Calendar
    ) -> (date: Date, turning: Int?)? {
        guard let month = parts.month, let day = parts.day else { return nil }
        let start = calendar.startOfDay(for: today)
        let thisYear = calendar.component(.year, from: start)
        for year in thisYear...(thisYear + 1) {
            let leap = calendar.range(of: .day, in: .month,
                                      for: calendar.date(from: DateComponents(year: year, month: 2, day: 1)) ?? start)?.count == 29
            let actualDay = month == 2 && day == 29 && !leap ? 28 : day
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: actualDay)),
                  date >= start else { continue }
            return (date, realYear(parts).map { year - $0 }.flatMap { plausibleAges.contains($0) ? $0 : nil })
        }
        return nil
    }
}
