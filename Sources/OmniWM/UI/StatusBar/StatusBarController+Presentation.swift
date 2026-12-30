// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension StatusBarController {
    static let statusIconPointSize: CGFloat = 18
    static let layoutSymbolPointSize: CGFloat = 14
    static let layoutIconSpacing: CGFloat = 5

    private static let niriLayoutGlyph = layoutGlyph(systemSymbolName: layoutSymbolName(.niri))
    private static let dwindleLayoutGlyph = layoutGlyph(systemSymbolName: layoutSymbolName(.dwindle))
    private static let brandedNiriLayoutImage = statusButtonImage(
        icon: OmniWMBrandMark.statusItemImage(pointSize: statusIconPointSize), layout: .niri
    )
    private static let brandedDwindleLayoutImage = statusButtonImage(
        icon: OmniWMBrandMark.statusItemImage(pointSize: statusIconPointSize), layout: .dwindle
    )

    nonisolated static func clickRoute(isRightClick: Bool, optionHeld: Bool) -> StatusItemClickRoute {
        isRightClick || optionHeld ? .hiddenIconsBar : .menu
    }

    nonisolated static func resolvedMonitorId(
        explicitMonitorId: Monitor.ID?,
        screenDisplayId: CGDirectDisplayID?
    ) -> Monitor.ID? {
        explicitMonitorId ?? screenDisplayId.map(Monitor.ID.init(displayId:))
    }

    static func statusButtonTitle(
        workspaceLabel: String?,
        focusedAppName: String?,
        modeTitle: String? = nil
    ) -> String {
        var title = workspaceLabel.map { " \($0)" } ?? ""
        if let focusedAppName, !focusedAppName.isEmpty {
            title += " \u{2013} \(truncatedStatusBarAppName(focusedAppName))"
        }
        if let modeTitle {
            title = " \(modeTitle)" + (title.isEmpty ? "" : " \u{00B7}" + title)
        }
        return title
    }

    static func truncatedStatusBarAppName(_ appName: String) -> String {
        guard appName.count > maxStatusBarAppNameLength else { return appName }
        return String(appName.prefix(maxStatusBarAppNameLength)) + "\u{2026}"
    }

    nonisolated static func labeledImagePosition(
        showIcon: Bool,
        hasStateIcon: Bool,
        showLayout: Bool = false
    ) -> NSControl.ImagePosition {
        showIcon || hasStateIcon || showLayout ? .imageLeft : .noImage
    }

    nonisolated static func layoutSymbolName(_ layout: ActiveLayoutKind) -> String {
        switch layout {
        case .niri: "rectangle.split.3x1"
        case .dwindle: "rectangle.split.2x2"
        }
    }

    nonisolated static func layoutDisplayName(_ layout: ActiveLayoutKind) -> String {
        switch layout {
        case .niri: LayoutType.niri.localizedDisplayName
        case .dwindle: LayoutType.dwindle.localizedDisplayName
        }
    }

    nonisolated static func statusButtonAccessibilityValue(
        workspaceLabel: String?,
        focusedAppName: String?,
        isRecording: Bool,
        isSecureInputActive: Bool,
        layout: ActiveLayoutKind? = nil,
        pills: [StatusBarWorkspacePill] = []
    ) -> String {
        var components: [String] = []
        if isRecording {
            components.append("Recording diagnostics")
        }
        if isSecureInputActive {
            components.append("Secure Input is on")
        }
        if !pills.isEmpty {
            components.append(contentsOf: pills.map(\.accessibilityText))
        } else if let workspaceLabel, !workspaceLabel.isEmpty {
            components.append("Workspace \(workspaceLabel)")
        }
        if let focusedAppName, !focusedAppName.isEmpty {
            components.append("Focused app \(focusedAppName)")
        }
        if let layout {
            components.append(Self.layoutDisplayName(layout))
        }
        return components.isEmpty ? "Window manager controls" : components
            .joined(separator: ", ")
    }

    static func layoutGlyph(_ layout: ActiveLayoutKind) -> NSImage? {
        switch layout {
        case .niri: niriLayoutGlyph
        case .dwindle: dwindleLayoutGlyph
        }
    }

    static func brandedLayoutImage(_ layout: ActiveLayoutKind) -> NSImage? {
        switch layout {
        case .niri: brandedNiriLayoutImage
        case .dwindle: brandedDwindleLayoutImage
        }
    }

    static func statusButtonImage(icon: NSImage?, layout: ActiveLayoutKind?) -> NSImage? {
        guard let layout, let glyph = layoutGlyph(layout) else { return icon }
        guard let icon else { return glyph }
        let height = max(icon.size.height, glyph.size.height)
        let iconRect = NSRect(
            x: 0, y: (height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height
        )
        let glyphRect = NSRect(
            x: icon.size.width + layoutIconSpacing, y: (height - glyph.size.height) / 2,
            width: glyph.size.width, height: glyph.size.height
        )
        let isTemplate = icon.isTemplate
        let drawnGlyph = isTemplate
            ? glyph
            : glyph.withSymbolConfiguration(.init(paletteColors: [.labelColor])) ?? glyph
        let image = NSImage(size: NSSize(width: glyphRect.maxX, height: height), flipped: false) { _ in
            icon.draw(in: iconRect)
            drawnGlyph.draw(in: glyphRect)
            return true
        }
        image.isTemplate = isTemplate
        return image
    }

    private static func layoutGlyph(systemSymbolName: String) -> NSImage? {
        NSImage(systemSymbolName: systemSymbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: layoutSymbolPointSize, weight: .regular))
    }

    struct StatusIconKey: Equatable {
        let profile: TraceCaptureProfile?
        let secureInput: Bool
        var inputUnavailable = false
        let mode: KeyboardModeKind
        let modeName: String?
        let layout: ActiveLayoutKind?
        let showIcon: Bool
        let hasStateIcon: Bool
    }

    static func statusImage(_ icon: StatusIconKey) -> NSImage? {
        let base = statusBaseImage(icon)
        guard icon.hasStateIcon, let layout = icon.layout else { return base }
        return statusButtonImage(icon: base, layout: layout)
    }

    static func statusToolTip(_ icon: StatusIconKey) -> String? {
        switch icon.profile {
        case .problem: return "OmniWM — recording diagnostics (auto-stops in 10 min)"
        case .performance: return "OmniWM — measuring performance (auto-stops in 10 min)"
        case nil: break
        }
        if icon.inputUnavailable { return "Some input features are unavailable. Open Diagnostics for details." }
        if icon.secureInput { return "Secure Input is on: Option shortcuts are paused" }
        if icon.mode != .normal { return keyboardModeToolTip(icon.mode, name: icon.modeName) }
        return icon.layout.map(layoutDisplayName)
    }

    private static func statusBaseImage(_ icon: StatusIconKey) -> NSImage? {
        switch icon.profile {
        case .problem:
            return stateSymbol(
                "record.circle.fill", color: .systemRed,
                description: "OmniWM, recording diagnostics"
            )
        case .performance:
            return stateSymbol(
                "gauge.with.dots.needle.67percent", color: .systemBlue,
                description: "OmniWM, measuring performance"
            )
        case nil: break
        }
        if icon.inputUnavailable {
            return stateSymbol(
                "exclamationmark.triangle.fill", color: .systemOrange,
                description: "OmniWM, some input features are unavailable"
            )
        }
        if icon.secureInput {
            let image = OmniWMBrandMark.secureInputStatusImage(pointSize: statusIconPointSize, tint: .labelColor)
            image.accessibilityDescription = "OmniWM, Secure Input is on"
            return image
        }
        if icon.mode != .normal { return keyboardModeStatusImage(icon.mode, name: icon.modeName) }
        if let layout = icon.layout { return icon.showIcon ? brandedLayoutImage(layout) : layoutGlyph(layout) }
        return OmniWMBrandMark.statusItemImage(pointSize: statusIconPointSize)
    }

    private static func stateSymbol(_ name: String, color: NSColor, description: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
        image?.isTemplate = false
        return image
    }
}
