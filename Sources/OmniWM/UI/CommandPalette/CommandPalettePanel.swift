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
    private let motionPolicy: MotionPolicy
    private let ownedWindowRegistry: OwnedWindowRegistry
    private var savedOrigin: NSPoint?
    private var savedExpandedSize = NSSize(width: CommandPalettePanel.width, height: CommandPalettePanel.expandedHeight)
    private var displayedExpandedSize = NSSize(
        width: CommandPalettePanel.width,
        height: CommandPalettePanel.expandedHeight
    )
    private var transitionID = 0
    private var dismissalCompletion: (@MainActor () -> Void)?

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

    private func coverPointer(in frame: NSRect, excluding previous: NSRect = .zero) {
        let location = pointer.location()
        guard frame.contains(location), !previous.contains(location) else { return }
        shell?.surface.deferHover(at: location)
        pointer.hideUntilMoved()
    }

    func reveal(_ panel: NSPanel) {
        coverPointer(in: panel.frame)
        guard animatesPresentation else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveRevealDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func expand(_ panel: NSPanel) {
        let current = panel.frame
        guard let frame = Self.expandedFrame(
            for: current,
            displayedExpandedSize: displayedExpandedSize,
            visibleFrame: panel.screen?.visibleFrame
        ) else {
            return
        }
        coverPointer(in: frame, excluding: current)
        transitionID += 1
        panel.contentMinSize = NSSize(
            width: min(Self.width, frame.width),
            height: min(Self.expandedHeight, frame.height)
        )
        guard animatesPresentation else {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveExpansionDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    func rememberPlacement(_ panel: NSPanel, expanded: Bool) {
        let frame = panel.frame
        guard Self.isFiniteRect(frame), frame.width > 0, frame.height > 0 else { return }
        if expanded, frame.height >= Self.expandedHeight {
            if frame.size != displayedExpandedSize {
                savedExpandedSize = frame.size
            }
            displayedExpandedSize = frame.size
        }
        savedOrigin = NSPoint(
            x: frame.minX,
            y: frame.maxY - displayedExpandedSize.height
        )
    }

    func dismiss(_ panel: NSPanel, completion: @escaping @MainActor () -> Void) {
        transitionID += 1
        let currentTransition = transitionID
        dismissalCompletion = completion
        let currentFrame = panel.frame
        let collapsedHeight = min(Self.collapsedHeight, currentFrame.height)
        let frame = NSRect(
            x: currentFrame.minX,
            y: currentFrame.maxY - collapsedHeight,
            width: currentFrame.width,
            height: collapsedHeight
        )
        panel.contentMinSize = NSSize(
            width: min(Self.width, currentFrame.width),
            height: min(Self.collapsedHeight, collapsedHeight)
        )
        panel.ignoresMouseEvents = true
        guard Self.isFiniteRect(frame), frame.width > 0, frame.height > 0 else {
            completeDismissal(currentTransition)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveDismissalDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.completeDismissal(currentTransition)
            }
        }
    }

    func cancelPendingDismissal() {
        transitionID += 1
        dismissalCompletion = nil
        panel?.ignoresMouseEvents = false
    }

    private func completeDismissal(_ transition: Int) {
        guard transitionID == transition else { return }
        panel?.orderOut(nil)
        let completion = dismissalCompletion
        dismissalCompletion = nil
        completion?()
    }
}

extension CommandPalettePanel {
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

    func scaledDuration(_ baseDuration: TimeInterval) -> TimeInterval {
        baseDuration / motionPolicy.animationSpeed
    }

    var effectiveRevealDuration: TimeInterval {
        scaledDuration(Self.revealDuration)
    }

    var effectiveExpansionDuration: TimeInterval {
        scaledDuration(Self.expansionDuration)
    }

    var effectiveDismissalDuration: TimeInterval {
        scaledDuration(Self.dismissalDuration)
    }

    static func placementFrame(
        visibleFrame: NSRect,
        screenFrame: NSRect,
        savedExpandedSize: NSSize,
        displayedExpandedSize: NSSize,
        savedOrigin: NSPoint?
    ) -> (collapsedFrame: NSRect, expandedSize: NSSize)? {
        guard isFiniteRect(visibleFrame),
              visibleFrame.width > 0,
              visibleFrame.height > 0,
              isFiniteRect(screenFrame)
        else {
            return nil
        }

        let baseWidth = savedExpandedSize.width.isFinite && savedExpandedSize.width > 0
            ? savedExpandedSize.width : Self.width
        let baseHeight = savedExpandedSize.height.isFinite && savedExpandedSize.height > 0
            ? savedExpandedSize.height : Self.expandedHeight
        let size = NSSize(
            width: min(baseWidth, visibleFrame.width),
            height: min(baseHeight, visibleFrame.height)
        )
        let collapsedHeight = min(Self.collapsedHeight, size.height)
        let priorWidth = displayedExpandedSize.width.isFinite && displayedExpandedSize.width > 0
            ? displayedExpandedSize.width : size.width
        let priorHeight = displayedExpandedSize.height.isFinite && displayedExpandedSize.height > 0
            ? displayedExpandedSize.height : size.height
        let savedTopCenter = savedOrigin.flatMap { origin -> NSPoint? in
            guard origin.x.isFinite, origin.y.isFinite else { return nil }
            return NSPoint(
                x: origin.x + priorWidth / 2,
                y: origin.y + priorHeight - collapsedHeight / 2
            )
        }
        let preferredOrigin = if let savedOrigin, let savedTopCenter, screenFrame.contains(savedTopCenter) {
            savedOrigin
        } else {
            NSPoint(x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2 + 80)
        }
        let x = min(max(preferredOrigin.x, visibleFrame.minX), visibleFrame.maxX - size.width)
        let y = min(max(preferredOrigin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        let collapsedFrame = NSRect(
            x: x,
            y: y + size.height - collapsedHeight,
            width: size.width,
            height: collapsedHeight
        )
        guard isFiniteRect(collapsedFrame) else { return nil }
        return (collapsedFrame, size)
    }

    static func expandedFrame(
        for panelFrame: NSRect,
        displayedExpandedSize: NSSize,
        visibleFrame: NSRect?
    ) -> NSRect? {
        guard isFiniteRect(panelFrame),
              panelFrame.width > 0,
              displayedExpandedSize.height.isFinite,
              displayedExpandedSize.height > 0
        else {
            return nil
        }
        var height = displayedExpandedSize.height
        var x = panelFrame.minX
        var y = panelFrame.maxY - height
        if let visibleFrame, isFiniteRect(visibleFrame), visibleFrame.width > 0, visibleFrame.height > 0 {
            height = min(height, visibleFrame.height)
            y = min(max(panelFrame.maxY - height, visibleFrame.minY), visibleFrame.maxY - height)
            x = min(max(x, visibleFrame.minX), visibleFrame.maxX - min(panelFrame.width, visibleFrame.width))
        }
        let width = if let visibleFrame, isFiniteRect(visibleFrame), visibleFrame.width > 0 {
            min(panelFrame.width, visibleFrame.width)
        } else {
            panelFrame.width
        }
        let frame = NSRect(x: x, y: y, width: width, height: height)
        return isFiniteRect(frame) ? frame : nil
    }

    static func isFiniteRect(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }
}
