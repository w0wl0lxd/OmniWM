// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

public struct PatchBuffer: ~Copyable {
    var ops: Slab<PatchOp>

    public init(capacity: Int) {
        ops = Slab(capacity: capacity)
    }

    deinit {}

    public var count: Int {
        ops.count
    }

    public func op(at index: Int) -> PatchOp {
        ops[index]
    }

    public mutating func removeAll() {
        ops.removeAll()
    }
}

let flagAlive: UInt8 = 1
let flagMeasureDirty: UInt8 = 2
let flagLayoutDirty: UInt8 = 4
let flagWraps: UInt8 = 8
let flagTextPending: UInt8 = 16
let unkeyedMarker: UInt64 = 1 << 63

public struct SurfaceCore: ~Copyable {
    var generation: Slab<UInt32>
    var kind: Slab<ElementKind>
    var emptyPlaces: Slab<UInt16>
    var parent: Slab<Int32>
    var firstChild: Slab<Int32>
    var lastChild: Slab<Int32>
    var nextSibling: Slab<Int32>
    var key: Slab<UInt64>
    var layout: Slab<LayoutStyle>
    var paint: Slab<Paint>
    var content: Slab<Content>
    var frame: Slab<Rect>
    var measured: Slab<Size2>
    var fitted: Slab<Size2>
    var offered: Slab<Float>
    var shaped: Slab<UInt32>
    var releasedText: Slab<UInt32>
    var scrollOffset: Slab<Float>
    var scrollLimit: Slab<Float>
    var flags: Slab<UInt8>
    var freeSlots: Slab<Int32>
    var root: Int32
    var newChildren: Slab<Int32>
    var oldChildren: Slab<Int32>
    var matches: Slab<Int32>
    var marks: Slab<UInt8>
    var hashKeys: Slab<UInt64>
    var hashValues: Slab<Int32>
    var lisTails: Slab<Int32>
    var lisPrevious: Slab<Int32>
    var freeStack: Slab<Int32>
    var measureFunction: MeasureText?
    var shapeFunction: ShapeText?
    var measureContext: UnsafeMutableRawPointer?
    public internal(set) var liveCount: Int
    public internal(set) var effectCount: Int
    public internal(set) var inputCount: Int
    public private(set) var rootBleed: Insets
    public private(set) var rootLimit: Size2
    public var rootFillsLimit: Bool

    public init(capacity: Int) {
        generation = Slab(capacity: capacity)
        kind = Slab(capacity: capacity)
        emptyPlaces = Slab(capacity: capacity)
        parent = Slab(capacity: capacity)
        firstChild = Slab(capacity: capacity)
        lastChild = Slab(capacity: capacity)
        nextSibling = Slab(capacity: capacity)
        key = Slab(capacity: capacity)
        layout = Slab(capacity: capacity)
        paint = Slab(capacity: capacity)
        content = Slab(capacity: capacity)
        frame = Slab(capacity: capacity)
        measured = Slab(capacity: capacity)
        fitted = Slab(capacity: capacity)
        offered = Slab(capacity: capacity)
        shaped = Slab(capacity: capacity)
        releasedText = Slab(capacity: 16)
        scrollOffset = Slab(capacity: capacity)
        scrollLimit = Slab(capacity: capacity)
        flags = Slab(capacity: capacity)
        freeSlots = Slab(capacity: capacity)
        root = -1
        newChildren = Slab(capacity: 256)
        oldChildren = Slab(capacity: 256)
        matches = Slab(capacity: 256)
        marks = Slab(capacity: 512)
        hashKeys = Slab(capacity: 256)
        hashValues = Slab(capacity: 256)
        lisTails = Slab(capacity: 256)
        lisPrevious = Slab(capacity: 256)
        freeStack = Slab(capacity: 256)
        measureFunction = nil
        shapeFunction = nil
        measureContext = nil
        liveCount = 0
        effectCount = 0
        inputCount = 0
        rootBleed = Insets()
        rootLimit = Size2(width: .infinity, height: .infinity)
        rootFillsLimit = false
    }

