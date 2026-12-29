// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMAutomation
import OmniWMExternalClaims
import OmniWMIPC

@MainActor
final class IPCQueryRouter {
    let controller: WMController
    private let appVersion: String?
    let sessionToken: String
    var windowBoundsProvider: ([UInt32]) -> [UInt32: CGRect] = { SkyLight.shared.getWindowBounds($0) }
    var windowOrderedInProvider: (UInt32) -> Bool? = { SkyLight.shared.isWindowOrderedIn($0) }
    var visibleWindowsProvider: () -> [WindowServerInfo] = { SkyLight.shared.queryAllVisibleWindows() }
    var applicationWindowsReader: IPCUnmanagedWindowProjection.ApplicationWindowsReader = {
        try AXWindowEnumerationInspector.enumerateApplication(
            pid: $0, timeout: $1, context: $2, includedWindowIds: $3
        )
    }

    var uptimeProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    init(
        controller: WMController,
        appVersion: String? = Bundle.main.appVersion,
        sessionToken: String
    ) {
        self.controller = controller
        self.appVersion = appVersion
        self.sessionToken = sessionToken
    }

    func pingResult() -> IPCPingResult {
        IPCPingResult()
    }

    nonisolated static func versionResult(
        appVersion: String?,
        executableSHA256: String?
    ) -> IPCVersionResult {
        IPCVersionResult(
            protocolVersion: OmniWMIPCProtocol.version,
            appVersion: appVersion,
            gitHash: OmniWMBuildInfo.gitHash,
            buildConfiguration: OmniWMBuildInfo.configuration,
            executableSHA256: executableSHA256
        )
    }

    func shellWidgetsResult() -> IPCShellWidgetsQueryResult {
        let report = controller.workspaceBarManager.shellHost?.widgetReport ?? .empty
        return IPCShellWidgetsQueryResult(
            profile: report.profile,
            widgets: report.widgets.map {
                IPCShellWidget(
                    name: $0.name, source: $0.source, state: $0.state.rawValue,
                    error: $0.error, problems: $0.problems, placements: $0.placements
                )
            },
            problems: report.problems
        )
    }

    func workspaceBarResult() -> IPCWorkspaceBarQueryResult {
        let monitors = controller.workspaceManager.monitors.map { monitor in
            let resolved = controller.settings.workspaceBar.resolved(for: monitor)
            let isVisible = controller.isWorkspaceBarVisible(on: monitor, resolved: resolved)
            let geometry = WorkspaceBarGeometry.resolve(
                monitor: monitor,
                resolved: resolved,
                isVisible: isVisible
            )
            let projection = controller.workspaceBarProjection(
                for: monitor,
                projection: resolved.projectionOptions()
            )

            return IPCWorkspaceBarMonitor(
                id: IPCDisplayRef.identifier(monitor.id),
                name: monitor.name,
                enabled: resolved.enabled,
                isVisible: isVisible,
                showLabels: resolved.showLabels,
                backgroundOpacity: resolved.backgroundOpacity,
                barHeight: Double(geometry.barHeight),
                scratchpads: projection.scratchpads.map(workspaceBarScratchpad(from:)),
                workspaces: projection.items.map(workspaceBarWorkspace(from:))
            )
        }

        return IPCWorkspaceBarQueryResult(
            interactionMonitorId: controller.workspaceManager.interactionMonitorId.map(IPCDisplayRef.identifier),
            monitors: monitors
        )
    }

    func activeWorkspaceResult() -> IPCActiveWorkspaceQueryResult {
        let (monitor, workspace) = controller.interactionWorkspaceProjection()
        let focusedApp: IPCAppRef?

        if let workspace,
           let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
           let entry = controller.workspaceManager.entry(for: focusedToken),
           entry.workspaceId == workspace.id
        {
            if let hosted = entry.target.hostedMetadata {
                focusedApp = IPCAppRef(name: hosted.title, bundleId: hosted.appId)
            } else {
                focusedApp = IPCAppRef(appInfo: controller.appInfoCache.info(for: entry.pid))
            }
        } else {
            focusedApp = nil
        }

        return IPCActiveWorkspaceQueryResult(
            display: monitor.map(IPCDisplayRef.init(monitor:)),
            workspace: workspace.map { IPCWorkspaceRef(descriptor: $0, settings: controller.settings) },
            focusedApp: focusedApp
        )
    }

