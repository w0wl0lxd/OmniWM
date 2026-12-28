// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import os

private struct TouchCountProviderBox: Sendable {
    var provider: (@Sendable () -> Int)?
    var hasInstalledProvider = false
}

final class InputTapThread: @unchecked Sendable {
    private var thread: Thread?
    private var runLoopRef: CFRunLoop?
    private var stopSourceRef: CFRunLoopSource?
    private var sessionTapRef: CFMachPort?
    private let condition = NSCondition()
    private var started = false
    private var generation: UInt64 = 0

    private let filterLock = OSAllocatedUnfairLock(initialState: TapFilterSnapshot())
    private let touchCountLock = OSAllocatedUnfairLock(initialState: TouchCountProviderBox())

    var runLoop: CFRunLoop? {
        condition.lock()
        defer { condition.unlock() }
        return runLoopRef
    }

    var sessionTap: CFMachPort? {
        get { condition.withLock { sessionTapRef } }
        set { condition.withLock { sessionTapRef = newValue } }
    }

    var filterSnapshot: TapFilterSnapshot {
        filterLock.withLock { $0 }
    }

    func updateFilterSnapshot(_ mutate: @Sendable (inout TapFilterSnapshot) -> Void) {
        filterLock.withLock(mutate)
    }

    func startAndGetRunLoop() -> CFRunLoop {
        condition.lock()
        defer { condition.unlock() }
        if !started {
            started = true
            generation &+= 1
            let currentGeneration = generation
            let tapThread = Thread { [weak self] in
                self?.runTapThread(generation: currentGeneration)
            }
            tapThread.name = "app.omniwm.input-tap"
            tapThread.qualityOfService = .userInteractive
            self.thread = tapThread
            tapThread.start()
        }

        while started && runLoopRef == nil {
            condition.wait()
        }
        if let loop = runLoopRef {
            return loop
        }
        return CFRunLoopGetCurrent()
    }

    private func runTapThread(generation currentGeneration: UInt64) {
        guard let currentRunLoop = CFRunLoopGetCurrent() else {
            abortStartup(for: currentGeneration)
            return
        }

        var context = CFRunLoopSourceContext()
        context.perform = { _ in
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        let stopSource = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
        if let stopSource {
            CFRunLoopAddSource(currentRunLoop, stopSource, .commonModes)
        }
        defer {
            if let stopSource {
                CFRunLoopSourceInvalidate(stopSource)
            }
        }

        guard publishRunLoop(currentRunLoop, stopSource: stopSource, generation: currentGeneration) else {
            return
        }

        while !Thread.current.isCancelled {
            let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
            if result == .stopped || result == .finished {
                break
            }
        }
    }

    private func abortStartup(for currentGeneration: UInt64) {
        condition.lock()
        if generation == currentGeneration {
            started = false
            thread = nil
            condition.broadcast()
        }
        condition.unlock()
    }

    private func publishRunLoop(
        _ currentRunLoop: CFRunLoop,
        stopSource: CFRunLoopSource?,
        generation currentGeneration: UInt64
    ) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard started, generation == currentGeneration, !Thread.current.isCancelled else {
            return false
        }
        runLoopRef = currentRunLoop
        stopSourceRef = stopSource
        condition.broadcast()
        return true
    }

    func stop() {
        clearLeftMovePress()
        clearRightResizePress()
        condition.lock()
        guard started, let targetThread = thread else {
            condition.unlock()
            return
        }
        let loop = runLoopRef
        let stopSource = stopSourceRef
        started = false
        runLoopRef = nil
        stopSourceRef = nil
        sessionTapRef = nil
        thread = nil
        condition.broadcast()
        condition.unlock()

        targetThread.cancel()
        if let stopSource {
            CFRunLoopSourceSignal(stopSource)
        }
        if let loop {
            CFRunLoopWakeUp(loop)
            CFRunLoopStop(loop)
        }
    }
}

extension InputTapThread {
    nonisolated func evaluateTap(type: CGEventType, event: CGEvent) -> CGEvent? {
        let snap = filterSnapshot
        if snap.isInputSuppressed {
            return evaluateSuppressedTap(type: type, event: event, snap: snap)
        }

        switch type {
        case .mouseMoved:
            let location = ScreenCoordinateSpace.toAppKit(point: event.location)
            let modifiersRawValue = event.flags.rawValue
            let windowId = MouseEventHandler.eventWindowIdUnderPointer(event)
            EventIntake.post(.mouseMoved(
                location: location,
                modifiersRawValue: modifiersRawValue,
                windowIdUnderPointer: windowId
            ))
            return event

        case .leftMouseDown,
             .leftMouseDragged,
             .leftMouseUp:
            return evaluateLeftMouse(type: type, event: event, snap: snap)

        case .rightMouseDown,
             .rightMouseDragged,
             .rightMouseUp:
            return evaluateRightMouse(type: type, event: event, snap: snap)

        case .otherMouseDown,
             .otherMouseDragged,
             .otherMouseUp:
            return evaluateOtherMouse(type: type, event: event, snap: snap)

        case .scrollWheel:
            return evaluateScrollWheel(event: event, snap: snap)

        default:
            return event
        }
    }

