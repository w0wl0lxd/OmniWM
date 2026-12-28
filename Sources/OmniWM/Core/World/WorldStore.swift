// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class WorldStore {
    private let model: WindowModel
    let windows: WindowModel.ReadView
    let trace: ReconcileTraceRecorder
    private(set) var seq: UInt64 = 0
    private(set) var focus = FocusSessionSnapshot()
    private(set) var viewports: [WorkspaceDescriptor.ID: ViewportState] = [:]
    private var fullscreenViewportRestoreCount = 0
    private(set) var scratchpads = ScratchpadState()
    private(set) var hiddenAppPIDs: Set<pid_t> = []
    private var appVisibilityGenerationByPID: [pid_t: UInt64] = [:]
    private(set) var monitorSessions: [Monitor.ID: MonitorSession] = [:]
    private(set) var spaceTopology = SpaceTopology()
    private(set) var niriEngine: NiriLayoutEngine?
    private(set) var dwindleEngine: DwindleLayoutEngine?
    private(set) var activeLayoutResolver: ((WorkspaceDescriptor.ID) -> ActiveLayoutKind)?
    private(set) var epochMarks = InvalidationMarks()
    private var broadcastMarks = InvalidationMarks()
    private var workspaceMarks: [WorkspaceDescriptor.ID: InvalidationMarks] = [:]
    private(set) var commitDepth = 0
    private var currentCommitEvent: WMEvent?

    var pendingScriptWindowState: ConfigScriptEventObservers?
    var scriptWindowModeObserver: ConfigScriptEventObservers?
    var scriptWindowMinimizeObserver: ConfigScriptEventObservers?
    var scriptWindowMoveObserver: ConfigScriptEventObservers?
    private var pendingWindowMoves: ConfigScriptWindowMoves?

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

    init(validatesScopes: Bool = WorldStore.validatesScopesByDefault, nowProvider: @escaping () -> Date = Date.init) {
        let model = WindowModel()
        self.model = model
        windows = WindowModel.ReadView(model: model)
        trace = ReconcileTraceRecorder(validatesScopes: validatesScopes, nowProvider: nowProvider)
    }

    @discardableResult
    func commit(
        _ event: WMEvent,
        monitors: [Monitor],
        snapshot: () -> ReconcileSnapshot,
        completeSnapshot: (inout ReconcileSnapshot) -> Void = { _ in },
        preMutate: () -> Void = {},
        resolvePlan: (ActionPlan, WindowToken?, ReconcileSnapshot) -> ActionPlan
    ) -> ReconcileTxn {
        inCommitFrame(event) { isOutermost in
            let windowExistedBeforeMutation = if case .windowAdmitted = event {
                event.token.flatMap { model.entry(for: $0) } != nil
            } else {
                false
            }
            preMutate()
            let familyEvents = hostedFamilyEvents(for: event, monitors: monitors)
            applyWindowMutationBeforePlan(event, monitors: monitors)
            let existingEntry = event.token.flatMap { model.entry(for: $0) }
            let normalizedEvent = EventNormalizer.normalize(
                event: event,
                existingEntry: existingEntry,
                monitors: monitors
            )
            let reducerSnapshot = snapshot()
            let entryRevision = model.entryRevision
            let plan = StateReducer.reduce(
                event: normalizedEvent,
                existingEntry: existingEntry,
                currentSnapshot: reducerSnapshot,
                monitors: monitors,
                windowExistedBeforeMutation: windowExistedBeforeMutation
            )
            var resolvedPlan = resolvePlan(plan, normalizedEvent.token, reducerSnapshot)
            applyHostedFamilyEvents(familyEvents, monitors: monitors, snapshot: snapshot, plan: &resolvedPlan)
            applyWindowRemovalAfterPlan(event, monitors: monitors)

            var committedSnapshot = snapshotAfterPlan(
                resolvedPlan, for: event, from: reducerSnapshot,
                windowsUnchanged: familyEvents.isEmpty && model.entryRevision == entryRevision,
                rebuild: snapshot
            )
            completeSnapshot(&committedSnapshot)
            let transaction = trace.recordTransaction(
                event: event,
                normalizedEvent: normalizedEvent,
                resolvedPlan: resolvedPlan,
                committedSnapshot: committedSnapshot,
                validateInvariants: isOutermost
            )
            if let observer = pendingScriptWindowState, !windowExistedBeforeMutation, case .windowAdmitted = event {
                observer.discardFirstAdmissionChanges(event.token)
            }
            if scriptWindowMoveObserver != nil, let moves = pendingWindowMoves {
                publishMoves(transaction, in: moves, depth: commitDepth, wasTracked: windowExistedBeforeMutation)
            }
            return transaction
        }
    }

    func inCommitFrame<Result>(_ event: WMEvent, _ body: (_ isOutermost: Bool) -> Result) -> Result {
        commitDepth += 1
        pushEngineSanction()
        let previousCommitEvent = currentCommitEvent
        currentCommitEvent = event
        defer {
            commitDepth -= 1
            pushEngineSanction()
            currentCommitEvent = previousCommitEvent
            if let observer = pendingScriptWindowState, commitDepth == 0 {
                pendingScriptWindowState = nil
                observer.publishSettledWindowStates()
            }
        }
        seq &+= 1
        return body(commitDepth == 1)
    }

    func noteInvalidation(
        workspaceId: WorkspaceDescriptor.ID?,
        domains: InvalidationDomain,
        preservesInventory: Bool = false
    ) {
        guard !domains.isEmpty else { return }
        seq &+= 1
        epochMarks.record(seq, domains: domains, preservesInventory: preservesInventory)
        if let workspaceId {
            workspaceMarks[workspaceId, default: InvalidationMarks()]
                .record(seq, domains: domains, preservesInventory: preservesInventory)
        } else {
            broadcastMarks.record(seq, domains: domains, preservesInventory: preservesInventory)
        }
    }

    func noteInvalidation(
        workspaceIds: Set<WorkspaceDescriptor.ID>,
        domains: InvalidationDomain,
        preservesInventory: Bool = false
    ) {
        guard !workspaceIds.isEmpty, !domains.isEmpty else { return }
        seq &+= 1
        epochMarks.record(seq, domains: domains, preservesInventory: preservesInventory)
        for workspaceId in workspaceIds {
            workspaceMarks[workspaceId, default: InvalidationMarks()]
                .record(seq, domains: domains, preservesInventory: preservesInventory)
        }
    }

    func invalidationMarks(for workspaceId: WorkspaceDescriptor.ID) -> InvalidationMarks {
        broadcastMarks.merged(with: workspaceMarks[workspaceId] ?? InvalidationMarks())
    }

    func removeInvalidationMarks<S: Sequence>(for workspaceIds: S) where S.Element == WorkspaceDescriptor.ID {
        for workspaceId in workspaceIds {
            workspaceMarks.removeValue(forKey: workspaceId)
        }
    }

    func applyWindowMutationBeforePlan(_ event: WMEvent, monitors: [Monitor]) {
        switch event.reconcileDomain {
        case .window:
            applyWindowEventBeforePlan(event, monitors: monitors)
        case .session:
            applySessionEventBeforePlan(event)
        case .focus,
             .viewport:
            break
        }
    }

    private func applyWindowEventBeforePlan(_ event: WMEvent, monitors: [Monitor]) {
        switch event {
        case .windowAdmitted: applyWindowAdmission(event, monitors: monitors)
        case .windowRekeyed: applyWindowRekey(event)
        case let .nativeFullscreenTransition(token, _, _, _, _):
            niriEngine?.discardInitialPlacement(for: token)
            fallthrough
        case .topLevelInventoryObserved,
             .floatingGeometryUpdated,
             .hostedWindowGeometryObserved,
             .floatingStateChanged,
             .manualLayoutOverrideChanged,
             .niriPlacementsResolved,
             .dwindlePlacementsResolved,
             .hiddenStateChanged,
             .managedReplacementMetadataChanged:
            model.applyFieldMutation(event, monitors: monitors)
        case let .workspaceAssigned(token, from, to, _, _):
            let previousWorkspace = from ?? windows.workspace(for: token)
            updateWorkspace(for: token, workspace: to, monitors: monitors)
            refreshProjectionExclusions(in: previousWorkspace.map { [$0, to] } ?? [to])
        case let .windowModeChanged(token, workspaceId, _, mode, _):
            let previousMode = windows.mode(for: token)
            setMode(mode, for: token, monitors: monitors)
            if mode == .tiling || previousMode == .tiling { refreshProjectionExclusions(in: [workspaceId]) }
        case let .windowAdmissionHintsChanged(token, _, admissionHints, _):
            guard canUpdateAdmissionHints(for: token) else { return }
            model.setAdmissionHints(admissionHints, for: token)
        case .hiddenApplicationsChanged: applyHiddenApplications(event)
        case let .windowMinimizedChanged(token, workspaceId, minimized, _):
            applyObservedSuppression(for: token, in: workspaceId, minimized: minimized, withdrawn: nil)
        case let .windowNativeWithdrawalChanged(token, workspaceId, withdrawn, _):
            applyObservedSuppression(for: token, in: workspaceId, minimized: nil, withdrawn: withdrawn)
        case let .appVisibilityInvalidated(pid, _, _):
            appVisibilityGenerationByPID[pid, default: 0] &+= 1
        case .layoutOperationPerformed,
             .windowRemoved:
            break
        default: preconditionFailure("Expected a window event")
        }
    }

    private func applySessionEventBeforePlan(_ event: WMEvent) {
        switch event {
        case let .scratchpadMembershipChanged(token, index, _):
            scratchpads.assign(token, to: index)

        case let .scratchpadRevealChanged(index, _):
            scratchpads.reveal(index)

        case let .visibleWorkspacesChanged(sessions, _):
            monitorSessions = sessions

        case let .spaceTopologyChanged(topology, _):
            spaceTopology = topology

        case .activeSpaceChanged,
             .systemSleep,
             .systemWake,
             .topologyChanged,
             .userCommand:
            break

        default:
            preconditionFailure("Expected a session event")
        }
    }

    private func applyWindowAdmission(_ event: WMEvent, monitors: [Monitor]) {
        guard case let .windowAdmitted(
            token,
            workspaceId,
            _,
            mode,
            target,
            ruleEffects,
            admissionHints,
            lifetimeAuthority,
            _,
            metadata,
            _,
            _
        ) = event else { preconditionFailure("Unexpected event for applyWindowAdmission") }
        let previousWorkspace = windows.workspace(for: token)
        let wasTiling = windows.mode(for: token) == .tiling
        let resolvedAdmissionHints = canUpdateAdmissionHints(for: token)
            ? admissionHints
            : model.admissionHints(for: token) ?? admissionHints
        model.upsert(
            target: target,
            pid: token.pid,
            windowId: token.windowId,
            workspace: workspaceId,
            mode: mode,
            ruleEffects: ruleEffects,
            admissionHints: resolvedAdmissionHints,
            lifetimeAuthority: lifetimeAuthority,
            managedReplacementMetadata: metadata
        )
        reconcileNiriMembershipAndViewportRestores(
            for: token,
            keeping: mode == .tiling ? workspaceId : nil,
            leaving: previousWorkspace,
            wasTiling: wasTiling,
            monitors: monitors
        )
        refreshProjectionExclusions(in: previousWorkspace.map { [$0, workspaceId] } ?? [workspaceId])
    }

    private func applyWindowRekey(_ event: WMEvent) {
        guard case let .windowRekeyed(from, to, workspaceId, _, _, newAXRef, metadata, _) = event
        else { preconditionFailure("Unexpected event for applyWindowRekey") }
        spaceTopology.rekeyWindow(from: from.windowId, to: to.windowId)
        model.rekeyWindow(
            from: from,
            to: to,
            newAXRef: newAXRef,
            managedReplacementMetadata: metadata
        )
        _ = niriEngine?.rekeyWindow(from: from, to: to, in: workspaceId)
        _ = dwindleEngine?.rekeyWindow(from: from, to: to, in: workspaceId)
        scratchpads.rekey(from: from, to: to)
        rekeyFullscreenViewportRestore(from: from, to: to)
        refreshProjectionExclusions(in: [workspaceId])
    }

    private func applyHiddenApplications(_ event: WMEvent) {
        guard case let .hiddenApplicationsChanged(pids, affectedWorkspaceIds, _) = event
        else { preconditionFailure("Unexpected event for applyHiddenApplications") }
        for pid in hiddenAppPIDs.symmetricDifference(pids) {
            appVisibilityGenerationByPID[pid, default: 0] &+= 1
        }
        hiddenAppPIDs = pids
        refreshProjectionExclusions(in: affectedWorkspaceIds)
    }

    private func applyWindowRemovalAfterPlan(_ event: WMEvent, monitors: [Monitor]) {
        guard case let .windowRemoved(token, workspaceId, source) = event else { return }
        let removedEntry = model.removeWindow(key: token)
        spaceTopology.windowSpace.removeValue(forKey: token.windowId)
        reconcileNiriMembershipAndViewportRestores(
            for: token,
            keeping: nil,
            leaving: removedEntry?.workspaceId,
            wasTiling: removedEntry?.mode == .tiling,
            monitors: monitors
        )
        if source == .externalTransfer, let workspaceId { dwindleEngine?.removeWindow(token: token, from: workspaceId) }
        if let removedEntry,
           removedEntry.mode == .tiling,
           hiddenAppPIDs.contains(removedEntry.pid) || removedEntry.observedState.isNativeSuppressed
        {
            refreshProjectionExclusions(in: [removedEntry.workspaceId])
        }
    }
}

