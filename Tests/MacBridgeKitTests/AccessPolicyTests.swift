//
//  AccessPolicyTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Read-only mode and confirmation before deleting.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import Testing

@testable import MacBridgeKit

/// The policy decides before any EventKit access, so none of this touches data.
@Suite("Access policy")
struct AccessPolicyTests {

    @Test("By default everything runs, and deleting is confirmed")
    func defaults() {
        let policy = AccessPolicy()
        #expect(policy.decision(for: "calendar_create_event", arguments: nil) == .allow)
        #expect(policy.decision(for: "reminders_search_reminders", arguments: nil) == .allow)
        for tool in ToolRegistry.destructiveToolNames {
            #expect(policy.decision(for: tool, arguments: nil) == .confirm, "\(tool) should be confirmed")
        }
    }

    @Test("Read-only refuses every tool that changes data, and only those")
    func readOnly() {
        let policy = AccessPolicy(readOnly: true)
        for tool in ToolRegistry.definitions() {
            let decision = policy.decision(for: tool.name, arguments: nil)
            if tool.annotations.readOnlyHint == true || tool.name.contains("_open_") {
                #expect(decision == .allow, "\(tool.name) only reads and should still run")
            } else {
                guard case .refuse(let message) = decision else {
                    Issue.record("\(tool.name) changes data and should be refused")
                    continue
                }
                #expect(message.contains(tool.name))
                #expect(message.contains("nothing was changed"))
            }
        }
    }

    @Test("Deleting or merging contacts is refused unless switched on, and then always asked about",
          arguments: ["contacts_delete", "contacts_merge"])
    func contactRemoval(tool: String) {
        var policy = AccessPolicy(confirmDestructive: false)
        guard case .refuse(let message) = policy.decision(for: tool, arguments: nil) else {
            Issue.record("\(tool) should be refused by default")
            return
        }
        #expect(message.contains("nothing"))
        policy.allowContactRemoval = true
        #expect(policy.decision(for: tool, arguments: nil) == .confirm)
        policy[readOnly: .contacts] = true
        #expect(policy.decision(for: tool, arguments: nil) != .confirm)
        #expect(policy.decision(for: tool, arguments: nil) != .allow)
    }

    @Test("Changing an event's repeat is held for confirmation; other edits aren't")
    func repeatChange() {
        let policy = AccessPolicy()
        #expect(policy.decision(for: "calendar_update_event", arguments: ["title": .string("x")]) == .allow)
        #expect(policy.decision(for: "calendar_update_event", arguments: ["recurrence": .string("none")]) == .confirm)
        #expect(policy.decision(for: "calendar_update_event", arguments: ["recurrence_count": .int(3)]) == .confirm)
        // A reminder's repeat removes nothing.
        #expect(policy.decision(for: "reminders_update_reminder", arguments: ["recurrence": .string("none")]) == .allow)
        #expect(AccessPolicy(confirmDestructive: false)
            .decision(for: "calendar_update_event", arguments: ["recurrence": .string("none")]) == .allow)
    }

    @Test("Turning off confirmation lets deletes through")
    func noConfirmation() {
        let policy = AccessPolicy(confirmDestructive: false)
        #expect(policy.decision(for: "reminders_delete_list", arguments: nil) == .allow)
    }

    @Test("The policy round-trips through defaults, and a missing key keeps confirmation on")
    func storage() throws {
        let suite = "AccessPolicyTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AccessPolicy.load(from: defaults) == AccessPolicy())

        let changed = AccessPolicy(readOnly: true, confirmDestructive: false)
        changed.save(to: defaults)
        #expect(AccessPolicy.load(from: defaults) == changed)

        let mixed = AccessPolicy(readOnlyDomains: [.contacts])
        mixed.save(to: defaults)
        #expect(AccessPolicy.load(from: defaults) == mixed)
    }

    @Test("The single switch of earlier versions still protects everything")
    func oldSwitch() throws {
        let suite = "macbridge.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "accessPolicy.readOnly")
        #expect(AccessPolicy.load(from: defaults).readOnly)
    }

    @Test("Each domain is switched on its own")
    func perDomain() {
        for locked in MacDomain.allCases {
            let policy = AccessPolicy(readOnlyDomains: [locked])
            #expect(!policy.readOnly)
            for tool in ToolRegistry.toolNames where ToolRegistry.changesData(tool) {
                let refused: Bool
                if case .refuse = policy.decision(for: tool, arguments: [:]) { refused = true } else { refused = false }
                #expect(refused == (ToolRegistry.domain(of: tool) == locked), "\(tool) with \(locked) read-only")
            }
        }
    }

    @Test("The contact removal switch is stored, and off when nothing is")
    func removalStored() throws {
        let name = "macbridge.tests.removal"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.removePersistentDomain(forName: name)
        #expect(!AccessPolicy.load(from: defaults).allowContactRemoval)
        var policy = AccessPolicy()
        policy.allowContactRemoval = true
        policy.save(to: defaults)
        #expect(AccessPolicy.load(from: defaults).allowContactRemoval)
    }

    @Test("Search refuses a group together with an account, before asking for access")
    func groupWithAccount() async {
        await #expect(throws: MacBridgeError.self) {
            _ = try await ContactsService().searchContacts(
                Arguments(["group": .string("Any"), "account": .string("Any")]))
        }
    }
}
