//
//  ContactAnalysisTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Problem cards and duplicate matching, on invented cards.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Testing

@testable import MacBridgeKit

private func card(
    _ id: String, _ first: String = "", _ last: String = "", account: String = "iCloud",
    suffix: String = "", phones: [String] = [], emails: [String] = []
) -> ContactCard {
    ContactCard(id: id, account: account, first: first, last: last, suffix: suffix, phones: phones, emails: emails)
}

@Suite("Contact problems")
struct ContactIssueTests {

    @Test("A tidy card has none")
    func tidy() {
        #expect(ContactAnalysis.issues(of: card("1", "Zoë", "Example", phones: ["555-010-0199"])).isEmpty)
    }

    @Test("Each kind of problem is found", arguments: [
        (card("1", phones: ["5550100199"]), ContactAnalysis.Issue.noName),
        (card("2", "Zoë", "Example"), .noPhoneOrEmail),
        (card("3", "Zoë", phones: ["5550100199"]), .singleWordName),
        (card("4", "ZOE", "EXAMPLE", phones: ["5550100199"]), .capitalisation),
        (card("5", "zoe@example.com", emails: ["zoe@example.com"]), .nameIsEmailOrNumber),
        (card("6", "Zoë Example", "Example", phones: ["5550100199"]), .repeatedLastName),
        (card("7", "Zoë", "Example", phones: ["+1 555 010 0199", "(555) 010-0199"]), .duplicatePhone),
        (card("8", "Zoë", "Example", emails: ["a@example.com", "A@example.com "]), .duplicateEmail),
        (card("9", "Zoë", "Example", emails: ["zoe.example.com"]), .invalidEmail),
    ])
    func found(card: ContactCard, issue: ContactAnalysis.Issue) {
        #expect(ContactAnalysis.issues(of: card).contains(issue))
    }

    @Test("A script without two cases isn't called wrongly capitalised")
    func uncased() {
        #expect(!ContactAnalysis.issues(of: card("1", "山田", "太郎さん")).contains(.capitalisation))
    }
}

@Suite("Duplicate contacts")
struct DuplicateContactTests {

    let phone = "555-010-0199"

    @Test("The same name in two accounts matches across but not within")
    func scopes() {
        let cards = [card("1", "Zoë", "Example"), card("2", "Zoe", "Example", account: "Google", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .across).count == 1)
        #expect(ContactAnalysis.duplicates(in: cards, scope: .within).isEmpty)
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).first?.keep.id == "2", "the fuller card is kept")
    }

    @Test("A shared number joins names that agree", arguments: [
        ("Robert", "T Example", "Robert", "Example"),
        ("Example", "Tammy", "Tammy", "Example"),
        ("Gina", "Example", "Gina", "Doctolero Example"),
        ("Jeff", "", "Jeff", "Example"),
    ])
    func agreeing(first: String, last: String, otherFirst: String, otherLast: String) {
        let cards = [card("1", first, last, phones: [phone]), card("2", otherFirst, otherLast, phones: ["+1" + phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).first?.cards.count == 2)
    }

    @Test("A household's shared number isn't a duplicate, only a shared detail")
    func household() {
        let cards = [card("1", "Ann", "Example", phones: [phone]), card("2", "Bob", "Example", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).isEmpty)
        #expect(ContactAnalysis.sharedDetails(in: cards, scope: .all).first?.reasons == [.sharedPhone])
    }

    @Test("A surname-only card doesn't pull a household together")
    func surnameOnly() {
        let cards = [card("1", "Ann", "Example", phones: [phone]), card("2", "Bob", "Example", phones: [phone]),
                     card("3", "", "Example", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).isEmpty)
    }

    @Test("Colleagues with one first name and an office number stay apart")
    func colleagues() {
        let cards = [card("1", "John", "Smith", phones: [phone]), card("2", "John", "Doe", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).isEmpty)
    }

    @Test("A one-word or company name needs a shared detail")
    func weakNames() {
        var work = card("3"), other = card("4")
        work.company = "Acme Widgets"
        other.company = "Acme Widgets"
        let cards = [card("1", "Mike"), card("2", "Mike"), work, other]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).isEmpty)
        let sharing = [card("1", "Mike", phones: [phone]), card("2", "Mike", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: sharing, scope: .all).count == 1)
    }

    @Test("Different suffixes are different people")
    func fatherAndSon() {
        let cards = [card("1", "Al", "Example", suffix: "Jr.", phones: [phone]),
                     card("2", "Al", "Example", suffix: "Sr.", phones: [phone])]
        #expect(ContactAnalysis.duplicates(in: cards, scope: .all).isEmpty)
    }

    @Test("Matches that chain make one group")
    func chain() {
        let cards = [card("1", "Zoë", "Example", emails: ["z@example.com"]),
                     card("2", "Zoë", "Example"),
                     card("3", "Zoë", "Q Example", account: "Google", emails: ["z@example.com"])]
        let found = ContactAnalysis.duplicates(in: cards, scope: .all)
        #expect(found.count == 1)
        #expect(found.first?.cards.count == 3)
    }
}
