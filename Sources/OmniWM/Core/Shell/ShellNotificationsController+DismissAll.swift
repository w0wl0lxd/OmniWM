// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ShellNotificationsController {
    func dismissAll() -> Bool {
        guard isListening, actionTask == nil else { return false }
        guard current.canDismiss else {
            publishDismissAll(total: current.items.count, state: "failed", outcome: .unavailable)
            return false
        }
        guard let requests = dismissAllRequests() else { return false }
        guard !requests.isEmpty else {
            guard current.items.isEmpty else { return false }
            clearKept()
            publishDismissAll(total: 0, state: "completed", outcome: .dispatched)
            return true
        }
        let generation = self.generation
        actionTask = Task { [weak self, performDismissAll] in
            let outcome: ShellNotificationActionOutcome
            if Task.isCancelled {
                outcome = .cancelled
            } else {
                outcome = await performDismissAll(requests) { [weak self] result in
                    guard let self, isListening, self.generation == generation else { return }
                    let index = Int(current.dismissAll?.fields?["completed"]?.number ?? 0)
                    guard requests.indices.contains(index) else { return }
                    recordDismissAllProgress(result, request: requests[index])
                }
            }
            guard let self, isListening, self.generation == generation else { return }
            actionTask = nil
            finishDismissAll(outcome)
            refresh(.action)
        }
        clearKept()
        publishDismissAll(total: requests.count, active: true, state: "pending")
        return true
    }

    private func dismissAllRequests() -> [ShellNotificationActionRequest]? {
        var targets: [(bundle: String, id: UUID)] = []
        var peers: [String: Set<UUID>] = [:]
        var identifiers = Set<UUID>()
        for value in current.items {
            guard let item = value.fields, let bundle = item["bundle"]?.string,
                  ShellNotificationsCommand.validBundle(bundle),
                  let id = item["id"]?.string.flatMap(UUID.init(uuidString:))
            else {
                publishDismissAll(total: current.items.count, state: "failed", outcome: .unavailable)
                return nil
            }
            guard identifiers.insert(id).inserted else {
                publishDismissAll(total: current.items.count, state: "failed", outcome: .ambiguous)
                return nil
            }
            if !hasDispatched(id) { targets.append((bundle, id)) }
            peers[bundle, default: []].insert(id)
        }
        return targets.map {
            ShellNotificationActionRequest(
                bundle: $0.bundle,
                id: $0.id,
                peers: peers[$0.bundle] ?? [],
                operation: .dismiss
            )
        }
    }

    func cancelDismissAll() -> Bool {
        guard isListening, current.dismissAll?.fields?["active"] == .bool(true), let actionTask else { return false }
        actionTask.cancel()
        updateDismissAll(state: "cancelling")
        return true
    }

    private func recordDismissAllProgress(
        _ outcome: ShellNotificationActionOutcome, request: ShellNotificationActionRequest
    ) {
        guard var fields = current.dismissAll?.fields, fields["active"] == .bool(true) else { return }
        fields["completed"] = .number((fields["completed"]?.number ?? 0) + 1)
        if outcome == .dispatched || outcome == .dispatchedPanelOpen {
            recordDispatched(request.id)
        } else {
            fields["failed"] = .number((fields["failed"]?.number ?? 0) + 1)
        }
        current.dismissAll = .object(fields)
        ShellNotificationTrace.record("batch.progress", fields: "outcome=\(outcome.rawValue)")
        onChange?(current)
    }

    private func finishDismissAll(_ outcome: ShellNotificationActionOutcome) {
        let fields = current.dismissAll?.fields ?? [:]
        let complete = fields["completed"] == fields["total"]
        let failed = fields["failed"]?.number ?? 0
        let state: String
        switch outcome {
        case .cancelled: state = "cancelled"
        case .failedPanelOpen where fields["state"]?.string == "cancelling": state = "cancelled"
        case .dispatched where complete,
             .dispatchedPanelOpen where complete: state = failed == 0 ? "completed" : "partial"
        default: state = "failed"
        }
        updateDismissAll(active: false, state: state, outcome: outcome)
    }

    private func updateDismissAll(active: Bool? = nil, state: String, outcome: ShellNotificationActionOutcome? = nil) {
        guard var fields = current.dismissAll?.fields else { return }
        if let active { fields["active"] = .bool(active) }
        fields["state"] = .text(state)
        if let outcome { fields["outcome"] = .text(outcome.rawValue) }
        current.dismissAll = .object(fields)
        ShellNotificationTrace.record("batch.status", fields: "state=\(state)")
        onChange?(current)
    }

    private func publishDismissAll(
        total: Int, active: Bool = false, state: String, outcome: ShellNotificationActionOutcome? = nil
    ) {
        current.dismissAll = .object([
            "total": .number(Double(total)), "completed": .number(0), "failed": .number(0),
            "active": .bool(active), "state": .text(state), "outcome": outcome.map { .text($0.rawValue) } ?? .null
        ])
        ShellNotificationTrace.record("batch.status", fields: "state=\(state) total=\(total)")
        onChange?(current)
    }
}
