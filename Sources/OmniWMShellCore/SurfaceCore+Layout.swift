// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension SurfaceCore {
    static let autoShaderSize: Float = 16

    @inline(__always) static func nonNegativeFinite(_ value: Float) -> Float {
        value.isFinite && value > 0 ? value : 0
    }

    @inline(__always) static func finiteOrZero(_ value: Float) -> Float {
        value.isFinite ? value : 0
    }

    mutating func measure(slot: Int32) -> Size2 {
        let slotIndex = Int(slot)
        if flags[slotIndex] & flagMeasureDirty == 0 {
            return measured[slotIndex]
        }
        var style = layout[slotIndex]
        if kind[slotIndex] == .glass { style.axis = .overlay }
        var size = switch kind[slotIndex] {
        case .label:
            measureText(slotIndex)
        case .group,
             .box,
             .glass:
            measureChildren(of: slotIndex, style: style)
        case .shader:
            Size2(width: Self.autoShaderSize, height: Self.autoShaderSize)
        case .path:
            Size2(
                width: content[slotIndex].params.z.isFinite && content[slotIndex].params.z > 0
                    ? content[slotIndex].params.z : Self.autoShaderSize,
                height: content[slotIndex].params.w.isFinite && content[slotIndex].params.w > 0
                    ? content[slotIndex].params.w : Self.autoShaderSize
            )
        case .symbol,
             .image,
             .bitmap,
             .progress,
             .slider,
             .shape,
             .input:
            Size2(width: 0, height: 0)
        }
        let maxWidth = Self.nonNegativeFinite(content[slotIndex].maxWidth)
        if content[slotIndex].marquee, maxWidth > 0 {
            size.width = Swift.min(size.width, maxWidth)
        }
        if style.width.isFinite, style.width >= 0 {
            size.width = style.width
        }
        if style.height.isFinite, style.height >= 0 {
            size.height = style.height
        }
        size.width = Self.nonNegativeFinite(size.width)
        size.height = Self.nonNegativeFinite(size.height)
        measured[slotIndex] = size
        flags[slotIndex] &= ~flagMeasureDirty
        return size
    }

    func measureText(_ slotIndex: Int) -> Size2 {
        let current = content[slotIndex]
        let textID = current.reserve != 0 ? current.reserve : current.text
        guard textID != 0, let measureFunction else { return Size2(width: 0, height: 0) }
        var width: Float = 0
        var height: Float = 0
        let maxWidth = Self.nonNegativeFinite(current.maxWidth)
        measureFunction(measureContext, textID, current.style, maxWidth, current.lines, &width, &height)
        width = Self.nonNegativeFinite(width)
        height = Self.nonNegativeFinite(height)
        if maxWidth > 0 {
            width = Swift.min(width, maxWidth)
        }
        return Size2(width: width, height: height)
    }

    mutating func measureChildren(of slotIndex: Int, style: LayoutStyle) -> Size2 {
        var mainTotal: Float = 0
        var crossMax: Float = 0
        var count = 0
        var child = firstChild[slotIndex]
        while child >= 0 {
            let childSize = measure(slot: child)
            switch style.axis {
            case .row:
                mainTotal += childSize.width
                crossMax = Swift.max(crossMax, childSize.height)
            case .column:
                mainTotal += childSize.height
                crossMax = Swift.max(crossMax, childSize.width)
            case .overlay:
                if !fills(Int(child), across: true) {
                    mainTotal = Swift.max(mainTotal, childSize.width)
                }
                if !fills(Int(child), across: false) {
                    crossMax = Swift.max(crossMax, childSize.height)
                }
            }
            count += 1
            child = nextSibling[Int(child)]
        }
        if count > 1, style.axis != .overlay {
            mainTotal += Self.nonNegativeFinite(style.gap) * Float(count - 1)
        }
        let inset = Self.nonNegativeFinite(style.padding) * 2
        return switch style.axis {
        case .row,
             .overlay:
            Size2(width: Self.nonNegativeFinite(mainTotal + inset), height: Self.nonNegativeFinite(crossMax + inset))
        case .column:
            Size2(width: Self.nonNegativeFinite(crossMax + inset), height: Self.nonNegativeFinite(mainTotal + inset))
        }
    }

    mutating func arrange(slot: Int32, to newFrame: Rect, patches: inout PatchBuffer) {
        let slotIndex = Int(slot)
        let old = frame[slotIndex]
        if old != newFrame {
            frame[slotIndex] = newFrame
            patches.ops.append(.setFrame(handle(slot), newFrame))
        }
        let resized = !(old.width == newFrame.width && old.height == newFrame.height)
        guard resized || flags[slotIndex] & flagLayoutDirty != 0 else { return }
        flags[slotIndex] &= ~flagLayoutDirty
        guard firstChild[slotIndex] >= 0 else { return }
        if layout[slotIndex].axis == .overlay || kind[slotIndex] == .glass {
            arrangeOverlay(slotIndex, in: newFrame, patches: &patches)
        } else {
            arrangeLinear(slotIndex, in: newFrame, patches: &patches)
        }
    }

    mutating func arrangeOverlay(_ slotIndex: Int, in newFrame: Rect, patches: inout PatchBuffer) {
        let bleed = slotIndex == Int(root) ? rootBleed : Insets()
        let bleedLeft = Self.finiteOrZero(bleed.left)
        let bleedTop = Self.finiteOrZero(bleed.top)
        let bleedRight = Self.finiteOrZero(bleed.right)
        let bleedBottom = Self.finiteOrZero(bleed.bottom)
        var child = firstChild[slotIndex]
        while child >= 0 {
            var size = measured[Int(child)]
            let style = layout[Int(child)]
            if style.axis != .overlay,
               content[Int(child)].scrolls || scrollingLength(of: Int(child), along: style.axis) > 0
            {
                if style.axis == .row {
                    size.width = Swift.min(size.width, newFrame.width)
                } else {
                    size.height = Swift.min(size.height, newFrame.height)
                }
            }
            let fillsWidth = fills(Int(child), across: true)
            let fillsHeight = fills(Int(child), across: false)
            let dx = Self.finiteOrZero(style.dx)
            let dy = Self.finiteOrZero(style.dy)
            let childFrame = Rect(
                x: (fillsWidth ? -bleedLeft : Self.aligned(style.align & 3, free: newFrame.width - size.width)) + dx,
                y: (fillsHeight ? -bleedTop : Self.aligned(style.align >> 2 & 3, free: newFrame.height - size.height))
                    + dy,
                width: fillsWidth ? Swift.max(0, newFrame.width + bleedLeft + bleedRight) : size.width,
                height: fillsHeight ? Swift.max(0, newFrame.height + bleedTop + bleedBottom) : size.height
            )
            arrange(slot: child, to: childFrame, patches: &patches)
            child = nextSibling[Int(child)]
        }
    }

    func fills(_ slotIndex: Int, across horizontal: Bool) -> Bool {
        (kind[slotIndex] == .shader || kind[slotIndex] == .path || kind[slotIndex] == .glass
            || kind[slotIndex] == .shape)
            && (horizontal ? layout[slotIndex].width : layout[slotIndex].height) < 0
    }

    mutating func clampScroll(_ slotIndex: Int, limit: Float, patches: inout PatchBuffer) {
        scrollLimit[slotIndex] = limit
        guard scrollOffset[slotIndex] > limit else { return }
        scrollOffset[slotIndex] = limit
        patches.ops.append(.setScroll(
            handle(Int32(slotIndex)),
            offset: limit,
            vertical: layout[slotIndex].axis == .column
        ))
    }

    func scrolls(_ slotIndex: Int, along axis: Axis) -> Bool {
        content[slotIndex].scrolls && layout[slotIndex].axis == axis
    }

    func scrollingLength(of slotIndex: Int, along axis: Axis) -> Float {
        var length: Float = 0
        var child = firstChild[slotIndex]
        while child >= 0 {
            if scrolls(Int(child), along: axis) {
                length += axis == .row ? measured[Int(child)].width : measured[Int(child)].height
            }
            child = nextSibling[Int(child)]
        }
        return length
    }

    static func aligned(_ edge: UInt8, free: Float) -> Float {
        switch edge {
        case 1: 0
        case 2: free
        default: free / 2
        }
    }

    struct LinearMetrics {
        var used: Float
        var growTotal: Float
        var shrinkable: Float
    }

    func linearMetrics(_ slotIndex: Int, style: LayoutStyle, row: Bool) -> LinearMetrics {
        var used: Float = Self.nonNegativeFinite(style.padding) * 2
        var growTotal: Float = 0
        var shrinkable: Float = 0
        var count = 0
        var child = firstChild[slotIndex]
        while child >= 0 {
            let childIndex = Int(child)
            let size = measured[childIndex]
            let mainSize = row ? size.width : size.height
            used += mainSize
            growTotal += Self.nonNegativeFinite(layout[childIndex].grow)
            if scrolls(childIndex, along: style.axis) {
                shrinkable += mainSize
            }
            count += 1
            child = nextSibling[childIndex]
        }
        if count > 1 {
            used += Self.nonNegativeFinite(style.gap) * Float(count - 1)
        }
        return LinearMetrics(used: used, growTotal: growTotal, shrinkable: shrinkable)
    }

    mutating func arrangeLinear(_ slotIndex: Int, in newFrame: Rect, patches: inout PatchBuffer) {
        let style = layout[slotIndex]
        let row = style.axis == .row
        let padding = Self.nonNegativeFinite(style.padding)
        let gap = Self.nonNegativeFinite(style.gap)
        let metrics = linearMetrics(slotIndex, style: style, row: row)
        let available = row ? newFrame.width : newFrame.height
        let crossAvailable = row ? newFrame.height : newFrame.width
        let free = Swift.max(0, available - metrics.used)
        let overflow = Swift.max(0, metrics.used - available)
        let absorbed = metrics.shrinkable > 0 ? Swift.min(overflow, metrics.shrinkable) : 0
        if content[slotIndex].scrolls {
            clampScroll(slotIndex, limit: Swift.max(0, overflow - absorbed), patches: &patches)
        }
        var cursor = padding
        var child = firstChild[slotIndex]
        while child >= 0 {
            let childIndex = Int(child)
            let size = measured[childIndex]
            var main = row ? size.width : size.height
            let grow = Self.nonNegativeFinite(layout[childIndex].grow)
            if metrics.growTotal > 0, metrics.growTotal.isFinite, grow > 0 {
                main += free * (grow / metrics.growTotal)
            }
            if absorbed > 0, metrics.shrinkable > 0, scrolls(childIndex, along: style.axis) {
                main = Swift.max(0, main - absorbed * (main / metrics.shrinkable))
            }
            let cross = row ? size.height : size.width
            let crossPosition = style.centerCross ? (crossAvailable - cross) / 2 : padding
            let childFrame = row
                ? Rect(x: cursor, y: crossPosition, width: main, height: cross)
                : Rect(x: crossPosition, y: cursor, width: cross, height: main)
            arrange(slot: child, to: childFrame, patches: &patches)
            cursor += main + gap
            child = nextSibling[childIndex]
        }
    }
}
