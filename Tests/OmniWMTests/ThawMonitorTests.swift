// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class ThawMonitorTests: XCTestCase {
    private final class Fake: Sendable {
        private struct State {
            var processes: [pid_t] = []
            var windows: [ThawWindow] = []
            var lookups = 0
        }

        private let state = Mutex(State())

        var lookups: Int {
            state.withLock { $0.lookups }
        }

        func set(processes: [pid_t], windows: [ThawWindow] = []) {
            state.withLock {
                $0.processes = processes
                $0.windows = windows
            }
        }

        var source: ThawMonitor.Source {
            ThawMonitor.Source(
                processIdentifiers: { [self] in
                    state.withLock { state in
                        state.lookups += 1
                        return state.processes
                    }
                },
                windows: { [self] _ in state.withLock { $0.windows } }
            )
        }
    }

    private let hidden = ShellThaw.hiddenItemTitle
    private let bar = ShellThaw.barTitle

    private func monitor(_ fake: Fake) -> ThawMonitor {
        ThawMonitor(source: fake.source, notificationCenter: NotificationCenter())
    }

    func testAbsentThawReportsNotRunning() {
        XCTAssertEqual(
            ShellThaw.resolve(running: false, windows: [ThawWindow(title: hidden, width: 20, onScreen: true)]),
            ShellThaw(running: false, hiddenExpanded: false, thawBarOpen: false)
        )
    }

    func testCollapsedHiddenSectionHasAWideControlItem() {
        let windows = [
            ThawWindow(title: "Thaw.ControlItem.Visible", width: 22, onScreen: true),
            ThawWindow(title: hidden, width: 10000, onScreen: true)
        ]
        XCTAssertEqual(
            ShellThaw.resolve(running: true, windows: windows),
            ShellThaw(running: true, hiddenExpanded: false, thawBarOpen: false)
        )
    }

    func testExpandedHiddenSectionHasANarrowControlItem() {
        let windows = [ThawWindow(title: hidden, width: 22, onScreen: true)]
        XCTAssertEqual(
            ShellThaw.resolve(running: true, windows: windows),
            ShellThaw(running: true, hiddenExpanded: true, thawBarOpen: false)
        )
    }

    func testThawBarCountsOnlyWhenItsWindowIsOnScreen() {
        let open = [ThawWindow(title: hidden, width: 10000, onScreen: true), ThawWindow(
            title: bar,
            width: 600,
            onScreen: true
        )]
        XCTAssertTrue(ShellThaw.resolve(running: true, windows: open).thawBarOpen)
        let closed = [ThawWindow(title: hidden, width: 10000, onScreen: true), ThawWindow(
            title: bar,
            width: 600,
            onScreen: false
        )]
        XCTAssertFalse(ShellThaw.resolve(running: true, windows: closed).thawBarOpen)
    }

    func testNewerThawCollapsesTheControlItemToAHairline() {
        for width in [0.0, 1.0] {
            let windows = [ThawWindow(title: hidden, width: width, onScreen: true)]
            XCTAssertFalse(ShellThaw.resolve(running: true, windows: windows).hiddenExpanded)
        }
    }

    func testUntitledWindowsNeverReportAnExpandedSection() {
        let untitled = [
            ThawWindow(title: nil, width: 22, onScreen: true),
            ThawWindow(title: nil, width: 40, onScreen: true)
        ]
        XCTAssertFalse(ShellThaw.resolve(running: true, windows: untitled).hiddenExpanded)
        let overlay = [ThawWindow(title: nil, width: 1440, onScreen: true)]
        XCTAssertFalse(ShellThaw.resolve(running: true, windows: overlay).hiddenExpanded)
        XCTAssertFalse(ShellThaw.resolve(running: true, windows: []).hiddenExpanded)
    }

    func testValueWritesTheThreeFields() throws {
        var writer = ShellValueWriter()
        ShellThaw(running: true, hiddenExpanded: true, thawBarOpen: false).write(into: &writer)
        let fields = try XCTUnwrap(ShellServiceValue.decode(writer.bytes).fields)
        XCTAssertEqual(fields["running"]?.boolean, true)
        XCTAssertEqual(fields["hiddenExpanded"]?.boolean, true)
        XCTAssertEqual(fields["thawBarOpen"]?.boolean, false)
    }

    func testAbsentThawCostsNoTimer() {
        let fake = Fake()
        let monitor = monitor(fake)
        monitor.setListening(true)
        XCTAssertEqual(monitor.value, ShellThaw())
        XCTAssertFalse(monitor.isPolling)
        monitor.setListening(false)
        XCTAssertNil(monitor.value)
        XCTAssertFalse(monitor.isObserving)
    }

    func testRefreshFollowsThawStartStopAndStateChanges() {
        let fake = Fake()
        let monitor = monitor(fake)
        var changes: [ShellThaw?] = []
        monitor.onChange = { changes.append($0) }
        monitor.setListening(true)
        fake.set(processes: [42], windows: [ThawWindow(title: hidden, width: 10000, onScreen: true)])
        monitor.refresh()
        XCTAssertTrue(monitor.isPolling)
        XCTAssertEqual(monitor.value, ShellThaw(running: true, hiddenExpanded: false, thawBarOpen: false))
        monitor.refresh()
        fake.set(processes: [42], windows: [ThawWindow(title: hidden, width: 22, onScreen: true)])
        monitor.refresh()
        XCTAssertEqual(monitor.value, ShellThaw(running: true, hiddenExpanded: true, thawBarOpen: false))
        fake.set(processes: [])
        monitor.refresh()
        XCTAssertFalse(monitor.isPolling)
        XCTAssertEqual(monitor.value, ShellThaw())
        XCTAssertEqual(changes.count, 4)
        monitor.setListening(false)
        XCTAssertFalse(monitor.isPolling)
    }

    func testThawIsSampledOnlyWhileAWidgetReadsIt() throws {
        let fake = Fake()
        fake.set(processes: [7], windows: [ThawWindow(title: hidden, width: 10000, onScreen: true)])
        let devices = ShellDevices(thaw: monitor(fake))
        let feed = ShellDataFeed(devices: devices, deliver: { _ in })
        defer { feed.stop() }
        feed.start()
        XCTAssertNil(feed.current.thaw)
        XCTAssertEqual(fake.lookups, 0)
        let thaw = ShellDataKey.thaw.bit
        feed.setDemand(thaw, cadence: .of([(thaw, nil)]))
        XCTAssertEqual(feed.current.thaw, ShellThaw(running: true, hiddenExpanded: false, thawBarOpen: false))
        XCTAssertTrue(devices.thaw.isPolling)
        let clock = ShellDataKey.clock.bit
        feed.setDemand(clock, cadence: .of([(clock, nil)]))
        XCTAssertNil(feed.current.thaw)
        XCTAssertNil(devices.thaw.value)
        XCTAssertNil(devices.thaw.onChange)
        XCTAssertFalse(devices.thaw.isPolling)
    }

    func testDeinitStopsObserversAndTimerWithoutManualStop() {
        let fake = Fake()
        fake.set(processes: [7], windows: [ThawWindow(title: hidden, width: 10000, onScreen: true)])
        let center = NotificationCenter()
        weak var weakMonitor: ThawMonitor?
        do {
            let monitor = ThawMonitor(source: fake.source, notificationCenter: center)
            weakMonitor = monitor
            monitor.setListening(true)
            XCTAssertTrue(monitor.isObserving)
            XCTAssertTrue(monitor.isPolling)
        }
        XCTAssertNil(weakMonitor)
        let lookupsAfterDeinit = fake.lookups
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        XCTAssertEqual(fake.lookups, lookupsAfterDeinit)
    }

    func testAsyncRefreshQueriesWindowsOffMainThreadAndSkipsWindowListWithoutScreenRecordingAccess() async {
        let queriedOnMain = Mutex<Bool?>(nil)
        let windowQueries = Mutex(0)
        let allowed = Mutex(true)
        let source = ThawMonitor.Source(
            processIdentifiers: { [99] },
            windows: { _ in
                queriedOnMain.withLock { $0 = Thread.isMainThread }
                windowQueries.withLock { $0 += 1 }
                return [ThawWindow(title: ShellThaw.hiddenItemTitle, width: 22, onScreen: true)]
            },
            canReadWindowTitles: { allowed.withLock { $0 } },
            performsWindowQueryAsynchronously: true
        )
        let monitor = ThawMonitor(source: source, notificationCenter: NotificationCenter())
        defer { monitor.setListening(false) }

        let updated = expectation(description: "async thaw refresh")
        monitor.onChange = { reading in
            if reading?.hiddenExpanded == true {
                updated.fulfill()
            }
        }
        monitor.setListening(true)
        await fulfillment(of: [updated], timeout: failureBound)
        XCTAssertEqual(queriedOnMain.withLock { $0 }, false)
        XCTAssertEqual(monitor.value, ShellThaw(running: true, hiddenExpanded: true, thawBarOpen: false))
        XCTAssertTrue(monitor.isPolling)

        let queriesBeforeDeny = windowQueries.withLock { $0 }
        allowed.withLock { $0 = false }
        let degraded = expectation(description: "denied screen recording refresh")
        monitor.onChange = { reading in
            if reading == ShellThaw(running: true, hiddenExpanded: false, thawBarOpen: false) {
                degraded.fulfill()
            }
        }
        monitor.refresh()
        await fulfillment(of: [degraded], timeout: failureBound)
        XCTAssertEqual(windowQueries.withLock { $0 }, queriesBeforeDeny)
    }
}
