//
//  ContactNotes.swift
//  MacBridgeKit · MacBridge
//
//  What has to be asked of the Contacts app: notes, and leaving a list.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// Notes, which the Contacts framework withholds from any app without an entitlement
/// Apple grants one by one. The Contacts app can be asked instead, once the user
/// allows MacBridge to control it. Notes are only read; the one change made this way
/// is taking a card out of a list, which the framework often fails to do on macOS.
enum ContactNotes {

    /// Card identifiers come in as arguments, never as part of the script.
    private static let script = """
        on run argv
            set found to ""
            tell application "Contacts"
                repeat with wanted in argv
                    try
                        set theNote to note of person id (contents of wanted)
                        if theNote is not missing value then
                            set found to found & theNote & (character id 30)
                        end if
                    on error message number code
                        if code is not -1728 then error message number code
                        set found to found & (character id 29)
                    end try
                end repeat
            end tell
            return found
        end run
        """

    private static let removeScript = """
        on run argv
            tell application "Contacts"
                remove person id (item 1 of argv) from group id (item 2 of argv)
                save
            end tell
        end run
        """

    /// Take a card out of a list; false when Contacts refused or didn't answer.
    static func remove(cardID: String, fromGroupID groupID: String) async -> Bool {
        await ask(removeScript, [cardID, groupID]) != nil
    }

    /// Long enough for the user to answer the permission prompt the first time.
    private static let timeout: TimeInterval = 45

    /// The notes on these cards, without repeats; nil when Contacts wouldn't say:
    /// permission refused, no answer, or a card it couldn't find and no note elsewhere.
    static func read(cardIDs: [String]) async -> [String]? {
        await ask(script, cardIDs).flatMap(parse)
    }

    /// Run `script`, on a Dispatch thread: it blocks while the user answers the
    /// permission prompt, which must not tie up the pool every actor shares.
    private static func ask(_ script: String, _ arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: run(script, arguments))
            }
        }
    }

    private static func run(_ script: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The script's output: each note followed by a record separator, and a group
    /// separator for each card Contacts didn't find.
    static func parse(_ output: String) -> [String]? {
        var notes: [String] = []
        for part in output.replacingOccurrences(of: "\u{1D}", with: "").split(separator: "\u{1E}") {
            let note = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty, !notes.contains(note) { notes.append(note) }
        }
        return notes.isEmpty && output.contains("\u{1D}") ? nil : notes
    }
}
