// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import os
import Synchronization

private struct ShellWallpaperRecordState: Sendable {
    var generation: UInt64 = 0
    var scheme: ShellWallpaperScheme?
    var written: ShellWallpaperPalette.StillWallpaper?
    var unreadable: ShellWallpaperPalette.StillWallpaper?
    var pixels: [UInt32]?
}

private struct StillRefreshContext {
    let aerial: Bool
    let onlyIfChanged: Bool
    let scheme: ShellWallpaperScheme
    let destination: URL
    let record: ShellWallpaperRecord
    let lifetime: OSAllocatedUnfairLock<Bool>
    let read: (URL) -> CGImage?
    let capture: (Bool, URL?) -> Void
    let updateRecheck: (Bool) -> Void
    let publish: () -> Void
}

private final class ShellWallpaperRecord: Sendable {
    let state = Mutex(ShellWallpaperRecordState())

    func readStill(_ still: ShellWallpaperPalette.StillWallpaper, using read: (URL) -> CGImage?) -> CGImage? {
        let image = read(still.url)
        let shouldLog = state.withLock { state in
            let log = image == nil && state.unreadable != still
            state.unreadable = image == nil ? still : nil
            return log
        }
        if shouldLog {
            Log.shell.error("Failed to read the wallpaper file for the wallpaper palette")
        }
        return image
    }
}

@MainActor
final class ShellWallpaperPaletteWriter {
    typealias Lookup = @Sendable () -> ShellWallpaperPalette.Source
    typealias CaptureImage = @MainActor (Bool, ShellWallpaperPalette.FileFallback) -> ShellWallpaperPalette.ScreenImage?
    typealias Perform = @Sendable (@escaping @Sendable () -> Void) -> Void
    typealias Deliver = @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

    nonisolated static let store = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store", isDirectory: true)
    static let recheckInterval: TimeInterval = 60
    private nonisolated static let queue = DispatchQueue(label: "com.barut.OmniWM.shell.wallpaper", qos: .utility)

    private let destination: URL
    private let source: @MainActor () -> Lookup
    private let read: @Sendable (URL) -> CGImage?
    private let image: CaptureImage
    private let perform: Perform
    private let deliver: Deliver
    private let onFailure: @MainActor (String) -> Void
    private var observation: ShellDirectoryObservation?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var scheme: ShellWallpaperScheme
    private var recheck: DispatchSourceTimer?
    private var needsRecheck = true
    private var paused = false
    private let record = ShellWallpaperRecord()
    private var refreshLifetime: OSAllocatedUnfairLock<Bool>?
    var onWrite: (@MainActor () -> Void)?

    var isRechecking: Bool {
        recheck != nil
    }

    init(
        destination: URL,
        scheme: ShellWallpaperScheme,
        source: @escaping @MainActor () -> Lookup = {
            let probe = ShellWallpaperPalette.stillProbe(for: CGMainDisplayID())
            return { ShellWallpaperPalette.source(probe, store: ShellWallpaperPalette.storeIndex()) }
        },
        read: @escaping @Sendable (URL) -> CGImage? = { ShellWallpaperPalette.read($0) },
        image: @escaping CaptureImage = { aerial, fileFallback in
            ShellWallpaperPalette.screenImage(for: CGMainDisplayID(), aerial: aerial, fileFallback: fileFallback)
        },
        perform: @escaping Perform = ShellWallpaperPaletteWriter.performOnWriterQueue,
        deliver: @escaping Deliver = ShellWallpaperPaletteWriter.deliverOnMain,
        onFailure: @escaping @MainActor (String) -> Void
    ) {
        self.destination = destination
        self.scheme = scheme
        self.source = source
        self.read = read
        self.image = image
        self.perform = perform
        self.deliver = deliver
        self.onFailure = onFailure
    }

    isolated deinit {
        stop()
    }

