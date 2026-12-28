// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import GhosttyKit
import QuartzCore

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
struct GhosttySurfaceDisplayTestHooks {
    var displayId: (NSWindow) -> UInt32?
    var readSize: () -> ghostty_surface_size_s
    var setDisplayId: (UInt32) -> Void
    var setContentScale: (CGFloat) -> Void
    var setSize: (GhosttySurfacePixelSize) -> Void
}

@MainActor
final class GhosttySurfaceView: NSView {
    private(set) var ghosttySurface: ghostty_surface_t?
    private var retainedCallbackContext: Unmanaged<GhosttySurfaceCallbackContext>?
    private lazy var textInput = GhosttySurfaceTextInput(view: self)
    private var lastAppliedSurfacePixelSize: GhosttySurfacePixelSize?
    private var lastAppliedContentScale: CGFloat?
    private var lastAppliedDisplayId: UInt32?
    private var occlusionHandlerForTests: ((Bool) -> Void)?
    private var displayHooksForTests: GhosttySurfaceDisplayTestHooks?
    private var isSynchronizingSplitFocus = false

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
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didChangeBackingPropertiesNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        updateSurfaceOcclusion()
        guard let window else { return }
        updateDisplayState()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidChangeBackingProperties(_:)),
            name: NSWindow.didChangeBackingPropertiesNotification,
            object: window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidChangeScreen(_:)),
            name: NSWindow.didChangeScreenNotification,
            object: window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidChangeOcclusionState(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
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

    private func updateSurfaceOcclusion() {
        let visible = window?.occlusionState.contains(.visible) == true
        if let occlusionHandlerForTests {
            occlusionHandlerForTests(visible)
        } else if let surface = ghosttySurface {
            ghostty_surface_set_occlusion(surface, visible)
        }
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
        if !isSynchronizingSplitFocus {
            syncSplitContainerFocusIfNeeded()
            if let surface = ghosttySurface {
                ghostty_surface_set_focus(surface, true)
            }
        }
        return true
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

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result, let surface = ghosttySurface {
            ghostty_surface_set_focus(surface, false)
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

    override func mouseMoved(with event: NSEvent) {
        windowInteraction.updateCursor(for: event, in: self)
        handleMouseMove(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if !windowInteraction.handleMouseDrag(in: self) {
            handleMouseMove(event)
        }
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
}

extension GhosttySurfaceView {
    nonisolated static func ghosttyButton(forOtherMouseButton buttonNumber: Int) -> ghostty_input_mouse_button_e? {
        buttonNumber == Int(CGMouseButton.center.rawValue) ? GHOSTTY_MOUSE_MIDDLE : nil
    }
}

extension GhosttySurfaceView {
    private var displayId: UInt32? {
        if let displayHooksForTests, let window {
            return displayHooksForTests.displayId(window)
        }
        guard let screen = window?.screen ?? NSScreen.main else { return nil }
        return screen.displayId
    }

    private func updateDisplayState() {
        guard ghosttySurface != nil || displayHooksForTests != nil, let window else { return }
        let scale = window.backingScaleFactor
        guard scale.isFinite, scale > 0 else { return }

        if let layer, layer.contentsScale != scale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = scale
            CATransaction.commit()
        }

        if let displayId, displayId != lastAppliedDisplayId {
            if let surface = ghosttySurface {
                ghostty_surface_set_display_id(surface, displayId)
            } else {
                displayHooksForTests?.setDisplayId(displayId)
            }
            lastAppliedDisplayId = displayId
            lastAppliedSurfacePixelSize = nil
        }

        if lastAppliedContentScale != scale {
            if let surface = ghosttySurface {
                ghostty_surface_set_content_scale(surface, scale, scale)
            } else {
                displayHooksForTests?.setContentScale(scale)
            }
            lastAppliedContentScale = scale
            lastAppliedSurfacePixelSize = nil
        }

        syncGhosttySurfaceSize(backingScale: scale)
    }

    func refreshDisplayStateForCurrentScreen() {
        lastAppliedDisplayId = nil
        lastAppliedContentScale = nil
        lastAppliedSurfacePixelSize = nil
        updateDisplayState()
    }

    func syncGhosttySurfaceSize(backingScale explicitBackingScale: CGFloat? = nil) {
        guard let scale = explicitBackingScale ?? window?.backingScaleFactor else { return }
        let surfaceSize: ghostty_surface_size_s
        if let surface = ghosttySurface {
            surfaceSize = ghostty_surface_size(surface)
        } else if let displayHooksForTests {
            surfaceSize = displayHooksForTests.readSize()
        } else {
            return
        }

        let pixelSize = GhosttySurfacePixelSizeNormalizer.normalize(
            pointSize: frame.size,
            backingScale: scale,
            cellMetrics: GhosttySurfaceCellMetrics(surfaceSize: surfaceSize)
        )
        guard let pixelSize, pixelSize != lastAppliedSurfacePixelSize else { return }

        if let surface = ghosttySurface {
            ghostty_surface_set_size(surface, pixelSize.widthPx, pixelSize.heightPx)
        } else {
            displayHooksForTests?.setSize(pixelSize)
        }
        lastAppliedSurfacePixelSize = pixelSize
    }
}

extension GhosttySurfaceView: @preconcurrency NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        textInput.insertText(string, replacementRange: replacementRange)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        textInput.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    func unmarkText() {
        textInput.unmarkText()
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        textInput.markedRange()
    }

    func hasMarkedText() -> Bool {
        textInput.hasMarkedText()
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        let viewRect: NSRect
        if let surface = ghosttySurface {
            var x: Double = 0
            var y: Double = 0
            var width: Double = 0
            var height: Double = 0
            ghostty_surface_ime_point(surface, &x, &y, &width, &height)
            if x.isFinite, y.isFinite, width.isFinite, height.isFinite {
                viewRect = NSRect(
                    x: CGFloat(x),
                    y: bounds.height - CGFloat(y),
                    width: range.length == 0 ? 0 : max(CGFloat(width), 1),
                    height: max(CGFloat(height), 1)
                )
            } else {
                viewRect = .zero
            }
        } else {
            viewRect = .zero
        }
        let windowRect = convert(viewRect, to: nil)
        return window.convertToScreen(windowRect)
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }
}
