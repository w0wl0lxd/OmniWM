// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension WorldStore {
    func installWindowModeObserver(_ observer: ConfigScriptEventObservers?) {
        scriptWindowModeObserver = observer
        model.onModeChange = observer?.noteModeChange(_:was:)
    }

    func installWindowMoveObserver(_ observer: ConfigScriptEventObservers?) {
        scriptWindowMoveObserver = observer
        guard let catalog = observer?.controller?.workspaceManager.workspaceCatalog else {
            pendingWindowMoves = nil
            model.onMembershipChange = nil
            return
        }
        let moves = ConfigScriptWindowMoves()
        pendingWindowMoves = moves
        model.onMembershipChange = { [unowned self] change in
            moves.record(change, depth: commitDepth, primary: currentCommitEvent?.token, catalog: catalog)
        }
    }

    func installActiveLayoutResolver(_ resolver: ((WorkspaceDescriptor.ID) -> ActiveLayoutKind)?) {
        activeLayoutResolver = resolver
    }

    @discardableResult
    func installNiriEngine(_ engine: NiriLayoutEngine?, monitors: [Monitor]) -> Bool {
        let captured = if let current = niriEngine, current !== engine {
            captureNiriPlacements(from: current, monitors: monitors)
        } else {
            false
        }
        engine?.isMutationSanctioned = isEngineMutationSanctioned
        niriEngine = engine
        return captured
    }

    @discardableResult
    func storeNiriPlacement(
        _ placement: PersistedNiriPlacement,
        detached: Bool,
        for token: WindowToken,
        monitors: [Monitor]
    ) -> Bool {
        model.storeNiriPlacement(placement, detached: detached, for: token, monitors: monitors)
    }

    func installDwindleEngine(_ engine: DwindleLayoutEngine?) {
        engine?.isMutationSanctioned = isEngineMutationSanctioned
        dwindleEngine = engine
    }

    func setCachedConstraints(_ constraints: WindowSizeConstraints, for token: WindowToken, now: Date = Date()) {
        model.setCachedConstraints(constraints, for: token, now: now)
    }

    func deferConstraintsRefresh(for token: WindowToken) {
        model.deferConstraintsRefresh(for: token)
    }

    @discardableResult
    func setObservedSizeEvidence(_ evidence: ObservedSizeEvidence, for token: WindowToken) -> Bool {
        model.setObservedSizeEvidence(evidence, for: token)
    }

    func rekeyFullscreenViewportRestore(from oldToken: WindowToken, to newToken: WindowToken) {
        guard oldToken != newToken, fullscreenViewportRestoreCount > 0 else { return }
        var matchingWorkspaceIds: [WorkspaceDescriptor.ID] = []
        for (id, viewport) in viewports where viewport.fullscreenViewportRestore?.token == oldToken {
            matchingWorkspaceIds.append(id)
        }
        for id in matchingWorkspaceIds {
            guard let restore = viewports[id]?.fullscreenViewportRestore else { continue }
            viewports[id]?.fullscreenViewportRestore = NiriFullscreenViewportRestore(
                token: newToken, offset: restore.offset, geometry: restore.geometry
            )
        }
    }

    @inline(__always)
    func clearFullscreenViewportRestore(
        for token: WindowToken,
        keeping authoritativeWorkspaceId: WorkspaceDescriptor.ID? = nil
    ) {
        guard fullscreenViewportRestoreCount > 0 else { return }
        var matchingWorkspaceIds: [WorkspaceDescriptor.ID] = []
        for (id, viewport) in viewports
            where id != authoritativeWorkspaceId && viewport.fullscreenViewportRestore?.token == token
        {
            matchingWorkspaceIds.append(id)
        }
        for id in matchingWorkspaceIds where viewports[id]?.fullscreenViewportRestore != nil {
            viewports[id]?.fullscreenViewportRestore = nil
            fullscreenViewportRestoreCount -= 1
        }
    }
}
