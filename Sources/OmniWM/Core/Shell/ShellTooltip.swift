// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class ShellTooltip {
    private static let offset = CGPoint(x: 10, y: 22)
    private static let padding = CGSize(width: 8, height: 4)
    static let noticeDuration: TimeInterval = 2

    let panel: NSPanel
    private let label: NSTextField
    private(set) var dismissalTimer: Timer?

    init(wrapping: Bool = false) {
        if wrapping {
            label = NSTextField(wrappingLabelWithString: "")
            label.preferredMaxLayoutWidth = 360
        } else {
            label = NSTextField(labelWithString: "")
        }
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let background = NSVisualEffectView()
        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 4
        label.font = .toolTipsFont(ofSize: 0)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.padding.width),
            label.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
        panel.contentView = background
    }

    isolated deinit {
        dismissalTimer?.invalidate()
        dismissalTimer = nil
    }

    var text: String? {
        panel.isVisible ? label.stringValue : nil
    }

    func show(_ text: String, at location: CGPoint, above level: NSWindow.Level) {
        guard !text.isEmpty else {
            hide()
            return
        }
        label.stringValue = text
        let size = label.fittingSize
        let frameSize = CGSize(
            width: size.width + Self.padding.width * 2,
            height: size.height + Self.padding.height * 2
        )
        var origin = CGPoint(x: location.x + Self.offset.x, y: location.y - Self.offset.y - frameSize.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) {
            let visible = screen.visibleFrame
            origin = Self.clampedOrigin(origin, size: frameSize, in: visible)
        }
        panel.setFrame(CGRect(origin: origin, size: frameSize), display: true)
        panel.level = max(level, .popUpMenu)
        panel.orderFrontRegardless()
    }

    static func clampedOrigin(_ origin: CGPoint, size: CGSize, in visible: CGRect) -> CGPoint {
        let maxX = max(visible.minX, visible.maxX - size.width)
        let maxY = max(visible.minY, visible.maxY - size.height)
        return CGPoint(
            x: min(max(origin.x, visible.minX), maxX),
            y: min(max(origin.y, visible.minY), maxY)
        )
    }

    func hide() {
        dismissalTimer?.invalidate()
        dismissalTimer = nil
        panel.orderOut(nil)
    }

    func showTransient(_ text: String, at location: CGPoint) {
        guard !text.isEmpty else {
            hide()
            return
        }
        show(text, at: location, above: .popUpMenu)
        if let dismissalTimer {
            dismissalTimer.fireDate = Date(timeIntervalSinceNow: Self.noticeDuration)
            return
        }
        let timer = Timer(
            timeInterval: Self.noticeDuration, target: self, selector: #selector(dismiss(_:)),
            userInfo: nil, repeats: false
        )
        timer.tolerance = 0.2
        dismissalTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func dismiss(_ timer: Timer) {
        guard timer === dismissalTimer else { return }
        dismissalTimer = nil
        hide()
    }
}
