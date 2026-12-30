// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

extension AXWindowService {
    struct FrameWriteOptions {
        let currentFrameHint: CGRect?
        let components: AXFrameComponents
        let verify: Bool
        let messenger: AXFrameMessenger
    }

    private struct FrameAttributeWrites {
        var sizeError: AXError = .success
        var positionError: AXError = .success
        var timedOut = false
    }

    private enum FrameWriteAttribute {
        case size
        case position
    }

    static func frameWriteOrder(
        currentFrame: CGRect?,
        targetFrame: CGRect,
        canSkipMatchingSize: Bool = false
    ) -> AXFrameWriteOrder {
        guard let currentFrame else {
            return .sizeThenPosition
        }
        if canSkipMatchingSize, currentFrame.size == targetFrame.size {
            return .positionWithMatchingSize
        }
        if targetFrame.width > currentFrame.width + 0.5 || targetFrame.height > currentFrame.height + 0.5 {
            return .positionThenSize
        }
        return .sizeThenPosition
    }

    static func setFrame(
        _ window: AXWindowRef,
        frame: CGRect,
        currentFrameHint: CGRect? = nil,
        components: AXFrameComponents = .all,
        verify: Bool = true,
        messenger: AXFrameMessenger = .unbounded
    ) -> AXFrameWriteResult {
        setFrame(
            window,
            frame: frame,
            options: FrameWriteOptions(
                currentFrameHint: currentFrameHint, components: components, verify: verify, messenger: messenger
            ),
            timing: nil
        )
    }

    static func setFrame(
        _ window: AXWindowRef,
        frame: CGRect,
        options: FrameWriteOptions,
        isInvalidated: () -> Bool = { false }
    ) -> AXFrameWriteResult {
        setFrame(window, frame: frame, options: options, timing: nil, isInvalidated: isInvalidated)
    }

    private static func resolveCurrentFrame(
        for window: AXWindowRef,
        options: FrameWriteOptions,
        timing: UnsafeMutablePointer<AXFrameSetterTiming>?
    ) -> (frame: CGRect?, timedOut: Bool) {
        guard options.components == .all, options.currentFrameHint == nil else {
            return (options.currentFrameHint, false)
        }
        let start = timing == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        let preRead = options.messenger.frame(of: window)
        if let timing { timing.pointee.preReadNs = elapsedNanoseconds(since: start) }
        return (preRead.value, preRead.timedOut)
    }

    private static func setFrame(
        _ window: AXWindowRef,
        frame: CGRect,
        options: FrameWriteOptions,
        timing: UnsafeMutablePointer<AXFrameSetterTiming>?,
        isInvalidated: () -> Bool = { false }
    ) -> AXFrameWriteResult {
        let components = options.components
        precondition(!components.isEmpty)
        let preRead = resolveCurrentFrame(for: window, options: options, timing: timing)
        guard !preRead.timedOut else { return timedOutBeforeWrite }
        let currentFrame = preRead.frame
        if isInvalidated() {
            return .skipped(
                targetFrame: frame, currentFrameHint: currentFrame, failureReason: .cancelled, components: components
            )
        }
        let canSkipMatchingSize = !options.verify && options.currentFrameHint == nil
        let writeOrder = components == .all
            ? frameWriteOrder(currentFrame: currentFrame, targetFrame: frame, canSkipMatchingSize: canSkipMatchingSize)
            : .sizeThenPosition
        let axFrame = convertToAX(frame)
        guard let values = makeFrameAXValues(
            axFrame: axFrame,
            components: components,
            writeOrder: writeOrder
        ) else {
            return .skipped(
                targetFrame: frame,
                currentFrameHint: options.currentFrameHint,
                failureReason: .valueCreationFailed,
                components: components
            )
        }

        let writes = setFrameAttributes(
            window,
            values: values,
            order: writeOrder,
            options: options,
            timing: timing,
            isInvalidated: isInvalidated
        )
        let readback = verifyFrameWrite(
            for: window, writes: writes, options: options, timing: timing, isInvalidated: isInvalidated
        )
        let failureReason = writes.timedOut || readback.timedOut ? .timedOut : frameWriteFailure(
            errors: (writes.sizeError, writes.positionError), observedFrame: readback.value, frame: frame,
            options: options
        )

        return AXFrameWriteResult(
            observedFrame: readback.value,
            writeOrder: writeOrder,
            sizeError: writes.sizeError,
            positionError: writes.positionError,
            failureReason: failureReason,
            components: components
        )
    }

    private static func verifyFrameWrite(
        for window: AXWindowRef,
        writes: FrameAttributeWrites,
        options: FrameWriteOptions,
        timing: UnsafeMutablePointer<AXFrameSetterTiming>?,
        isInvalidated: () -> Bool
    ) -> (value: CGRect?, timedOut: Bool) {
        let shouldVerify = options.verify && !isInvalidated()
            && !isFatalWriteError(writes.sizeError) && !isFatalWriteError(writes.positionError)
        guard shouldVerify else { return (value: nil, timedOut: false) }
        let start = timing == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        let readback = options.messenger.frame(of: window)
        if let timing { timing.pointee.verificationNs = elapsedNanoseconds(since: start) }
        return readback
    }

