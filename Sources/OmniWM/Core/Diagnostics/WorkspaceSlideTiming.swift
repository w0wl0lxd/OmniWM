// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

// Every timestamp uses the CACurrentMediaTime clock. A timestamp that is not finite and positive counts as missing.
struct WorkspaceSlideTiming: Sendable {
    static let category = "workspace-slide"
    private static let channel = LogChannel(category: category)

    let route: Route
    let requestedAt: TimeInterval
    var outcome: Outcome?
    var ending: Ending?
    var serial: Int?
    var displayId: CGDirectDisplayID?
    var chained = false

    var panelOrderedAt: TimeInterval?
    var flushedAt: TimeInterval?
    var beganAt: TimeInterval? {
        didSet { ticks = TickGaps() }
    }

    var commitStartedAt: TimeInterval?
    var commitEndedAt: TimeInterval?
    var motionEndedAt: TimeInterval?
    var placementSubmittedAt: TimeInterval?
    var panelRemovedAt: TimeInterval?

    var sourcePictures: Pictures?
    var destinationPictures: Pictures?

    private var ticks = TickGaps()
    private var captureStarts: [TimeInterval] = []
    private(set) var emitted = false

    init(route: Route, requestedAt: TimeInterval) {
        self.route = route
        self.requestedAt = requestedAt
    }

    mutating func noteMainThreadTick(at timestamp: TimeInterval) {
        guard let began = Self.known(beganAt), let tick = Self.known(timestamp), motionEndedAt == nil else { return }
        ticks.note(tick, after: began)
    }

    mutating func noteCaptureStarted(at timestamp: TimeInterval) {
        guard let start = Self.known(timestamp) else { return }
        captureStarts.append(start)
    }

    mutating func emit(through sink: (String) -> Void = { channel.notice($0) }) {
        guard !emitted else { return }
        emitted = true
        sink(line)
    }
}

extension WorkspaceSlideTiming {
    enum Route: String, Sendable {
        case keyboard, swipe, bar, command
    }

    enum Outcome: Equatable, Sendable {
        case slide
        case placeholder
        case cut(CutReason)
    }

    // Only a literal makes a reason, so no window title or app name can reach the log.
    struct CutReason: Equatable, Sendable, ExpressibleByStringLiteral {
        let label: String

        init(stringLiteral value: StaticString) {
            label = value.description
        }
    }

    enum Ending: String, Sendable {
        case completed, cancelled, chained, disabled, invalidated, keyboard, overview, quit, reset, superseded
        case chainFallback = "chain-fallback"
        case commitFailed = "commit-failed"
        case commitSuperseded = "commit-superseded"
        case displayChange = "display-change"
        case displayLinkUnavailable = "display-link-unavailable"
        case handoffUnconfirmed = "handoff-unconfirmed"
        case invalidRelease = "invalid-release"
        case lockScreen = "lock-screen"
        case newContact = "new-contact"
        case otherGesture = "other-gesture"
        case placementFailed = "placement-failed"
        case placementInvalidated = "placement-invalidated"
        case placementTimeout = "placement-timeout"
        case sourceReplaced = "source-replaced"
        case worldInvalidated = "world-invalidated"
        case other

        init(reason: String) {
            self = Self(rawValue: reason) ?? .other
        }
    }

    struct Pictures: Equatable, Sendable {
        let count: Int
        let missing: Int
        let oldestAge: TimeInterval?

        init(ages: [TimeInterval?]) {
            let present = ages.compactMap(\.self).filter(\.isFinite)
            count = present.count
            missing = ages.count - present.count
            oldestAge = present.max()
        }
    }

    // Holds the newest gap open, so that a tick after the end of the motion can still be cut at that end.
    private struct TickGaps {
        var longestClosed: TimeInterval = 0
        var previous: TimeInterval?
        var latest: TimeInterval?

        mutating func note(_ tick: TimeInterval, after began: TimeInterval) {
            guard tick > latest ?? began else { return }
            if let latest {
                longestClosed = max(longestClosed, latest - (previous ?? began))
                previous = latest
            }
            latest = tick
        }

