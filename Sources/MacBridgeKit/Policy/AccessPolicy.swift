//
//  AccessPolicy.swift
//  MacBridgeKit · MacBridge
//
//  What connected clients may do: read-only mode and confirmation before deleting.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MCP

/// What connected clients may do, as the user set it in Settings › Safety (read-only, per domain,
/// is also switchable from the menu-bar panel and the icon's right-click menu).
///
/// Decides each call before it runs: allow it, refuse it with a message the model
/// can relay, or hold it for the user to confirm. The app shows the confirmation;
/// this type only says one is needed, so it stays terminal-testable.
///
/// Stored in the app's defaults, which `macbridge mcp --direct` reads too, so a
/// client can't step around Read-only by running without the app.
public struct AccessPolicy: Equatable, Sendable {

    /// The domains whose data may not be changed: their tools that do are refused.
    /// Reads, and revealing an item in Calendar or Reminders, still work.
    public var readOnlyDomains: Set<MacDomain>

    /// True when nothing at all may be changed. Setting it switches every domain.
    public var readOnly: Bool {
        get { readOnlyDomains.count == MacDomain.allCases.count }
        set { readOnlyDomains = newValue ? Set(MacDomain.allCases) : [] }
    }

    /// Ask the user before running a destructive tool (delete or cancel). Changing an
    /// existing contact is asked about even when this is off.
    public var confirmDestructive: Bool

    /// Whether contacts may be deleted or merged, over and above Read & write. Off
    /// unless the user turns it on; no tool does either yet.
    public var allowContactRemoval = false

    /// The defaults: everything allowed, deleting confirmed.
    public init(readOnly: Bool = false, confirmDestructive: Bool = true) {
        self.init(readOnlyDomains: readOnly ? Set(MacDomain.allCases) : [], confirmDestructive: confirmDestructive)
    }

    /// Only `readOnlyDomains` are protected from changes.
    public init(readOnlyDomains: Set<MacDomain>, confirmDestructive: Bool = true) {
        self.readOnlyDomains = readOnlyDomains
        self.confirmDestructive = confirmDestructive
    }

    /// Whether one domain is read-only.
    public subscript(readOnly domain: MacDomain) -> Bool {
        get { readOnlyDomains.contains(domain) }
        set {
            if newValue { readOnlyDomains.insert(domain) } else { readOnlyDomains.remove(domain) }
        }
    }

    /// What to do with one call.
    public enum Decision: Equatable, Sendable {
        case allow
        /// Refuse, with the message the model should see.
        case refuse(String)
        /// Run only if the user approves it.
        case confirm
    }

    /// The decision for a call to `tool`.
    ///
    /// `.confirm` means the call may remove data or change an existing contact; the caller asks
    /// ``ToolRegistry/confirmation(_:arguments:)`` whether it really does.
    /// `arguments` has no default: left out, a repeat change would be allowed
    /// without asking.
    public func decision(for tool: String, arguments: [String: Value]?) -> Decision {
        if let domain = ToolRegistry.domain(of: tool), self[readOnly: domain], ToolRegistry.changesData(tool) {
            return .refuse(Self.readOnlyRefusal(tool, domain: domain))
        }
        if ToolRegistry.contactRemovalToolNames.contains(tool) {
            if self[readOnly: .contacts] { return .refuse(Self.readOnlyRefusal(tool, domain: .contacts)) }
            // Always asked about once allowed, whatever Ask before deleting says.
            return allowContactRemoval ? .confirm : .refuse(Self.removalRefusal(tool))
        }
        if ToolRegistry.alwaysConfirmedToolNames.contains(tool)
            || (confirmDestructive && ToolRegistry.mayRemoveData(tool, arguments: arguments)) {
            return .confirm
        }
        return .allow
    }

    // MARK: Messages
    // Written for the model: what happened, that nothing changed, and what the user
    // can do, so it reports back instead of retrying or trying another tool.

    static func readOnlyRefusal(_ tool: String, domain: MacDomain) -> String {
        """
        MacBridge has \(domain.displayName) set to Read only, so \(tool) was not run and nothing was \
        changed. Tell the user; they can switch \(domain.displayName) to Read & write in the MacBridge \
        menu-bar panel.
        """
    }

