// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreVideo
import IOSurface
import Metal
import QuartzCore

extension ShellShaderDrawer {
    func draw(_ slot: Int32, _ target: Target) {
        guard visible,
              let program = target.program,
              let authoredPipeline = program.pipeline,
              let device = ShellShaderGPU.device,
              let queue = ShellShaderGPU.queue
        else {
            return
        }
        guard ready(target, device: device) else { return }
        let pipeline = target.group?.neutral == true ? target.group?.identityPipeline : authoredPipeline
        guard let pipeline else { return }
        let index = target.next
        guard target.textures.indices.contains(index),
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: Self.pass(into: target.textures[index]))
        else {
            target.group?.disable("output pass could not be encoded")
            return
        }
        let now = CACurrentMediaTime()
        encode(target, pipeline: pipeline, encoder: encoder, at: now)
        target.inFlight = true
        target.group?.beginFrame()
        target.pending = false
        target.lastDraw = now
        let completion = completion
        let submitted = Frame(
            slot: slot, token: target.token, index: index, program: program, revision: target.revision,
            failure: nil, duration: 0, lease: target.group?.lease
        )
        let timing = target.group?.timing
        buffer.addCompletedHandler { buffer in
            Self.complete(buffer, submitted: submitted, timing: timing, completion: completion)
        }
        buffer.commit()
    }

    private func encode(
        _ target: Target, pipeline: any MTLRenderPipelineState,
        encoder: any MTLRenderCommandEncoder, at now: CFTimeInterval
    ) {
        var uniforms = target.input.uniforms(
            size: target.layer.bounds.size,
            scale: target.scale,
            elapsed: now - target.start,
            now: now,
            transition: transition,
            stage: stage(in: target.layer),
            audio: target.input.audio ? bands.current : .init(repeating: 0)
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(target.source, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShellShaderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func ready(_ target: Target, device: any MTLDevice) -> Bool {
        if let group = target.group {
            target.scale = scale
            guard !target.inFlight else {
                target.pending = true
                return false
            }
            guard group.prepare(at: CACurrentMediaTime()), let resources = group.resources else {
                if group.failed {
                    clear(target)
                } else {
                    target.pending = false
                }
                return false
            }
            if target.textures.first !== resources.outputs.first {
                target.surfaces = resources.surfaces
                target.textures = resources.outputs
                target.width = resources.source.width
                target.height = resources.source.height
                target.displayed = nil
                target.next = 0
            }
            target.source = resources.mapped
            return true
        }
        target.scale = Self.scale(for: target.layer.bounds.size, backingScale: scale)
        let (width, height) = Self.pixels(of: target.layer.bounds.size, scale: target.scale)
        guard width > 0, height > 0 else { return false }
        guard !target.inFlight else {
            target.pending = true
            return false
        }
        if width != target.width || height != target.height {
            return allocate(target, width: width, height: height, device: device)
        }
        return true
    }

    private func stage(in layer: CALayer) -> ShellShaderStage? {
        stage.map { stage in
            ShellShaderStage(
                anchor: layer.convert(stage.anchor, from: container),
                content: layer.convert(stage.content, from: container)
            )
        }
    }

    private func allocate(_ target: Target, width: Int, height: Int, device: any MTLDevice) -> Bool {
        var surfaces: [IOSurface] = []
        var textures: [any MTLTexture] = []
        for _ in 0 ..< 2 {
            guard let surface = IOSurface(properties: [
                .width: width,
                .height: height,
                .bytesPerElement: 4,
                .pixelFormat: kCVPixelFormatType_32BGRA
            ]) else {
                return false
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
                return false
            }
            surfaces.append(surface)
            textures.append(texture)
        }
        target.surfaces = surfaces
        target.textures = textures
        target.displayed = nil
        target.width = width
        target.height = height
        target.next = 0
        return true
    }

    private var shaderRate: Int {
        targets.values.lazy.filter { $0.program?.pipeline != nil && $0.group?.failed != true }.map {
            Self.rate(
                input: $0.input,
                neutral: $0.group?.neutral == true,
                sourceRate: $0.group?.sourceRate ?? 0
            )
        }.max() ?? 0
    }

    static func timerLeewayMilliseconds(for rate: Int) -> Int {
        guard rate > 0 else { return 0 }
        return min(10, max(2, 250 / rate))
    }

    func updateTimer() {
        let drawsTransition = transition.drivesFrames(at: CACurrentMediaTime())
            && targets.values.contains { $0.program?.pipeline != nil }
        let rate = visible ? max(shaderRate, drawsTransition ? Self.transitionRate : 0) : 0
        guard rate != timerRate else { return }
        timerRate = rate
        timer?.cancel()
        timer = nil
        guard rate > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let leewayMs = Self.timerLeewayMilliseconds(for: rate)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(1_000_000_000 / rate),
            leeway: .milliseconds(leewayMs)
        )
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = CACurrentMediaTime()
        guard !transition.drivesFrames(at: now) else {
            redrawAll()
            return
        }
        if timerRate > shaderRate {
            redrawAll()
            updateTimer()
            return
        }
        for (slot, target) in targets {
            let rate = Self.rate(
                input: target.input,
                neutral: target.group?.neutral == true,
                sourceRate: target.group?.sourceRate ?? 0
            )
            guard rate > 0, now - target.lastDraw >= 1 / Double(rate) - 0.002 else { continue }
            draw(slot, target)
        }
        updateTimer()
    }
}
