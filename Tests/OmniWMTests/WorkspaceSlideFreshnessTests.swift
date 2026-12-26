// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class WorkspaceSlideFreshnessTests: XCTestCase {
    func testPictureAgeSeparatesFreshOlderAndOutdatedPictures() {
        typealias Age = WorkspaceSwipePreview.PictureAge
        func age(_ capturedAt: TimeInterval?, isDirty: Bool = false) -> Age {
            Age(capturedAt: capturedAt, now: 100, isDirty: isDirty, freshFor: 5)
        }
        XCTAssertEqual(age(96), .fresh)
        XCTAssertEqual(age(96, isDirty: true), .older)
        XCTAssertEqual(age(95), .older)
        XCTAssertEqual(age(71), .older)
        XCTAssertEqual(age(70), .outdated)
        XCTAssertEqual(age(nil), .outdated)
        XCTAssertLessThan(Age.older, .outdated)
        XCTAssertLessThan(Age.fresh, .older)
    }

    func testDestinationPictureAgeFollowsTheOldestVisibleWindow() async throws {
        var now: TimeInterval = 10
        let rig = try makeRig { now }
        let first = item(1)
        let second = item(2)
        XCTAssertEqual(rig.preview.pictureAge(of: [], monitor: monitor), .fresh)
        XCTAssertEqual(rig.preview.pictureAge(of: [first], monitor: monitor), .outdated)

        rig.preview.warm(source: [], destination: [first], monitor: monitor)
        try await publish(rig, stream: 0)
        XCTAssertEqual(rig.preview.pictureAge(of: [first], monitor: monitor), .fresh)

        now = 20
        rig.preview.warm(source: [], destination: [second], monitor: monitor)
        try await publish(rig, stream: 1)
        XCTAssertEqual(rig.preview.pictureAge(of: [second], monitor: monitor), .fresh)
        XCTAssertEqual(rig.preview.pictureAge(of: [first, second], monitor: monitor), .older)
        XCTAssertEqual(rig.preview.pictureAge(of: [second, item(3)], monitor: monitor), .outdated)

        now = 40
        XCTAssertEqual(rig.preview.pictureAge(of: [second], monitor: monitor), .older)
        XCTAssertEqual(rig.preview.pictureAge(of: [first, second], monitor: monitor), .outdated)
        let elsewhere = WorkspaceSwipePreview.Item(
            handle: first.handle, frame: first.frame.offsetBy(dx: monitor.frame.width, dy: 0)
        )
        XCTAssertEqual(rig.preview.pictureAge(of: [elsewhere, second], monitor: monitor), .older)
    }

    func testReplacingAnOlderPictureCrossFades() throws {
        let rig = try makeRig { 10 }
        let item = item(1)
        let request = item.captureRequest(backingScale: 1)
        let frames = try (0 ..< 3).map { _ in try makeWorkspaceSwipeTestFrame(for: request) }
        let presentation = try XCTUnwrap(rig.capture.pinPresentation(frames))
        let content = WorkspaceSwipePreview.Content(
            preview: frames[0], request: request, isSource: false, frame: item.frame, scale: 1
        )
        let key = WorkspaceSwipePreview.Content.refreshFadeKey

        content.update(frames[1], presentation: presentation)
        XCTAssertTrue(content.preview === frames[1])
        XCTAssertNil(content.layer.animation(forKey: key))

        content.update(frames[2], presentation: presentation, fades: true)
        XCTAssertTrue(content.preview === frames[2])
        let fade = try XCTUnwrap(content.layer.animation(forKey: key) as? CATransition)
        XCTAssertEqual(fade.type, .fade)
        XCTAssertEqual(fade.duration, 0.12, accuracy: 0.001)
    }

    func testClaimKeepsACaptureThatIsStillRunning() async throws {
        let rig = try makeRig(display: makeImage()) { 10 }
        let source = item(1)
        rig.preview.captureIdleSourceIfStale(for: [source], monitor: monitor, sourceWorkspace: nil)
        let capture = try XCTUnwrap(rig.preview.sourceSnapshotTask)

        XCTAssertFalse(rig.preview.claimFreshSource(for: [source], monitor: monitor, sourceWorkspace: nil))
        XCTAssertNotNil(rig.preview.sourceSnapshotTask)
        await capture.value
        XCTAssertTrue(rig.preview.claimFreshSource(for: [source], monitor: monitor, sourceWorkspace: nil))
        XCTAssertNotNil(rig.preview.sourceSnapshot)
    }

    func testAnEmptyListProvesNothingWhileWindowsLackAPlace() async throws {
        let rig = try makeRig(display: makeImage()) { 10 }
        func claim(_ needsSnapshot: Bool) -> Bool {
            rig.preview.claimFreshSource(
                for: [], monitor: monitor, sourceWorkspace: nil, needsSnapshot: needsSnapshot
            )
        }
        XCTAssertTrue(claim(false))
        XCTAssertFalse(claim(true))

        rig.preview.captureIdleSourceIfStale(for: [], monitor: monitor, sourceWorkspace: nil)
        XCTAssertNil(rig.preview.sourceSnapshotTask)
        let unplaced: Set<Int> = [12, 13]
        rig.preview.captureIdleSourceIfStale(
            for: [], monitor: monitor, sourceWorkspace: nil, unplacedWindowIds: unplaced
        )
        await rig.preview.sourceSnapshotTask?.value
        XCTAssertEqual(rig.preview.snapshotState.windowIds(for: []), unplaced)
        XCTAssertTrue(claim(true))

        rig.preview.recaptureSource()
        await rig.preview.sourceSnapshotTask?.value
        XCTAssertEqual(rig.preview.snapshotState.windowIds(for: []), unplaced)
    }

    func testIntentFiresOncePerPressOfAWorkspaceSwitchModifierSet() {
        let control: UInt32 = 0x1000
        let option: UInt32 = 0x0800
        let command: UInt32 = 0x0100
        let rawControl: UInt64 = 0x40000
        let rawOption: UInt64 = 0x80000
        let rawCommand: UInt64 = 0x100000
        var intents = 0
        let intentMonitor = WorkspaceSlideIntentMonitor { intents += 1 }
        intentMonitor.handleFlagsChanged(rawFlags: rawControl | rawOption)
        XCTAssertEqual(intents, 0)
        intentMonitor.handleFlagsChanged(rawFlags: 0)

        intentMonitor.updateBindings([
            HotkeyBinding(
                id: "up", command: .focusNavigation(.windowOrWorkspaceUp),
                binding: KeyBinding(keyCode: 126, modifiers: control | option)
            ),
            HotkeyBinding(
                id: "close", command: .windowState(.close), binding: KeyBinding(keyCode: 13, modifiers: command)
            ),
            HotkeyBinding(id: "next", command: .workspace(.next), binding: KeyBinding(keyCode: 105, modifiers: 0))
        ])
        for (flags, expected) in [
            (rawControl, 0), (rawControl | rawOption, 1), (rawControl | rawOption, 1), (rawControl, 1), (0, 1),
            (rawCommand, 1), (0, 1), (rawControl | rawOption, 2)
        ] {
            intentMonitor.handleFlagsChanged(rawFlags: flags)
            XCTAssertEqual(intents, expected)
        }
    }

    private struct Rig {
        let preview: WorkspaceSwipePreview
        let capture: OverviewThumbnailCapture
        let driver: OverviewPreviewTestDriver
    }

    private func makeRig(
        display: CGImage? = nil, now: @escaping () -> TimeInterval
    ) throws -> Rig {
        let wallpaper = try makeImage()
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in wallpaper }
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture,
            backdrop: WorkspaceSwipeBackdrop(wallpaperCache: cache), hasCaptureAccess: { true },
            captureDisplay: { _, _ in display }, snapshotSleep: { _ in throw CancellationError() }, now: now
        )
        addTeardownBlock { @MainActor in
            preview.stop()
            capture.clear()
            driver.finish()
        }
        return Rig(preview: preview, capture: capture, driver: driver)
    }

    private func publish(_ rig: Rig, stream index: Int) async throws {
        try await rig.driver.waitForStarts(index + 1)
        rig.driver.streams[index].completeStart()
        try await publishWorkspaceSwipeTestFrame(through: rig.driver.streams[index], into: rig.capture)
        try await rig.driver.waitForStops(index + 1)
    }

    private func item(_ index: Int) -> WorkspaceSwipePreview.Item {
        WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 553_001, windowId: 553_010 + index)),
            frame: CGRect(x: 40, y: 40, width: 400, height: 300)
        )
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 997), displayId: 997,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false, name: "Slide freshness test"
        )
    }

    private func makeImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 4800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }
}
