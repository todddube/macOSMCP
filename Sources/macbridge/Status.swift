//
//  Status.swift
//  macbridge · MacBridge
//
//  `macbridge status`: whether the running app is this exact build.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation
import MacBridgeKit

/// `macbridge status [--wait SECONDS]`: this copy's build next to the running
/// app's, and whether they are the same build.
///
/// `make install` runs it after launching the new copy, so an install that left
/// an old app running (or never started the new one) says so instead of looking
/// fine. The app is asked with a ``BridgeProbe``, which doesn't show up as a
/// client. With `--wait`, it keeps asking until the app answers as this build or
/// the time runs out, since a just-opened app takes a moment to listen; the
/// verdict is from the last answer, never an older one.
///
/// - Returns: 0 when the running app is this build, 1 when it is a different
///   build or can't be compared, 2 when no app answered.
func runStatus(waitSeconds: Double) async -> Int32 {
    let mine = BuildInfo.current
    print("This copy:    MacBridge \(MacBridge.version), \(describe(mine))")
    if let bundle = AppLauncher.containingAppBundleForDiagnostics() {
        print("              \(bundle.path)")
    }

    guard let socketURL = try? BridgeProtocol.socketURL() else {
        print("Running app:  unknown (no socket path)")
        return 2
    }

    let deadline = Date().addingTimeInterval(max(waitSeconds, 0))
    var outcome: BridgeProbe.Outcome
    repeat {
        outcome = BridgeProbe.probe(socketURL: socketURL, timeout: 2)
        if case .answered(let welcome) = outcome {
            // Stop on a match, and on answers that only another process could
            // change: a refusal, or an app too old to send a build stamp. Retrying
            // those would only fill the running app's log.
            if verdict(welcome, mine) == .same || welcome.refusal != nil || welcome.appBuild == nil { break }
        }
        guard Date() < deadline else { break }
        try? await Task.sleep(for: .milliseconds(500))
    } while true

    let welcome: BridgeWelcome
    switch outcome {
    case .notRunning:
        print("Running app:  not running")
        return 2
    case .noAnswer(let detail):
        print("Running app:  something is listening but didn't answer (\(detail))")
        return 2
    case .answered(let answer):
        welcome = answer
    }

    print("Running app:  MacBridge \(welcome.appVersion), \(welcome.appBuild.map(describe) ?? "no build stamp (an older app)")")
    if let path = welcome.bundlePath { print("              \(path)") }
    if let refusal = welcome.refusal {
        // A protocol bump makes an old app refuse this copy: the very case to report.
        print("MISMATCH: the running app refused this copy: \(refusal)")
        return 1
    }

    switch verdict(welcome, mine) {
    case .same:
        print("OK: the running app is this build.")
        return 0
    case .different:
        print("MISMATCH: the running app is a different build. Quit MacBridge from its menu-bar icon and open it again.")
        return 1
    case .unknown:
        print("UNKNOWN: neither build is stamped (built outside make), so they can't be told apart.")
        return 1
    }
}

private enum Verdict { case same, different, unknown }

/// Same version and stamp. Two unstamped builds (Xcode's Run button) carry the
/// same fallback number and nothing else, so they can't be called the same.
private func verdict(_ welcome: BridgeWelcome, _ mine: BuildInfo) -> Verdict {
    guard welcome.appVersion == MacBridge.version, let theirs = welcome.appBuild, theirs == mine else {
        return .different
    }
    return mine.isStamped ? .same : .unknown
}

private func describe(_ build: BuildInfo) -> String {
    guard build.isStamped else {
        return (build.number.map { "build \($0), " } ?? "") + "not stamped (built outside make)"
    }
    return build.summary
}
