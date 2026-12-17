// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization

final class OverviewPreviewStream: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private struct State {
        var active = true
        var scheduled = false
        var pending: OverviewPreviewFrame?
    }

    private let state = Mutex(State())
    private let onReady: @Sendable () -> Void
    private let onFailure: @Sendable () -> Void

    init(onReady: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.onReady = onReady
        self.onFailure = onFailure
    }

    func offer(_ frame: OverviewPreviewFrame) {
        let schedule = state.withLock { value in
            guard value.active else { return false }
            value.pending = frame
            guard !value.scheduled else { return false }
            value.scheduled = true
            return true
        }
        if schedule { onReady() }
    }

    func take() -> OverviewPreviewFrame? {
        state.withLock { value in
            let frame = value.pending
            value.pending = nil
            value.scheduled = false
            return frame
        }
    }

    func invalidate() {
        state.withLock { value in
            value.active = false
            value.pending = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
              as? [[SCStreamFrameInfo: Any]],
              let metadata = attachments.first,
              let status = metadata[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        let contentRect: CGRect?
        if let dictionary = metadata[.contentRect] as? [String: Any] {
            contentRect = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        } else {
            contentRect = metadata[.contentRect] as? CGRect
        }
        let scaleFactor = (metadata[.scaleFactor] as? NSNumber)?.doubleValue ?? 1
        guard let frame = OverviewPreviewFrame(
            pixelBuffer: pixelBuffer,
            contentRect: contentRect,
            scaleFactor: scaleFactor
        ) else { return }
        offer(frame)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        invalidate()
        onFailure()
    }
}

enum PreviewCaptureFormat {
    static func configure(_ config: SCStreamConfiguration) {
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.captureDynamicRange = .SDR
        config.colorSpaceName = CGColorSpace.sRGB
        config.backgroundColor = .clear
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
    }
}

@MainActor
protocol OverviewPreviewStreamControl: AnyObject {
    func start() async throws
    func stop()
}

final class OneShotStartContinuation: Sendable {
    private let state: Mutex<CheckedContinuation<Void, any Error>?>

    init(_ continuation: CheckedContinuation<Void, any Error>) {
        state = Mutex(continuation)
    }

    deinit {
        resume(throwing: CancellationError())
    }

    func resume(with error: (any Error)?) {
        if let error {
            resume(throwing: error)
        } else {
            resume()
        }
    }

    func resume() {
        let continuation = state.withLock { slot in
            let current = slot
            slot = nil
            return current
        }
        continuation?.resume()
    }

    func resume(throwing error: any Error) {
        let continuation = state.withLock { slot in
            let current = slot
            slot = nil
            return current
        }
        continuation?.resume(throwing: error)
    }
}

@MainActor
final class OverviewNativePreviewStream: OverviewPreviewStreamControl {
    private enum State {
        case idle
        case starting(stopRequested: Bool)
        case running
        case stopped
    }

    private let stream: SCStream
    private let gate: ScreenCaptureStreamGate
    private var state = State.idle

    convenience init(window: SCWindow, request: OverviewPreviewRequest, output: OverviewPreviewStream) throws {
        try self.init(window: window, pixelWidth: request.pixelWidth, pixelHeight: request.pixelHeight, output: output)
    }

    init(
        window: SCWindow,
        pixelWidth: Int,
        pixelHeight: Int,
        output: OverviewPreviewStream,
        gate: ScreenCaptureStreamGate = .shared
    ) throws {
        self.gate = gate
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        PreviewCaptureFormat.configure(config)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        config.queueDepth = 3
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window),
            configuration: config,
            delegate: output
        )
        try stream.addStreamOutput(
            output,
            type: .screen,
            sampleHandlerQueue: DispatchQueue(label: "app.omniwm.overview.preview")
        )
    }

    func start() async throws {
        guard case .idle = state else { throw CancellationError() }
        state = .starting(stopRequested: false)
        do {
            try await gate.start { [stream] in
                try await Self.awaitStart { completion in
                    stream.startCapture { error in
                        completion(error)
                    }
                }
            }
        } catch {
            state = .stopped
            throw error
        }
        var stopRequested = false
        if case .starting(stopRequested: true) = state { stopRequested = true }
        state = .running
        guard !stopRequested, !gate.isClosed else {
            stop()
            throw CancellationError()
        }
        gate.register(self) { [weak self] in self?.stop() }
    }

    // Wraps a ScreenCaptureKit-style start callback in a one-shot box whose deinit resumes with
    // CancellationError if the framework drops the completion block without invoking it.
    static func awaitStart(
        _ begin: (@escaping @Sendable ((any Error)?) -> Void) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let box = OneShotStartContinuation(continuation)
            begin { error in
                box.resume(with: error)
            }
        }
    }

    // SCStreamError -3808 (attemptToStopStreamState) means the stream was not running, and
    // -3817 (userStopped) means it already ended. Both are a normal end, not a failure.
    nonisolated static func isStopFailure(_ error: (any Error)?) -> Bool {
        guard let error else { return false }
        switch (error as? SCStreamError)?.code {
        case .attemptToStopStreamState,
             .userStopped:
            return false
        default:
            return true
        }
    }

    func stop() {
        switch state {
        case .idle:
            state = .stopped
        case .starting:
            state = .starting(stopRequested: true)
        case .running:
            state = .stopped
            gate.unregister(self)
            gate.beginCall()
            stream.stopCapture { [self] error in
                if Self.isStopFailure(error) {
                    FallbackFiringRecorder.shared.note(.capture, "overviewStreamStopException")
                }
                Task { @MainActor in self.gate.endCall() }
            }
        case .stopped:
            return
        }
    }
}
