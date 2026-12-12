// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

struct Slab<Element: BitwiseCopyable>: ~Copyable {
    var base: UnsafeMutablePointer<Element>
    private(set) var count: Int
    var capacity: Int

    init(capacity: Int) {
        let initial = Swift.max(capacity, 4)
        base = UnsafeMutablePointer<Element>.allocate(capacity: initial)
        count = 0
        self.capacity = initial
    }

    deinit {
        base.deallocate()
    }

    subscript(index: Int) -> Element {
        get {
            precondition(index >= 0 && index < count, "Slab index \(index) out of bounds (count: \(count))")
            return base[index]
        }
        nonmutating set {
            precondition(index >= 0 && index < count, "Slab index \(index) out of bounds (count: \(count))")
            base[index] = newValue
        }
    }

    mutating func append(_ element: Element) {
        if count == capacity {
            grow(to: capacity * 2)
        }
        (base + count).initialize(to: element)
        count += 1
    }

    mutating func removeAll() {
        count = 0
    }

    mutating func truncate(to newCount: Int) {
        precondition(newCount >= 0 && newCount <= count, "Slab truncate \(newCount) out of bounds (count: \(count))")
        count = newCount
    }

    mutating func removeLast() -> Element {
        precondition(count >= 1, "Cannot removeLast from empty Slab")
        count -= 1
        return base[count]
    }

    mutating func popLast() -> Element? {
        guard count >= 1 else { return nil }
        count -= 1
        return base[count]
    }

    mutating func fill(count newCount: Int, with element: Element) {
        precondition(newCount >= 0, "Slab fill count \(newCount) must be non-negative")
        if newCount > capacity {
            var target = capacity
            while target < newCount {
                target *= 2
            }
            grow(to: target)
        }
        base.update(repeating: element, count: Swift.min(count, newCount))
        if newCount > count {
            (base + count).initialize(repeating: element, count: newCount - count)
        }
        count = newCount
    }

    mutating func grow(to newCapacity: Int) {
        let newBase = UnsafeMutablePointer<Element>.allocate(capacity: newCapacity)
        newBase.moveInitialize(from: base, count: count)
        base.deallocate()
        base = newBase
        capacity = newCapacity
    }
}
