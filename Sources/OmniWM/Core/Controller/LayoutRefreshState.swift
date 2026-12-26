// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

struct LayoutRefreshState {
    var activeRefreshTask: Task<Void, Never>?
    var activeRefresh: LayoutRefreshController.ScheduledRefresh?
    var pendingRefresh: LayoutRefreshController.ScheduledRefresh?
    var isRefreshSuspendedForLockScreen = false
    var isAwaitingPostUnlockTopologySample = false
    var isImmediateLayoutInProgress: Bool = false
    var isIncrementalRefreshInProgress: Bool = false
    var activeFullEnumerationCount: Int = 0
    var displayLinksByDisplay: [CGDirectDisplayID: CADisplayLink] = [:]
    var modifierResizeDisplayId: CGDirectDisplayID?
    var lastTickTimestampByDisplay: [CGDirectDisplayID: CFTimeInterval] = [:]
    var lastParkAuditTime: CFTimeInterval = 0
    var trailingAuditTask: Task<Void, Never>?
    var refreshRateByDisplay: [CGDirectDisplayID: Double] = [:]
    var backingScaleByDisplay: [CGDirectDisplayID: CGFloat]?
    var screenChangeObserver: NSObjectProtocol?
    var wallpaperStoreObservation: ShellDirectoryObservation?
    var hasCompletedInitialRefresh: Bool = false
    var lastHidePassActiveWorkspaceIds: Set<WorkspaceDescriptor.ID>?
    var didExecuteEffectPlan: Bool = false
    var refreshGeneration: UInt64 = 0
    var pendingDebounceTask: Task<Void, Never>?
    var missingConfirmationTask: Task<Void, Never>?
    var pendingMissingConfirmationScope: RescanScope?
    var consecutiveMissCountByHandle: [WindowHandle: Int] = [:]
    var inventoryStabilityBarrierActive = false
    var inventoryStabilityHoldFullRescans = false
    var inventoryStabilityHeldFullRescan: LayoutRefreshController.ScheduledRefresh?
}