extension WorldStore {
    func configVisibleMonitorID(for workspace: WorkspaceDescriptor.ID) -> Monitor.ID? {
        ConfigScriptCatalogMonitor.visibleID(for: workspace, in: &monitorSessions)
    }

    func readConfigWindow<Result>(_ token: WindowToken, _ read: (borrowing WindowState) -> Result) -> Result? {
        model.withEntry(token, read)
    }

    func configWindow(for token: WindowToken, withoutMetadata: Bool = false) -> ConfigScriptWindowIdentity? {
        model.configWindow(for: token, withoutMetadata: withoutMetadata)
    }

    func appVisibilityGeneration(for pid: pid_t) -> UInt64 {
        appVisibilityGenerationByPID[pid] ?? 0
    }

    func applyMonitorSessions(_ sessions: [Monitor.ID: MonitorSession]) {
        assertInCommit("applyMonitorSessions")
        monitorSessions = sessions
    }

    func setLifecyclePhase(_ phase: WindowLifecyclePhase, for token: WindowToken) {
        assertInCommit("setLifecyclePhase")
        model.setLifecyclePhase(phase, for: token)
    }

    func setObservedState(_ state: ObservedWindowState, for token: WindowToken) {
        assertInCommit("setObservedState")
        model.setObservedState(state, for: token)
    }

