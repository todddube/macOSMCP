//
//  EventKitDomain.swift
//  MacBridgeKit · MacBridge
//
//  The two domains EventKit serves.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// The domains EventKit serves, a subset of ``MacDomain``.
///
/// A type of its own so EventKit code can't be handed Contacts, which has no
/// `EKEntityType` and a different authorization.
public enum EventKitDomain: String, Sendable, CaseIterable {
    case calendar
    case reminders

    /// The same domain among everything MacBridge serves.
    public var macDomain: MacDomain {
        switch self {
        case .calendar: return .calendar
        case .reminders: return .reminders
        }
    }

    public var displayName: String { macDomain.displayName }
}
