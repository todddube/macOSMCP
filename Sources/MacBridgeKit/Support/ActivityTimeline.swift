//
//  ActivityTimeline.swift
//  MacBridgeKit · MacBridge
//
//  Counts recent calls into equal slices of time, for the panel's activity chart.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Foundation

/// Recent tool calls grouped into equal slices of time, oldest first.
///
/// Pure, so the arithmetic is testable; the panel only draws the result.
public enum ActivityTimeline {

    /// How a call is counted. A failure counts as one whatever it was trying to do.
    public enum Kind: Sendable, CaseIterable {
        case read, write, destructive, failed
    }

    /// One call: when it finished, and what it was.
    public struct Mark: Sendable, Equatable {
        public let at: Date
        public let kind: Kind

        public init(at: Date, kind: Kind) {
            self.at = at
            self.kind = kind
        }
    }

    /// The calls in one slice.
    public struct Slice: Sendable, Equatable {
        public private(set) var counts: [Kind: Int] = [:]
        public var total: Int { counts.values.reduce(0, +) }

        public init() {}

        public func count(_ kind: Kind) -> Int { counts[kind] ?? 0 }

        mutating func add(_ kind: Kind) { counts[kind, default: 0] += 1 }
    }

    /// The `window` seconds up to `now` in `count` slices; calls outside it are left out.
    public static func slices(of marks: [Mark], now: Date, window: TimeInterval, count: Int) -> [Slice] {
        guard count > 0, window > 0 else { return [] }
        var slices = Array(repeating: Slice(), count: count)
        for mark in marks {
            let age = now.timeIntervalSince(mark.at)
            guard age >= 0, age < window else { continue }
            let index = count - 1 - Int(age / window * Double(count))
            slices[min(max(index, 0), count - 1)].add(mark.kind)
        }
        return slices
    }
}