    func setModelObservedState(_ state: ObservedWindowState, for token: WindowToken) {
        model.setObservedState(state, for: token)
    }

    func setDesiredState(_ state: DesiredWindowState, for token: WindowToken) {
        assertInCommit("setDesiredState")
        model.setDesiredState(state, for: token)
    }

    func setRestoreIntent(_ intent: RestoreIntent?, for token: WindowToken) {
        assertInCommit("setRestoreIntent")
        model.setRestoreIntent(intent, for: token)
    }

    func assignNiriBatchWorkspace(_ workspace: WorkspaceDescriptor.ID, to token: WindowToken) {
        assertInCommit("assignNiriBatchWorkspace")
        if let previousWorkspace = model.workspace(for: token),
           previousWorkspace != workspace
        {
            discardFullSpanViewportRestore(in: previousWorkspace)
            clearFullscreenViewportRestore(for: token, keeping: workspace)
        }
        model.updateWorkspace(for: token, workspace: workspace)
    }

    func updateWorkspace(for token: WindowToken, workspace: WorkspaceDescriptor.ID, monitors: [Monitor]) {
        assertInCommit("updateWorkspace")
        let previousWorkspace = model.workspace(for: token)
        let wasTiling = model.mode(for: token) == .tiling
        model.updateWorkspace(for: token, workspace: workspace)
        reconcileNiriMembershipAndViewportRestores(
            for: token,
            keeping: model.mode(for: token) == .tiling ? workspace : nil,
            leaving: previousWorkspace,
            wasTiling: wasTiling,
            monitors: monitors
        )
    }