    private static func makeFrameAXValues(
        axFrame: CGRect,
        components: AXFrameComponents,
        writeOrder: AXFrameWriteOrder
    ) -> (size: AXValue?, position: AXValue?)? {
        var position = CGPoint(x: axFrame.origin.x, y: axFrame.origin.y)
        var size = CGSize(width: axFrame.size.width, height: axFrame.size.height)
        let positionValue = components.contains(.position) ? AXValueCreate(.cgPoint, &position) : nil
        let writesSize = components.contains(.size) && writeOrder != .positionWithMatchingSize
        let sizeValue = writesSize ? AXValueCreate(.cgSize, &size) : nil
        guard !components.contains(.position) || positionValue != nil,
              !writesSize || sizeValue != nil
        else { return nil }
        return (sizeValue, positionValue)
    }

    static let timedOutBeforeWrite = AXFrameWriteResult(
        observedFrame: nil,
        writeOrder: .sizeThenPosition,
        sizeError: .cannotComplete,
        positionError: .cannotComplete,
        failureReason: .timedOut
    )

    static func setFrameTraced(
        _ window: AXWindowRef,
        frame: CGRect,
        currentFrameHint: CGRect? = nil,
        components: AXFrameComponents = .all,
        verify: Bool = true,
        messenger: AXFrameMessenger = .unbounded
    ) -> (result: AXFrameWriteResult, timing: AXFrameSetterTiming) {
        setFrameTraced(
            window,
            frame: frame,
            options: FrameWriteOptions(
                currentFrameHint: currentFrameHint, components: components, verify: verify, messenger: messenger
            )
        )
    }

    static func setFrameTraced(
        _ window: AXWindowRef,
        frame: CGRect,
        options: FrameWriteOptions,
        isInvalidated: () -> Bool = { false }
    ) -> (result: AXFrameWriteResult, timing: AXFrameSetterTiming) {
        var timing = AXFrameSetterTiming()
        let result = withUnsafeMutablePointer(to: &timing) { pointer in
            setFrame(window, frame: frame, options: options, timing: pointer, isInvalidated: isInvalidated)
        }
        return (result, timing)
    }

    private static func frameWriteFailure(
        errors: (size: AXError, position: AXError),
        observedFrame: CGRect?,
        frame: CGRect,
        options: FrameWriteOptions
    ) -> AXFrameWriteFailureReason? {
        if errors.size != .success {
            mapFrameWriteFailure(errors.size, attribute: .size)
        } else if errors.position != .success {
            mapFrameWriteFailure(errors.position, attribute: .position)
        } else if !options.verify {
            nil
        } else if let observedFrame {
            axFrameMatches(observedFrame, target: frame, components: options.components) ? nil : .verificationMismatch
        } else {
            .readbackFailed
        }
    }

    private static func setFrameAttributes(
        _ window: AXWindowRef,
        values: (size: AXValue?, position: AXValue?),
        order: AXFrameWriteOrder,
        options: FrameWriteOptions,
        timing: UnsafeMutablePointer<AXFrameSetterTiming>?,
        isInvalidated: () -> Bool = { false }
    ) -> FrameAttributeWrites {
        let messenger = options.messenger
        var writes = FrameAttributeWrites()

        func setSize() {
            guard let sizeValue = values.size else { return }
            let start = timing == nil ? 0 : DispatchTime.now().uptimeNanoseconds
            let write = messenger.write(sizeValue, to: kAXSizeAttribute as CFString, of: window.element)
            if let timing {
                timing.pointee.sizeNs = elapsedNanoseconds(since: start)
            }
            writes.sizeError = write.error
            writes.timedOut = writes.timedOut || write.timedOut
        }

        func setPosition() {
            guard let positionValue = values.position else { return }
            let start = timing == nil ? 0 : DispatchTime.now().uptimeNanoseconds
            let write = messenger.write(positionValue, to: kAXPositionAttribute as CFString, of: window.element)
            if let timing {
                timing.pointee.positionNs = elapsedNanoseconds(since: start)
            }
            writes.positionError = write.error
            writes.timedOut = writes.timedOut || write.timedOut
        }

        switch order {
        case .positionWithMatchingSize:
            setPosition()
        case .sizeThenPosition:
            setSize()
            if !isFatalWriteError(writes.sizeError), !isInvalidated() {
                setPosition()
            }
        case .positionThenSize:
            setPosition()
            if !isFatalWriteError(writes.positionError), !isInvalidated() {
                setSize()
            }
        }

        return writes
    }

    private static func isFatalWriteError(_ error: AXError) -> Bool {
        error == .invalidUIElement || error == .cannotComplete
    }

    private static func elapsedNanoseconds(since start: UInt64) -> UInt64 {
        let end = DispatchTime.now().uptimeNanoseconds
        return end >= start ? end - start : 0
    }

    private static func convertToAX(_ rect: CGRect) -> CGRect {
        ScreenCoordinateSpace.toWindowServer(rect: rect)
    }

    private static func mapFrameWriteFailure(
        _ error: AXError,
        attribute: FrameWriteAttribute
    ) -> AXFrameWriteFailureReason {
        if error == .invalidUIElement || error == .cannotComplete {
            return .staleElement
        }

        return switch attribute {
        case .size:
            .sizeWriteFailed(error)
        case .position:
            .positionWriteFailed(error)
        }
    }
}
