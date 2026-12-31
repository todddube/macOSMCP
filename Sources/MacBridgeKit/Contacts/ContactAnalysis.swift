//
//  ContactAnalysis.swift
//  MacBridgeKit · MacBridge
//
//  Finds problem cards and likely duplicates in a snapshot of the address book.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// One account's card, as much of it as the finders look at. Its note is not here:
/// notes are only to be had one at a time through the Contacts app.
struct ContactCard: Sendable, Equatable {
    var id: String
    var account: String
    var first = ""
    var last = ""
    var suffix = ""
    var nickname = ""
    var company = ""
    var isCompany = false
    var phones: [String] = []
    var emails: [String] = []
    /// How many other things the card holds: addresses, web pages, birthday and so on.
    var otherDetails = 0

    /// The person's name, else the company's.
    var name: String {
        let person = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        return person.isEmpty ? company : person
    }

    /// How much would be lost with this card, to suggest the one to keep.
    var richness: Int {
        phones.count + emails.count + otherDetails
            + [first, last, suffix, nickname, company].filter { !$0.isEmpty }.count
    }
}

/// The rules behind `contacts_find_issues` and `contacts_find_duplicates`. Pure, so
/// all of it is tested on invented cards.
enum ContactAnalysis {

    // MARK: - Issues

    /// A kind of problem one card can have; the raw value is what `issue` takes.
    enum Issue: String, CaseIterable, Sendable {
        case noName = "no_name"
        case noPhoneOrEmail = "no_phone_or_email"
        case singleWordName = "single_word_name"
        case capitalisation
        case nameIsEmailOrNumber = "name_is_email_or_number"
        case repeatedLastName = "repeated_last_name"
        case duplicatePhone = "duplicate_phone_on_card"
        case duplicateEmail = "duplicate_email_on_card"
        case invalidEmail = "invalid_email"
    }