    func focusedMonitorResult() -> IPCFocusedMonitorQueryResult {
        let (monitor, activeWorkspace) = controller.interactionWorkspaceProjection()

        return IPCFocusedMonitorQueryResult(
            display: monitor.map(IPCDisplayRef.init(monitor:)),
            activeWorkspace: activeWorkspace.map { IPCWorkspaceRef(descriptor: $0, settings: controller.settings) }
        )
    }

    func appsResult() -> IPCAppsQueryResult {
        IPCAppsQueryResult(
            apps: controller.runningAppsWithWindows().map { app in
                IPCManagedAppSummary(
                    bundleId: app.bundleId ?? "",
                    appName: app.appName,
                    windowSize: IPCSize(
                        width: app.windowSize.width,
                        height: app.windowSize.height
                    )
                )
            }
        )
    }

    func metricsResult() -> IPCMetricsQueryResult {
        IPCMetricsQueryResult(
            axWrites: AXWriteMetrics.shared.snapshot(),
            displayTicks: controller.layoutRefreshController.displayTickMetricsSnapshot(),
            layoutBuilds: controller.layoutRefreshController.layoutBuildMetricsCounts(),
            process: ProcessResourceSnapshot.capture(),
            mainThread: ThreadScheduling.current(),
            traceCaptureActive: FrameEffectTraceContext.isActive
        )
    }

