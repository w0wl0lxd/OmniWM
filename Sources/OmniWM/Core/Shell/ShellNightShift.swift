// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import ObjectiveC

struct ShellNightShift: Equatable, Sendable, ShellValueWritable {
    var available = false
    var enabled = false
    // Warmth from 0 to 100. It stays nil when this macOS version has no strength selector.
    var strength: Double?

    func write(into writer: inout ShellValueWriter) {
        writer.map(strength == nil ? 2 : 3)
        writer.key("available")
        writer.bool(available)
        writer.key("enabled")
        writer.bool(enabled)
        if let strength {
            writer.key("strength")
            writer.number(strength)
        }
    }
}

enum ShellNightShiftCommand: Equatable, Sendable {
    case on
    case off
    case strength(Double)

    init?(words: [String]) {
        switch words {
        case ["on"]: self = .on
        case ["off"]: self = .off
        case let words where words.count == 2 && words[0] == "strength":
            guard let percent = Double(words[1]), percent.isFinite, (0 ... 100).contains(percent) else { return nil }
            self = .strength(percent)
        default: return nil
        }
    }
}

@MainActor
struct ShellNightShiftAccess {
    var read: () -> Bool?
    var setEnabled: (Bool) -> Bool
    // The warmth as a fraction from 0 to 1. nil means the selector is missing or the read failed.
    var readStrength: () -> Double? = { nil }
    var setStrength: (Double) -> Bool = { _ in false }

    static let live = ShellNightShiftAccess(
        read: { CoreBrightnessNightShift.shared?.enabled() },
        setEnabled: { CoreBrightnessNightShift.shared?.setEnabled($0) ?? false },
        readStrength: { CoreBrightnessNightShift.shared?.strength() },
        setStrength: { CoreBrightnessNightShift.shared?.setStrength($0) ?? false }
    )

    func snapshot() -> ShellNightShift {
        guard let enabled = read() else { return .init() }
        return ShellNightShift(
            available: true, enabled: enabled, strength: readStrength().map { ($0 * 100).rounded() }
        )
    }
}

@MainActor
final class ShellNightShiftMonitor: ShellDeviceSource {
    private(set) var value: ShellNightShift?
    var onChange: ((ShellNightShift?) -> Void)?
    private let access: ShellNightShiftAccess
    private var listening = false

    init(access: ShellNightShiftAccess = .live) {
        self.access = access
    }

    func setListening(_ listening: Bool) {
        guard self.listening != listening else { return }
        self.listening = listening
        if listening { publish(access.snapshot()) }
        else { value = nil }
    }

    @discardableResult
    func perform(_ command: ShellNightShiftCommand) -> Bool {
        switch command {
        case .on: setEnabled(true)
        case .off: setEnabled(false)
        case let .strength(percent): setStrength(percent)
        }
    }

    private func setStrength(_ percent: Double) -> Bool {
        let current = access.snapshot()
        guard current.available, current.strength != nil else {
            if listening { publish(current) }
            return false
        }
        let succeeded = access.setStrength(percent / 100)
        if listening { publish(access.snapshot()) }
        return succeeded
    }

    private func setEnabled(_ enabled: Bool) -> Bool {
        let current = access.snapshot()
        guard current.available, current.enabled != enabled else {
            if listening { publish(current) }
            return current.available
        }
        let succeeded = access.setEnabled(enabled)
        if listening { publish(access.snapshot()) }
        return succeeded
    }

    private func publish(_ value: ShellNightShift) {
        guard value != self.value else { return }
        self.value = value
        onChange?(value)
    }
}

