//
//  MacDomain.swift
//  MacBridgeKit · MacBridge
//
//  The macOS domains MacBridge serves, their tool prefixes and access state.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// The kinds of data on this Mac that MacBridge serves.
///
/// Each maps to one TCC grant against the MacBridge app bundle and one tool prefix.
/// Calendar and Reminders come from EventKit (``EventKitDomain``); Contacts has a
/// framework and an authorization of its own.
public enum MacDomain: String, Sendable, CaseIterable {
    case calendar
    case reminders
    case contacts

    public var displayName: String {
        switch self {
        case .calendar: return "Calendars"
        case .reminders: return "Reminders"
        case .contacts: return "Contacts"
        }
    }

    /// Prefix shared by every tool in this domain (`domain_verb_object` naming).
    public var toolPrefix: String { rawValue + "_" }

    /// False for a domain MacBridge works fully without.
    ///
    /// Contacts came later and is an extra: leaving it ungranted is a choice, not a
    /// fault, so it never turns the menu-bar icon or a client's dot to a warning.
    public var isRequired: Bool { self != .contacts }

    /// The domains whose missing access is a problem to report.
    public static var required: [MacDomain] { allCases.filter(\.isRequired) }

    /// The EventKit side of this domain; nil for Contacts.
    var eventKit: EventKitDomain? { EventKitDomain(rawValue: rawValue) }
}

/// What macOS lets this process do with a domain, whichever framework says so.
public enum AccessStatus: Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    /// Everything MacBridge needs.
    case granted
    /// Calendar only: events can be added but not read, which isn't enough here.
    case writeOnly
    case unknown

    /// A short word for the panel, error messages and `doctor`.
    public var label: String {
        switch self {
        case .notDetermined: return "not yet requested"
        case .restricted: return "restricted by policy"
        case .denied: return "denied"
        case .granted: return "granted"
        case .writeOnly: return "write-only"
        case .unknown: return "unknown"
        }
    }

    /// True when asking can still change the answer; see
    /// ``EventKitAuthorization/canPrompt(_:)``.
    public var canPrompt: Bool { self == .notDetermined || self == .writeOnly }
}

/// One way in to every domain's authorization, for code that handles them all alike:
/// the panel, `doctor` and diagnostics.
public enum DomainAccess {

    /// The current grant for this process. Never prompts.
    public static func status(for domain: MacDomain) -> AccessStatus {
        guard let eventKit = domain.eventKit else { return ContactsAuthorization.status() }
        switch EventKitAuthorization.status(for: eventKit) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .fullAccess: return .granted
        case .writeOnly: return .writeOnly
        @unknown default: return .unknown
        }
    }

    /// Ask for access while asking can still change it, then throw unless it is held.
    ///
    /// - Parameter timeout: nil to wait as long as the user takes to read the prompt.
    public static func request(_ domain: MacDomain, timeout: TimeInterval?) async throws {
        if let eventKit = domain.eventKit {
            try await EventKitAuthorization.request(eventKit, timeout: timeout)
        } else {
            try await ContactsAuthorization.ensureAccess(timeout: timeout)
        }
    }
}
