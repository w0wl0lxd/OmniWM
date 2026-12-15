// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Darwin
import Foundation

enum FocusPolicyLeaseOwner: String, Equatable {
    case foreignTransientUI = "foreign_transient_ui"
    case nativeMenu = "native_menu"
    case statusPanel = "status_panel"
    case commandPalette = "command_palette"
    case windowSwitcher = "window_switcher"
    case workspaceBarRename = "workspace_bar_rename"
    case shellIsland = "shell_island"
    case windowCloseFocusRecovery = "window_close_focus_recovery"
    case nativeAppSwitch = "native_app_switch"
}

struct FocusPolicyLease: Equatable {
    let owner: FocusPolicyLeaseOwner
    let reason: String
    let suppressesFocusFollowsMouse: Bool
    let expiresAt: Date?
}

enum FocusPolicyRequest: Equatable {
    case focusFollowsMouse
    case managedAppActivation(source: ActivationEventSource)
    case managedFocusRecovery
    case windowFronting
}

struct FocusPolicyDecision: Equatable {
    let allowsFocusChange: Bool
    let reason: String?

    static let allow = FocusPolicyDecision(allowsFocusChange: true, reason: nil)

    static func deny(reason: String) -> FocusPolicyDecision {
        FocusPolicyDecision(allowsFocusChange: false, reason: reason)
    }
}

@MainActor
final class FocusPolicyEngine {
    private static let effectiveLeasePriority: [FocusPolicyLeaseOwner] = [
        .foreignTransientUI,
        .nativeMenu,
        .statusPanel,
        .commandPalette,
        .windowSwitcher,
        .workspaceBarRename,
        .shellIsland,
        .windowCloseFocusRecovery,
        .nativeAppSwitch
    ]

    private let nowProvider: () -> Date
    private var leasesByOwner: [FocusPolicyLeaseOwner: FocusPolicyLease] = [:]
    private var leaseIntentIds: [FocusPolicyLeaseOwner: IntentID] = [:]
    private var activeLeaseStorage: FocusPolicyLease?
    private var screenshotSelectionDetector = ScreenshotSelectionDetector()
    private var scopedScreenshotSelectionActive: Bool?
    var screenshotSelectionActiveProvider: (() -> Bool)?
    var activeLease: FocusPolicyLease? {
        pruneExpiredLeases()
        return activeLeaseStorage
    }

    var onLeaseChanged: ((FocusPolicyLease?) -> Void)?
    weak var intentLedger: IntentLedger?
    weak var deadlineWheel: DeadlineWheel?

    init(nowProvider: @escaping () -> Date = Date.init) {
        self.nowProvider = nowProvider
    }

    func hasLease(owner: FocusPolicyLeaseOwner) -> Bool {
        pruneExpiredLeases()
        return leasesByOwner[owner] != nil
    }

    func reset() {
        let hadLeases = !leasesByOwner.isEmpty || activeLeaseStorage != nil
        for owner in Array(leaseIntentIds.keys) {
            retireLeaseIntent(owner: owner) { intentLedger?.cancel(id: $0) }
        }
        leasesByOwner.removeAll(keepingCapacity: false)
        leaseIntentIds.removeAll(keepingCapacity: false)
        activeLeaseStorage = nil
        scopedScreenshotSelectionActive = nil
        if hadLeases {
            onLeaseChanged?(nil)
        }
    }

    func beginLease(
        owner: FocusPolicyLeaseOwner,
        reason: String,
        suppressesFocusFollowsMouse: Bool = true,
        duration: TimeInterval? = 0.35,
        notify: Bool = true
    ) {
        let pruned = pruneExpiredLeases(notify: false)
        let expiresAt = duration.map { nowProvider().addingTimeInterval($0) }
        let lease = FocusPolicyLease(
            owner: owner,
            reason: reason,
            suppressesFocusFollowsMouse: suppressesFocusFollowsMouse,
            expiresAt: expiresAt
        )
        leasesByOwner[owner] = lease
        retireLeaseIntent(owner: owner) { intentLedger?.supersede(id: $0) }
        if let duration, let intentLedger, let deadlineWheel {
            let intent = intentLedger.registerFocusPolicyLease(owner: owner)
            leaseIntentIds[owner] = intent.id
            deadlineWheel.schedule(intentId: intent.id, after: .seconds(duration))
        }
        reconcileActiveLease(notify: notify || pruned.shouldNotify)
    }

    func endLease(owner: FocusPolicyLeaseOwner, notify: Bool = true) {
        let removed = leasesByOwner.removeValue(forKey: owner) != nil
        retireLeaseIntent(owner: owner) { intentLedger?.cancel(id: $0) }
        let pruned = pruneExpiredLeases(notify: false)
        guard removed || pruned.prunedAny else { return }
        reconcileActiveLease(notify: notify || pruned.shouldNotify)
    }

    func handleLeaseDeadlineExpired(owner: FocusPolicyLeaseOwner, intentId: IntentID) {
        guard leaseIntentIds[owner] == intentId else { return }
        leaseIntentIds.removeValue(forKey: owner)
        guard leasesByOwner.removeValue(forKey: owner) != nil else { return }
        let pruned = pruneExpiredLeases(notify: false)
        reconcileActiveLease(notify: shouldNotifyExpiredLeaseChange(owner: owner) || pruned.shouldNotify)
    }