    /// Every problem `card` has, judged on that card alone.
    static func issues(of card: ContactCard) -> Set<Issue> {
        var found: Set<Issue> = []
        let person = [card.first, card.last].filter { !$0.isEmpty }.joined(separator: " ")
        let words = fold(card.name).split(separator: " ")

        if card.name.isEmpty, card.nickname.isEmpty { found.insert(.noName) }
        if card.phones.isEmpty, card.emails.isEmpty { found.insert(.noPhoneOrEmail) }
        if !card.isCompany, card.company.isEmpty, words.count == 1 { found.insert(.singleWordName) }
        // Only scripts with two cases can be wrongly capitalised.
        if person.filter(\.isLetter).count > 3, person.uppercased() != person.lowercased(),
           person == person.uppercased() || person == person.lowercased() {
            found.insert(.capitalisation)
        }
        if person.contains("@") || person.wholeMatch(of: #/[\d\s()+.\-]{7,}/#) != nil {
            found.insert(.nameIsEmailOrNumber)
        }
        if !card.isCompany, words.count > 2, words[words.count - 1] == words[words.count - 2] {
            found.insert(.repeatedLastName)
        }
        let numbers = card.phones.compactMap(phoneKey)
        if Set(numbers).count < numbers.count { found.insert(.duplicatePhone) }
        let addresses = card.emails.map(emailKey)
        if Set(addresses).count < addresses.count { found.insert(.duplicateEmail) }
        if addresses.contains(where: { $0.wholeMatch(of: #/[^@\s]+@[^@\s]+\.[^@\s.]{2,}/#) == nil }) {
            found.insert(.invalidEmail)
        }
        return found
    }

    // MARK: - Duplicates

    /// Which pairs are compared: cards in the same account, in different ones, or both.
    enum Scope: String, CaseIterable, Sendable {
        case all, within, across
    }

    /// What two or more cards have in common.
    enum Reason: String, Sendable {
        case sameName = "same_name"
        case sharedPhone = "shared_phone"
        case sharedEmail = "shared_email"
    }

    /// Cards joined by matching pairs, fullest first, with everything the pairs shared.
    struct Cluster: Sendable, Equatable {
        var cards: [ContactCard]
        var reasons: [Reason]
        /// The fullest card: the one to keep if these are merged.
        var keep: ContactCard { cards[0] }
    }

    /// Cards that look like the same person, each group fullest card first.
    static func duplicates(in cards: [ContactCard], scope: Scope) -> [Cluster] {
        clusters(cards, scope: scope) { samePerson($0, $1) }
    }

    /// Cards with different names that share a number or address: often family or
    /// colleagues, so they are reported and never proposed for merging.
    static func sharedDetails(in cards: [ContactCard], scope: Scope) -> [Cluster] {
        clusters(cards, scope: scope) { !samePerson($0, $1) && !sharedReasons($0, $1).isEmpty }
    }

    /// Equal full names, or a shared number or address together with names that agree.
    static func samePerson(_ a: ContactCard, _ b: ContactCard) -> Bool {
        // A father and son share a name and a home phone.
        let suffixes = (fold(a.suffix), fold(b.suffix))
        if !suffixes.0.isEmpty, !suffixes.1.isEmpty, suffixes.0 != suffixes.1 { return false }
        let left = fold(a.name), right = fold(b.name)
        guard !left.isEmpty, !right.isEmpty else { return false }
        let shared = !sharedReasons(a, b).isEmpty
        let leftWords = left.split(separator: " "), rightWords = right.split(separator: " ")
        if left == right {
            // One word, or a company standing in for a missing name, is too little on its own.
            let weak = leftWords.count < 2 || (a.first + a.last).isEmpty || (b.first + b.last).isEmpty
            return shared || !weak
        }
        guard shared else { return false }
        let (short, long) = leftWords.count <= rightWords.count ? (leftWords, rightWords) : (rightWords, leftWords)
        // "Jeff" is Jeff Example; a lone surname would pair up a whole household.
        if short.count == 1 { return short.first == long.first }
        return Set(short).isSubset(of: Set(long))
    }

    private static func sharedReasons(_ a: ContactCard, _ b: ContactCard) -> [Reason] {
        var reasons: [Reason] = []
        if !Set(a.phones.compactMap(phoneKey)).isDisjoint(with: b.phones.compactMap(phoneKey)) {
            reasons.append(.sharedPhone)
        }
        if !Set(a.emails.map(emailKey)).isDisjoint(with: b.emails.map(emailKey)) { reasons.append(.sharedEmail) }
        return reasons
    }

    /// Groups of cards joined by `related`, comparing only cards that have a name,
    /// number or address in common.
    private static func clusters(
        _ cards: [ContactCard], scope: Scope, related: (ContactCard, ContactCard) -> Bool
    ) -> [Cluster] {
        var buckets: [String: [Int]] = [:]
        for (index, card) in cards.enumerated() {
            var keys = Set(card.phones.compactMap(phoneKey).map { "p:" + $0 })
            keys.formUnion(card.emails.map { "e:" + emailKey($0) })
            if !fold(card.name).isEmpty { keys.insert("n:" + fold(card.name)) }
            for key in keys { buckets[key, default: []].append(index) }
        }

        var parent = Array(cards.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        var reasons: [Int: Set<Reason>] = [:]
        var joined: [(Int, Int, [Reason])] = []
        for members in buckets.values where members.count > 1 {
            for (position, a) in members.enumerated() {
                for b in members[(position + 1)...] {
                    let sameAccount = cards[a].account == cards[b].account
                    if scope == .within && !sameAccount || scope == .across && sameAccount { continue }
                    guard related(cards[a], cards[b]) else { continue }
                    var why = sharedReasons(cards[a], cards[b])
                    if fold(cards[a].name) == fold(cards[b].name), !fold(cards[a].name).isEmpty { why.append(.sameName) }
                    joined.append((a, b, why))
                    parent[root(a)] = root(b)
                }
            }
        }
        for (a, _, why) in joined { reasons[root(a), default: []].formUnion(why) }

        var groups: [Int: [ContactCard]] = [:]
        for index in cards.indices where reasons[root(index)] != nil {
            groups[root(index), default: []].append(cards[index])
        }
        return groups.map { key, members in
            Cluster(
                cards: members.sorted { ($1.richness, $0.account, $0.id) < ($0.richness, $1.account, $1.id) },
                reasons: (reasons[key] ?? []).sorted { $0.rawValue < $1.rawValue }
            )
        }
        .sorted { (fold($0.keep.name), $0.keep.id) < (fold($1.keep.name), $1.keep.id) }
    }

    // MARK: - Keys

    /// A name without case, accents or punctuation.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    /// A number's last ten digits, which drops a country code; nil when too short to
    /// tell people apart, such as an extension.
    static func phoneKey(_ number: String) -> String? {
        let digits = number.filter(\.isWholeNumber)
        return digits.count >= 7 ? String(digits.suffix(10)) : nil
    }

    /// An address trimmed and lowercased, so the same mailbox compares equal.
    static func emailKey(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
