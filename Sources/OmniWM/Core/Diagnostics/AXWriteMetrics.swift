// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import os

enum AXWriteFailureKind: Sendable {
    case sizeRejected
    case positionRejected
    case staleElement
    case cannotComplete
    case readbackFailed
    case verificationMismatch
    case other
}

struct AXWriteFailureCounts: Equatable, Sendable {
    private(set) var sizeRejected = 0
    private(set) var positionRejected = 0
    private(set) var staleElement = 0
    private(set) var cannotComplete = 0
    private(set) var readbackFailed = 0
    private(set) var verificationMismatch = 0
    private(set) var other = 0

    var total: Int {
        sizeRejected + positionRejected + staleElement + cannotComplete
            + readbackFailed + verificationMismatch + other
    }

    mutating func add(_ kind: AXWriteFailureKind) {
        switch kind {
        case .sizeRejected: sizeRejected += 1
        case .positionRejected: positionRejected += 1
        case .staleElement: staleElement += 1
        case .cannotComplete: cannotComplete += 1
        case .readbackFailed: readbackFailed += 1
        case .verificationMismatch: verificationMismatch += 1
        case .other: other += 1
        }
    }
}

extension AXFrameWriteResult {
    var failureKind: AXWriteFailureKind? {
        guard let failureReason else { return nil }
        if sizeError == .cannotComplete || positionError == .cannotComplete { return .cannotComplete }
        return switch failureReason {
        case .sizeWriteFailed: .sizeRejected
        case .positionWriteFailed: .positionRejected
        case .staleElement: .staleElement
        case .timedOut: .cannotComplete
        case .readbackFailed: .readbackFailed
        case .verificationMismatch: .verificationMismatch
        case .valueCreationFailed,
             .contextUnavailable,
             .cancelled,
             .suppressed: .other
        }
    }
}

struct AXWriteMetricsBucket: Equatable, Sendable {
    let pid: pid_t
    let callbackGeneration: UInt64
    let app: String?
    let bundleId: String?
    let lane: AppAXFrameLane
    let writeCount: Int
    let failures: AXWriteFailureCounts
    let totalNanoseconds: UInt64
    let maxNanoseconds: UInt64

    var failureCount: Int {
        failures.total
    }

    var meanNanoseconds: UInt64 {
        writeCount == 0 ? 0 : totalNanoseconds / UInt64(writeCount)
    }
}

struct AXWriteMetricsSnapshot: Equatable, Sendable {
    let buckets: [AXWriteMetricsBucket]
    let totalCount: Int
    let totalFailures: AXWriteFailureCounts
    let totalNanoseconds: UInt64
    let maxNanoseconds: UInt64

    static let empty = AXWriteMetricsSnapshot(
        buckets: [],
        totalCount: 0,
        totalFailures: AXWriteFailureCounts(),
        totalNanoseconds: 0,
        maxNanoseconds: 0
    )

    var totalFailureCount: Int {
        totalFailures.total
    }

    var meanNanoseconds: UInt64 {
        totalCount == 0 ? 0 : totalNanoseconds / UInt64(totalCount)
    }
}

final class AXWriteMetrics: Sendable {
    struct ContextToken: Hashable, Sendable {
        let pid: pid_t
        let callbackGeneration: UInt64
    }

    static let shared = AXWriteMetrics()

    private struct Stat {
        var count = 0
        var failures = AXWriteFailureCounts()
        var totalNanoseconds: UInt64 = 0
        var maxNanoseconds: UInt64 = 0

        mutating func add(nanoseconds: UInt64, failure: AXWriteFailureKind?) {
            count += 1
            if let failure { failures.add(failure) }
            totalNanoseconds &+= nanoseconds
            maxNanoseconds = max(maxNanoseconds, nanoseconds)
        }
    }

    private struct LiveContext {
        let app: String?
        let bundleId: String?
        var lanes: [AppAXFrameLane: Stat] = [:]
    }

    private struct State {
        var lifetime = Stat()
        var live: [ContextToken: LiveContext] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func register(_ token: ContextToken, app: String?, bundleId: String?) {
        state.withLock { state in
            guard state.live[token] == nil else { return }
            state.live[token] = LiveContext(
                app: app.map { RuntimeTraceLimits.boundedString($0, maxBytes: 256) },
                bundleId: bundleId.map { RuntimeTraceLimits.boundedString($0, maxBytes: 256) }
            )
        }
    }

    func retire(_ token: ContextToken) {
        state.withLock { _ = $0.live.removeValue(forKey: token) }
    }

    func record(_ token: ContextToken, lane: AppAXFrameLane, nanoseconds: UInt64, failure: AXWriteFailureKind?) {
        state.withLock { state in
            state.lifetime.add(nanoseconds: nanoseconds, failure: failure)
            state.live[token]?.lanes[lane, default: Stat()].add(nanoseconds: nanoseconds, failure: failure)
        }
    }

    func measure<Value>(
        _ token: ContextToken,
        lane: AppAXFrameLane,
        _ body: () -> Value,
        failure: (Value) -> AXWriteFailureKind?
    ) -> Value {
        let startedNs = DispatchTime.now().uptimeNanoseconds
        let value = body()
        record(
            token,
            lane: lane,
            nanoseconds: DispatchTime.now().uptimeNanoseconds &- startedNs,
            failure: failure(value)
        )
        return value
    }

    func snapshot() -> AXWriteMetricsSnapshot {
        let (lifetime, live) = state.withLock { ($0.lifetime, $0.live) }
        var buckets = live.flatMap { token, context in
            context.lanes.map { lane, stat in
                AXWriteMetricsBucket(
                    pid: token.pid,
                    callbackGeneration: token.callbackGeneration,
                    app: context.app,
                    bundleId: context.bundleId,
                    lane: lane,
                    writeCount: stat.count,
                    failures: stat.failures,
                    totalNanoseconds: stat.totalNanoseconds,
                    maxNanoseconds: stat.maxNanoseconds
                )
            }
        }
        buckets.sort { lhs, rhs in
            if lhs.totalNanoseconds != rhs.totalNanoseconds {
                return lhs.totalNanoseconds > rhs.totalNanoseconds
            }
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            if lhs.callbackGeneration != rhs.callbackGeneration {
                return lhs.callbackGeneration < rhs.callbackGeneration
            }
            return lhs.lane.traceDescription < rhs.lane.traceDescription
        }
        return AXWriteMetricsSnapshot(
            buckets: buckets,
            totalCount: lifetime.count,
            totalFailures: lifetime.failures,
            totalNanoseconds: lifetime.totalNanoseconds,
            maxNanoseconds: lifetime.maxNanoseconds
        )
    }
}
