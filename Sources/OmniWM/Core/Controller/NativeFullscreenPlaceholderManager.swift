// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreText

struct NativeFullscreenPlaceholderUpdate: Equatable {
    let originalToken: WindowToken
    let currentToken: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    var windowTitle: String = ""
    var frame: CGRect
    var displayContext: NativeFullscreenDisplayContext?
    let selected: Bool
    var visible: Bool

    func hidden() -> NativeFullscreenPlaceholderUpdate {
        var update = self
        update.visible = false
        return update
    }
}

struct NativeFullscreenDisplayContext: Equatable {
    let workingFrame: CGRect
    let scale: CGFloat
}

enum NativeFullscreenPlaceholderGeometry {
    static func resolve(
        slotFrame: CGRect,
        workingFrame: CGRect
    ) -> CGRect? {
        guard isValid(slotFrame), isValid(workingFrame) else { return nil }
        let visibleIntersection = slotFrame.intersection(workingFrame)
        guard !visibleIntersection.isNull,
              !visibleIntersection.isEmpty,
              isValid(visibleIntersection)
        else { return nil }
        return slotFrame
    }

    private static func isValid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.width.isFinite
            && frame.height.isFinite
            && frame.width > 0
            && frame.height > 0
    }
}

enum NativeFullscreenCaptureExclusionOutcome: String, Equatable {
    case failed
    case acceptedUnverified = "accepted_unverified"
    case verified

    static func resolve(writeAccepted: Bool, readback: Bool?) -> NativeFullscreenCaptureExclusionOutcome {
        guard writeAccepted else { return .failed }
        switch readback {
        case true:
            return .verified
        case nil:
            return .acceptedUnverified
        case false:
            return .failed
        }
    }
}

@MainActor
final class NativeFullscreenPlaceholderManager {
    var onActivate: ((WindowToken) -> Void)?
    var appInfoCache: AppInfoCache?

    private var windowsByOriginalToken: [WindowToken: NativeFullscreenPlaceholderWindow] = [:]
    private var suppressedDisplayContextsByWorkspace: [WorkspaceDescriptor.ID: NativeFullscreenDisplayContext] = [:]
    private var expectedDisplayContextProvider: ((WorkspaceDescriptor.ID) -> NativeFullscreenDisplayContext?)?
    private var isTopologyStabilityRevealSuppressed = false
    private var lastAppliedVisibilityByOriginalToken: [WindowToken: Bool] = [:]
    private var lastRequestedPlaceholders: [NativeFullscreenPlaceholderUpdate] = []

    func setTopologyStabilityRevealSuppressed(
        _ suppressed: Bool,
        transformReplayedPlaceholders: (
            ([NativeFullscreenPlaceholderUpdate]) -> [NativeFullscreenPlaceholderUpdate]
        )? = nil
    ) {
        let wasSuppressed = isTopologyStabilityRevealSuppressed
        isTopologyStabilityRevealSuppressed = suppressed
        guard wasSuppressed, !suppressed, !lastRequestedPlaceholders.isEmpty else { return }
        apply(transformReplayedPlaceholders?(lastRequestedPlaceholders) ?? lastRequestedPlaceholders)
    }

    func invalidateDisplayGeometry(
        expectedDisplayContext: ((WorkspaceDescriptor.ID) -> NativeFullscreenDisplayContext?)? = nil
    ) {
        if let expectedDisplayContext {
            expectedDisplayContextProvider = expectedDisplayContext
        }
        for (originalToken, window) in windowsByOriginalToken {
            let diagnostics = window.diagnosticsSnapshot()
            guard let workspaceId = diagnostics.workspaceId,
                  let displayContext = diagnostics.displayContext
            else { continue }
            if expectedDisplayContextProvider?(workspaceId) == displayContext {
                suppressedDisplayContextsByWorkspace.removeValue(forKey: workspaceId)
                continue
            }
            suppressedDisplayContextsByWorkspace[workspaceId] = displayContext
            if diagnostics.descriptorVisible || diagnostics.appliedVisible {
                let hidden = NativeFullscreenPlaceholderUpdate(
                    originalToken: originalToken,
                    currentToken: diagnostics.currentToken ?? originalToken,
                    workspaceId: workspaceId,
                    frame: diagnostics.slotFrame,
                    displayContext: displayContext,
                    selected: false,
                    visible: false
                )
                window.update(hidden, forceOrdering: false)
                lastAppliedVisibilityByOriginalToken[originalToken] = false
            }
        }
    }

