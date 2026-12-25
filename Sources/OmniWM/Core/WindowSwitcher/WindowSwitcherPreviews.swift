// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@MainActor
struct WindowSwitcherPreviews {
    private var frames: [WindowHandle: OverviewPreviewFrame] = [:]
    private var freshHandles: Set<WindowHandle> = []

    func isReady(for handles: [WindowHandle]) -> Bool {
        handles.allSatisfy { freshHandles.contains($0) }
    }

    mutating func preview(
        for handle: WindowHandle,
        candidate: OverviewPreviewFrame?,
        isFresh: Bool = true
    ) -> OverviewPreviewFrame? {
        if isFresh {
            guard let candidate else {
                frames.removeValue(forKey: handle)
                freshHandles.remove(handle)
                return nil
            }
            frames[handle] = candidate
            freshHandles.insert(handle)
            return candidate
        }
        if let frame = frames[handle] { return frame }
        frames[handle] = candidate
        return candidate
    }

    mutating func removeAll() {
        frames.removeAll()
        freshHandles.removeAll()
    }
}