    deinit {}

    public var rootFrame: Rect {
        root >= 0 ? frame[Int(root)] : .zero
    }

    public var rootSize: Size2 {
        root >= 0
            ? Size2(width: measured[Int(root)].width, height: fitted[Int(root)].height)
            : Size2(width: 0, height: 0)
    }

    public var rootHandle: ElementHandle {
        root >= 0 ? handle(root) : .none
    }

    public mutating func apply(
        _ tree: UnsafeBufferPointer<TreeNode>,
        measure measureText: MeasureText,
        shape shapeText: ShapeText? = nil,
        context: UnsafeMutableRawPointer?,
        into patches: inout PatchBuffer
    ) {
        measureFunction = measureText
        shapeFunction = shapeText
        measureContext = context
        if tree.isEmpty {
            if root >= 0 {
                patches.ops.append(.remove(handle(root)))
                freeSubtree(root)
                root = -1
            }
            return
        }
        let rootNode = tree[0]
        if root >= 0, kind[Int(root)] == rootNode.kind, key[Int(root)] == rootNode.key {
            update(slot: root, node: rootNode, patches: &patches)
            reconcileChildren(of: root, at: 0, tree: tree, patches: &patches)
        } else {
            if root >= 0 {
                patches.ops.append(.remove(handle(root)))
                freeSubtree(root)
            }
            root = create(at: 0, parentSlot: -1, after: -1, tree: tree, patches: &patches)
        }
        layOutRoot(into: &patches)
    }

    mutating func layOutRoot(into patches: inout PatchBuffer) {
        let natural = measure(slot: root)
        if flags[Int(root)] & flagWraps != 0 {
            fit(slot: root, to: rootRect(natural).width)
        }
        arrange(slot: root, to: rootRect(fitted[Int(root)]), patches: &patches)
    }

    func rootRect(_ size: Size2) -> Rect {
        let limitWidth = rootLimit.width.isNaN ? Float.infinity : Swift.max(0, rootLimit.width)
        let limitHeight = rootLimit.height.isNaN ? Float.infinity : Swift.max(0, rootLimit.height)
        if root >= 0, growsWithRoot(firstChild[Int(root)]) {
            return Rect(
                x: 0,
                y: 0,
                width: limitWidth.isFinite ? limitWidth : size.width,
                height: limitHeight.isFinite ? limitHeight : size.height
            )
        }
        return Rect(
            x: 0,
            y: 0,
            width: Swift.min(size.width, limitWidth),
            height: Swift.min(size.height, limitHeight)
        )
    }

    public func layoutFrame(of handle: ElementHandle) -> Rect {
        guard contains(handle) else { return .zero }
        return frame[Int(handle.slot)]
    }

    public func layoutStyle(of handle: ElementHandle) -> LayoutStyle {
        guard contains(handle) else { return LayoutStyle() }
        return layout[Int(handle.slot)]
    }

    public func key(of handle: ElementHandle) -> UInt64 {
        guard contains(handle) else { return 0 }
        return key[Int(handle.slot)]
    }

    public func kind(of handle: ElementHandle) -> ElementKind {
        guard contains(handle) else { return .group }
        return kind[Int(handle.slot)]
    }

    public func paint(of handle: ElementHandle) -> Paint {
        guard contains(handle) else { return .none }
        return paint[Int(handle.slot)]
    }

    public func content(of handle: ElementHandle) -> Content {
        guard contains(handle) else { return Content() }
        return content[Int(handle.slot)]
    }

    public func shapedText(of handle: ElementHandle) -> UInt32 {
        guard contains(handle) else { return 0 }
        return shaped[Int(handle.slot)]
    }

