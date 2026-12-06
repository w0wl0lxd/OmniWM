// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

/// Fades auto-hidden bar panels in and out.
///
/// A reveal orders the panel front at zero alpha and fades it to one. A hide fades to zero and orders the panel out
/// only when the fade ends. The last request for a display always wins, and a request that repeats the current target
/// does not restart the fade. Without animation, the panels appear and disappear at once.
@MainActor
final class WorkspaceBarVisibilityFader {
    static let fadeSeconds = 0.16

    var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var fade: @MainActor (NSWindow, CGFloat, TimeInterval) -> Void = { window, alpha, seconds in
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = alpha
        }
    }

    private var hides: [Monitor.ID: (task: Task<Void, Never>, panels: [NSWindow])] = [:]

    var hidingIds: Set<Monitor.ID> {
        Set(hides.keys)
    }

    func apply(visible: Bool, on id: Monitor.ID, panels: [NSWindow], animated: Bool, speed: Double = 1) {
        guard animated else {
            cancel(id)
            for panel in panels {
                panel.alphaValue = 1
                if panel.isVisible != visible {
                    if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
                }
            }
            return
        }
        let seconds = Self.fadeSeconds / AnimationSpeed.normalized(speed)
        if visible {
            cancel(id)
            for panel in panels {
                if !panel.isVisible {
                    panel.alphaValue = 0
                    panel.orderFrontRegardless()
                }
                if panel.alphaValue != 1 { fade(panel, 1, seconds) }
            }
            return
        }
        guard hides[id] == nil, panels.contains(where: \.isVisible) else { return }
        for panel in panels where panel.isVisible {
            fade(panel, 0, seconds)
        }
        let sleep = sleep
        let task = Task { [weak self] in
            do { try await sleep(.seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled, let pending = hides.removeValue(forKey: id) else { return }
            for panel in pending.panels {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        }
        hides[id] = (task, panels)
    }

    func cancel(_ id: Monitor.ID) {
        hides.removeValue(forKey: id)?.task.cancel()
    }

    func cancelAll() {
        for pending in hides.values {
            pending.task.cancel()
        }
        hides = [:]
    }
}
