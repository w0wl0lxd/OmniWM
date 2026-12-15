// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import Synchronization
import UniformTypeIdentifiers

actor ShellThumbnailProducer {
    struct Generator: Sendable {
        var generate: @Sendable (
            QLThumbnailGenerator.Request,
            @escaping @Sendable (QLThumbnailRepresentation?, (any Error)?) -> Void
        ) -> Void
        var cancel: @Sendable (QLThumbnailGenerator.Request) -> Void

        static let live = Generator(
            generate: { request, completion in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request, completion: completion)
            },
            cancel: { request in
                QLThumbnailGenerator.shared.cancel(request)
            }
        )
    }

    private struct PendingRequest {
        let request: QLThumbnailGenerator.Request
        let continuation: CheckedContinuation<CGImage, any Error>
    }

    private let queue = DispatchSerialQueue(label: "com.barut.OmniWM.shell.thumbnails.decode", qos: .utility)
    private let generator: Generator
    private var requests: [UUID: PendingRequest] = [:]
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(generator: Generator = .live) {
        self.generator = generator
    }

    func produce(_ source: ShellResourceStore.ThumbnailSource, request: ShellThumbnailRequest) async throws -> CGImage {
        try Task.checkCancellation()
        if let image = decodeImageIO(source.file, pixels: request.pixels) {
            try Task.checkCancellation()
            return image
        }
        return try await generateQuickLook(source, request: request)
    }

    private func decodeImageIO(_ file: URL, pixels: Int) -> CGImage? {
        guard let imageSource = CGImageSourceCreateWithURL(
            file as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary)
    }

    private func generateQuickLook(
        _ source: ShellResourceStore.ThumbnailSource,
        request: ShellThumbnailRequest
    ) async throws -> CGImage {
        let id = UUID()
        let cancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled || cancelled.withLock({ $0 }) {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let points = Double(request.pixels) / request.scale
                let thumbnail = QLThumbnailGenerator.Request(
                    fileAt: source.file, size: CGSize(width: points, height: points), scale: request.scale,
                    representationTypes: [.thumbnail, .icon]
                )
                thumbnail.contentType = UTType(source.uti)
                requests[id] = PendingRequest(request: thumbnail, continuation: continuation)
                if Task.isCancelled || cancelled.withLock({ $0 }) {
                    if let pending = requests.removeValue(forKey: id) {
                        pending.continuation.resume(throwing: CancellationError())
                    }
                    return
                }
                generator.generate(thumbnail) { [self] representation, error in
                    let result: Result<CGImage, ShellResourceFailure>
                    if let representation { result = .success(representation.cgImage) }
                    else {
                        result = .failure(ShellResourceFailure(error?.localizedDescription ?? "thumbnail unavailable"))
                    }
                    Task { await self.finish(id, result: result) }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let pending = requests.removeValue(forKey: id) else { return }
        generator.cancel(pending.request)
        pending.continuation.resume(throwing: CancellationError())
    }

    private func finish(_ id: UUID, result: Result<CGImage, ShellResourceFailure>) {
        guard let pending = requests.removeValue(forKey: id) else { return }
        pending.continuation.resume(with: result.mapError { $0 as any Error })
    }
}