    public mutating func forgetText() {
        measureFunction = nil
        shapeFunction = nil
        measureContext = nil
        for index in 0 ..< content.count where flags[index] & flagAlive != 0
            && (content[index].refersToText || content[index].reserve != 0)
        {
            releaseText(index)
            offered[index] = .nan
            content[index].text = .max
            content[index].reserve = .max
        }
    }

    public mutating func takeReleasedText(_ body: (UInt32) -> Void) {
        for index in 0 ..< releasedText.count { body(releasedText[index]) }
        releasedText.removeAll()
    }

    public func parent(of handle: ElementHandle) -> ElementHandle {
        guard contains(handle) else { return .none }
        let slot = parent[Int(handle.slot)]
        return slot >= 0 ? self.handle(slot) : .none
    }

    public func absoluteFrame(of handle: ElementHandle) -> Rect {
        guard contains(handle) else { return .zero }
        var rect = frame[Int(handle.slot)]
        var current = parent[Int(handle.slot)]
        while current >= 0 {
            let shift = scrollShift(current)
            rect.x += frame[Int(current)].x - shift.x
            rect.y += frame[Int(current)].y - shift.y
            current = parent[Int(current)]
        }
        return rect
    }

    public func scrollShift(_ slot: Int32) -> (x: Float, y: Float) {
        let slotIndex = Int(slot)
        guard content[slotIndex].scrolls else { return (0, 0) }
        return layout[slotIndex].axis == .column ? (0, scrollOffset[slotIndex]) : (scrollOffset[slotIndex], 0)
    }

    public mutating func scroll(_ handle: ElementHandle, by delta: Float) -> Float? {
        guard contains(handle), delta.isFinite else { return nil }
        let slotIndex = Int(handle.slot)
        let limit = Self.nonNegativeFinite(scrollLimit[slotIndex])
        let next = Swift.min(Swift.max(scrollOffset[slotIndex] + delta, 0), limit)
        guard next.isFinite, next != scrollOffset[slotIndex] else { return nil }
        scrollOffset[slotIndex] = next
        return next
    }

    public func scrollOffset(of handle: ElementHandle) -> Float {
        contains(handle) ? scrollOffset[Int(handle.slot)] : 0
    }

    public func scrollLimit(of handle: ElementHandle) -> Float {
        contains(handle) ? scrollLimit[Int(handle.slot)] : 0
    }

    public func firstHandle(withKey key: UInt64) -> ElementHandle? {
        guard root >= 0 else { return nil }
        var slot = root
        while slot >= 0 {
            if self.key[Int(slot)] == key { return handle(slot) }
            if firstChild[Int(slot)] >= 0 {
                slot = firstChild[Int(slot)]
                continue
            }
            while slot >= 0, nextSibling[Int(slot)] < 0 {
                slot = parent[Int(slot)]
            }
            if slot >= 0 { slot = nextSibling[Int(slot)] }
        }
        return nil
    }

    public func contains(_ handle: ElementHandle) -> Bool {
        guard handle.slot >= 0, Int(handle.slot) < generation.count else { return false }
        let slotIndex = Int(handle.slot)
        return flags[slotIndex] & flagAlive != 0 && generation[slotIndex] == handle.generation
    }

    public mutating func setRootLimit(_ limit: Size2, into patches: inout PatchBuffer) {
        guard limit != rootLimit else { return }
        rootLimit = limit
        guard root >= 0 else { return }
        flags[Int(root)] |= flagLayoutDirty
        layOutRoot(into: &patches)
    }

    public mutating func setRootBleed(_ bleed: Insets, into patches: inout PatchBuffer) {
        guard bleed != rootBleed else { return }
        rootBleed = bleed
        guard root >= 0 else { return }
        flags[Int(root)] |= flagLayoutDirty
        arrange(slot: root, to: frame[Int(root)], patches: &patches)
    }

    func handle(_ slot: Int32) -> ElementHandle {
        ElementHandle(slot: slot, generation: generation[Int(slot)])
    }
}
