// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct OverviewAccessibilityState {
    var sections: [OverviewAccessibilitySection] = []
    var elements: [OverviewAccessibilityElement] = []
    var announcedSections: [OverviewAccessibilitySection] = []
}

@MainActor
final class OverviewAccessibilityElement: NSAccessibilityElement {
    private weak var overview: OverviewView?
    private let frameInView: @MainActor (OverviewView) -> CGRect
    private let press: @MainActor () -> Void

    init(
        overview: OverviewView,
        role: NSAccessibility.Role,
        label: String,
        value: String? = nil,
        frameInView: @escaping @MainActor (OverviewView) -> CGRect,
        press: @escaping @MainActor () -> Void
    ) {
        self.overview = overview
        self.frameInView = frameInView
        self.press = press
        super.init()
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
        setAccessibilityValue(value)
        setAccessibilityParent(overview)
    }

    override func accessibilityFrame() -> NSRect {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated {
            guard let overview = element.overview, let window = overview.window else { return .zero }
            return window.convertToScreen(overview.convert(element.frameInView(overview), to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        nonisolated(unsafe) let element = self
        MainActor.assumeIsolated { element.press() }
        return true
    }
}

extension OverviewLayerRenderer {
    func accessibilityFrame(for handle: WindowHandle) -> CGRect? {
        guard let layer = windowLayers[handle] else { return nil }
        let origin = OverviewLayerMotion.displayedFrame(of: content).origin
        return layer.displayedFrame.offsetBy(dx: origin.x, dy: origin.y)
    }
}

extension OverviewView {
    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .group
    }

    override func accessibilityLabel() -> String? {
        String(localized: "Overview")
    }

    override func accessibilityChildren() -> [Any]? {
        overviewAccessibilityChildren()
    }

    func overviewAccessibilityChildren() -> [Any] {
        let sections = OverviewAccessibility.sections(in: layout, selection: selection)
        if sections == accessibilityState.sections { return accessibilityState.elements }
        let elements = sections.map(makeAccessibilityElement)
        accessibilityState.sections = sections
        accessibilityState.elements = elements
        return elements
    }

    func announceAccessibilityChanges(previousSelection: OverviewSelection?) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let sections = OverviewAccessibility.sections(in: layout, selection: nil)
        if sections != accessibilityState.announcedSections {
            accessibilityState.announcedSections = sections
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        guard let text = OverviewAccessibility.announcement(from: previousSelection, to: selection, in: layout) else {
            return
        }
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    private func makeAccessibilityElement(for section: OverviewAccessibilitySection) -> OverviewAccessibilityElement {
        let handles = section.windows.map(\.handle)
        let group = OverviewAccessibilityElement(
            overview: self,
            role: .group,
            label: section.label,
            value: section.value,
            frameInView: { view in
                let frames = handles.compactMap { view.layerRenderer.accessibilityFrame(for: $0) }
                return frames.isEmpty ? view.bounds : frames.reduce(CGRect.null) { $0.union($1) }
            },
            press: { [weak self] in self?.onWorkspaceSelected?(section.workspaceId) }
        )
        let children = section.windows.map { window in
            let element = OverviewAccessibilityElement(
                overview: self,
                role: .button,
                label: window.label,
                value: window.isSelected ? String(localized: "Selected") : nil,
                frameInView: { $0.layerRenderer.accessibilityFrame(for: window.handle) ?? $0.bounds },
                press: { [weak self] in self?.onWindowSelected?(window.handle) }
            )
            element.setAccessibilityParent(group)
            return element
        }
        group.setAccessibilityChildren(children)
        return group
    }
}