    private nonisolated func evaluateSuppressedTap(
        type: CGEventType,
        event: CGEvent,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        switch type {
        case .leftMouseUp:
            if snap.activeCapture?.isMove == true {
                releaseLeftMovePress(at: ScreenCoordinateSpace.toAppKit(point: event.location))
                return nil
            }
            if let capture = snap.activeCapture, capture.button == .left {
                releaseSuppressedCapture(capture, at: ScreenCoordinateSpace.toAppKit(point: event.location))
            }
            return event
        case .leftMouseDragged:
            return snap.activeCapture?.isMove == true ? nil : event
        case .rightMouseUp:
            if snap.ownsRightResizePress {
                releaseRightResizePress(at: ScreenCoordinateSpace.toAppKit(point: event.location))
                return nil
            }
            if let capture = snap.activeCapture, capture.button == .right {
                releaseSuppressedCapture(capture, at: ScreenCoordinateSpace.toAppKit(point: event.location))
            }
            return event
        case .rightMouseDragged:
            return snap.ownsRightResizePress ? nil : event
        default:
            return event
        }
    }

    private nonisolated func evaluateLeftMouse(
        type: CGEventType,
        event: CGEvent,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        let location = ScreenCoordinateSpace.toAppKit(point: event.location)
        switch type {
        case .leftMouseDown:
            return evaluateLeftMouseDown(event, location: location, snap: snap)
        case .leftMouseDragged:
            guard snap.activeCapture?.button == .left else {
                EventIntake.post(.mouseDragged(button: .left, location: location))
                return event
            }
            if snap.activeCapture?.isMove == true {
                EventIntake.post(.modifierMouseMove(location, released: false))
                return nil
            }
            return forwardCapturedDrag(event, type: type, location: location, buttonNumber: 0)
        case .leftMouseUp:
            guard snap.activeCapture?.button == .left else {
                EventIntake.post(.leftMouseUp(location: location))
                return event
            }
            if snap.activeCapture?.isMove == true {
                releaseLeftMovePress(at: location)
                return nil
            }
            let suppress = evaluateAuthoritativeTapOnMain(
                type: type, location: location, modifiers: event.flags, buttonNumber: 0, scrollPayload: nil
            )
            return suppress ? nil : event
        default:
            return event
        }
    }

