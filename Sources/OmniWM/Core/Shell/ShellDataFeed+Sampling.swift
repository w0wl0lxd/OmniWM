// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreAudio
import IOKit.ps

private struct ShellDiskSampleState {
    weak var feed: ShellDataFeed?
    var nextSampleTime: TimeInterval?
    var pending = false
}

extension ShellDataFeed {
    static let diskSampleInterval: TimeInterval = 30
    private static var diskSampleStates: [ObjectIdentifier: ShellDiskSampleState] = [:]

    private static func pruneDiskSampleStates() {
        diskSampleStates = diskSampleStates.filter { $0.value.feed != nil }
    }

    private func diskSampleState() -> ShellDiskSampleState {
        Self.diskSampleStates[ObjectIdentifier(self)] ?? ShellDiskSampleState(feed: self)
    }

    private func setDiskSampleState(_ state: ShellDiskSampleState?) {
        let key = ObjectIdentifier(self)
        if let state {
            if Self.diskSampleStates[key] == nil, Self.diskSampleStates.count >= 16 {
                Self.pruneDiskSampleStates()
            }
            Self.diskSampleStates[key] = state
        } else {
            Self.diskSampleStates.removeValue(forKey: key)
        }
    }

    func updateBattery() {
        let wanted = started && !paused && (demands(.battery) || demands(.charging) || demands(.power))
        guard wanted != observesPowerSources else {
            if wanted, (data.power != nil) != demands(.power) {
                sampleBattery()
            }
            return
        }
        if wanted {
            sampleBattery()
            observePowerSources()
        } else {
            removePowerSource()
            data.battery = nil
            data.charging = false
            data.power = nil
        }
    }

    struct DiskSampleDecisionInput {
        let wantsDisk: Bool
        let diskWanted: Bool
        let hasDiskBytes: Bool
        let pending: Bool
        let nextSampleTime: TimeInterval?
    }

    private func sampleProviders() {
        let now = ProcessInfo.processInfo.systemUptime
        sampleDiskAndGPU(at: now)
        data.disk = diskPercent
        sampleNetwork(at: now)
    }

    private func sampleDiskAndGPU(at now: TimeInterval) {
        let wantsDisk = demands(.disk) || demands(.system)
        let readsDisk: Bool
        if wantsDisk {
            let state = diskSampleState()
            readsDisk = Self.shouldSampleDisk(
                DiskSampleDecisionInput(
                    wantsDisk: wantsDisk,
                    diskWanted: diskWanted,
                    hasDiskBytes: diskBytes != nil,
                    pending: state.pending,
                    nextSampleTime: state.nextSampleTime
                ),
                now: now
            )
        } else {
            readsDisk = false
            diskWanted = false
            setDiskSampleState(nil)
        }
        if sampleSlowly(gpu: demands(.gpu), disk: readsDisk) {
            if readsDisk {
                diskWanted = true
                setDiskSampleState(ShellDiskSampleState(
                    feed: self,
                    nextSampleTime: now + Self.diskSampleInterval,
                    pending: false
                ))
            }
        } else if readsDisk {
            var state = diskSampleState()
            state.pending = true
            setDiskSampleState(state)
        }
    }

    private func sampleNetwork(at now: TimeInterval) {
        let history = demands(.networkHistory)
        guard demands(.network) || history, let bytes = SystemStatsSampler.networkBytes() else {
            data.network = nil
            data.networkHistory = nil
            previousNetwork = nil
            return
        }
        var samples = history ? data.networkHistory ?? ShellNetworkHistory() : nil
        samples?.received = bytes.received
        samples?.sent = bytes.sent
        if let previous = previousNetwork, now > previous.time {
            let elapsed = now - previous.time
            let rate = ShellNetworkRate(
                down: (Double(bytes.received &- previous.bytes.received) / elapsed).rounded(),
                up: (Double(bytes.sent &- previous.bytes.sent) / elapsed).rounded()
            )
            data.network = demands(.network) ? rate : nil
            samples?.append(rate)
        }
        data.networkHistory = samples
        previousNetwork = (bytes, now)
    }

