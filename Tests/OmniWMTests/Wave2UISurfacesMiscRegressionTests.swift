// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMScriptHost
import QuartzCore
import SwiftUI
import Synchronization
import XCTest

@MainActor
final class Wave2UISurfacesMiscRegressionTests: XCTestCase {
    // MARK: - W2-W2-SHELL-WIDGETS-FEEDS-20

    func testWorkspacesWidgetHandlesNilBarStyleAndInvalidUTF8WorkspaceNames() throws {
        let widget = try ShellRenderedWidget("workspaces")

        var disabledBar = ShellBarData()
        disabledBar.barEnabled = false
        disabledBar.workspaces = [
            ShellBarWorkspace(id: "1", name: "1", focused: true, windows: [])
        ]
        widget.render(disabledBar)
        XCTAssertEqual(widget.surface.naturalSize, .zero)
        XCTAssertFalse(widget.renderPopout().isEmpty)

        let invalidUTF8Bytes = makeInvalidUTF8BarBytes()
        for indicator in ["pills", "numbers"] {
            widget.set("settings") { writer in
                writer.map(1)
                writer.key("indicator")
                writer.string(indicator)
            }
            widget.set("bar") { $0.encoded(invalidUTF8Bytes) }
            var stats = omni_render_stats()
            var error = [CChar](repeating: 0, count: 256)
            let status = omni_instance_render(
                widget.instance,
                OMNI_VIEW_BAR,
                ShellRenderTestBudget.ordinaryRender,
                &stats,
                &error,
                error.count
            )
            XCTAssertEqual(
                status,
                OMNI_OK,
                "indicator=\(indicator): "
                    + String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            )
        }
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-04 & W2-W2-LAYOUT-MOTION-RACES-02

    func testSyncAvailabilityClearsPendingTrackpadPreparationWhenSwipesDisabledWhileSlidesStayEnabled() throws {
        let rig = try makeSwipeRig()
        defer { rig.swipe.cancelAll(reason: "test-complete") }

        rig.controller.settings.gestures.workspaceSwipeEnabled = true
        rig.controller.settings.slideWorkspaceSwitches = true

        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.0)
        XCTAssertNotNil(rig.swipe.preparation)
        rig.swipe.chainMonitorId = rig.monitor.id

        rig.controller.settings.gestures.workspaceSwipeEnabled = false
        rig.swipe.syncAvailability()

        XCTAssertNil(rig.swipe.preparation)
        XCTAssertNil(rig.swipe.chainMonitorId)
    }