    private nonisolated func evaluateRightMouse(
        type: CGEventType,
        event: CGEvent,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        let location = ScreenCoordinateSpace.toAppKit(point: event.location)
        let flags = event.flags
        switch type {
        case .rightMouseDown:
            if !snap.rightResizeModifier.isEmpty,
               MouseEventHandler.modifierFlagsMatch(flags, required: snap.rightResizeModifier),
               evaluateAuthoritativeTapOnMain(
                   type: type, location: location, modifiers: flags, buttonNumber: 1, scrollPayload: nil,
                   windowIdUnderPointer: MouseEventHandler.eventWindowIdUnderPointer(event)
               )
            {
                return nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = MouseEventHandler._instance?.receiveTapMouseDown(
                        at: location,
                        modifiers: flags,
                        button: .right
                    )
                }
            }
            return event
        case .rightMouseDragged:
            if snap.ownsRightResizePress {
                EventIntake.post(.modifierMouseResizeDragged(location))
                return nil
            }
            EventIntake.post(.mouseDragged(button: .right, location: location))
            return event
        case .rightMouseUp:
            if snap.ownsRightResizePress {
                releaseRightResizePress(at: location)
                return nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MouseEventHandler._instance?.receiveTapMouseUp(at: location, button: .right)
                }
            }
            return event
        default:
            return event
        }
    }

    nonisolated func clearLeftMovePress() {
        updateFilterSnapshot {
            if $0.activeCapture == .leftMove { $0.activeCapture = nil }
        }
    }

    private nonisolated func releaseLeftMovePress(at location: CGPoint) {
        clearLeftMovePress()
        EventIntake.post(.modifierMouseMove(location, released: true))
    }

    private nonisolated func releaseSuppressedCapture(_ capture: TapFilterSnapshot.Capture, at location: CGPoint) {
        updateFilterSnapshot {
            if $0.activeCapture == capture { $0.activeCapture = nil }
        }
        let button = capture.button
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                MouseEventHandler._instance?.receiveTapMouseUp(at: location, button: button)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MouseEventHandler._instance?.receiveTapMouseUp(at: location, button: button)
                }
            }
        }
    }

    nonisolated func clearRightResizePress() {
        updateFilterSnapshot { $0.ownsRightResizePress = false }
    }

    nonisolated func clearTransientPressState() {
        updateFilterSnapshot { snapshot in
            snapshot.ownsRightResizePress = false
            snapshot.fusionDoubleClickArmedAt = nil
        }
    }

    private nonisolated func releaseRightResizePress(at location: CGPoint) {
        clearRightResizePress()
        EventIntake.post(.modifierMouseResizeReleased(location))
    }

    private nonisolated func evaluateOtherMouse(
        type: CGEventType,
        event: CGEvent,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        guard MouseButtonBinding.supportedButtons.contains(button),
              snap.claimedOtherButtonMask & (UInt32(1) << button) != 0
        else {
            return event
        }
        let location = ScreenCoordinateSpace.toAppKit(point: event.location)
        let suppress = evaluateAuthoritativeTapOnMain(
            type: type, location: location, modifiers: event.flags, buttonNumber: button, scrollPayload: nil
        )
        return suppress ? nil : event
    }

    private nonisolated func evaluateScrollWheel(
        event: CGEvent,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        let momentumPhase = UInt32(event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        let phase = UInt32(event.getIntegerValueField(.scrollWheelEventScrollPhase))
        let isTrackpad = momentumPhase != 0 || phase != 0
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let location = ScreenCoordinateSpace.toAppKit(point: event.location)
        let flags = event.flags

        if !isTrackpad {
            let isModified = !snap.scrollModifier.isEmpty
                && MouseEventHandler.mouseWheelModifiersMatch(flags, required: snap.scrollModifier)
            let minFingers = max(1, snap.minGestureFingers)
            let isContinuousGestureCandidate = isContinuous
                && (snap.gestureActiveOrLatched || currentTouchCount() >= minFingers)
            guard isModified || isContinuousGestureCandidate else {
                let payload = MouseEventHandler.scrollPayload(event, at: location, modifiersRawValue: flags.rawValue)
                EventIntake.post(.mouseScroll(payload.payload))
                return event
            }
            let payload = MouseEventHandler.scrollPayload(event, at: location, modifiersRawValue: flags.rawValue)
            let suppress = evaluateAuthoritativeTapOnMain(
                type: .scrollWheel, location: location, modifiers: flags, buttonNumber: 0, scrollPayload: payload
            )
            return suppress ? nil : event
        }

        let touches = currentTouchCount()
        let isGestureCandidate = snap.gestureActiveOrLatched || touches >= max(1, snap.minGestureFingers)
        guard isGestureCandidate else {
            return event
        }
        let payload = MouseEventHandler.scrollPayload(event, at: location, modifiersRawValue: flags.rawValue)
        let suppress = evaluateAuthoritativeTapOnMain(
            type: .scrollWheel, location: location, modifiers: flags, buttonNumber: 0, scrollPayload: payload
        )
        return suppress ? nil : event
    }

    private nonisolated func evaluateAuthoritativeTapOnMain(
        type: CGEventType,
        location: CGPoint,
        modifiers: CGEventFlags,
        buttonNumber: Int64,
        scrollPayload: (payload: MouseScrollIntake, traceMetadata: TrackpadScrollTrace.ScrollMetadata?)?,
        clickCount: Int64 = 1,
        windowIdUnderPointer: Int? = nil
    ) -> Bool {
        evaluateOnMain {
            MouseEventHandler._instance?.dispatchAuthoritativeTap(
                type: type,
                location: location,
                modifiers: modifiers,
                buttonNumber: buttonNumber,
                scrollPayload: scrollPayload,
                clickCount: clickCount,
                windowIdUnderPointer: windowIdUnderPointer
            ) ?? false
        }
    }

    private nonisolated func evaluateOnMain(_ action: @MainActor @Sendable () -> Bool) -> Bool {
        if Thread.isMainThread { return MainActor.assumeIsolated(action) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(action) }
    }

    private nonisolated func captureModifierMove(
        at location: CGPoint, modifiers: CGEventFlags, windowId: Int?
    ) -> Bool {
        evaluateOnMain {
            guard let handler = MouseEventHandler._instance else { return false }
            if handler.isCapturingPerformance { handler.recordCGEvent(.leftMouseDown) }
            return handler.beginModifierMouseInteraction(
                .left, at: location, modifiers: modifiers, windowIdUnderPointer: windowId
            )
        }
    }
}

