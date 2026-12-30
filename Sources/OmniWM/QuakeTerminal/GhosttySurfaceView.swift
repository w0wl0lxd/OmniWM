// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import GhosttyKit

@MainActor
final class GhosttySurfaceCallbackContext {
    weak var controller: QuakeTerminalController?
    weak var view: GhosttySurfaceView?

    init(controller: QuakeTerminalController) {
        self.controller = controller
    }

    static var closeCallback: ghostty_runtime_close_surface_cb {
        { userdata, processAlive in
            guard let userdata else { return }
            let context = Unmanaged<GhosttySurfaceCallbackContext>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async {
                guard let controller = context.controller, let view = context.view else { return }
                controller.surfaceClosed(view: view, processAlive: processAlive)
            }
        }
    }
}

@MainActor
final class GhosttySurfaceView: NSView {
    private(set) var ghosttySurface: ghostty_surface_t?
    private var retainedCallbackContext: Unmanaged<GhosttySurfaceCallbackContext>?
    private var textInputStorage: GhosttySurfaceTextInput?
    var lastAppliedSurfacePixelSize: GhosttySurfacePixelSize?
    var lastAppliedContentScale: CGFloat?
    var lastAppliedDisplayId: UInt32?
    private var occlusionHandlerForTests: ((Bool) -> Void)?
    var displayHooksForTests: GhosttySurfaceDisplayTestHooks?
    private var isSynchronizingSplitFocus = false
    private var isFirstResponderView = false

    var textInput: GhosttySurfaceTextInput {
        if let textInputStorage {
            return textInputStorage
        }
        let created = GhosttySurfaceTextInput(view: self)
        textInputStorage = created
        return created
    }

    private let windowInteraction = QuakeWindowInteraction()

    var isInteracting: Bool {
        windowInteraction.isInteracting
    }

    let keepsCommandOutput: Bool
    var onCommandExit: (@MainActor () -> Void)?
    private var pendingProtectedClipboardRequests: [GhosttyProtectedClipboardRequest] = []
    var onFrameChanged: ((NSRect) -> Void)?

    override var acceptsFirstResponder: Bool {
        true
    }

    override var isFlipped: Bool {
        false
    }