    func focusedWindowResult(trace: FocusPipelineTrace.Projection? = nil) -> IPCFocusedWindowQueryResult {
        let started = trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        guard let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
              let entry = controller.workspaceManager.entry(for: focusedToken)
        else {
            return IPCFocusedWindowQueryResult(window: nil)
        }

        let workspaceDescriptor = controller.workspaceManager.descriptor(for: entry.workspaceId)
        let monitor = controller.workspaceManager.monitor(for: entry.workspaceId)
        let appInfo = controller.appInfoCache.info(for: entry.pid)
        let frame: CGRect?
        if let axRef = entry.axRef {
            frame = AXWindowService.framePreferFast(axRef)
        } else {
            frame = controller.shellAppWindowManager.frame(for: entry.token)
        }
        let hosted = entry.target.hostedMetadata
        let snapshot = IPCFocusedWindowSnapshot(
            id: IPCWindowOpaqueID.encode(token: focusedToken, sessionToken: sessionToken),
            pid: entry.pid,
            workspace: workspaceDescriptor.map { IPCWorkspaceRef(descriptor: $0, settings: controller.settings) },
            display: monitor.map(IPCDisplayRef.init(monitor:)),
            app: hosted.map { IPCAppRef(name: $0.title, bundleId: $0.appId) } ?? IPCAppRef(appInfo: appInfo),
            title: hosted?.title ?? AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId)),
            frame: frame.map(IPCRect.init),
            isFullscreen: controller.workspaceManager.layoutTopology(for: entry.workspaceId).isFullscreen(focusedToken)
        )

        let result = IPCFocusedWindowQueryResult(window: snapshot)
        if let trace {
            FocusPipelineTrace.record(.projection(
                trace, token: focusedToken, startNs: started, endNs: DispatchTime.now().uptimeNanoseconds
            ))
        }
        return result
    }

    func windowsResult(_ request: IPCQueryRequest) -> IPCWindowsQueryResult {
        IPCWindowQueryProjection(
            controller: controller,
            sessionToken: sessionToken,
            request: request,
            windowOrderedInProvider: windowOrderedInProvider,
            windowBoundsProvider: windowBoundsProvider
        ).result()
    }

    func unmanagedWindowsResult() -> IPCUnmanagedWindowsQueryResult {
        IPCUnmanagedWindowProjection(
            controller: controller,
            visibleWindows: visibleWindowsProvider,
            readApplicationWindows: applicationWindowsReader,
            uptime: uptimeProvider
        ).result()
    }

    func workspacesResult(_ request: IPCQueryRequest) -> IPCWorkspacesQueryResult {
        IPCWorkspaceQueryProjection(
            controller: controller,
            sessionToken: sessionToken,
            request: request
        ).result()
    }

    func displaysResult(_ request: IPCQueryRequest) -> IPCDisplaysQueryResult {
        let fieldSet = IPCQuerySelection.requestedFieldSet(from: request)
        let currentMonitorId = controller.workspaceManager.interactionMonitorId ?? controller.monitorForInteraction()?
            .id
        var displays = Monitor.sortedByPosition(controller.workspaceManager.monitors)
            .filter { monitor in
                matchesDisplayQuery(monitor, selectors: request.selectors, currentMonitorId: currentMonitorId)
            }
            .map { monitor in
                displaySnapshot(from: monitor, currentMonitorId: currentMonitorId, fields: fieldSet)
            }
        if request.selectors.managed != true {
            let lifecycle = controller.serviceLifecycleManager
            let claimed = lifecycle.externalClaims?.claimedMonitors ?? []
            let withheld = [(claimed, true), (lifecycle.withheldDisplays.unmanaged, false)]
            for (monitors, isClaimed) in withheld {
                for monitor in Monitor.sortedByPosition(monitors)
                    where matchesDisplayQuery(monitor, selectors: request.selectors, currentMonitorId: nil)
                {
                    displays.append(displaySnapshot(
                        from: monitor, currentMonitorId: nil, fields: fieldSet, externallyClaimed: isClaimed
                    ))
                }
            }
        }

        return IPCDisplaysQueryResult(displays: displays)
    }

    func rulesResult() -> IPCRulesQueryResult {
        IPCRuleProjection.result(
            settings: controller.settings,
            windowRuleEngine: controller.windowRuleEngine
        )
    }

    func ruleActionsResult() -> IPCRuleActionsQueryResult {
        IPCRuleActionsQueryResult(ruleActions: IPCAutomationManifest.ruleActionDescriptors)
    }

    func queriesResult() -> IPCQueriesQueryResult {
        IPCQueriesQueryResult(queries: IPCAutomationManifest.queryDescriptors)
    }

    func commandsResult() -> IPCCommandsQueryResult {
        IPCCommandsQueryResult(
            commands: IPCAutomationManifest.commandDescriptors,
            workspaceActions: IPCAutomationManifest.workspaceActionDescriptors,
            windowActions: IPCAutomationManifest.windowActionDescriptors,
            windowMarkActions: IPCAutomationManifest.windowMarkActionDescriptors,
            windowGatherActions: IPCAutomationManifest.windowGatherActionDescriptors,
            dwindleActions: IPCAutomationManifest.dwindleActionDescriptors,
            shellActions: IPCAutomationManifest.shellActionDescriptors
        )
    }

    func subscriptionsResult() -> IPCSubscriptionsQueryResult {
        IPCSubscriptionsQueryResult(subscriptions: IPCAutomationManifest.subscriptionDescriptors)
    }

    func capabilitiesResult() -> IPCCapabilitiesQueryResult {
        IPCCapabilitiesQueryResult(
            protocolVersion: OmniWMIPCProtocol.version,
            appVersion: appVersion,
            authorizationRequired: true,
            windowIdScope: "session",
            queries: IPCAutomationManifest.queryDescriptors,
            commands: IPCAutomationManifest.commandDescriptors,
            captureActions: IPCAutomationManifest.captureActionDescriptors,
            ruleActions: IPCAutomationManifest.ruleActionDescriptors,
            workspaceActions: IPCAutomationManifest.workspaceActionDescriptors,
            windowActions: IPCAutomationManifest.windowActionDescriptors,
            windowMarkActions: IPCAutomationManifest.windowMarkActionDescriptors,
            windowGatherActions: IPCAutomationManifest.windowGatherActionDescriptors,
            dwindleActions: IPCAutomationManifest.dwindleActionDescriptors,
            shellActions: IPCAutomationManifest.shellActionDescriptors,
            subscriptions: IPCAutomationManifest.subscriptionDescriptors
        )
    }
}