extension InputTapThread {
    nonisolated func evaluateLeftMouseDown(
        at location: CGPoint,
        modifiers: CGEventFlags,
        timestamp: CGEventTimestamp,
        clickCount: Int64 = 1,
        snapshot: TapFilterSnapshot,
        scriptGeometryWindowID: UInt32 = 0,
        captureWindowFrames: () -> [WindowToken: CGRect]
    ) {
        let needsNativeResizeBaseline = snapshot.capturesNativeResizeBaseline
            && modifiers.isDisjoint(with: MouseEventHandler.relevantModifierFlags.subtracting(.maskAlternate))
        let windowServerFrames = needsNativeResizeBaseline ? captureWindowFrames() : [:]
        EventIntake.post(.leftMouseDown(.init(
            location: location,
            modifiers: modifiers,
            timestamp: timestamp,
            windowServerFrames: windowServerFrames,
            clickCount: clickCount,
            scriptGeometryGeneration: snapshot.scriptGeometryGeneration,
            scriptGeometryWindowID: scriptGeometryWindowID
        )))
    }

    private nonisolated static func captureWindowFrames() -> [WindowToken: CGRect] {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return [:] }
        var frames: [WindowToken: CGRect] = [:]
        frames.reserveCapacity(windows.count)
        for window in windows {
            guard let windowId = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            frames[WindowToken(pid: pid, windowId: windowId)] = frame
        }
        return frames
    }

    private nonisolated func evaluateLeftMouseDown(
        _ event: CGEvent,
        location: CGPoint,
        snap: TapFilterSnapshot
    ) -> CGEvent? {
        let flags = event.flags
        let clickCount = event.getIntegerValueField(.mouseEventClickState)
        if let press = snap.leftPress {
            if !press.move.isEmpty, MouseEventHandler.modifierFlagsMatch(flags, required: press.move),
               captureModifierMove(
                   at: location, modifiers: flags, windowId: MouseEventHandler.eventWindowIdUnderPointer(event)
               )
            {
                updateFilterSnapshot {
                    $0.activeCapture = .leftMove
                    $0.fusionDoubleClickArmedAt = nil
                }
                return nil
            }
            if MouseEventHandler.asksAboutFusionDoubleClick(
                clickCount: clickCount, flags: flags, armedAt: press.armedAt, location: location
            ) {
                let suppress = evaluateAuthoritativeTapOnMain(
                    type: .leftMouseDown, location: location, modifiers: flags, buttonNumber: 0, scrollPayload: nil,
                    clickCount: clickCount
                )
                return suppress ? nil : event
            }
        }
        let scriptGeometryWindowID: UInt32 = if snap.scriptGeometryGeneration != 0,
                                                let id = MouseEventHandler.eventWindowIdUnderPointer(event)
        {
            UInt32(id)
        } else {
            0
        }
        evaluateLeftMouseDown(
            at: location,
            modifiers: flags,
            timestamp: event.timestamp,
            clickCount: clickCount,
            snapshot: snap,
            scriptGeometryWindowID: scriptGeometryWindowID,
            captureWindowFrames: Self.captureWindowFrames
        )
        return event
    }

    private nonisolated func forwardCapturedDrag(
        _ event: CGEvent,
        type: CGEventType,
        location: CGPoint,
        buttonNumber: Int64
    ) -> CGEvent? {
        let flags = event.flags
        guard !Thread.isMainThread else {
            let suppress = evaluateAuthoritativeTapOnMain(
                type: type, location: location, modifiers: flags, buttonNumber: buttonNumber, scrollPayload: nil
            )
            return suppress ? nil : event
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                _ = MouseEventHandler._instance?.dispatchAuthoritativeTap(
                    type: type, location: location, modifiers: flags, buttonNumber: buttonNumber, scrollPayload: nil
                )
            }
        }
        return nil
    }
}

extension InputTapThread {
    var touchCountProvider: (@Sendable () -> Int)? {
        get { touchCountLock.withLock { $0.provider } }
        set {
            touchCountLock.withLock { box in
                box.provider = newValue
                if newValue != nil {
                    box.hasInstalledProvider = true
                }
            }
        }
    }

    nonisolated func clearTouchCountProvider() {
        touchCountLock.withLock { box in
            box.provider = nil
            box.hasInstalledProvider = false
        }
    }

    private nonisolated func currentTouchCount() -> Int {
        let box = touchCountLock.withLock { $0 }
        if let provider = box.provider {
            return provider()
        }
        if box.hasInstalledProvider {
            return MultitouchGestureSource.shared?.rawFrameMailbox.activePhysicalFingerCount ?? 0
        }
        return 0
    }
}
