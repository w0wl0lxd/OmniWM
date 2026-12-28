// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreAudio
import Foundation
import OmniWMAudioTap

struct AudioSpectrumCapture: Sendable {
    var bands = ShellSpectrumBands.live
    var status: @Sendable () -> AppVolumeAccess
    var request: @Sendable (_ answered: @escaping @Sendable () -> Void) -> Bool
    var open: @Sendable (_ queue: DispatchSerialQueue, _ changed: @escaping @Sendable () -> Void) throws
        -> any AudioSpectrumSource
    var listen: (@Sendable (_ queue: DispatchSerialQueue, _ changed: @escaping @Sendable () -> Void)
        -> (@Sendable () -> Void)?)?

    init(
        bands: ShellSpectrumBands = .live,
        status: @escaping @Sendable () -> AppVolumeAccess,
        request: @escaping @Sendable (_ answered: @escaping @Sendable () -> Void) -> Bool,
        open: @escaping @Sendable (_ queue: DispatchSerialQueue, _ changed: @escaping @Sendable () -> Void) throws
            -> any AudioSpectrumSource,
        listen: (@Sendable (_ queue: DispatchSerialQueue, _ changed: @escaping @Sendable () -> Void)
            -> (@Sendable () -> Void)?)? = nil
    ) {
        self.bands = bands
        self.status = status
        self.request = request
        self.open = open
        self.listen = listen
    }

    static let live = AudioSpectrumCapture(
        status: { AudioCapturePermission.status ?? .granted },
        request: { answered in AudioCapturePermission.request { _ in answered() } },
        open: { queue, changed in try AudioSpectrumTap(queue: queue, changed: changed) },
        listen: { queue, changed in
            guard let listener = AudioPropertyListener.listen(
                to: AudioObjectID(kAudioObjectSystemObject),
                address: ShellAudio.defaultOutputAddress,
                queue: queue,
                block: { _, _ in changed() }
            ) else { return nil }
            let box = UncheckedListenerBox(listener: listener, queue: queue)
            return { box.remove() }
        }
    )
}

private final class UncheckedListenerBox: @unchecked Sendable {
    private let listener: AudioPropertyListener
    private let queue: DispatchSerialQueue

    init(listener: AudioPropertyListener, queue: DispatchSerialQueue) {
        self.listener = listener
        self.queue = queue
    }

    func remove() {
        listener.remove(on: queue)
    }
}

@MainActor
final class AudioSpectrumMonitor: ShellDeviceSource {
    private(set) var value: ShellSpectrum?
    private(set) var engineUpdate: Task<Void, Never>?
    var onChange: ((ShellSpectrum?) -> Void)?
    private let capture: AudioSpectrumCapture
    private var listening = false
    private var version = 0

    private lazy var engine = AudioSpectrumEngine(capture: capture) { [weak self] version, spectrum in
        Task { @MainActor in
            self?.received(spectrum, version: version)
        }
    }

    init(capture: AudioSpectrumCapture = .live) {
        self.capture = capture
    }

    isolated deinit {
        if listening {
            version += 1
            let version = version
            let engine = engine
            Task {
                await engine.update(version: version, listening: false)
            }
        }
    }

    func setListening(_ listening: Bool) {
        guard self.listening != listening else { return }
        self.listening = listening
        version += 1
        value = listening ? ShellSpectrum() : nil
        let version = version
        engineUpdate = Task { [engine] in
            await engine.update(version: version, listening: listening)
        }
    }

    private func received(_ spectrum: ShellSpectrum, version: Int) {
        guard listening, version == self.version, spectrum != value else { return }
        value = spectrum
        onChange?(spectrum)
    }
}

