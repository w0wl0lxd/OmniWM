// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import IOSurface
import Metal
@testable import OmniWM
import OmniWMShellCore
import QuartzCore
import XCTest

@MainActor
final class ShellGroupEffectTests: XCTestCase {
    private func program() throws -> ShellShaderProgram {
        _ = try XCTUnwrap(ShellShaderGPU.device, "Group effect tests require Metal")
        let pipeline = try ShellShaderLibrary.pipeline(Data("""
        #define OMNI_TEXTURE
        float4 shade(float2 uv, constant OmniShader& shader, texture2d<float> image) {
            return omni_sample(image, uv + float2(shader.values.x, 0));
        }
        """.utf8), name: "group-test")
        let program = ShellShaderProgram(name: "group-test")
        program.finish(pipeline, failure: nil)
        return program
    }

    private func input(
        _ program: ShellShaderProgram,
        x: Float = 0,
        bleed: CGFloat = 0,
        rate: Int = 0,
        display: UInt32 = .max
    ) -> ShellGroupEffectInput {
        ShellGroupEffectInput(
            program: program,
            shader: ShellShaderInput(values: SIMD4(x, 0, 0, 0), rate: rate, colors: .init(repeating: .zero)),
            bleed: bleed, display: display
        )
    }

    private func waitForPublishedEffect(_ scene: ShellLayerScene, slot: Int32) async throws {
        let deadline = Date().addingTimeInterval(failureBound)
        while Date() < deadline {
            let published = ShellLayerScene.engineQueue.sync {
                scene.effects[slot]?.output.value(forKey: ShellGroupEffect.leaseKey) != nil
            }
            if published { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The group effect published no frame")
    }

    private func assertDisplayBudgetIsFree(_ display: UInt32) async throws {
        let deadline = Date().addingTimeInterval(failureBound)
        while Date() < deadline {
            if ShellGroupEffectBudget.reserve(bytes: ShellGroupEffectBudget.displayLimit, display: display) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The removed effect still holds its display budget")
    }

    private func ordinaryPixels(_ container: CALayer, width: Int, height: Int) throws -> [UInt32] {
        let bytes = try ShellOffscreenRenderer(root: container, width: width, height: height).render()
        return stride(from: 0, to: bytes.count, by: 4).map {
            UInt32(bytes[$0]) | UInt32(bytes[$0 + 1]) << 8 | UInt32(bytes[$0 + 2]) << 16 | UInt32(bytes[$0 + 3]) << 24
        }
    }

    func testRetainedSourceUpdatesWithoutCaptureForOutputChangesAndClearsOldPixels() async throws {
        let program = try program()
        let container = CALayer()
        container.isGeometryFlipped = true
        let source = CALayer()
        source.anchorPoint = .zero
        source.bounds = CGRect(x: 0, y: 0, width: 24, height: 16)
        let square = CALayer()
        square.anchorPoint = .zero
        square.frame = CGRect(x: 2, y: 3, width: 4, height: 4)
        square.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        source.addSublayer(square)
        container.addSublayer(source)
        let group = ShellGroupEffect(source: source, scale: 1, input: input(program))
        group.attach()
        let frames = AsyncStream.makeStream(of: ShellShaderDrawer.Frame.self)
        var next = frames.stream.makeAsyncIterator()
        let drawer = ShellShaderDrawer(
            scale: 1, container: container, queue: ShellLayerScene.engineQueue
        ) { frames.continuation.yield($0) }
        drawer.updateGroup(0, group: group)
        drawer.redrawGroups()
        let first = await next.next()
        drawer.finish(try XCTUnwrap(first))
        XCTAssertEqual(group.renders, 1)
        XCTAssertTrue(source.superlayer !== container)
        XCTAssertTrue(container.sublayers?.first === group.output)
        XCTAssertTrue(source.sublayers?.first === square)
        let baseline = try XCTUnwrap(group.resources)
        var oldPixel: [UInt8] = [0, 0, 0, 0]
        baseline.mapped.getBytes(&oldPixel, bytesPerRow: 4, from: MTLRegionMake2D(3, 4, 1, 1), mipmapLevel: 0)
        XCTAssertEqual(oldPixel, [0, 0, 255, 255])
        group.output.position = CGPoint(x: 100, y: 40)
        group.output.masksToBounds = true
        group.output.bounds.size = CGSize(width: 12, height: 8)
        drawer.redrawGroups()
        XCTAssertEqual(group.renders, 1)
        group.update(input(program, x: 0.1))
        drawer.updateGroup(0, group: group)
        drawer.redrawGroups()
        let warp = await next.next()
        drawer.finish(try XCTUnwrap(warp))
        XCTAssertEqual(group.renders, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        square.position.x = 12
        CATransaction.commit()
        group.invalidate()
        drawer.redrawGroups()
        let changed = await next.next()
        drawer.finish(try XCTUnwrap(changed))
        XCTAssertEqual(group.renders, 2)
        baseline.mapped.getBytes(&oldPixel, bytesPerRow: 4, from: MTLRegionMake2D(3, 4, 1, 1), mipmapLevel: 0)
        XCTAssertEqual(oldPixel, [0, 0, 0, 0])
        group.restore()
        drawer.remove(0)
        XCTAssertTrue(source.superlayer === container)
        XCTAssertTrue(source.sublayers?.first === square)
        frames.continuation.finish()
    }

    func testAGroupIsCapturedAgainWhenItsShapedTextChanges() async throws {
        let scene = ShellLayerScene(container: CALayer(), scale: 1)
        let effect = input(try program())
        let frame = CGRect(x: 0, y: 0, width: 40, height: 16)
        let frames = AsyncStream.makeStream(of: ShellShaderDrawer.Frame.self)
        var next = frames.stream.makeAsyncIterator()
        func text(_ string: String) -> ShellLayerCommand {
            let entry = ShellTextEntry(
                string, font: ShellTextStyle.font(for: 0), key: ShellTextKey(id: 1, style: 0), room: .infinity, limit: 1
            )
            return .shapedText(
                slot: 1, ShellTextPicture(text: entry.text, layout: entry.layout), color: CGColor(gray: 1, alpha: 1),
                fontSmoothing: true, animation: nil
            )
        }
        let group = try ShellLayerScene.engineQueue.sync {
            scene.shaders = ShellShaderDrawer(
                scale: 1, container: scene.container, queue: ShellLayerScene.engineQueue
            ) { frames.continuation.yield($0) }
            let commands: [ShellLayerCommand] = [
                .insert(slot: 0, parent: -1, kind: .group, after: -1), .frame(slot: 0, rect: frame, animation: nil),
                .insert(slot: 1, parent: 0, kind: .label, after: -1), .frame(slot: 1, rect: frame, animation: nil),
                text("First"), .effect(slot: 0, input: effect)
            ]
            for command in commands { scene.apply(command, animated: false) }
            scene.shaders?.redrawGroups()
            return try XCTUnwrap(scene.effects[0])
        }
        let drawn = await next.next()
        let first = try XCTUnwrap(drawn)
        XCTAssertNil(first.failure)
        ShellLayerScene.engineQueue.sync {
            scene.shaders?.finish(first)
            XCTAssertFalse(group.needsSource(at: 0))
            scene.apply(text("Second"), animated: false)
            XCTAssertTrue(group.needsSource(at: 0))
            scene.apply(.effect(slot: 0, input: nil), animated: false)
        }
        frames.continuation.finish()
    }

    func testOrientationNeutralOutputAndActualByteAdmission() async throws {
        let program = try program()
        let source = CALayer()
        source.anchorPoint = .zero
        source.bounds = CGRect(x: 0, y: 0, width: 8, height: 6)
        let stripe = CALayer()
        stripe.frame = CGRect(x: 0, y: 0, width: 8, height: 2)
        stripe.backgroundColor = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        source.addSublayer(stripe)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 2, width: 4, height: 2))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        let image = CALayer()
        image.frame = CGRect(x: 4, y: 2, width: 4, height: 4)
        image.contents = context.makeImage()
        source.addSublayer(image)
        let container = CALayer()
        container.isGeometryFlipped = true
        container.anchorPoint = .zero
        container.bounds = CGRect(x: 0, y: 0, width: 8, height: 6)
        container.addSublayer(source)
        let ordinary = try ordinaryPixels(container, width: 8, height: 6)
        let group = ShellGroupEffect(source: source, scale: 1, input: input(program, x: 1))
        group.attach()
        group.setNeutral(true)
        let frames = AsyncStream.makeStream(of: ShellShaderDrawer.Frame.self)
        var next = frames.stream.makeAsyncIterator()
        let drawer = ShellShaderDrawer(
            scale: 1, container: container, queue: ShellLayerScene.engineQueue
        ) { frames.continuation.yield($0) }
        drawer.updateGroup(0, group: group)
        drawer.redrawGroups()
        let completed = await next.next()
        drawer.finish(try XCTUnwrap(completed))
        let resources = try XCTUnwrap(group.resources)
        let surface = try XCTUnwrap(group.output.contents as? IOSurface)
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        for y in 0 ..< 6 {
            for x in 0 ..< 8 {
                XCTAssertEqual(
                    surface.baseAddress.load(fromByteOffset: y * surface.bytesPerRow + x * 4, as: UInt32.self),
                    ordinary[y * 8 + x]
                )
            }
            XCTAssertEqual(
                surface.baseAddress.load(fromByteOffset: y * surface.bytesPerRow + 4, as: UInt32.self),
                y < 2 ? 0xFF00_FF00 : 0
            )
        }
        XCTAssertEqual(resources.lease.bytes, resources.backing.reduce(0) { $0 + $1.allocationSize })
        group.restore()
        drawer.remove(0)
        frames.continuation.finish()
    }

    func testNeutralStaticGroupStopsAuthoredFramesButKeepsTheSourceRate() async throws {
        let program = try program()
        let container = CALayer()
        container.isGeometryFlipped = true
        let source = CALayer()
        source.anchorPoint = .zero
        source.bounds = CGRect(x: 0, y: 0, width: 8, height: 6)
        source.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        container.addSublayer(source)
        let group = ShellGroupEffect(source: source, scale: 1, input: input(program, rate: 30))
        group.attach()
        group.setNeutral(true)
        let frames = AsyncStream.makeStream(of: ShellShaderDrawer.Frame.self)
        var next = frames.stream.makeAsyncIterator()
        let drawer = ShellShaderDrawer(
            scale: 1, container: container, queue: ShellLayerScene.engineQueue
        ) { frames.continuation.yield($0) }
        drawer.updateGroup(0, group: group)
        drawer.redrawGroups()
        XCTAssertEqual(drawer.timerRate, 0)
        let completed = await next.next()
        drawer.finish(try XCTUnwrap(completed))
        drawer.redrawGroups()
        XCTAssertEqual(drawer.timerRate, 0)
        XCTAssertEqual(group.renders, 1)
        let shader = group.input.shader
        XCTAssertEqual(ShellShaderDrawer.rate(input: shader, neutral: true, sourceRate: 60), 60)
        XCTAssertEqual(ShellShaderDrawer.rate(input: shader, neutral: true, sourceRate: 0), 0)
        group.restore()
        drawer.remove(0)
        frames.continuation.finish()
    }

    func testEffectsHoldOnePictureWhileMotionIsOffOrPowerIsSaved() async throws {
        let rate = 30
        let name = "still.metal"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("""
        float4 shade(float2 uv, constant OmniShader& shader) {
            return shader.time > 0 ? float4(1, 0, 0, 1) : float4(0, shader.values.x, 1, 1);
        }
        """.utf8).write(to: directory.appendingPathComponent(name))
        let motion = MotionPolicy()
        let resources = ShellResources(motion: motion)
        let program = resources.shaders.program(source: name, directories: [directory])
        await waitForShaders(in: resources.shaders) { !program.isCompiling }
        _ = try XCTUnwrap(program.pipeline, program.failure ?? name)
        ShellWidgetSurface.savesPowerOverride = false
        defer { ShellWidgetSurface.savesPowerOverride = nil }
        let fixture = ShellBackingScaleFixture(scale: 1, resources: resources, directories: [directory])
        var root = ShellBackingScaleFixture.node(.group, size: CGSize(width: 8, height: 6))
        root.subtree_end = 1
        root.effect_ref = 1
        fixture.apply([root], strings: [0, 1].map { "effect:\(rate):0:\($0):0:0:0:\(name)" })
        let surface = fixture.surface
        let scene = surface.scene
        let slot = surface.layout.core.rootHandle.slot
        let output = try ShellLayerScene.engineQueue.sync { try XCTUnwrap(scene.effects[slot]?.output) }
        func assertShows(_ color: UInt32, at expected: Int, line: UInt = #line) async {
            let (changes, changed) = boundedChanges()
            let observation = ShellLayerScene.engineQueue.sync {
                output.observe(\.contents) { _, _ in changed.yield() }
            }
            defer { ShellLayerScene.engineQueue.sync { observation.invalidate() } }
            await changes.wait(line: line) {
                ShellLayerScene.engineQueue.sync {
                    guard let shown = output.contents as? IOSurface else { return false }
                    shown.lock(options: .readOnly, seed: nil)
                    defer { shown.unlock(options: .readOnly, seed: nil) }
                    return shown.baseAddress.load(as: UInt32.self) == color
                }
            }
            XCTAssertEqual(ShellLayerScene.engineQueue.sync { scene.shaders?.timerRate }, expected, line: line)
            XCTAssertEqual(surface.animatesShaders, expected > 0, line: line)
        }
        let moving: UInt32 = 0xFFFF_0000
        let still: UInt32 = 0xFF00_00FF
        let changed: UInt32 = 0xFF00_FFFF
        await assertShows(moving, at: rate)
        for hold in [
            { motion.animationsEnabled = !$0 },
            { ShellWidgetSurface.savesPowerOverride = $0 }
        ] as [(Bool) -> Void] {
            hold(true)
            surface.refreshShaders()
            await assertShows(still, at: 0)
            root.effect_ref = 2
            fixture.apply([root], strings: [])
            await assertShows(changed, at: 0)
            root.effect_ref = 1
            fixture.apply([root], strings: [])
            await assertShows(still, at: 0)
            hold(false)
            surface.refreshShaders()
            await assertShows(moving, at: rate)
        }
        await ShellBackingScaleFixture.submit([.remove(slot: slot)], to: scene)
    }

    func testBudgetAndAxisRejectionLeaveTheOriginalContentVisible() throws {
        let program = try program()
        let container = CALayer()
        container.isGeometryFlipped = true
        let source = CALayer()
        source.bounds = CGRect(x: 0, y: 0, width: 4097, height: 1)
        container.addSublayer(source)
        let group = ShellGroupEffect(source: source, scale: 1, input: input(program))
        group.attach()
        XCTAssertFalse(group.prepare(at: CACurrentMediaTime()))
        XCTAssertTrue(source.superlayer === container)
        XCTAssertNil(group.output.superlayer)
        XCTAssertNil(ShellGroupEffectBudget.reserve(
            bytes: ShellGroupEffectBudget.displayLimit + 1,
            display: UInt32.max
        ))
        let display = UInt32.max - 1
        let reservation = try XCTUnwrap(ShellGroupEffectBudget.reserve(
            bytes: ShellGroupEffectBudget.displayLimit,
            display: display
        ))
        XCTAssertNil(ShellGroupEffectBudget.reserve(bytes: 1, display: display))
        let fitting = CALayer()
        fitting.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        container.addSublayer(fitting)
        let exhausted = ShellGroupEffect(source: fitting, scale: 1, input: ShellGroupEffectInput(
            program: program, shader: input(program).shader, bleed: 0, display: display
        ))
        exhausted.attach()
        XCTAssertFalse(exhausted.prepare(at: CACurrentMediaTime()))
        XCTAssertEqual(exhausted.allocations, 0)
        XCTAssertTrue(fitting.superlayer === container)
        withExtendedLifetime(reservation) {}
    }

    func testExplicitEffectCommandRecoversAfterBoundsRejection() async throws {
        let program = try program()
        let binding = input(program)
        let container = CALayer()
        container.isGeometryFlipped = true
        let scene = ShellLayerScene(container: container, scale: 1)
        let applied = AsyncStream.makeStream(of: Void.self)
        var next = applied.stream.makeAsyncIterator()
        scene.submit([
            .insert(slot: 0, parent: -1, kind: .group, after: -1),
            .frame(slot: 0, rect: CGRect(x: 0, y: 0, width: 4097, height: 1), animation: nil),
            .effect(slot: 0, input: binding)
        ], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()
        let rejected = ShellLayerScene.engineQueue.sync {
            (scene.effects[0]?.failed == true, scene.displayedLayer(0) === scene.layers[0])
        }
        XCTAssertTrue(rejected.0)
        XCTAssertTrue(rejected.1)
        scene.submit([
            .frame(slot: 0, rect: CGRect(x: 0, y: 0, width: 16, height: 16), animation: nil),
            .effect(slot: 0, input: binding)
        ], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()
        let recovered = ShellLayerScene.engineQueue.sync {
            (
                scene.effects[0]?.failed == false,
                scene.effects[0]?.output.superlayer === container,
                scene.effects[0]?.resources != nil
            )
        }
        XCTAssertTrue(recovered.0)
        XCTAssertTrue(recovered.1)
        XCTAssertTrue(recovered.2)
        scene.submit([.remove(slot: 0)], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()
        applied.continuation.finish()
    }

    func testScalarGestureAndSettlementInvalidateTheContainingSource() async throws {
        let program = try program()
        let container = CALayer()
        container.isGeometryFlipped = true
        let source = CALayer()
        source.anchorPoint = .zero
        source.bounds = CGRect(x: 0, y: 0, width: 24, height: 16)
        let square = CALayer()
        square.anchorPoint = .zero
        square.frame = CGRect(x: 2, y: 3, width: 4, height: 4)
        square.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        source.addSublayer(square)
        container.addSublayer(source)
        let group = ShellGroupEffect(source: source, scale: 1, input: input(program))
        group.attach()
        let frames = AsyncStream.makeStream(of: ShellShaderDrawer.Frame.self)
        var next = frames.stream.makeAsyncIterator()
        let drawer = ShellShaderDrawer(
            scale: 1, container: container, queue: ShellLayerScene.engineQueue
        ) { frames.continuation.yield($0) }
        drawer.updateGroup(0, group: group)
        drawer.redrawGroups()
        let initial = await next.next()
        drawer.finish(try XCTUnwrap(initial))
        XCTAssertEqual(group.renders, 1)
        let scene = ShellLayerScene(container: container, scale: 1)
        scene.layers = [0: source, 1: square]
        scene.parents = [1: 0]
        scene.effects = [0: group]
        scene.shaders = drawer
        scene.submit([
            .gesture(slot: 1, token: 1, value: ShellGestureTransform(dx: 4, dy: 0, scale: 1, opacity: 1))
        ], animated: false)
        let moved = await next.next()
        let movedFrame = try XCTUnwrap(moved)
        ShellLayerScene.engineQueue.sync { drawer.finish(movedFrame) }
        XCTAssertEqual(ShellLayerScene.engineQueue.sync { group.renders }, 2)
        scene.submit([.settleGesture(slot: 1, token: 1, velocity: .zero, animation: nil)], animated: false)
        let settled = await next.next()
        let settledFrame = try XCTUnwrap(settled)
        ShellLayerScene.engineQueue.sync { drawer.finish(settledFrame) }
        XCTAssertEqual(ShellLayerScene.engineQueue.sync { group.renders }, 3)
        scene.submit([.remove(slot: 0)], animated: false)
        ShellLayerScene.engineQueue.sync {}
        frames.continuation.finish()
    }

    func testGestureWrappedEffectSlotCleansUpOutputAndReleasesLeaseOnRemoval() async throws {
        let binding = try input(program(), display: UInt32.max - 2)
        let container = CALayer()
        container.isGeometryFlipped = true
        let scene = ShellLayerScene(container: container, scale: 1)
        let applied = AsyncStream.makeStream(of: Void.self)
        var next = applied.stream.makeAsyncIterator()
        scene.submit([
            .insert(slot: 0, parent: -1, kind: .group, after: -1),
            .frame(slot: 0, rect: CGRect(x: 0, y: 0, width: 16, height: 16), animation: nil),
            .effect(slot: 0, input: binding),
            .gesture(slot: 0, token: 1, value: ShellGestureTransform(dx: 8, dy: 4, scale: 1.1, opacity: 0.9))
        ], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()

        let mounted = ShellLayerScene.engineQueue.sync {
            let wrapper = scene.gestureLayers[0]?.layer
            return (
                wrapper != nil && wrapper?.superlayer === container,
                wrapper != nil && scene.effects[0]?.output.superlayer === wrapper,
                wrapper != nil && scene.displayedLayer(0) === wrapper,
                scene.layers[0]?.superlayer !== wrapper
            )
        }
        XCTAssertTrue(mounted.0, "Gesture wrapper should mount in the scene container")
        XCTAssertTrue(mounted.1, "Effect output should mount inside the gesture wrapper")
        XCTAssertTrue(mounted.2, "displayedLayer should return the outer gesture wrapper")
        XCTAssertTrue(mounted.3, "Source layer should remain inside the offscreen effect tree")

        try await waitForPublishedEffect(scene, slot: 0)
        let layers = ShellLayerScene.engineQueue.sync { (scene.effects[0]?.output, scene.layers[0]) }
        let output = try XCTUnwrap(layers.0)
        let source = try XCTUnwrap(layers.1)
        XCTAssertNotNil(output.contents, "Effect output should publish its surface before removal")

        scene.submit([.remove(slot: 0)], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()
        ShellLayerScene.engineQueue.sync {
            XCTAssertNil(scene.effects[0])
            XCTAssertNil(scene.gestureLayers[0])
            XCTAssertTrue(container.sublayers?.isEmpty ?? true, "Container should have no orphaned layers")
            XCTAssertNil(output.superlayer)
            XCTAssertNil(output.contents)
            XCTAssertNil(output.value(forKey: ShellGroupEffect.leaseKey))
            XCTAssertFalse(source.superlayer === container, "Source layer should not return to the container")
        }
        try await assertDisplayBudgetIsFree(UInt32.max - 2)
        applied.continuation.finish()
    }

    func testRetainedExitKeepsTheEffectSurfaceUntilTheExitFinishes() async throws {
        let binding = try input(program(), display: UInt32.max - 3)
        let container = CALayer()
        container.isGeometryFlipped = true
        let scene = ShellLayerScene(container: container, scale: 1)
        let applied = AsyncStream.makeStream(of: Void.self)
        var next = applied.stream.makeAsyncIterator()
        var paint = ShellLayerPaint(
            fill: nil, border: nil, borderWidth: 0, radius: 0, opacity: 1, scale: 1, shadow: nil, shadowRadius: 0
        )
        paint.exit = ShellPresence(
            opacity: 0, scale: 0.95, offset: .zero,
            animation: ShellAnimation(motion: .ease(seconds: 0.2), speed: 1)
        )
        scene.submit([
            .insert(slot: 0, parent: -1, kind: .group, after: -1),
            .frame(slot: 0, rect: CGRect(x: 0, y: 0, width: 16, height: 16), animation: nil),
            .paint(slot: 0, paint, animation: nil),
            .effect(slot: 0, input: binding),
            .gesture(slot: 0, token: 1, value: ShellGestureTransform(dx: 2, dy: 2, scale: 1, opacity: 1))
        ], animated: false) { applied.continuation.yield(()) }
        _ = await next.next()
        try await waitForPublishedEffect(scene, slot: 0)

        try ShellLayerScene.engineQueue.sync {
            let output = try XCTUnwrap(scene.effects[0]?.output)
            scene.remove(0, animated: true)
            XCTAssertNil(scene.effects[0])
            XCTAssertEqual(scene.presence.retained.count, 1, "Animated removal should retain the exiting subtree")
            XCTAssertNotNil(output.contents, "The exiting subtree should keep its rendered surface")
            XCTAssertNotNil(output.value(forKey: ShellGroupEffect.leaseKey), "The surface should stay in the budget")

            scene.finishAllPresenceExits()
            XCTAssertTrue(scene.presence.retained.isEmpty)
            XCTAssertTrue(container.sublayers?.isEmpty ?? true)
            XCTAssertNil(output.contents)
            XCTAssertNil(output.value(forKey: ShellGroupEffect.leaseKey))
        }
        try await assertDisplayBudgetIsFree(UInt32.max - 3)
        applied.continuation.finish()
    }

    func testWidgetSurfaceResetClearsEffectBindingsAndStaleHandlesEmitNilEffect() {
        let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false))
        let surface = ShellWidgetSurface(scale: 1, resources: resources, directories: [])
        let text = ShellTextStore()
        let recipe = ShellEffectRecipe("effect:0:0:0:0:0:0:blur")
        XCTAssertNotNil(recipe)
        if let recipe {
            surface.effects[3] = ShellWidgetSurface.EffectBinding(
                handle: ElementHandle(slot: 3, generation: 99),
                reference: 1,
                recipe: recipe,
                program: ShellShaderProgram(name: "blur"),
                display: nil,
                size: CGSize(width: 16, height: 16)
            )
            let commands = surface.effectCommands(text: text)
            XCTAssertTrue(commands.contains { command in
                if case let .effect(slot, input) = command {
                    return slot == 3 && input == nil
                }
                return false
            }, "Stale handle bindings must emit .effect(slot:, input: nil)")
            XCTAssertTrue(surface.effects.isEmpty)

            surface.effects[5] = ShellWidgetSurface.EffectBinding(
                handle: ElementHandle(slot: 5, generation: 42),
                reference: 1,
                recipe: recipe,
                program: ShellShaderProgram(name: "blur"),
                display: nil,
                size: CGSize(width: 16, height: 16)
            )
            surface.reset(text: text)
            XCTAssertTrue(surface.effects.isEmpty, "reset(text:) must clear tracked effect bindings")
        }
    }
}