    func evaluate(_ request: FocusPolicyRequest) -> FocusPolicyDecision {
        pruneExpiredLeases()
        switch request {
        case .focusFollowsMouse:
            if let lease = suppressingFocusFollowsMouseLease() {
                return .deny(reason: lease.reason)
            }
            if scopedScreenshotSelectionActive
                ?? (screenshotSelectionActiveProvider?() ?? screenshotSelectionDetector.isActive())
            {
                return .deny(reason: "screenshot_selection")
            }
            return .allow
        case let .managedAppActivation(source):
            if let menuLease = leasesByOwner[.nativeMenu], !source.isAuthoritative {
                return .deny(reason: menuLease.reason)
            }
            return .allow
        case .managedFocusRecovery:
            guard let lease = leasesByOwner[.statusPanel] else { return .allow }
            return .deny(reason: lease.reason)
        case .windowFronting:
            guard let lease = leasesByOwner[.foreignTransientUI] else { return .allow }
            return .deny(reason: lease.reason)
        }
    }

    func performIfFocusFollowsMouseAllowed(_ action: () -> Void) {
        guard evaluate(.focusFollowsMouse).allowsFocusChange else { return }
        let previousSnapshot = scopedScreenshotSelectionActive
        scopedScreenshotSelectionActive = false
        defer { scopedScreenshotSelectionActive = previousSnapshot }
        action()
    }

    @discardableResult
    private func pruneExpiredLeases(notify: Bool = true) -> (prunedAny: Bool, shouldNotify: Bool) {
        guard !leasesByOwner.isEmpty else { return (false, false) }
        let now = nowProvider()
        var expiredOwners: [FocusPolicyLeaseOwner] = []
        for (owner, lease) in leasesByOwner {
            if let expiresAt = lease.expiresAt, expiresAt <= now {
                expiredOwners.append(owner)
            }
        }
        guard !expiredOwners.isEmpty else { return (false, false) }
        var shouldNotify = false
        for owner in expiredOwners {
            leasesByOwner.removeValue(forKey: owner)
            retireLeaseIntent(owner: owner) { intentLedger?.markExpired(id: $0) }
            if shouldNotifyExpiredLeaseChange(owner: owner) {
                shouldNotify = true
            }
        }
        if notify {
            reconcileActiveLease(notify: shouldNotify)
        }
        return (true, shouldNotify)
    }

    private func retireLeaseIntent(
        owner: FocusPolicyLeaseOwner,
        _ retire: (IntentID) -> Intent?
    ) {
        guard let intentId = leaseIntentIds.removeValue(forKey: owner) else { return }
        _ = retire(intentId)
        deadlineWheel?.cancel(intentId: intentId)
    }

    private func shouldNotifyExpiredLeaseChange(owner: FocusPolicyLeaseOwner) -> Bool {
        owner != .windowCloseFocusRecovery
    }

    private func reconcileActiveLease(notify: Bool) {
        let nextLease = currentEffectiveLease()
        guard nextLease != activeLeaseStorage else { return }
        activeLeaseStorage = nextLease
        if notify {
            onLeaseChanged?(nextLease)
        }
    }

    private func currentEffectiveLease() -> FocusPolicyLease? {
        for owner in Self.effectiveLeasePriority {
            if let lease = leasesByOwner[owner] {
                return lease
            }
        }
        return nil
    }

    private func suppressingFocusFollowsMouseLease() -> FocusPolicyLease? {
        for owner in Self.effectiveLeasePriority {
            if let lease = leasesByOwner[owner], lease.suppressesFocusFollowsMouse {
                return lease
            }
        }
        return nil
    }
}

// Hover decisions ask this on the main actor, and each miss lists every on-screen window. The answer is kept
// for 100 ms, which a screenshot selection outlasts, so a burst of hover decisions makes one window-server query.
struct ScreenshotSelectionDetector {
    static let cacheLifetime: Duration = .milliseconds(100)

    private var activeWindowId: CGWindowID?
    private var cached: (isActive: Bool, at: ContinuousClock.Instant)?
    private let windowList: (CGWindowListOption, CGWindowID) -> [[String: Any]]?
    private let isSelectionWindow: ([String: Any]) -> Bool
    private let now: () -> ContinuousClock.Instant

    init(
        windowList: @escaping (CGWindowListOption, CGWindowID) -> [[String: Any]]? = { option, windowId in
            CGWindowListCopyWindowInfo(option, windowId) as? [[String: Any]]
        },
        isSelectionWindow: @escaping ([String: Any]) -> Bool = ScreenshotSelectionDetector.isSelectionWindow,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.windowList = windowList
        self.isSelectionWindow = isSelectionWindow
        self.now = now
    }

    mutating func isActive() -> Bool {
        let current = now()
        if let cached, current - cached.at < Self.cacheLifetime {
            return cached.isActive
        }
        let result = queryWindowServer()
        cached = (result, current)
        return result
    }

    private mutating func queryWindowServer() -> Bool {
        if let activeWindowId,
           let windows = windowList(.optionIncludingWindow, activeWindowId),
           windows.contains(where: isSelectionWindow)
        {
            return true
        }

        activeWindowId = nil
        guard let windows = windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return false }
        guard let selectionWindow = windows.first(where: isSelectionWindow),
              let windowId = selectionWindow[kCGWindowNumber as String] as? CGWindowID
        else { return false }
        activeWindowId = windowId
        return true
    }

    static func isSelectionWindow(_ window: [String: Any]) -> Bool {
        guard window[kCGWindowIsOnscreen as String] as? Bool == true,
              let layer = window[kCGWindowLayer as String] as? Int,
              layer >= Int(CGWindowLevelForKey(.screenSaverWindow)),
              let pid = window[kCGWindowOwnerPID as String] as? pid_t
        else { return false }
        if let title = window[kCGWindowName as String] as? String,
           !title.isEmpty,
           title != "touchshield"
        {
            return false
        }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return path.withUnsafeBufferPointer {
            strcmp($0.baseAddress, "/usr/sbin/screencapture") == 0
        }
    }
}
