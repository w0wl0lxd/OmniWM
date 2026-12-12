// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
extension CommandPaletteController {
    func setClipboardItemPinned(_ pinned: Bool, id: UUID) {
        guard let wmController, isClipboardHistoryEnabled,
              environment.isClipboardHistoryEnabled(wmController)
        else { return }
        Task { @MainActor [weak self, environment, wmController] in
            let items = await environment.setClipboardItemPinned(wmController, id, pinned)
            guard let self, self.isVisible, environment.isClipboardHistoryEnabled(wmController) else { return }
            self.clipboardErrorText = nil
            self.clipboardItems = items
        }
    }

    func deleteClipboardItem(_ id: UUID) {
        guard let wmController, isClipboardHistoryEnabled,
              environment.isClipboardHistoryEnabled(wmController)
        else { return }
        Task { @MainActor [weak self, environment, wmController] in
            let items = await environment.deleteClipboardItem(wmController, id)
            guard let self, self.isVisible, environment.isClipboardHistoryEnabled(wmController) else { return }
            self.clipboardItems = items
            self.clipboardErrorText = nil
        }
    }

    func clearClipboardHistory() {
        guard let wmController, isClipboardHistoryEnabled,
              environment.isClipboardHistoryEnabled(wmController)
        else { return }
        isConfirmingClipboardClear = true
        defer {
            restoreKeyWindowAfterModalPrompt()
            isConfirmingClipboardClear = false
        }
        guard environment.confirmClearClipboardHistory() else { return }
        Task { @MainActor [weak self, environment, wmController] in
            do {
                let items = try await environment.clearClipboardHistory(wmController)
                guard let self, self.isVisible, environment.isClipboardHistoryEnabled(wmController) else { return }
                self.clipboardItems = items
                self.clipboardErrorText = nil
            } catch {
                guard let self, self.isVisible, environment.isClipboardHistoryEnabled(wmController) else { return }
                self.clipboardErrorText = "Could not clear clipboard history."
            }
        }
    }

    func enableClipboardHistory() {
        guard let wmController else { return }
        environment.setClipboardHistoryEnabled(wmController, true)
        isClipboardHistoryEnabled = true
        refreshClipboardItems()
    }

    func refreshClipboardItems() {
        guard let wmController else {
            clipboardItems = []
            return
        }
        isClipboardHistoryEnabled = environment.isClipboardHistoryEnabled(wmController)
        clipboardItems = isClipboardHistoryEnabled ? environment.clipboardItems(wmController) : []
    }

    func resetClipboardPreviewState() {
        clipboardPreviewTask?.cancel()
        clipboardPreviewTask = nil
        clipboardPreviewGeneration &+= 1
        clipboardPreview = nil
        clipboardPreviewImage = nil
        isClipboardPreviewLoading = false
    }

    func loadSelectedClipboardPreview() {
        resetClipboardPreviewState()
        let generation = clipboardPreviewGeneration
        guard isVisible,
              !isUnifiedSearch,
              selectedMode == .clipboard,
              let wmController,
              case let .clipboard(id)? = selectedItemID
        else {
            return
        }
        isClipboardPreviewLoading = true
        clipboardPreviewTask = Task { @MainActor [weak self, environment, wmController] in
            let preview = await environment.clipboardItemPreview(wmController, id)
            guard !Task.isCancelled,
                  let self,
                  self.isVisible,
                  self.clipboardPreviewGeneration == generation,
                  self.selectedItemID == .clipboard(id)
            else {
                return
            }
            self.clipboardPreview = preview
            if case let .image(data)? = preview {
                self.clipboardPreviewImage = NSImage(data: data)
            }
            self.isClipboardPreviewLoading = false
            self.clipboardPreviewTask = nil
        }
    }
}