    nonisolated static func performOnWriterQueue(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    nonisolated static func deliverOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated(work)
        }
    }

    func start() {
        guard observation == nil else { return }
        observation = ShellDirectoryObservation { [weak self] in
            self?.watchStore()
            self?.refresh()
        }
        watchStore()
        observers = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)
        ].map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        } + [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification, false)
        ].map { center, name, asleep in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(asleep) }
            })
        }
        needsRecheck = true
        startRecheckTimer()
        refreshLifetime = OSAllocatedUnfairLock(initialState: true)
        refresh()
    }

    func setPaused(_ isPaused: Bool) {
        guard paused != isPaused else { return }
        paused = isPaused
        guard observation != nil else { return }
        if paused {
            stopRecheckTimer()
        } else {
            if needsRecheck {
                startRecheckTimer()
            }
            refreshIfChanged()
        }
    }

    private func setNeedsRecheck(_ required: Bool, generation: UInt64) {
        guard observation != nil, record.state.withLock({ $0.generation == generation }) else { return }
        needsRecheck = required
        if required {
            startRecheckTimer()
        } else {
            stopRecheckTimer()
        }
    }

    private func startRecheckTimer() {
        guard !paused, needsRecheck, recheck == nil else { return }
        let recheck = DispatchSource.makeTimerSource(queue: .main)
        recheck.schedule(
            deadline: .now() + Self.recheckInterval,
            repeating: Self.recheckInterval,
            leeway: .milliseconds(Int(Self.recheckInterval * 100))
        )
        recheck.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshIfChanged() }
        }
        recheck.resume()
        self.recheck = recheck
    }

    private func stopRecheckTimer() {
        recheck?.cancel()
        recheck = nil
    }

    func setScheme(_ next: ShellWallpaperScheme) {
        guard next != scheme else { return }
        scheme = next
        refresh()
    }

    func stop() {
        refreshLifetime?.withLock { $0 = false }
        refreshLifetime = nil
        paused = false
        needsRecheck = true
        observation?.cancel()
        observation = nil
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        observers = []
        stopRecheckTimer()
    }

    func refresh() {
        refresh(onlyIfChanged: false)
    }

    func refreshIfChanged() {
        refresh(onlyIfChanged: true)
    }
}

extension ShellWallpaperPaletteWriter {
    private func refresh(onlyIfChanged: Bool) {
        guard let refreshLifetime else { return }
        let lookup = source()
        let read = read
        let scheme = scheme
        let destination = destination
        let record = record
        let publish = writeNotification(for: refreshLifetime)
        let recheck = recheckUpdater(for: refreshLifetime)
        let captureUpdate = captureUpdater(onlyIfChanged: onlyIfChanged, for: refreshLifetime)
        perform {
            guard refreshLifetime.withLock({ $0 }) else { return }
            let generation = record.state.withLock { state in
                state.generation &+= 1
                return state.generation
            }
            let updateRecheck: @Sendable (Bool) -> Void = { required in
                recheck(required, generation)
            }
            let capture: @Sendable (Bool, URL?) -> Void = { aerial, fallbackFile in
                let fileFallback = Self.fileFallback(
                    aerial: aerial,
                    fallbackFile: fallbackFile,
                    destination: destination
                )
                captureUpdate(aerial, fileFallback, generation)
            }
            switch lookup() {
            case let .capture(aerial, fallbackFile):
                capture(aerial, fallbackFile)
            case let .still(still, aerial):
                Self.handleStill(still, context: StillRefreshContext(
                    aerial: aerial,
                    onlyIfChanged: onlyIfChanged,
                    scheme: scheme,
                    destination: destination,
                    record: record,
                    lifetime: refreshLifetime,
                    read: read,
                    capture: capture,
                    updateRecheck: updateRecheck,
                    publish: publish
                ))
            }
        }
    }

    private func recheckUpdater(for lifetime: OSAllocatedUnfairLock<Bool>) -> @Sendable (Bool, UInt64) -> Void {
        let deliver = deliver
        return { [weak self] required, generation in
            deliver {
                guard lifetime.withLock({ $0 }) else { return }
                self?.setNeedsRecheck(required, generation: generation)
            }
        }
    }

