// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
@testable import OmniWM
import XCTest

final class SettingsReadBoundaryTests: XCTestCase {
    private func assertPOSIXError(_ error: Error, _ expected: POSIXErrorCode) {
        let nsError = error as NSError
        XCTAssertEqual(nsError.domain, NSPOSIXErrorDomain)
        XCTAssertEqual(nsError.code, Int(expected.rawValue))
    }

    func testReadRejectsSpecialFilesEvenWithoutAnExplicitLimit() {
        XCTAssertThrowsError(try SettingsFileAccess.readContents(at: URL(fileURLWithPath: "/dev/null"))) {
            assertPOSIXError($0, .EFTYPE)
        }
    }

    func testReadUsesChunksUpToTheExactLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data(repeating: 42, count: 512 * 1024 + 3)
        try bytes.write(to: url)
        let result = try SettingsFileAccess.readContents(at: url, maximumBytes: bytes.count)
        XCTAssertEqual(result.data, bytes)
        XCTAssertEqual(result.fingerprint, try SettingsFileAccess.fileFingerprint(at: url))
        XCTAssertThrowsError(try SettingsFileAccess.readContents(at: url, maximumBytes: bytes.count - 1)) {
            assertPOSIXError($0, .EFBIG)
        }
    }

    func testTruncationAndGrowthCannotReturnPartialOrMixedSnapshots() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        func snapshot(size: Int, limit: Int = .max) throws -> Data {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try SettingsFileAccess.readSnapshot(file, size: size, maximumBytes: limit)
        }
        XCTAssertThrowsError(try snapshot(size: .max)) { assertPOSIXError($0, .ESTALE) }
        XCTAssertThrowsError(try snapshot(size: 2)) { assertPOSIXError($0, .ESTALE) }
        XCTAssertThrowsError(try snapshot(size: 2, limit: 2)) { assertPOSIXError($0, .EFBIG) }
        XCTAssertThrowsError(try snapshot(size: 0)) { assertPOSIXError($0, .ESTALE) }
    }

    func testFingerprintsKeepSignedDeviceIdentityAndExtremeDatePrecision() {
        var status = stat()
        status.st_dev = -1
        status.st_mtimespec.tv_sec = .max
        status.st_ctimespec.tv_sec = .min
        let first = SettingsFileAccess.fingerprint(from: status)
        XCTAssertNotEqual(first.deviceID, 0)
        status.st_mtimespec.tv_nsec = 1
        status.st_ctimespec.tv_nsec = 1
        let second = SettingsFileAccess.fingerprint(from: status)
        XCTAssertNotEqual(first.modificationTimeNanoseconds, second.modificationTimeNanoseconds)
        XCTAssertNotEqual(first.statusChangeTimeNanoseconds, second.statusChangeTimeNanoseconds)
        status.st_dev = 1
        XCTAssertNotEqual(second, SettingsFileAccess.fingerprint(from: status))
    }

    @MainActor
    func testCancelledEvaluationDoesNotTryToReadAMissingFile() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fingerprint = try SettingsFileAccess.fileFingerprint(at: missing.deletingLastPathComponent())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SettingsLuauEvaluator.shared.read(missing, fingerprint: fingerprint)
        }
        let result = await task.value
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testFormulaReplacementPreservesSingleCRLFPerLineComment() throws {
        let source = "return { gaps = { size = (4 -- keep this\r\n + 1) } }\r\n"
        let table = try SettingsLuauDocument(Data(source.utf8)).table
        let result = table.preservingComments(in: 0 ..< table.source.count, before: "10", newline: "\r\n")
        XCTAssertEqual(result, "-- keep this\r\n10")
    }
}