    private var diskPercent: Double? {
        guard demands(.disk), let diskBytes, diskBytes.total > 0 else { return nil }
        return (Double(diskBytes.used) / Double(diskBytes.total) * 100).rounded()
    }

    private func sampleSlowly(gpu: Bool, disk: Bool) -> Bool {
        guard gpu || disk, !slowSampling else { return false }
        slowSampling = true
        Self.slowSampler.async { [weak self] in
            let usage = gpu ? SystemStatsSampler.gpuUtilization() : nil
            let bytes = disk ? SystemStatsSampler.diskSample() : nil
            DispatchQueue.main.async { [weak self] in
                self?.finishSlowSample(gpu: gpu, usage: usage, disk: bytes)
            }
        }
        return true
    }

    private func finishSlowSample(gpu sampledGPU: Bool, usage: Double?, disk: (used: Int64, total: Int64)?) {
        slowSampling = false
        guard started else {
            setDiskSampleState(nil)
            return
        }
        let previous = data
        if sampledGPU, demands(.gpu) {
            data.gpu = usage.map { ($0 * 100).rounded() }
        }
        if let disk {
            diskBytes = disk
            data.disk = diskPercent
            refreshSystem(
                memory: data.system.map { ($0.memoryUsed, $0.memoryTotal) } ?? SystemStatsSampler
                    .memorySample()
            )
        }
        if data != previous {
            publish()
        }
        let wantsDisk = !paused && (demands(.disk) || demands(.system))
        if wantsDisk, diskSampleState().pending {
            let now = ProcessInfo.processInfo.systemUptime
            if sampleSlowly(gpu: false, disk: true) {
                diskWanted = true
                setDiskSampleState(ShellDiskSampleState(
                    feed: self,
                    nextSampleTime: now + Self.diskSampleInterval,
                    pending: false
                ))
            }
        } else if !wantsDisk {
            setDiskSampleState(nil)
        }
    }

    static func shouldSampleDisk(_ input: DiskSampleDecisionInput, now: TimeInterval) -> Bool {
        guard input.wantsDisk else { return false }
        return !input.diskWanted || !input.hasDiskBytes || input.pending
            || input.nextSampleTime.map { now >= $0 } ?? true
    }

    func sampleSystem() {
        sampleProviders()
        if demands(.cpu) {
            let now = ProcessInfo.processInfo.systemUptime
            if cpuMeter.isDue(at: now), let usage = cpuMeter.usage(of: SystemStatsSampler.currentCPUTicks(), at: now) {
                data.cpu = (usage * 100).rounded()
            }
        } else {
            data.cpu = nil
            cpuMeter.reset()
        }
        let memory = demands(.memory) || demands(.system) ? SystemStatsSampler.memorySample() : (used: 0, total: 0)
        data.memory = demands(.memory) && memory.total > 0
            ? (Double(memory.used) / Double(memory.total) * 100).rounded() : 0
        refreshSystem(memory: memory)
    }

    private func refreshSystem(memory: (used: UInt64, total: UInt64)) {
        guard demands(.system), let diskBytes else {
            data.system = nil
            return
        }
        var system = data.system ?? ShellSystemData(host: host, displays: NSScreen.screens.map { screen in
            ShellSystemDisplay(
                width: Int(screen.frame.width * screen.backingScaleFactor),
                height: Int(screen.frame.height * screen.backingScaleFactor),
                refresh: screen.maximumFramesPerSecond
            )
        })
        system.memoryUsed = memory.used
        system.memoryTotal = memory.total
        system.pressure = SystemStatsSampler.memoryPressure()
        system.diskUsed = diskBytes.used
        system.diskTotal = diskBytes.total
        system.uptime = SystemStatsSampler.uptime().rounded(.down)
        data.system = system
    }
}