    func apply(_ placeholders: [NativeFullscreenPlaceholderUpdate], forceOrdering: Bool = false) {
        lastRequestedPlaceholders = placeholders
        let desiredTokens = Set(placeholders.map(\.originalToken))
        let staleTokens = windowsByOriginalToken.keys.filter { !desiredTokens.contains($0) }
        for token in staleTokens {
            destroyPanel(originalToken: token)
        }

        for placeholder in placeholders {
            applyPlaceholder(placeholder, forceOrdering: forceOrdering)
        }
    }

    func moveForAnimation(_ placeholder: NativeFullscreenPlaceholderUpdate) {
        if let index = lastRequestedPlaceholders.firstIndex(where: { $0.originalToken == placeholder.originalToken }) {
            lastRequestedPlaceholders[index] = placeholder
        }
        guard let window = windowsByOriginalToken[placeholder.originalToken] else { return }
        let isStale = isDisplayContextStale(placeholder.displayContext, for: placeholder.workspaceId)
        // A panel hidden for stale geometry reappears through its first projection on the new display.
        if !isStale, lastAppliedVisibilityByOriginalToken[placeholder.originalToken] != placeholder.visible {
            applyPlaceholder(placeholder, forceOrdering: false)
        } else if !isStale {
            window.moveForAnimation(slotFrame: placeholder.frame, displayContext: placeholder.displayContext)
        }
    }

    private func applyPlaceholder(_ placeholder: NativeFullscreenPlaceholderUpdate, forceOrdering: Bool) {
        let isStale = isDisplayContextStale(placeholder.displayContext, for: placeholder.workspaceId)
        let isRevealSuppressed = isTopologyStabilityRevealSuppressed
            && lastAppliedVisibilityByOriginalToken[placeholder.originalToken] != true
        let effective = placeholder.visible && (isStale || isRevealSuppressed)
            ? placeholder.hidden()
            : placeholder
        let window = windowsByOriginalToken[placeholder.originalToken] ?? makePanel(for: effective)
        window.update(effective, forceOrdering: forceOrdering)
        lastAppliedVisibilityByOriginalToken[placeholder.originalToken] = effective.visible
    }

    private func isDisplayContextStale(
        _ displayContext: NativeFullscreenDisplayContext?,
        for workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let displayContext else { return false }
        if let expected = expectedDisplayContextProvider?(workspaceId) {
            guard displayContext == expected else { return true }
        } else if displayContext == suppressedDisplayContextsByWorkspace[workspaceId] {
            return true
        }
        suppressedDisplayContextsByWorkspace.removeValue(forKey: workspaceId)
        return false
    }

    func panelIdentity(for originalToken: WindowToken) -> ObjectIdentifier? {
        windowsByOriginalToken[originalToken].map(ObjectIdentifier.init)
    }

    func diagnosticsSnapshot() -> [NativeFullscreenPanelDiagnostics] {
        windowsByOriginalToken.values
            .map { $0.diagnosticsSnapshot() }
            .sorted {
                ($0.originalToken.pid, $0.originalToken.windowId)
                    < ($1.originalToken.pid, $1.originalToken.windowId)
            }
    }

    func removeAll() {
        suppressedDisplayContextsByWorkspace.removeAll()
        expectedDisplayContextProvider = nil
        lastAppliedVisibilityByOriginalToken.removeAll()
        lastRequestedPlaceholders.removeAll()
        isTopologyStabilityRevealSuppressed = false
        for token in Array(windowsByOriginalToken.keys) {
            destroyPanel(originalToken: token)
        }
    }

    private func makePanel(for placeholder: NativeFullscreenPlaceholderUpdate) -> NativeFullscreenPlaceholderWindow {
        let appInfo = appInfoCache?.info(for: placeholder.currentToken.pid)
        let window = NativeFullscreenPlaceholderWindow(
            placeholder: placeholder,
            appName: appInfo?.name,
            icon: appInfo?.icon
        )
        window.onActivate = { [weak self] originalToken in
            self?.onActivate?(originalToken)
        }
        windowsByOriginalToken[placeholder.originalToken] = window
        NativeFullscreenPlaceholderTrace.record(
            NativeFullscreenPlaceholderTrace.makeRecord(
                .panelCreated,
                originalToken: placeholder.originalToken,
                currentToken: placeholder.currentToken,
                workspaceId: placeholder.workspaceId,
                slotFrame: placeholder.frame,
                visible: false,
                windowNumber: window.windowNumber
            )
        )
        window.prepareSurface()
        return window
    }

    private func destroyPanel(originalToken: WindowToken) {
        lastAppliedVisibilityByOriginalToken.removeValue(forKey: originalToken)
        windowsByOriginalToken.removeValue(forKey: originalToken)?.destroy()
    }
}
