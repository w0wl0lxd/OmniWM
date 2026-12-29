// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
import Observation
import QuartzCore

@MainActor
final class CommandPalettePanel {
    @MainActor
    struct Pointer {
        var location: () -> CGPoint = { NSEvent.mouseLocation }
        var hideUntilMoved: () -> Void = { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    static let width: CGFloat = 640
    static let expandedHeight: CGFloat = 430
    static let collapsedHeight: CGFloat = 56
    nonisolated static let searchFieldHeight: CGFloat = 24
    static let expansionDuration: TimeInterval = 0.3
    static let revealDuration: TimeInterval = 0.2
    static let dismissalDuration: TimeInterval = revealDuration

    private(set) var panel: NSPanel?
    private(set) var shell: CommandPaletteShellPresenter?
    private let pointer: Pointer
    private var container: NSView?
    private var rebuildFromBundled = false
    private var appliedChrome: ShellPopoutChrome?
    let motionPolicy: MotionPolicy
    private let ownedWindowRegistry: OwnedWindowRegistry
    var savedOrigin: NSPoint?
    var savedExpandedSize = NSSize(width: CommandPalettePanel.width, height: CommandPalettePanel.expandedHeight)
    var displayedExpandedSize = NSSize(
        width: CommandPalettePanel.width,
        height: CommandPalettePanel.expandedHeight
    )
    var transitionID = 0
    var dismissalCompletion: (@MainActor () -> Void)?

    var animatesPresentation: Bool {
        motionPolicy.animationsEnabled
    }

    func registerOwnedChild(_ window: NSWindow) {
        ownedWindowRegistry.register(window)
    }

    func unregisterOwnedChild(_ window: NSWindow) {
        ownedWindowRegistry.unregister(window)
    }

    init(motionPolicy: MotionPolicy, registry: OwnedWindowRegistry, pointer: Pointer) {
        self.motionPolicy = motionPolicy
        ownedWindowRegistry = registry
        self.pointer = pointer
    }

    func create(controller: CommandPaletteController) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.expandedHeight),
            styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.delegate = controller
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.contentMinSize = NSSize(width: Self.width, height: Self.collapsedHeight)
        panel.collectionBehavior = [.moveToActiveSpace]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.expandedHeight))
        panel.contentView = container
        self.container = container

        ownedWindowRegistry.register(panel)
        self.panel = panel
    }

    func prepareShell(
        from manager: WorkspaceBarManager?,
        controller: CommandPaletteController,
        checksFiles: Bool
    ) -> Bool {
        guard let panel, let container else { return false }
        if let shell, let manager, shell.config == manager.commandPaletteConfig,
           !checksFiles || shell.fingerprint == manager.commandPaletteFingerprint()
        {
            return true
        }
        closeShell()
        let source = rebuildFromBundled
            ? manager?.commandPaletteSource(bundled: true)
            : manager?.commandPaletteSource() ?? manager?.commandPaletteSource(bundled: true)
        guard let source else {
            Log.shell.error("No command palette source is available; leaving the palette closed")
            rebuildFromBundled = true
            return false
        }
        let presenter = CommandPaletteShellPresenter(
            source: source,
            scale: panel.backingScaleFactor,
            fieldFrame: Self.fieldFrame(width: container.bounds.width)
        ) { [weak manager] in
            manager?.commandPaletteSource(bundled: true)
        }
        configureServices(presenter, manager: manager, controller: controller)
        presenter.onQuery = { [weak controller] query in controller?.updatePaletteQuery(query) }
        presenter.onCommand = { [weak controller] command in controller?.performShellCommand(command) }
        presenter.onMenu = { [weak controller, weak presenter] target, anchor in
            guard let presenter else { return }
            controller?.presentShellMenu(target, at: anchor, in: presenter.surface.view)
        }
        presenter.onProblem = { failure in
            Log.shell.error("The command palette widget reported: \(failure.localizedDescription)")
        }
        presenter.onTree = { [weak self] in self?.applyShellChrome() }
        presenter.onWindowChange = { [weak controller] in controller?.publishShellData() }
        presenter.onFailure = { [weak self, weak controller] in
            guard let self, let controller else { return }
            rebuildFromBundled = true
            closeShell()
            if controller.isVisible { controller.dismiss(reason: .failure) }
        }
        presenter.chrome.frame = container.bounds
        presenter.chrome.fill()
        presenter.chrome.isHidden = true
        container.addSubview(presenter.chrome)
        shell = presenter
        rebuildFromBundled = false
        return true
    }

    private func configureServices(
        _ presenter: CommandPaletteShellPresenter, manager: WorkspaceBarManager?,
        controller: CommandPaletteController
    ) {
        presenter.commandManager = manager
        presenter.desktopPresentations = manager?.shellDesktopPresentations
        presenter.desktopPrompts = manager?.shellPermissionPrompts
        presenter.beginDesktopFocus = { [weak controller] window, child in
            guard let controller else { throw ShellResourceFailure("source_surface_unavailable") }
            return try controller.beginShellDesktopFocus(window, child: child)
        }
        presenter.onDesktopSessionRetired = { [weak controller, weak presenter] in
            guard let controller, let presenter, controller.presentation.shell === presenter else { return }
            controller.shellDesktopFocus = nil
        }
    }

    func showContent() {
        guard let panel, let shell else { return }
        shell.chrome.isHidden = false
        shell.setVisible(true)
        applyShellChrome()
        shell.focusField(in: panel)
    }

    func shellLayoutSize(expanded: Bool) -> CGSize {
        let width = panel?.contentView?.bounds.width ?? Self.width
        return CGSize(width: width, height: expanded ? displayedExpandedSize.height : Self.collapsedHeight)
    }

    func liveResized(_ panel: NSPanel, expanded: Bool) {
        guard expanded, panel.inLiveResize else { return }
        let size = panel.frame.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        displayedExpandedSize = size
    }

    private func applyShellChrome() {
        guard let shell, let panel, !shell.chrome.isHidden, shell.hasTree,
              shell.surface.chrome != appliedChrome else { return }
        let chrome = shell.surface.chrome
        appliedChrome = chrome
        shell.chrome.apply(chrome, masksContent: true)
        panel.hasShadow = !chrome.clear
    }

    private func closeShell() {
        appliedChrome = nil
        shell?.close()
        shell = nil
    }

    private static func fieldFrame(width: CGFloat) -> CGRect {
        let inset = collapsedHeight
        return CGRect(
            x: inset,
            y: (collapsedHeight - searchFieldHeight) / 2,
            width: max(width - 2 * inset, 0),
            height: searchFieldHeight
        )
    }

    static func placementDisplay(
        interaction: CGDirectDisplayID?,
        pointer: CGDirectDisplayID?,
        main: CGDirectDisplayID?,
        connected: [CGDirectDisplayID]
    ) -> CGDirectDisplayID? {
        [interaction, pointer, main].compactMap(\.self).first(where: connected.contains) ?? connected.first
    }

    func position(_ panel: NSPanel, interactionDisplay: CGDirectDisplayID?) {
        let screens = NSScreen.screens
        let display = Self.placementDisplay(
            interaction: interactionDisplay,
            pointer: NSScreen.screen(containing: NSEvent.mouseLocation)?.displayId,
            main: NSScreen.main?.displayId,
            connected: screens.compactMap(\.displayId)
        )
        guard let screen = screens.first(where: { $0.displayId == display }),
              let placement = Self.placementFrame(
                  visibleFrame: screen.visibleFrame,
                  screenFrame: screen.frame,
                  savedExpandedSize: savedExpandedSize,
                  displayedExpandedSize: displayedExpandedSize,
                  savedOrigin: savedOrigin
              )
        else { return }

        transitionID += 1
        dismissalCompletion = nil
        panel.alphaValue = animatesPresentation ? 0 : 1
        panel.ignoresMouseEvents = false

        displayedExpandedSize = placement.expandedSize
        panel.contentMinSize = NSSize(
            width: min(Self.width, placement.expandedSize.width),
            height: min(Self.collapsedHeight, placement.collapsedFrame.height)
        )
        panel.setFrame(placement.collapsedFrame, display: true)
        shell?.updateDisplayContext(scale: screen.backingScaleFactor)
    }

    func backingPropertiesChanged(_ panel: NSPanel) {
        shell?.updateDisplayContext(scale: panel.backingScaleFactor)
    }

    func coverPointer(in frame: NSRect, excluding previous: NSRect = .zero) {
        let location = pointer.location()
        guard frame.contains(location), !previous.contains(location) else { return }
        shell?.surface.deferHover(at: location)
        pointer.hideUntilMoved()
    }

    func close() {
        cancelPendingDismissal()
        closeShell()
        if let panel {
            panel.delegate = nil
            panel.orderOut(nil)
            panel.contentView = nil
            ownedWindowRegistry.unregister(panel)
            panel.close()
        }
        container = nil
        panel = nil
    }
}