    func testPresentKeepsCarryClosureWhenResidualVectorTransientlyEqualsZero() throws {
        let rig = try makeSwipeRig()
        defer { rig.swipe.cancelAll(reason: "test-complete") }

        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.0)
        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.01))
        let flight = try XCTUnwrap(rig.swipe.flight)

        final class StepBox {
            var calls = 0
        }
        let steps = StepBox()
        flight.carry = { _ in
            steps.calls += 1
            switch steps.calls {
            case 1: return .zero
            case 2: return CGVector(dx: 12, dy: 0)
            default: return nil
            }
        }

        rig.swipe.present(flight, at: 1.02)
        XCTAssertEqual(flight.carried, .zero)
        XCTAssertNotNil(flight.carry)

        rig.swipe.present(flight, at: 1.03)
        XCTAssertEqual(flight.carried, CGVector(dx: 12, dy: 0))
        XCTAssertNotNil(flight.carry)

        rig.swipe.present(flight, at: 1.04)
        XCTAssertEqual(flight.carried, .zero)
        XCTAssertNil(flight.carry)
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-05, -09, -04

    func testDecodeNativeSpaceWindowIdsReturnsNilOnNullArrayElementWithoutCrashing() throws {
        var elements: [UnsafeRawPointer?] = [nil]
        let array = elements.withUnsafeMutableBufferPointer { buffer in
            CFArrayCreate(nil, buffer.baseAddress, buffer.count, nil)
        }
        XCTAssertNil(SkyLight.decodeNativeSpaceWindowIds(try XCTUnwrap(array)))

        let valid = [NSNumber(value: UInt32(101)), NSNumber(value: UInt32(202))] as CFArray
        XCTAssertEqual(SkyLight.decodeNativeSpaceWindowIds(valid), [101, 202])
    }

    func testOrderWindowJoinsOpenScopedTransaction() throws {
        let skyLight = SkyLight.shared
        var created = false
        skyLight.withTransactionScope {
            XCTAssertNil(skyLight.scopedTransaction)
            skyLight.orderWindow(0, relativeTo: 0, order: .out)
            let scoped = skyLight.scopedTransaction
            created = scoped != nil
            skyLight.withTransaction { current in
                XCTAssertTrue(current === scoped)
            }
        }
        XCTAssertNil(skyLight.scopedTransaction)
        guard created else { throw MissingTestPrerequisite("WindowServer transactions unavailable") }
    }

    func testQueryWindowInfoHandlesHighBitWindowIDWithoutTrapping() {
        _ = SkyLight.shared.queryWindowInfo(UInt32.max)
        _ = SkyLight.shared.queryWindowInfo(0x8000_0001)
    }

    // MARK: - W1-D08-UI-SURFACES-BAR-OVERVIEW-04

    func testStatusMenuHostCloseAndDeinitClosePanelAndCancelPendingHover() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StatusMenuCloseTest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = makeSettings(root: root)
        let controller = WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard"),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics")
        )
        let model = StatusMenuModel(settings: settings, controller: controller)
        let sleeper = ManualSleeper()
        let panelClosed = Mutex(false)
        var observer: NSObjectProtocol?
        defer {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        do {
            let host = StatusMenuHost(model: model, controller: controller) { [sleeper] in
                try await sleeper.sleep(for: $0)
            }
            let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
            host.show(
                attachment: PopupAttachment(anchor: CGPoint(x: frame.maxX - 160, y: frame.maxY)),
                visibleFrame: frame
            )
            let panel = try XCTUnwrap(host.panel)
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: panel,
                queue: nil
            ) { _ in
                panelClosed.withLock { $0 = true }
            }
            host.hoverSubmenu(.advanced, hovered: true)
            XCTAssertNotNil(host.hoverTask)
            host.dismiss()
            XCTAssertNil(host.hoverTask)
            XCTAssertFalse(host.isVisible)
        }

        XCTAssertTrue(panelClosed.withLock { $0 })
    }

    // MARK: - W1-D08-UI-SURFACES-BAR-OVERVIEW-19

    func testWorkspacesSettingsTabRefreshesConnectedMonitorsOnScreenParameterChange() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkspacesMonitorsTest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = makeSettings(root: root)
        let controller = WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard"),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics")
        )
        let first = makeTestMonitor(displayId: 101, xOffset: 0, name: "Built-in", isMain: true)
        let second = makeTestMonitor(displayId: 202, xOffset: 1440, name: "External Studio", isMain: false)
        let box = MonitorProviderBox([first])
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 700, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        let hostingView = NSHostingView(
            rootView: WorkspacesSettingsTab(settings: settings, controller: controller) {
                box.reads += 1
                return box.monitors
            }
        )
        hostingView.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let readsBefore = box.reads
        box.monitors = [first, second]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertGreaterThan(box.reads, readsBefore)
    }

    // MARK: - W1-D08-UI-SURFACES-BAR-OVERVIEW-16

    func testOverviewDragGhostUpdatesFeedbackContentsScaleOnBackingPropertiesChange() throws {
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        let ghost = OverviewDragGhost(
            originalFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
            ownedWindowRegistry: registry
        )
        defer { ghost.destroy() }

        let label = try XCTUnwrap(ghost.contentView?.layer?.sublayers?.compactMap { $0 as? CATextLayer }.first)
        let staleScale = ghost.backingScaleFactor + 1
        label.contentsScale = staleScale
        XCTAssertEqual(label.contentsScale, staleScale)

        ghost.contentView?.viewDidChangeBackingProperties()

        XCTAssertEqual(label.contentsScale, ghost.backingScaleFactor)
        XCTAssertEqual(ghost.contentView?.layer?.contentsScale, ghost.backingScaleFactor)
    }

    // MARK: - W1-D09-CAPTURE-CLIPBOARD-BRIDGES-12

    func testHiddenBarCaptureCancelsTimeoutTaskWhenCaptureFinishesEarly() async {
        let sleepCancelled = Mutex(false)
        let sleepStarted = AsyncGate()
        let sleepFinished = AsyncGate()
        let item = ResolvedMenuBarItem(
            key: MenuBarItemKey(bundleID: "com.example.app", ordinal: 0),
            pid: 42,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24)
        )

        let result = await HiddenBarIconCaptureService.captureVisible(
            [item],
            timeout: .seconds(10),
            operation: { _ in
                await sleepStarted.wait()
                return [:]
            },
            sleep: { _ in
                await sleepStarted.open()
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    sleepCancelled.withLock { $0 = true }
                    await sleepFinished.open()
                    throw CancellationError()
                }
            }
        )

        XCTAssertTrue(result.isEmpty)
        await sleepFinished.wait()
        XCTAssertTrue(sleepCancelled.withLock { $0 })
    }

    func testHiddenBarCaptureCancelsOperationOnTimeout() async {
        let operationCancelled = Mutex(false)
        let cancelledGate = AsyncGate()
        let item = ResolvedMenuBarItem(
            key: MenuBarItemKey(bundleID: "com.example.app", ordinal: 0),
            pid: 42,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24)
        )

        let result = await HiddenBarIconCaptureService.captureVisible(
            [item],
            timeout: .milliseconds(10),
            operation: { _ in
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    operationCancelled.withLock { $0 = true }
                    await cancelledGate.open()
                } catch {}
                return [:]
            },
            sleep: { _ in
                try await Task.sleep(for: .milliseconds(10))
            }
        )

        XCTAssertTrue(result.isEmpty)
        await cancelledGate.wait()
        XCTAssertTrue(operationCancelled.withLock { $0 })
    }
}

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