extension IPCQueryRouter {
    func externalClaimsResult() -> IPCExternalClaimsQueryResult {
        let claims = controller.serviceLifecycleManager.externalClaims
        let report = claims?.inspection() ?? ClaimInspection()
        return IPCExternalClaimsQueryResult(
            protocolVersion: ClaimWire.version,
            enabled: controller.settings.externalClaimsEnabled,
            active: claims?.session != nil,
            status: controller.externalClaimsStatus,
            session: claims?.session?.id.uuidString,
            revision: claims?.snapshot?.revision ?? 0,
            claimedDisplays: claims?.claimedDisplayCount ?? 0,
            heldWindows: claims?.heldWindowCount ?? 0,
            boundWindowClaimCount: report.boundWindows,
            producers: claims?.snapshot?.producers.map(IPCExternalClaimsProducer.init) ?? [],
            requestedDisplays: report.requestedDisplays.map(IPCExternalClaimsDisplay.init),
            effectiveDisplays: report.effectiveDisplays.map(IPCExternalClaimsDisplay.init),
            refusedMainDisplays: report.refusedMainDisplays.map(IPCExternalClaimsDisplay.init),
            reservations: report.reservations.map(IPCExternalClaimsReservation.init),
            notYetBoundWindows: report.unboundWindows.map(IPCExternalClaimsWindow.init)
        )
    }

    func inactiveDimmingResult() -> IPCInactiveDimmingQueryResult {
        let dimming = controller.settings.borders.inactiveWindowDimming
        return IPCInactiveDimmingQueryResult(
            enabled: dimming.enabled, direction: dimming.direction, strength: dimming.strength
        )
    }

    func dwindleTreeResult() -> IPCDwindleTreeQueryResult {
        guard let workspace = controller.interactionWorkspaceProjection().workspace else {
            return IPCDwindleTreeQueryResult(workspace: nil, tree: nil, tooLarge: false)
        }
        let reference = IPCWorkspaceRef(descriptor: workspace, settings: controller.settings)
        let manager = controller.workspaceManager
        let engine: DwindleLayoutEngine
        switch manager.dwindleTreeAccess(for: workspace.id) {
        case .unavailable:
            return IPCDwindleTreeQueryResult(workspace: reference, tree: nil, tooLarge: false)
        case .tooLarge:
            return IPCDwindleTreeQueryResult(workspace: reference, tree: nil, tooLarge: true)
        case let .ready(ready):
            engine = ready
        }
        let windows = manager.windowQueries
        var nodes: [IPCDwindleNode] = []
        var hasher = Hasher()
        hasher.combine(sessionToken)
        let read = engine.readTree(
            in: workspace.id, hasher: hasher,
            admission: { windows.tiledAdmission(of: $0, in: workspace.id) },
            split: { orientation, ratio in
                let axis: IPCResizeAxis = orientation == .vertical ? .vertical : .horizontal
                nodes.append(IPCDwindleNode(orientation: axis, ratio: ratio))
                return true
            },
            leaf: { tile, active in
                let ids = tile.map { IPCWindowOpaqueID.encode(token: $0.token, sessionToken: sessionToken) }
                nodes.append(IPCDwindleNode(members: ids, active: active + 1))
                return true
            }
        )
        guard case let .read(preselection, revision) = read else {
            return IPCDwindleTreeQueryResult(workspace: reference, tree: nil, tooLarge: false)
        }
        let tree = IPCDwindleTree(
            workspaceId: workspace.id.uuidString,
            revision: String(format: "%016llX", revision),
            preselect: preselection.map(IPCDirection.init(direction:)),
            nodes: nodes
        )
        return IPCDwindleTreeQueryResult(workspace: reference, tree: tree, tooLarge: false)
    }
}
