//
//  BuildInfo.swift
//  MacBridgeKit · MacBridge
//
//  The build number, build time and git commit stamped into the bundle by `make app`.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// Which build this is, as stamped into Info.plist at build time.
///
/// `make app` passes three build settings to xcodebuild: `CURRENT_PROJECT_VERSION`
/// (the git commit count, so it rises with every commit), `MB_BUILD_DATE` (UTC,
/// ISO-8601) and `MB_GIT_COMMIT` (short hash, `-dirty` when built from uncommitted
/// changes). Info.plist carries them as `CFBundleVersion`, `MBBuildDate` and
/// `MBGitCommit`. A build that didn't go through `make` (Xcode's Run button, a bare
/// `swift build`) leaves the last two empty, which reads as nil here.
///
/// The app sends its own in the bridge handshake, so `macbridge status` can tell
/// whether the copy running is the one just installed.
public struct BuildInfo: Codable, Equatable, Sendable {
    /// `CFBundleVersion`: the commit count for a `make` build.
    public var number: String?
    /// When it was built, ISO-8601 in UTC.
    public var date: String?
    /// The short commit hash, with `-dirty` for uncommitted changes.
    public var commit: String?

    /// Blank or whitespace-only values become nil: Info.plist substitutes an unset
    /// build setting as an empty string.
    public init(number: String?, date: String?, commit: String?) {
        self.number = Self.nonEmpty(number)
        self.date = Self.nonEmpty(date)
        self.commit = Self.nonEmpty(commit)
    }

    /// Read from an Info.plist dictionary.
    public init(infoDictionary info: [String: Any]) {
        self.init(
            number: info["CFBundleVersion"] as? String,
            date: info["MBBuildDate"] as? String,
            commit: info["MBGitCommit"] as? String
        )
    }

    /// This process's build. Kept for the process's life: the bundle on disk may be
    /// replaced by an install while this copy keeps running, and the answer must
    /// describe the code that is actually executing. The lazy `static let` alone
    /// doesn't guarantee that (it reads on first use); `Bundle.main` caching its
    /// Info.plist from creation, at launch for the app, is what pins it.
    public static let current = BuildInfo(infoDictionary: Bundle.main.infoDictionary ?? [:])

    /// The build time as a `Date`; nil when unstamped or unparsable.
    public var builtAt: Date? {
        date.flatMap { try? Date($0, strategy: .iso8601) }
    }

    /// Whether this build was stamped by `make` at all.
    public var isStamped: Bool { date != nil }

    /// "Build 22" — or nil when there's no number, or it only repeats the version
    /// (a bare SwiftPM binary sets `CFBundleVersion` to the marketing version).
    public var numberText: String? {
        guard let number, number != MacBridge.version else { return nil }
        return "Build \(number)"
    }

    /// The one line people see, everywhere the app shows its build:
    /// "Build 22 · Dec 13, 2026 at 2:05 PM · 39f8520", the date in the viewer's
    /// time zone. The date is when this copy was built (and, through `make
    /// install`, put in Applications); there is deliberately no second date.
    /// A build outside `make` falls back to the version's release date.
    public var displayLine: String {
        var parts: [String] = [numberText ?? "Version \(MacBridge.version)"]
        if let builtAt {
            parts.append(builtAt.formatted(date: .abbreviated, time: .shortened))
            if let commit { parts.append(commit) }
        } else {
            parts.append("\(MacBridge.releaseDateText) (not stamped)")
        }
        return parts.joined(separator: " · ")
    }

    /// One line for logs, diagnostics and the CLI: "build 22, 2026-12-13T19:05:00Z, 39f8520".
    public var summary: String {
        [number.map { "build \($0)" }, date, commit].compactMap { $0 }.joined(separator: ", ")
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }
}