@MainActor
private struct CoreBrightnessNightShift {
    private typealias New = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    private typealias Supports = @convention(c) (AnyClass, Selector) -> Bool
    private typealias Read = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
    private typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Bool
    private typealias ReadStrength = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Float>) -> Bool
    private typealias SetStrength = @convention(c) (AnyObject, Selector, Float, Bool) -> Bool

    private static let library = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
        RTLD_LAZY | RTLD_LOCAL
    )
    private static let supportsSelector = NSSelectorFromString("supportsBlueLightReduction")
    private static let readSelector = NSSelectorFromString("getBlueLightStatus:")
    private static let setSelector = NSSelectorFromString("setEnabled:")
    private static let readStrengthSelector = NSSelectorFromString("getStrength:")
    private static let setStrengthSelector = NSSelectorFromString("setStrength:commit:")
    private static let statusEncoding = "^{?=BBBi{?={?=ii}{?=ii}}QB}"
    private static let statusWordCount = 5
    private static let enabledOffset = 1
    private static let availableOffset = 32

    static let shared: Self? = {
        let newSelector = NSSelectorFromString("new")
        guard library != nil, let clientClass = NSClassFromString("CBBlueLightClient"),
              let allocate = implementation(class_getClassMethod(clientClass, newSelector), returning: "@"),
              let supports = implementation(class_getClassMethod(clientClass, supportsSelector), returning: "B"),
              let read = implementation(
                  class_getInstanceMethod(clientClass, readSelector), returning: "B", argument: statusEncoding
              ),
              let set = implementation(
                  class_getInstanceMethod(clientClass, setSelector), returning: "B", argument: "B"
              ),
              let client = unsafeBitCast(allocate, to: New.self)(clientClass, newSelector)?.takeRetainedValue()
        else { return nil }
        // Warmth is optional. A macOS version without both selectors keeps the on and off switch.
        let readStrength = implementation(
            class_getInstanceMethod(clientClass, readStrengthSelector), returning: "B", argument: "^f"
        ).map { unsafeBitCast($0, to: ReadStrength.self) }
        let strengthWriter = strengthSetter(clientClass).map { unsafeBitCast($0, to: SetStrength.self) }
        let hasStrength = readStrength != nil && strengthWriter != nil
        return Self(
            clientClass: clientClass, client: client, supports: unsafeBitCast(supports, to: Supports.self),
            read: unsafeBitCast(read, to: Read.self), set: unsafeBitCast(set, to: Set.self),
            readStrength: hasStrength ? readStrength : nil, strengthWriter: hasStrength ? strengthWriter : nil
        )
    }()

    private let clientClass: AnyClass
    private let client: AnyObject
    private let supports: Supports
    private let read: Read
    private let set: Set
    private let readStrength: ReadStrength?
    private let strengthWriter: SetStrength?

    func enabled() -> Bool? {
        guard supports(clientClass, Self.supportsSelector) else { return nil }
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: Self.statusWordCount) { words in
            words.initialize(repeating: 0)
            let bytes = UnsafeMutableRawBufferPointer(words)
            guard let address = bytes.baseAddress, read(client, Self.readSelector, address),
                  bytes[Self.availableOffset] == 1, bytes[Self.enabledOffset] <= 1
            else { return nil }
            return bytes[Self.enabledOffset] == 1
        }
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        set(client, Self.setSelector, enabled)
    }

    func strength() -> Double? {
        guard let readStrength else { return nil }
        var value: Float = 0
        guard readStrength(client, Self.readStrengthSelector, &value), value.isFinite, (0 ... 1).contains(value)
        else { return nil }
        return Double(value)
    }

    func setStrength(_ fraction: Double) -> Bool {
        guard let strengthWriter, fraction.isFinite else { return false }
        return strengthWriter(client, Self.setStrengthSelector, Float(min(max(fraction, 0), 1)), true)
    }

    // setStrength:commit: takes a float and a BOOL, so the one-argument check below does not fit.
    private static func strengthSetter(_ clientClass: AnyClass) -> IMP? {
        guard let method = class_getInstanceMethod(clientClass, setStrengthSelector),
              method_getNumberOfArguments(method) == 4
        else { return nil }
        let returnType = method_copyReturnType(method)
        defer { free(returnType) }
        guard String(cString: returnType) == "B" else { return nil }
        for (index, encoding) in [(2, "f"), (3, "B")] {
            guard let argumentType = method_copyArgumentType(method, UInt32(index)) else { return nil }
            defer { free(argumentType) }
            guard String(cString: argumentType) == encoding else { return nil }
        }
        return method_getImplementation(method)
    }

    private static func implementation(_ method: Method?, returning result: String, argument: String? = nil) -> IMP? {
        guard let method, method_getNumberOfArguments(method) == (argument == nil ? 2 : 3) else { return nil }
        let returnType = method_copyReturnType(method)
        defer { free(returnType) }
        guard String(cString: returnType) == result else { return nil }
        if let argument {
            guard let argumentType = method_copyArgumentType(method, 2) else { return nil }
            defer { free(argumentType) }
            guard String(cString: argumentType) == argument else { return nil }
        }
        return method_getImplementation(method)
    }
}
