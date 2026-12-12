// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ShellDataFeedEfficiencyTests: XCTestCase {
    private func demand(_ keys: [ShellDataKey]) -> UInt64 {
        keys.reduce(0) { $0 | $1.bit }
    }

    func testUnstartedFeedDoesNotSubscribeDevicesOrPowerSources() {
        var inputReads = 0
        let devices = ShellDevices(
            inputSource: InputSourceController(notificationCenter: NotificationCenter()) {
                inputReads += 1
                return nil
            },
            wifi: WiFiMonitor(read: { _ in ShellWiFi(power: true, location: "denied") })
        )
        let feed = ShellDataFeed(devices: devices, deliver: { _ in })
        defer { feed.stop() }

        let keys = demand([.battery, .power, .inputSource, .wifi, .connection, .privacy])
        feed.setDemand(keys, cadence: .of([(keys, nil)]))
        XCTAssertFalse(feed.observesPowerSources)
        XCTAssertNil(feed.current.battery)
        XCTAssertNil(feed.current.power)
        XCTAssertEqual(inputReads, 0)
        XCTAssertFalse(devices.wifi.isListening)
        XCTAssertFalse(devices.connection.isListening)
        XCTAssertEqual(devices.privacy.listenerCount, 0)

        feed.start()
        XCTAssertTrue(feed.observesPowerSources)
        XCTAssertEqual(inputReads, 1)
        XCTAssertTrue(devices.wifi.isListening)
        XCTAssertTrue(devices.connection.isListening)
        XCTAssertGreaterThanOrEqual(devices.privacy.listenerCount, 2)
    }

    func testStartWithoutDemandDoesNotSampleBatteryOrFormatClock() {
        let feed = ShellDataFeed(deliver: { _ in })
        defer { feed.stop() }
        feed.start()
        XCTAssertFalse(feed.observesPowerSources)
        XCTAssertNil(feed.current.battery)
        XCTAssertFalse(feed.current.charging)
        XCTAssertNil(feed.current.power)
        XCTAssertEqual(feed.current.clock, "")
        XCTAssertEqual(feed.current.date, "")
        XCTAssertEqual(feed.current.seconds, 0)
        XCTAssertEqual(feed.interval, 0)

        let clockDemand = demand([.clock])
        feed.setDemand(clockDemand, cadence: .of([(clockDemand, nil)]))
        XCTAssertFalse(feed.current.clock.isEmpty)
        XCTAssertEqual(feed.current.date, "")
        XCTAssertEqual(feed.current.seconds, 0)
    }

    func testBatteryStateClearsWhenDemandEndsOrFeedPauses() {
        let feed = ShellDataFeed(deliver: { _ in })
        defer { feed.stop() }
        feed.start()

        let powerDemand = demand([.battery, .power])
        feed.setDemand(powerDemand, cadence: .of([(powerDemand, nil)]))
        XCTAssertTrue(feed.observesPowerSources)
        XCTAssertNotNil(feed.current.power)

        feed.setPaused(true)
        XCTAssertFalse(feed.observesPowerSources)
        XCTAssertNil(feed.current.battery)
        XCTAssertFalse(feed.current.charging)
        XCTAssertNil(feed.current.power)

        feed.setPaused(false)
        XCTAssertTrue(feed.observesPowerSources)
        XCTAssertNotNil(feed.current.power)

        feed.setDemand(0, cadence: .init())
        XCTAssertFalse(feed.observesPowerSources)
        XCTAssertNil(feed.current.battery)
        XCTAssertFalse(feed.current.charging)
        XCTAssertNil(feed.current.power)
    }

    func testDataFeedDeinitReleasesTimersAndPowerObservers() {
        let devices = ShellDevices(wifi: WiFiMonitor(read: { _ in ShellWiFi(power: true, location: "denied") }))
        var feed: ShellDataFeed? = ShellDataFeed(devices: devices, deliver: { _ in })
        feed?.start()
        let keys = demand([.cpu, .wifi, .connection])
        feed?.setDemand(keys, cadence: .of([(keys, 2)]))
        XCTAssertTrue(devices.wifi.isListening)
        XCTAssertTrue(devices.connection.isListening)

        weak let weakFeed = feed
        feed = nil
        XCTAssertNil(weakFeed)
        XCTAssertFalse(devices.wifi.isListening)
        XCTAssertFalse(devices.connection.isListening)
    }

    func testDataFeedDeinitReleasesPowerSourceObservationWithoutExplicitStop() {
        var feed: ShellDataFeed? = ShellDataFeed(deliver: { _ in })
        feed?.start()
        let powerKeys = demand([.battery, .power])
        feed?.setDemand(powerKeys, cadence: .of([(powerKeys, nil)]))
        XCTAssertEqual(feed?.observesPowerSources, true)

        weak let weakFeed = feed
        feed = nil
        XCTAssertNil(weakFeed)
    }

    func testDiskSamplingScheduleTriggersIndependentlyOfTimerIntervalAndRetriesPending() {
        XCTAssertTrue(ShellDataFeed.shouldSampleDisk(
            .init(wantsDisk: true, diskWanted: false, hasDiskBytes: false, pending: false, nextSampleTime: nil),
            now: 10
        ))
        XCTAssertFalse(ShellDataFeed.shouldSampleDisk(
            .init(wantsDisk: true, diskWanted: true, hasDiskBytes: true, pending: false, nextSampleTime: 40),
            now: 35
        ))
        XCTAssertTrue(ShellDataFeed.shouldSampleDisk(
            .init(wantsDisk: true, diskWanted: true, hasDiskBytes: true, pending: false, nextSampleTime: 40),
            now: 42
        ))
        XCTAssertTrue(ShellDataFeed.shouldSampleDisk(
            .init(wantsDisk: true, diskWanted: true, hasDiskBytes: true, pending: true, nextSampleTime: 40),
            now: 15
        ))
        XCTAssertFalse(ShellDataFeed.shouldSampleDisk(
            .init(wantsDisk: false, diskWanted: false, hasDiskBytes: false, pending: true, nextSampleTime: nil),
            now: 100
        ))
    }

    func testStopClearsDiskSampleSchedule() {
        let feed = ShellDataFeed(deliver: { _ in })
        feed.diskWanted = true
        feed.diskSampleNextTime = 123
        feed.diskSamplePending = true

        feed.stop()

        XCTAssertFalse(feed.diskWanted)
        XCTAssertNil(feed.diskSampleNextTime)
        XCTAssertFalse(feed.diskSamplePending)
    }

    func testMonitorDeinitReleasesResourcesWithoutExplicitStop() {
        var wifi: WiFiMonitor? = WiFiMonitor(read: { _ in ShellWiFi(power: true, location: "denied") })
        wifi?.setListening(true)
        weak let weakWiFi = wifi
        wifi = nil
        XCTAssertNil(weakWiFi)

        var connection: ConnectionMonitor? = ConnectionMonitor()
        connection?.setListening(true)
        weak let weakConnection = connection
        connection = nil
        XCTAssertNil(weakConnection)

        var thermal: ThermalMonitor? = ThermalMonitor()
        thermal?.setListening(true)
        weak let weakThermal = thermal
        thermal = nil
        XCTAssertNil(weakThermal)

        let center = NotificationCenter()
        var inputReads = 0
        var inputSource: InputSourceController? = InputSourceController(notificationCenter: center) {
            inputReads += 1
            return nil
        }
        inputSource?.setListening(true)
        XCTAssertEqual(inputReads, 1)
        weak let weakInputSource = inputSource
        inputSource = nil
        XCTAssertNil(weakInputSource)
        center.post(name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        XCTAssertEqual(inputReads, 1)
    }

    func testWallpaperPaletteWriterPausesRecheckDuringDisplaySleep() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("wallpaper.luau")
        let writer = ShellWallpaperPaletteWriter(
            destination: destination,
            scheme: .tonalSpot,
            source: { { .capture(aerial: false) } },
            image: { _, _ in nil },
            perform: { $0() },
            deliver: { MainActor.assumeIsolated($0) },
            onFailure: { _ in }
        )
        defer { writer.stop() }
        writer.start()
        XCTAssertTrue(writer.isRechecking)

        writer.setPaused(true)
        XCTAssertFalse(writer.isRechecking)

        writer.setPaused(false)
        XCTAssertTrue(writer.isRechecking)
    }
}