    private func captureUpdater(
        onlyIfChanged: Bool,
        for lifetime: OSAllocatedUnfairLock<Bool>
    ) -> @Sendable (Bool, ShellWallpaperPalette.FileFallback, UInt64) -> Void {
        let deliver = deliver
        return { [weak self] aerial, fileFallback, generation in
            deliver {
                guard lifetime.withLock({ $0 }) else { return }
                self?.setNeedsRecheck(true, generation: generation)
                self?.refreshImage(
                    onlyIfChanged: onlyIfChanged, aerial: aerial, fileFallback: fileFallback, generation: generation
                )
            }
        }
    }

    private nonisolated static func fileFallback(
        aerial: Bool,
        fallbackFile: URL?,
        destination: URL
    ) -> ShellWallpaperPalette.FileFallback {
        if aerial || exists(destination) {
            return .automatic
        }
        if let fallbackFile {
            return .file(fallbackFile)
        }
        return .appKit
    }

    private nonisolated static func handleStill(
        _ still: ShellWallpaperPalette.StillWallpaper,
        context: StillRefreshContext
    ) {
        let needsRead = context.record.state.withLock { state in
            still != state.written || state.unreadable == still || context.scheme != state.scheme
        } || !exists(context.destination)
        guard !context.onlyIfChanged || needsRead else {
            context.updateRecheck(false)
            return
        }
        guard let image = context.record.readStill(still, using: context.read) else {
            context.capture(context.aerial, nil)
            return
        }
        let pixels = ShellWallpaperPalette.pixels(of: image)
        guard context.lifetime.withLock({ $0 }),
              let changed = write(pixels: pixels, scheme: context.scheme, to: context.destination)
        else {
            context.updateRecheck(true)
            return
        }
        context.record.state.withLock { state in
            state.scheme = context.scheme
            state.written = still
            state.pixels = nil
        }
        context.updateRecheck(false)
        if changed { context.publish() }
    }

    private func refreshImage(
        onlyIfChanged: Bool, aerial: Bool, fileFallback: ShellWallpaperPalette.FileFallback, generation: UInt64
    ) {
        guard let refreshLifetime else { return }
        guard let sample = image(aerial, fileFallback) else {
            onFailure("The wallpaper palette keeps its last colors because the wallpaper image is unavailable")
            return
        }
        let pixels = ShellWallpaperPalette.pixels(of: sample.image)
        let onlyIfMissing = sample.onlyIfMissing
        let scheme = scheme
        let destination = destination
        let record = record
        let publish = writeNotification(for: refreshLifetime)
        perform {
            guard refreshLifetime.withLock({ $0 }) else { return }
            let shouldWrite = record.state.withLock { state in
                state.generation == generation
                    && (!onlyIfChanged || pixels != state.pixels || scheme != state.scheme)
            } || (record.state.withLock { $0.generation == generation } && !Self.exists(destination))
            guard shouldWrite,
                  let changed = Self.write(
                      pixels: pixels,
                      scheme: scheme,
                      to: destination,
                      onlyIfMissing: onlyIfMissing
                  ),
                  changed || !onlyIfMissing
            else { return }
            record.state.withLock { state in
                state.scheme = scheme
                state.pixels = pixels
                state.written = nil
            }
            if changed { publish() }
        }
    }

    private func writeNotification(for lifetime: OSAllocatedUnfairLock<Bool>) -> @Sendable () -> Void {
        let deliver = deliver
        return { [weak self] in
            deliver {
                guard lifetime.withLock({ $0 }) else { return }
                self?.onWrite?()
            }
        }
    }

    private nonisolated static func write(
        pixels: [UInt32],
        scheme: ShellWallpaperScheme,
        to destination: URL,
        onlyIfMissing: Bool = false
    ) -> Bool? {
        do {
            return try ShellWallpaperPalette.write(
                ShellWallpaperPalette.theme(pixels: pixels, scheme: scheme),
                to: destination,
                onlyIfMissing: onlyIfMissing
            )
        } catch {
            Log.shell.error("Failed to write the wallpaper palette: \(error.localizedDescription)")
            return nil
        }
    }

    private nonisolated static func exists(_ destination: URL) -> Bool {
        FileManager.default.fileExists(atPath: destination.path)
    }

    private func watchStore() {
        observation?.sync(
            paths: [Self.store, Self.store.appendingPathComponent("Index.plist")], recursivePaths: [Self.store]
        )
    }
}