actor AudioSpectrumEngine {
    private static let interval = DispatchTimeInterval.nanoseconds(1_000_000_000 / 30)
    private static let reportEvery = 8
    private static let tempoEvery = 30

    private let queue = DispatchSerialQueue(label: "com.barut.OmniWM.shell.spectrum", qos: .utility)
    private let capture: AudioSpectrumCapture
    private let deliver: @Sendable (Int, ShellSpectrum) -> Void
    private var version = 0
    private var listening = false
    private var requestingAccess = false
    private var answeredAccess = false
    private var source: (any AudioSpectrumSource)?
    private var stopOutputListener: (@Sendable () -> Void)?
    private var analyzer: ShellSpectrumAnalyzer?
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var reported: ShellSpectrum?

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(capture: AudioSpectrumCapture, deliver: @escaping @Sendable (Int, ShellSpectrum) -> Void) {
        self.capture = capture
        self.deliver = deliver
    }

    isolated deinit {
        stopOutputListener?()
        stopOutputListener = nil
        close()
    }

    func update(version: Int, listening: Bool) {
        guard version > self.version else { return }
        self.version = version
        if listening, !self.listening { answeredAccess = false }
        self.listening = listening
        reported = nil
        reconcile()
    }

    private func reconcile() {
        guard listening else {
            stopOutputListener?()
            stopOutputListener = nil
            return close()
        }
        let access = checkAccess()
        guard access == .granted else {
            stopOutputListener?()
            stopOutputListener = nil
            close()
            return report(ShellSpectrum(access: access))
        }
        if stopOutputListener == nil, let listen = capture.listen {
            stopOutputListener = listen(queue) { [weak self] in
                self?.assumeIsolated { $0.outputChanged() }
            }
        }
        guard source == nil else { return }
        do {
            let source = try capture.open(queue) { [weak self] in
                self?.assumeIsolated { $0.outputChanged() }
            }
            guard let analyzer = ShellSpectrumAnalyzer(sampleRate: source.sampleRate) else {
                source.stop()
                return report(ShellSpectrum(access: .granted))
            }
            self.source = source
            self.analyzer = analyzer
            startTimer()
        } catch {
            Log.shell.error("The audio spectrum could not tap system audio: \(error)")
            report(ShellSpectrum(access: .granted))
        }
    }

    private func checkAccess() -> AppVolumeAccess {
        let status = capture.status()
        guard status == .unknown else { return status }
        if answeredAccess { return .denied }
        if !requestingAccess {
            requestingAccess = capture.request { [weak self] in
                Task {
                    await self?.accessAnswered()
                }
            }
        }
        return status
    }

    private func accessAnswered() {
        requestingAccess = false
        answeredAccess = true
        reconcile()
    }

    private func outputChanged() {
        close()
        reconcile()
    }

    private func close() {
        timer?.cancel()
        timer = nil
        if source != nil {
            capture.bands.store(.init(repeating: 0))
        }
        source?.stop()
        source = nil
        analyzer = nil
        ticks = 0
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(4))
        timer.setEventHandler { [weak self] in
            self?.assumeIsolated { $0.tick() }
        }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        guard let source, let analyzer else { return }
        analyzer.analyze(source)
        var bars = ShellSpectrumBands.Bars(repeating: 0)
        analyzer.fill(&bars)
        capture.bands.store(bars)
        ticks += 1
        if ticks % Self.tempoEvery == 0 {
            analyzer.estimateTempo()
        }
        if ticks % Self.reportEvery == 0 {
            report(ShellSpectrum(
                access: .granted,
                bars: (0 ..< ShellSpectrumBands.Bars.count).map { (bars[$0] * 100).rounded() / 100 },
                bpm: analyzer.bpm?.rounded()
            ))
        }
    }

    private func report(_ spectrum: ShellSpectrum) {
        guard spectrum != reported else { return }
        reported = spectrum
        deliver(version, spectrum)
    }
}

final class AudioSpectrumTap: AudioSpectrumSource {
    private static let capacity: UInt32 = 1 << 15

    private let session: AudioTapSession

    var sampleRate: Double {
        session.sampleRate
    }

    var position: UInt64 {
        omni_audio_ring_position(session.client)
    }

    init(queue _: DispatchSerialQueue, changed _: @escaping @Sendable () -> Void) throws {
        guard let output = ShellAudio.defaultOutput().flatMap(ShellAudio.uid(of:)) else {
            throw AudioTapSession.Failure.output
        }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.isPrivate = true
        description.name = "OmniWM Spectrum"
        session = try AudioTapSession(
            description,
            output: output,
            render: omni_audio_ring_capture,
            client: { omni_audio_ring_create($0, Self.capacity) },
            destroy: omni_audio_ring_destroy
        )
    }

    func read(from start: UInt64, into samples: UnsafeMutableBufferPointer<Float>) -> Bool {
        guard let base = samples.baseAddress else { return false }
        return omni_audio_ring_read(session.client, start, base, UInt32(samples.count))
    }

    func stop() {
        session.stop()
    }
}