        func longest(from began: TimeInterval, to end: TimeInterval?) -> TimeInterval? {
            guard let latest else { return nil }
            let end = end ?? latest
            let last = min(latest, end)
            return max(longestClosed, last - (previous ?? began), end - last)
        }
    }
}

extension WorkspaceSlideTiming {
    var pressToPanelMs: Double? {
        Self.milliseconds(from: requestedAt, to: panelOrderedAt)
    }

    var pressToFlushMs: Double? {
        Self.milliseconds(from: requestedAt, to: flushedAt)
    }

    var flushToBeginMs: Double? {
        Self.milliseconds(from: flushedAt, to: beganAt)
    }

    var pressToCommitMs: Double? {
        Self.milliseconds(from: requestedAt, to: commitStartedAt)
    }

    var commitMs: Double? {
        Self.milliseconds(from: commitStartedAt, to: commitEndedAt)
    }

    var pressToPlacementMs: Double? {
        Self.milliseconds(from: requestedAt, to: placementSubmittedAt)
    }

    var motionMs: Double? {
        Self.milliseconds(from: beganAt, to: motionEndedAt)
    }

    var overlayTailMs: Double? {
        Self.milliseconds(from: motionEndedAt, to: panelRemovedAt)
    }

    var pressToRemovalMs: Double? {
        Self.milliseconds(from: requestedAt, to: panelRemovedAt)
    }

    var longestGapMs: Double? {
        guard let began = Self.known(beganAt) else { return nil }
        return ticks.longest(from: began, to: motionClosedAt).map { $0 * 1000 }
    }

    var capturesInMotion: Int? {
        guard let start = [flushedAt, beganAt].compactMap(Self.known).min() else { return nil }
        let end = motionClosedAt ?? .infinity
        return captureStarts.count(where: { $0 >= start && $0 < end })
    }

    private var motionClosedAt: TimeInterval? {
        Self.known(motionEndedAt) ?? Self.known(panelRemovedAt)
    }

    private static func known(_ timestamp: TimeInterval?) -> TimeInterval? {
        timestamp.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    private static func milliseconds(from start: TimeInterval?, to end: TimeInterval?) -> Double? {
        guard let start = known(start), let end = known(end) else { return nil }
        return (end - start) * 1000
    }
}

extension WorkspaceSlideTiming {
    var line: String {
        [labels, intervals, captures].joined(separator: " ")
    }

    private var labels: String {
        let (result, reason) = switch outcome {
        case .slide: ("slide", "none")
        case .placeholder: ("placeholder", "none")
        case let .cut(reason): ("cut", reason.label)
        case nil: ("none", "none")
        }
        return "route=\(route.rawValue) outcome=\(result) reason=\(reason) end=\(ending?.rawValue ?? "none")"
            + " serial=\(Self.number(serial)) display=\(Self.number(displayId)) chained=\(chained ? 1 : 0)"
    }

    private var intervals: String {
        let fields: [(String, Double?)] = [
            ("pressToPanelMs", pressToPanelMs),
            ("pressToFlushMs", pressToFlushMs),
            ("flushToBeginMs", flushToBeginMs),
            ("pressToCommitMs", pressToCommitMs),
            ("commitMs", commitMs),
            ("pressToPlacementMs", pressToPlacementMs),
            ("motionMs", motionMs),
            ("longestGapMs", longestGapMs),
            ("overlayTailMs", overlayTailMs),
            ("pressToRemovalMs", pressToRemovalMs)
        ]
        return fields.map { "\($0.0)=\(Self.decimal($0.1))" }.joined(separator: " ")
    }

    private var captures: String {
        "capturesInMotion=\(Self.number(capturesInMotion))"
            + " \(Self.pictures("source", sourcePictures)) \(Self.pictures("destination", destinationPictures))"
    }

    private static func pictures(_ side: String, _ pictures: Pictures?) -> String {
        "\(side)Pictures=\(number(pictures?.count)) \(side)Missing=\(number(pictures?.missing))"
            + " \(side)OldestMs=\(decimal(pictures?.oldestAge.map { $0 * 1000 }))"
    }

    private static func number(_ value: (some BinaryInteger)?) -> String {
        value.map { String($0) } ?? "none"
    }

    private static func decimal(_ value: Double?) -> String {
        value.map { String(format: "%.2f", $0) } ?? "none"
    }
}