extension Wave2UISurfacesMiscRegressionTests {
    private final class MonitorProviderBox {
        var monitors: [Monitor]
        var reads = 0
        init(_ monitors: [Monitor]) {
            self.monitors = monitors
        }
    }

    private struct SwipeRig {
        let controller: WMController
        let swipe: WorkspaceSwipePresentation
        let monitor: Monitor
    }

    private func makeInvalidUTF8BarBytes() -> [UInt8] {
        var writer = ShellValueWriter()
        writer.map(8)
        writer.key("drag")
        writer.null()
        writer.key("monitor")
        writer.string("Main")
        writer.key("monitorId")
        writer.string("display:1")
        writer.key("island")
        writer.string("all")
        writer.key("badges")
        writer.string("off")
        writer.key("style")
        ShellBarStyle().write(to: &writer)
        writer.key("workspaces")
        writer.array(1)
        writer.map(4)
        writer.key("id")
        writer.string("1")
        writer.key("name")
        writer.string(bytes: [0xFF, 0xFE])
        writer.key("focused")
        writer.bool(true)
        writer.key("windows")
        writer.array(0)
        writer.key("scratchpads")
        writer.array(0)
        return writer.bytes
    }

    private func makeTestMonitor(
        displayId: CGDirectDisplayID,
        xOffset: CGFloat,
        name: String,
        isMain: Bool
    ) -> Monitor {
        Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: CGRect(x: xOffset, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: xOffset, y: 0, width: 1440, height: 875),
            hasNotch: false,
            name: name,
            displayUUID: UUID().uuidString,
            isMain: isMain
        )
    }

    private func makeSwipeRig() throws -> SwipeRig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave2SwipeRig-\(UUID())")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        let settings = makeSettings(root: root)
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Wave 2 Swipe Test"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        _ = manager.workspaceId(for: "2", createIfMissing: true)
        XCTAssertTrue(manager.setActiveWorkspace(source, on: monitor.id))
        let backdrop = try makeBackdrop()
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: WorkspaceSwipePreview(
                ownedWindowRegistry: controller.ownedWindowRegistry,
                backdrop: backdrop,
                hasCaptureAccess: { true },
                captureDisplay: { _, _ in nil }
            ),
            previewFactory: { controller in
                WorkspaceSwipePreview(
                    ownedWindowRegistry: controller.ownedWindowRegistry,
                    backdrop: backdrop,
                    hasCaptureAccess: { true },
                    captureDisplay: { _, _ in nil }
                )
            },
            mediaTimeProvider: { 1.0 }
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        return SwipeRig(controller: controller, swipe: swipe, monitor: monitor)
    }

    private func makeBackdrop() throws -> WorkspaceSwipeBackdrop {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 1600,
            height: 900,
            bitsPerComponent: 8,
            bytesPerRow: 1600 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        let image = try XCTUnwrap(context.makeImage())
        let wallpaper = OverviewWallpaperCache()
        wallpaper.desktopImageURL = { _ in nil }
        wallpaper.captureWallpaper = { _ in image }
        return WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)
    }

    private func makeSettings(root: URL) -> SettingsStore {
        SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config"),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
    }
}
