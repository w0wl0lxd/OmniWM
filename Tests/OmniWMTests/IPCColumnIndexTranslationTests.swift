// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

final class IPCColumnIndexTranslationTests: XCTestCase {
    func testMoveColumnToIndexRejectsZeroAndNegativeIndices() {
        XCTAssertNil(HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 0)))
        XCTAssertNil(HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: -1)))
    }

    func testMoveColumnToIndexAcceptsOneBasedIndices() {
        XCTAssertEqual(
            HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 1)),
            .column(.moveToIndex(1))
        )
        XCTAssertEqual(
            HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 3)),
            .column(.moveToIndex(3))
        )
    }
}
