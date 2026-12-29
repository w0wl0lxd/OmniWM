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

    deinit {
        stop()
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

    nonisolated func currentTouchCount() -> Int {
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
