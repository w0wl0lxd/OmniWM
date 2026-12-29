// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreVideo
import IOSurface
import Metal
import QuartzCore

final class ShellShaderDrawer {
    static let frameBudget: CFTimeInterval = 0.008
    static let overrunLimit = 3
    static let maximumPixels = 4096
    static let timeWrap: CFTimeInterval = 86400
    static let transitionRate = 60

    typealias Completion = @Sendable (Frame) -> Void

    final class Target {
        let layer: CALayer
        let token: Int
        let start = CACurrentMediaTime()
        var program: ShellShaderProgram?
        var input: ShellShaderInput
        var image: CGImage?
        var source: (any MTLTexture)?
        var revision = 0
        var surfaces: [IOSurface] = []
        var textures: [any MTLTexture] = []
        var scale: CGFloat = 0
        var width = 0
        var height = 0
        var next = 0
        var inFlight = false
        var pending = false
        var lastDraw: CFTimeInterval = 0
        var overruns = 0
        var mask: ShellLayerMask?
        var displayed: Int?
        var group: ShellGroupEffect?

        init(layer: CALayer, token: Int, input: ShellShaderInput) {
            self.layer = layer
            self.token = token
            self.input = input
        }
    }

    private let emptySource = ShellShaderTexture.make(nil)
    var scale: CGFloat
    let container: CALayer
    let queue: DispatchSerialQueue
    let completion: Completion
    private let published: ((Int32) -> Void)?
    let bands: ShellSpectrumBands
    var targets: [Int32: Target] = [:]
    private var tokens = 0
    var visible = true
    var transition = ShellShaderTransition.settled
    var stage: ShellShaderStage?
    var timer: (any DispatchSourceTimer)?
    var timerRate = 0

    init(
        scale: CGFloat,
        container: CALayer,
        queue: DispatchSerialQueue,
        bands: ShellSpectrumBands = .live,
        published: ((Int32) -> Void)? = nil,
        completion: @escaping Completion
    ) {
        self.scale = scale
        self.container = container
        self.queue = queue
        self.bands = bands
        self.completion = completion
        self.published = published
    }

    deinit {
        timer?.cancel()
    }

    func update(
        _ slot: Int32,
        layer: CALayer,
        program: ShellShaderProgram?,
        input: ShellShaderInput,
        mask: ShellLayerMask? = nil
    ) {
        let target: Target
        if let existing = targets[slot] {
            target = existing
        } else {
            tokens += 1
            target = Target(layer: layer, token: tokens, input: input)
            targets[slot] = target
        }
        if target.program !== program {
            target.overruns = 0
        }
        target.revision += 1
        if target.image !== input.image || target.source == nil {
            target.image = input.image
            target.source = input.image.flatMap { ShellShaderTexture.make($0) } ?? emptySource
        }
        target.program = program
        target.input = input
        target.mask = mask
        if program?.pipeline == nil, program?.isCompiling != true {
            clear(target)
        }
        draw(slot, target)
        updateTimer()
    }

    func updateGroup(_ slot: Int32, group: ShellGroupEffect) {
        let target: Target
        if let existing = targets[slot] {
            target = existing
        } else {
            tokens += 1
            target = Target(layer: group.output, token: tokens, input: group.input.shader)
            targets[slot] = target
        }
        if target.program !== group.input.program { target.overruns = 0 }
        target.revision += 1
        target.program = group.input.program
        target.input = group.input.shader
        target.group = group
        target.pending = true
    }

    func redrawGroups() {
        let now = CACurrentMediaTime()
        for (slot, target) in targets where target.group != nil
            && (target.pending || target.group?.needsSource(at: now) == true)
        {
            draw(slot, target)
        }
        updateTimer()
    }

    func alpha(_ slot: Int32, at point: CGPoint) -> Float? {
        guard let target = targets[slot], let index = target.displayed, target.surfaces.indices.contains(index)
        else { return nil }
        let rect = target.layer.bounds.standardized
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0
        else { return nil }
        guard point.x.isFinite, point.y.isFinite, rect.contains(point) else { return 0 }
        let surface = target.surfaces[index]
        let width = surface.width
        let height = surface.height
        let bytesPerRow = surface.bytesPerRow
        let required = height.multipliedReportingOverflow(by: bytesPerRow)
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              !required.overflow, surface.allocationSize >= required.partialValue
        else { return nil }
        guard surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let rawX = (point.x - rect.minX) / rect.width * CGFloat(width)
        let rawY = (point.y - rect.minY) / rect.height * CGFloat(height)
        let clampedX = min(max(rawX.isNaN ? 0 : rawX, 0), CGFloat(width - 1))
        let clampedY = min(max(rawY.isNaN ? 0 : rawY, 0), CGFloat(height - 1))
        let x = max(0, min(Int(clampedX), width - 1))
        let y = max(0, min(Int(clampedY), height - 1))
        let alpha = surface.baseAddress.load(fromByteOffset: y * bytesPerRow + x * 4 + 3, as: UInt8.self)
        return Float(alpha) / 255
    }