    func setMode(_ mode: TrackedWindowMode, for token: WindowToken, monitors: [Monitor]) {
        assertInCommit("setMode")
        let previousWorkspace = model.workspace(for: token)
        let wasTiling = model.mode(for: token) == .tiling
        model.setMode(mode, for: token)
        reconcileNiriMembershipAndViewportRestores(
            for: token,
            keeping: mode == .tiling ? model.workspace(for: token) : nil,
            leaving: previousWorkspace,
            wasTiling: wasTiling,
            monitors: monitors
        )
    }

    func setFloatingState(_ state: FloatingState?, for token: WindowToken) {
        assertInCommit("setFloatingState")
        model.setFloatingState(state, for: token)
    }

    private func rekeyFullscreenViewportRestore(from oldToken: WindowToken, to newToken: WindowToken) {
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

    private func clearFullscreenViewportRestore(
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
        for id in matchingWorkspaceIds {
            if viewports[id]?.fullscreenViewportRestore != nil {
                viewports[id]?.fullscreenViewportRestore = nil
                fullscreenViewportRestoreCount -= 1
            }
        }
    }

    private func reconcileNiriMembershipAndViewportRestores(
        for token: WindowToken,
        keeping authoritativeWorkspaceId: WorkspaceDescriptor.ID?,
        leaving previousWorkspaceId: WorkspaceDescriptor.ID? = nil,
        wasTiling: Bool = false,
        monitors: [Monitor]
    ) {
        if wasTiling, let previousWorkspaceId, previousWorkspaceId != authoritativeWorkspaceId {
            discardFullSpanViewportRestore(in: previousWorkspaceId)
        }
        clearFullscreenViewportRestore(for: token, keeping: authoritativeWorkspaceId)
        reconcileNiriMembership(
            for: token,
            keeping: authoritativeWorkspaceId,
            monitors: monitors
        )
    }

    func applyFocusSession(_ focusSession: FocusSessionSnapshot) {
        assertInCommit("applyFocusSession")
        InteractionMonitorWriteRecorder.shared.recordFocusTransition(
            previousInteraction: focus.interactionMonitorId,
            previousPrevious: focus.previousInteractionMonitorId,
            to: focusSession,
            event: currentCommitEvent
        )
        discardFullSpanViewportRestore(whenChangingFocusTo: focusSession)
        if let previous = focus.selectedManagedToken,
           previous != focusSession.selectedManagedToken
        {
            clearFullscreenViewportRestore(for: previous)
        }
        focus = focusSession
    }

    @discardableResult
    func updateFocus<T>(_ mutate: (inout FocusSessionSnapshot) -> T) -> T {
        assertInCommit("updateFocus")
        let previousInteraction = focus.interactionMonitorId
        let previousPrevious = focus.previousInteractionMonitorId
        let result = mutate(&focus)
        InteractionMonitorWriteRecorder.shared.recordFocusTransition(
            previousInteraction: previousInteraction,
            previousPrevious: previousPrevious,
            to: focus,
            event: currentCommitEvent
        )
        return result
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

    func applyViewportPlan(_ viewportPlan: ViewportPlan) {
        assertInCommit("applyViewportPlan")
        switch viewportPlan {
        case let .set(workspaceId, state):
            let previous = viewports.updateValue(state, forKey: workspaceId)
            let hadRestore = previous?.fullscreenViewportRestore != nil
            let hasRestore = state.fullscreenViewportRestore != nil
            if hadRestore != hasRestore {
                fullscreenViewportRestoreCount += hasRestore ? 1 : -1
            }
            if previous?.selectedNodeId != state.selectedNodeId { discardFullSpanViewportRestore(in: workspaceId) }
        case let .remove(workspaceIds):
            for workspaceId in workspaceIds {
                if viewports.removeValue(forKey: workspaceId)?.fullscreenViewportRestore != nil {
                    fullscreenViewportRestoreCount -= 1
                }
            }
        }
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
}