    static func removalRefusal(_ tool: String) -> String {
        """
        MacBridge doesn't allow contacts to be deleted or merged, so \(tool) was not run and nothing \
        was changed. Tell the user; don't try another way.
        """
    }

    /// The user pressed Don't Allow.
    public static func declined(_ tool: String) -> String {
        """
        The user declined \(tool) in MacBridge's confirmation, so nothing was changed. \
        Don't call it again unless the user asks you to.
        """
    }

    /// Nobody answered before the confirmation gave up.
    public static func timedOut(_ tool: String) -> String {
        """
        Nobody answered MacBridge's confirmation for \(tool) in time, so it was not run and \
        nothing was changed. Ask the user to watch for the MacBridge prompt, then try again.
        """
    }

    /// The client hung up while the confirmation was waiting. Nobody reads this
    /// reply; it is what the activity list shows for the call.
    public static func clientGone(_ tool: String) -> String {
        "The client disconnected before \(tool) was confirmed, so it was not run and nothing was changed."
    }

    /// The app couldn't apply the policy at all; refuse rather than allow.
    public static let unavailable =
        "MacBridge couldn't check whether this call is allowed, so it was not run and nothing was changed."

    /// `mcp --direct` has no app to show a confirmation in.
    public static func cannotConfirm(_ tool: String) -> String {
        if ToolRegistry.alwaysConfirmedToolNames.contains(tool) {
            return """
            \(tool) needs the user's confirmation, which `macbridge mcp --direct` has no way to \
            show, so nothing was changed. Run MacBridge through the app (`macbridge mcp`).
            """
        }
        return """
        \(tool) needs the user's confirmation, which `macbridge mcp --direct` has no way to \
        show, so nothing was changed. Run MacBridge through the app (`macbridge mcp`), or \
        turn off Ask before deleting in MacBridge's Settings › Safety.
        """
    }

    // MARK: Storage

    /// The single switch of 0.11 and earlier: read for a domain not set since, and
    /// kept written for those builds.
    private static let readOnlyKey = "accessPolicy.readOnly"
    private static func readOnlyKey(_ domain: MacDomain) -> String { readOnlyKey + "." + domain.rawValue }
    private static let confirmDestructiveKey = "accessPolicy.confirmDestructive"
    private static let allowContactRemovalKey = "accessPolicy.allowContactRemoval"

    /// The app's own defaults domain, from either face of the binary.
    ///
    /// Inside the app (or the `macbridge` executable in its bundle, which shares its
    /// bundle identifier) that is `.standard`. A SwiftPM-built CLI has an identifier
    /// of its own, so it reads the release app's domain by name.
    public static var sharedDefaults: UserDefaults {
        let appDomain = "com.thedubes.macbridge"
        if let id = Bundle.main.bundleIdentifier, id == appDomain || id == appDomain + ".debug" {
            return .standard
        }
        return UserDefaults(suiteName: appDomain) ?? .standard
    }

    /// The stored policy, or the defaults where nothing is stored.
    public static func load(from defaults: UserDefaults = sharedDefaults) -> AccessPolicy {
        let all = defaults.bool(forKey: readOnlyKey)
        var policy = AccessPolicy(
            readOnlyDomains: Set(MacDomain.allCases.filter {
                defaults.object(forKey: readOnlyKey($0)) as? Bool ?? all
            }),
            confirmDestructive: defaults.object(forKey: confirmDestructiveKey) as? Bool ?? true
        )
        policy.allowContactRemoval = defaults.bool(forKey: allowContactRemovalKey)
        return policy
    }

    /// Store this policy.
    public func save(to defaults: UserDefaults = sharedDefaults) {
        for domain in MacDomain.allCases {
            defaults.set(self[readOnly: domain], forKey: Self.readOnlyKey(domain))
        }
        // Older builds read only this; any lock keeps them from writing at all.
        defaults.set(!readOnlyDomains.isEmpty, forKey: Self.readOnlyKey)
        defaults.set(confirmDestructive, forKey: Self.confirmDestructiveKey)
        defaults.set(allowContactRemoval, forKey: Self.allowContactRemovalKey)
    }
}