    func setMask(_ slot: Int32, _ mask: ShellLayerMask?) {
        guard let target = targets[slot] else { return }
        target.mask = mask
        if let mask, target.program?.pipeline == nil, target.program?.isCompiling != true {
            Self.unmask(mask)
        }
    }

    func resize(_ slot: Int32) {
        guard let target = targets[slot] else { return }
        let scale = Self.scale(for: target.layer.bounds.size, backingScale: scale)
        let (width, height) = Self.pixels(of: target.layer.bounds.size, scale: scale)
        guard scale != target.scale || width != target.width || height != target.height else { return }
        draw(slot, target)
    }

    func remove(_ slot: Int32) {
        guard targets.removeValue(forKey: slot) != nil else { return }
        updateTimer()
    }

    func setTransition(_ next: ShellShaderTransition) {
        guard transition != next else { return }
        transition = next
        redrawAll(deferGroups: true)
        updateTimer()
    }

    func updateBackingScale(_ next: CGFloat) {
        guard next != scale else { return }
        scale = next
        for target in targets.values {
            target.revision += 1
            target.displayed = nil
            target.pending = true
        }
        redrawAll(deferGroups: true)
        updateTimer()
    }

    func setStage(_ next: ShellShaderStage?) {
        guard stage != next else { return }
        stage = next
        redrawAll(deferGroups: true)
    }

    func redrawAll(deferGroups: Bool = false) {
        for (slot, target) in targets {
            if deferGroups, target.group != nil { target.pending = true }
            else { draw(slot, target) }
        }
    }

    func setVisible(_ isVisible: Bool) {
        guard visible != isVisible else { return }
        visible = isVisible
        if isVisible {
            for (slot, target) in targets {
                if target.group != nil { target.pending = true }
                else { draw(slot, target) }
            }
        }
        updateTimer()
    }

    func finish(_ frame: Frame) {
        let program = frame.program
        let index = frame.index
        guard let target = targets[frame.slot], target.token == frame.token else { return }
        target.inFlight = false
        target.group?.finishFrame(sourceGPU: frame.sourceDuration, totalGPU: frame.totalDuration)
        let current = target.program === program
        if handleFailure(frame, target: target, current: current) { return }
        guard acceptFrameBudget(frame, target: target, current: current) else { return }
        guard current, target.revision == frame.revision else {
            if target.pending { draw(frame.slot, target) }
            return
        }
        guard index < target.surfaces.count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.layer.contents = target.surfaces[index]
        target.layer.setValue(frame.lease, forKey: ShellGroupEffect.leaseKey)
        target.displayed = index
        if let mask = target.mask {
            mask.layer.contents = target.surfaces[index]
            if mask.host.mask !== mask.layer {
                mask.host.mask = mask.layer
            }
        }
        CATransaction.commit()
        published?(frame.slot)
        target.next = 1 - index
        if target.pending {
            draw(frame.slot, target)
        }
    }

    private func handleFailure(_ frame: Frame, target: Target, current: Bool) -> Bool {
        let program = frame.program
        if let failure = frame.failure {
            program.fail(failure)
            if current {
                clear(target)
            } else if target.pending {
                draw(frame.slot, target)
            }
            return true
        }
        return false
    }

    private func acceptFrameBudget(_ frame: Frame, target: Target, current: Bool) -> Bool {
        let program = frame.program
        if current, frame.duration > Self.frameBudget {
            target.overruns += 1
            if target.overruns >= Self.overrunLimit {
                program.fail("took \(Int((frame.duration * 1000).rounded())) ms per frame, over the 8 ms budget")
                clear(target)
                return false
            }
        } else if current {
            target.overruns = 0
        }
        return true
    }

    func clear(_ target: Target) {
        if let group = target.group {
            group.restore()
            target.surfaces.removeAll()
            target.textures.removeAll()
            target.source = nil
            target.displayed = nil
            target.pending = false
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.layer.contents = nil
        target.displayed = nil
        target.layer.setValue(nil, forKey: ShellGroupEffect.leaseKey)
        if let mask = target.mask {
            Self.unmask(mask)
        }
        CATransaction.commit()
    }

    private static func unmask(_ mask: ShellLayerMask) {
        mask.layer.contents = nil
        if mask.host.mask === mask.layer {
            mask.host.mask = nil
        }
    }
}
