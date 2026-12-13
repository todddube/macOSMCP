//
//  RoadmapToolsTests.swift
//  MacBridgeKitTests · MacBridge
//
//  Colours, the reminder priority filter, and policy for the calendar-management tools.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import CoreGraphics
import Foundation
import MCP
import Testing

@testable import MacBridgeKit

@Suite("Calendar and list colours")
struct ColorTests {

    @Test("Hex and named colours parse, and format back as #RRGGBB")
    func roundTrip() throws {
        #expect(CalendarMapping.hexColor(try CalendarMapping.parseColor("#1A2B3C")) == "#1A2B3C")
        #expect(CalendarMapping.hexColor(try CalendarMapping.parseColor("1a2b3c")) == "#1A2B3C")
        #expect(CalendarMapping.hexColor(try CalendarMapping.parseColor(" Orange ")) == "#FF9500")
        #expect(CalendarMapping.hexColor(try CalendarMapping.parseColor("grey")) == "#8E8E93")
    }

    @Test("Anything else is refused, naming the colours that work")
    func refused() {
        for bad in ["", "#12345", "chartreuse", "#GGGGGG"] {
            #expect(throws: MacBridgeError.self) { try CalendarMapping.parseColor(bad) }
        }
    }

    @Test("A colour argument that isn't a string is refused, not ignored")
    func nonStringArgument() throws {
        #expect(try CalendarMapping.colorArgument(Arguments([:])) == nil)
        #expect(try CalendarMapping.colorArgument(Arguments(["color": "blue"])) != nil)
        #expect(throws: MacBridgeError.self) { try CalendarMapping.colorArgument(Arguments(["color": 123])) }
    }

    @Test("The schema's colour help lists the same names the parser accepts")
    func helpMatchesParser() throws {
        for name in CalendarMapping.colorNames {
            #expect(Schema.colorHelp.contains(name))
            _ = try CalendarMapping.parseColor(name)
        }
    }

    @Test("No colour is no key")
    func missing() {
        #expect(CalendarMapping.hexColor(nil) == nil)
    }
}

@Suite("Reminder priority filter")
struct PriorityFilterTests {

    @Test("Absent is no filter; one level or several are accepted")
    func accepted() throws {
        #expect(try RemindersService.parsePriorityFilter(Arguments([:])) == nil)
        #expect(try RemindersService.parsePriorityFilter(Arguments(["priority": "High"])) == ["high"])
        #expect(try RemindersService.parsePriorityFilter(
            Arguments(["priority": .array(["high", "med"])])) == ["high", "medium"])
    }

    @Test("An unknown level is refused")
    func refused() {
        #expect(throws: MacBridgeError.self) {
            try RemindersService.parsePriorityFilter(Arguments(["priority": "urgent"]))
        }
    }

    @Test("Filter labels line up with EventKit's 0–9 scale")
    func labels() {
        #expect(ReminderMapping.priorityLabel(1) == "high")
        #expect(ReminderMapping.priorityLabel(5) == "medium")
        #expect(ReminderMapping.priorityLabel(9) == "low")
        #expect(ReminderMapping.priorityLabel(0) == "none")
    }
}

@Suite("Policy for the new calendar tools")
struct CalendarManagementPolicyTests {

    @Test("Deleting a calendar is confirmed; checking conflicts is a plain read")
    func decisions() {
        let policy = AccessPolicy(readOnly: false, confirmDestructive: true)
        #expect(policy.decision(for: "calendar_delete_calendar", arguments: nil) == .confirm)
        #expect(policy.decision(for: "calendar_check_conflicts", arguments: nil) == .allow)
        #expect(policy.decision(for: "calendar_create_calendar", arguments: nil) == .allow)
    }

    @Test("Read-only refuses creating, changing and deleting calendars, but not checking conflicts")
    func readOnly() {
        let policy = AccessPolicy(readOnly: true)
        for tool in ["calendar_create_calendar", "calendar_update_calendar", "calendar_delete_calendar"] {
            guard case .refuse = policy.decision(for: tool, arguments: nil) else {
                Issue.record("\(tool) should be refused in Read-only"); continue
            }
        }
        #expect(policy.decision(for: "calendar_check_conflicts", arguments: nil) == .allow)
    }

    @Test("Misspelt arguments to the new tools are caught")
    func argumentNames() {
        #expect(throws: MacBridgeError.self) {
            try ToolRegistry.checkArgumentNames(tool: "calendar_check_conflicts", arguments: ["start_date": "today"])
        }
        #expect(throws: MacBridgeError.self) {
            try ToolRegistry.checkArgumentNames(tool: "reminders_search_reminders", arguments: ["completed_since": "today"])
        }
    }
}
