//
//  ContactApprovals.swift
//  MacBridgeKit · MacBridge
//
//  What the user was shown for each contact change, so only that gets saved.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// The prompt and the save each work out a change from the card as it is then, and the
/// card can sync in between. The words shown are kept here, and the save goes ahead
/// only if it would still say the same.
struct ContactApprovals {

    /// One call as the client sent it: the prompt and the save see the same arguments.
    struct Call: Hashable {
        let tool: String
        let arguments: [String: Value]
    }

    private var shown: [Call: String] = [:]

    /// Record what is about to be asked; nil when nothing is. Replaces whatever an
    /// earlier identical call left behind, such as one the user declined.
    mutating func record(_ summary: String?, for call: Call) {
        shown[call] = summary
    }

    /// Use up the approval for `call`, throwing unless it was for exactly `summary`.
    mutating func consume(_ summary: String, for call: Call) throws {
        guard shown.removeValue(forKey: call) == summary else {
            throw MacBridgeError.saveFailed(
                underlying: "the contact is not as it was when you were asked, so nothing was saved; try again"
            )
        }
    }
}