    init(
        ghosttyApp: ghostty_app_t,
        callbackContext: GhosttySurfaceCallbackContext,
        launch: LauncherLaunchRequest? = nil
    ) {
        keepsCommandOutput = launch != nil
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 400))

        callbackContext.view = self
        let retainedContext = Unmanaged.passRetained(callbackContext)

        let initialScale = NSScreen.main?.backingScaleFactor ?? 1.0
        let safeScale = initialScale.isFinite && initialScale > 0 ? initialScale : 1.0

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(self).toOpaque()
        ))
        config.scale_factor = Double(safeScale)
        config.userdata = retainedContext.toOpaque()

        let surface = if let launch {
            Self.makeLaunchSurface(app: ghosttyApp, config: &config, launch: launch)
        } else {
            ghostty_surface_new(ghosttyApp, &config)
        }
        guard let surface else {
            Log.terminal.error("Failed to create surface")
            retainedContext.release()
            return
        }
        self.ghosttySurface = surface
        self.retainedCallbackContext = retainedContext
        lastAppliedContentScale = safeScale
        updateSurfaceOcclusion()
        updateSurfaceFocus()

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
    }

    init(
        occlusionHandlerForTests: @escaping (Bool) -> Void,
        displayHooksForTests: GhosttySurfaceDisplayTestHooks? = nil
    ) {
        keepsCommandOutput = false
        self.occlusionHandlerForTests = occlusionHandlerForTests
        self.displayHooksForTests = displayHooksForTests
        super.init(frame: .zero)
        updateSurfaceOcclusion()
    }

    required init?(coder: NSCoder) {
        nil
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        releaseSurface()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        isFirstResponderView = window != nil && window?.firstResponder === self
        if !isFirstResponderView {
            windowInteraction.cancelInteraction()
            textInputStorage?.discardMarkedText()
        }
        updateSurfaceOcclusion()
        updateSurfaceFocus()
        guard let window else { return }
        updateDisplayState()
        addWindowObservers(for: window)
    }

    @objc private func windowDidChangeBackingProperties(_ notification: Notification) {
        updateDisplayState()
    }

    @objc private func windowDidChangeScreen(_ notification: Notification) {
        updateDisplayState()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDisplayState()
    }

    @objc private func windowDidChangeOcclusionState(_ notification: Notification) {
        updateSurfaceOcclusion()
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        updateSurfaceFocus()
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        windowInteraction.cancelInteraction()
        textInputStorage?.discardMarkedText()
        updateSurfaceFocus()
    }

    func registerProtectedClipboardRequest(_ request: GhosttyProtectedClipboardRequest) {
        pendingProtectedClipboardRequests.append(request)
    }

    func resolveProtectedClipboardRequest(
        _ request: GhosttyProtectedClipboardRequest,
        allowing allowed: Bool,
        remember: Bool = false
    ) {
        pendingProtectedClipboardRequests.removeAll { $0 === request }
        guard let surface = ghosttySurface else { return }
        request.complete(on: surface, allowing: allowed, remember: remember)
    }

    private func denyPendingProtectedClipboardRequests(on surface: ghostty_surface_t) {
        let requests = pendingProtectedClipboardRequests
        pendingProtectedClipboardRequests.removeAll()
        for request in requests {
            request.complete(on: surface, allowing: false)
        }
    }

    func releaseSurface() {
        removeWindowObservers()
        windowInteraction.cancelInteraction()
        textInputStorage?.discardMarkedText()
        guard let surface = ghosttySurface else { return }
        retainedCallbackContext?.takeUnretainedValue().controller?.cancelClipboardPrompt(for: self)
        denyPendingProtectedClipboardRequests(on: surface)
        ghosttySurface = nil
        ghostty_surface_free(surface)

        guard let retainedContext = retainedCallbackContext else { return }
        retainedCallbackContext = nil
        DispatchQueue.main.async {
            retainedContext.release()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncGhosttySurfaceSize()
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        guard result else { return false }
        isFirstResponderView = true
        if !isSynchronizingSplitFocus {
            syncSplitContainerFocusIfNeeded()
        }
        updateSurfaceFocus()
        return true
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            isFirstResponderView = false
            windowInteraction.cancelInteraction()
            textInputStorage?.discardMarkedText()
            updateSurfaceFocus()
        }
        return result
    }

    override func keyDown(with event: NSEvent) {
        textInput.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        textInput.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        textInput.flagsChanged(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        textInput.performKeyEquivalent(with: event)
    }

    override func doCommand(by selector: Selector) {
        textInput.doCommand(by: selector)
    }

    override func mouseDown(with event: NSEvent) {
        if let container = superview as? QuakeSplitContainer,
           container.focusedView !== self,
           container.contains(view: self)
        {
            container.focus(view: self)
        }
        if !windowInteraction.handleMouseDown(event, in: self) {
            handleMouseButton(event, button: GHOSTTY_MOUSE_LEFT, state: GHOSTTY_MOUSE_PRESS)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !windowInteraction.handleMouseUp(in: self, onFrameChanged: onFrameChanged) {
            handleMouseButton(event, button: GHOSTTY_MOUSE_LEFT, state: GHOSTTY_MOUSE_RELEASE)
        }
        windowInteraction.finishMouseUp()
    }

    override func rightMouseDown(with event: NSEvent) {
        handleMouseButton(event, button: GHOSTTY_MOUSE_RIGHT, state: GHOSTTY_MOUSE_PRESS)
    }

    override func rightMouseUp(with event: NSEvent) {
        handleMouseButton(event, button: GHOSTTY_MOUSE_RIGHT, state: GHOSTTY_MOUSE_RELEASE)
    }

    override func rightMouseDragged(with event: NSEvent) {
        handleMouseMove(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let button = Self.ghosttyButton(forOtherMouseButton: event.buttonNumber) else {
            return super.otherMouseDown(with: event)
        }
        handleMouseButton(event, button: button, state: GHOSTTY_MOUSE_PRESS)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let button = Self.ghosttyButton(forOtherMouseButton: event.buttonNumber) else {
            return super.otherMouseUp(with: event)
        }
        handleMouseButton(event, button: button, state: GHOSTTY_MOUSE_RELEASE)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard Self.ghosttyButton(forOtherMouseButton: event.buttonNumber) != nil else {
            return super.otherMouseDragged(with: event)
        }
        handleMouseMove(event)
    }

    override func mouseMoved(with event: NSEvent) {
        windowInteraction.updateCursor(for: event, in: self)
        handleMouseMove(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if !windowInteraction.handleMouseDrag(in: self) {
            handleMouseMove(event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard !windowInteraction.isInteracting, NSEvent.pressedMouseButtons == 0 else { return }
        NSCursor.arrow.set()
        guard let surface = ghosttySurface else { return }
        let mods = QuakeGhosttyInputBridge.ghosttyMods(event.modifierFlags)
        ghostty_surface_mouse_pos(surface, -1, -1, mods)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface = ghosttySurface else { return }
        var scrollMods: ghostty_input_scroll_mods_t = 0
        if event.hasPreciseScrollingDeltas {
            scrollMods |= 1
        }

        ghostty_surface_mouse_scroll(
            surface,
            event.scrollingDeltaX,
            event.scrollingDeltaY,
            scrollMods
        )
    }
}

extension GhosttySurfaceView {
    private func removeWindowObservers() {
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeBackingPropertiesNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    private func addWindowObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(windowDidChangeBackingProperties(_:)),
            name: NSWindow.didChangeBackingPropertiesNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowDidChangeScreen(_:)),
            name: NSWindow.didChangeScreenNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowDidChangeOcclusionState(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
    }

    private func updateSurfaceOcclusion() {
        let visible = window?.occlusionState.contains(.visible) == true
        if let occlusionHandlerForTests {
            occlusionHandlerForTests(visible)
        } else if let surface = ghosttySurface {
            ghostty_surface_set_occlusion(surface, visible)
        }
    }

    private func updateSurfaceFocus() {
        guard let surface = ghosttySurface else { return }
        let focused = isFirstResponderView && window?.isKeyWindow == true
        ghostty_surface_set_focus(surface, focused)
    }

    private func syncSplitContainerFocusIfNeeded() {
        guard let container = superview as? QuakeSplitContainer,
              container.focusedView !== self,
              container.contains(view: self)
        else {
            return
        }
        isSynchronizingSplitFocus = true
        defer { isSynchronizingSplitFocus = false }
        container.focus(view: self)
    }

    private func handleMouseButton(
        _ event: NSEvent,
        button: ghostty_input_mouse_button_e,
        state: ghostty_input_mouse_state_e
    ) {
        guard let surface = ghosttySurface else { return }
        let point = convert(event.locationInWindow, from: nil)
        let mods = QuakeGhosttyInputBridge.ghosttyMods(event.modifierFlags)
        let flippedY = bounds.height - point.y
        ghostty_surface_mouse_pos(surface, point.x, flippedY, mods)
        _ = ghostty_surface_mouse_button(surface, state, button, mods)
    }

    private func handleMouseMove(_ event: NSEvent) {
        guard let surface = ghosttySurface else { return }
        let point = convert(event.locationInWindow, from: nil)
        let mods = QuakeGhosttyInputBridge.ghosttyMods(event.modifierFlags)
        let flippedY = bounds.height - point.y
        ghostty_surface_mouse_pos(surface, point.x, flippedY, mods)
    }

    nonisolated static func ghosttyButton(forOtherMouseButton buttonNumber: Int) -> ghostty_input_mouse_button_e? {
        buttonNumber == Int(CGMouseButton.center.rawValue) ? GHOSTTY_MOUSE_MIDDLE : nil
    }
}
