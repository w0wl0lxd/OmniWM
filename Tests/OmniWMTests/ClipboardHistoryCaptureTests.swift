// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

final class ClipboardHistoryCaptureTests: XCTestCase {
    func testRetainsNativeRepresentationsAndItemGrouping() throws {
        let first = NSPasteboardItem()
        first.setData(Data("plain".utf8), forType: .string)
        first.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("com.adobe.pdf"))
        let second = NSPasteboardItem()
        second.setData(Data([4, 5, 6]), forType: NSPasteboard.PasteboardType("public.jpeg"))
        let third = NSPasteboardItem()
        third.setData(Data([7, 8, 9]), forType: NSPasteboard.PasteboardType("public.heic"))

        let capture = try XCTUnwrap(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [first, second, third],
            configuration: configuration()
        ))

        XCTAssertEqual(capture.contents.count, 4)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "com.adobe.pdf" })?.kind, .other)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "com.adobe.pdf" })?.itemIndex, 0)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "public.jpeg" })?.kind, .image)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "public.jpeg" })?.itemIndex, 1)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "public.heic" })?.kind, .image)
        XCTAssertEqual(capture.contents.first(where: { $0.type == "public.heic" })?.itemIndex, 2)
    }

    func testConfiguredIgnoredTypeRejectsEntireCopy() {
        let item = NSPasteboardItem()
        item.setData(Data("secret".utf8), forType: .string)
        item.setData(Data([1]), forType: NSPasteboard.PasteboardType("org.example.private"))

        XCTAssertNil(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration(ignoredTypes: ["org.example.private"])
        ))
    }

    func testConcealedTypeRejectsEntireCopy() {
        let ordinary = NSPasteboardItem()
        ordinary.setData(Data("ordinary".utf8), forType: .string)
        let concealed = NSPasteboardItem()
        concealed.setData(Data([1]), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))

        XCTAssertNil(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [ordinary, concealed],
            configuration: configuration()
        ))
    }

    func testRichOnlyContentHasDerivedSearchText() throws {
        let item = NSPasteboardItem()
        item.setData(Data("<html><body><p>Readable rich content</p></body></html>".utf8), forType: .html)

        let capture = try XCTUnwrap(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration()
        ))

        XCTAssertTrue(capture.derivedText?.contains("Readable rich content") == true)
    }

    func testRTFOnlyContentHasDerivedSearchText() throws {
        let attributed = NSAttributedString(string: "Readable RTF content")
        let data = try XCTUnwrap(attributed.rtf(from: NSRange(location: 0, length: attributed.length)))
        let item = NSPasteboardItem()
        item.setData(data, forType: .rtf)

        let capture = try XCTUnwrap(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration()
        ))

        XCTAssertEqual(capture.derivedText, "Readable RTF content")
    }

    func testUnknownOnlyContentIsSkipped() {
        let item = NSPasteboardItem()
        item.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("org.example.opaque"))

        XCTAssertNil(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration()
        ))
    }

    func testOversizeNativeRepresentationFallsBackToText() throws {
        let item = NSPasteboardItem()
        item.setData(Data("small".utf8), forType: .string)
        item.setData(Data(repeating: 0x42, count: 32), forType: NSPasteboard.PasteboardType("com.adobe.pdf"))

        let capture = try XCTUnwrap(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration(maxItemBytes: 16)
        ))

        XCTAssertEqual(capture.contents.map(\.kind), [.text])
    }

    func testOversizeRepresentationShortCircuitsRemainingNonTextTypesAndSkipsRedundantTIFF() throws {
        let requestedTypes = Mutex<[NSPasteboard.PasteboardType]>([])
        final class TrackingProvider: NSObject, NSPasteboardItemDataProvider {
            let requestedTypes: Mutex<[NSPasteboard.PasteboardType]>
            let payloads: [NSPasteboard.PasteboardType: Data]

            init(
                requestedTypes: Mutex<[NSPasteboard.PasteboardType]>,
                payloads: [NSPasteboard.PasteboardType: Data]
            ) {
                self.requestedTypes = requestedTypes
                self.payloads = payloads
            }

            func pasteboard(
                _: NSPasteboard?,
                item: NSPasteboardItem,
                provideDataForType type: NSPasteboard.PasteboardType
            ) {
                requestedTypes.withLock { $0.append(type) }
                if let data = payloads[type] {
                    item.setData(data, forType: type)
                }
            }
        }

        let pdfType = NSPasteboard.PasteboardType("com.adobe.pdf")
        let extraType = NSPasteboard.PasteboardType("org.example.trailing-heavy")
        let provider = TrackingProvider(
            requestedTypes: requestedTypes,
            payloads: [
                .string: Data("ok".utf8),
                .png: Data([1, 2, 3, 4]),
                .tiff: Data(repeating: 0x11, count: 64),
                pdfType: Data(repeating: 0x22, count: 64),
                extraType: Data(repeating: 0x33, count: 64)
            ]
        )
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setDataProvider(provider, forTypes: [.string, .png, .tiff, pdfType, extraType]))

        let capture = try XCTUnwrap(ClipboardHistoryPasteboard.capture(
            pasteboardItems: [item],
            configuration: configuration(maxItemBytes: 16)
        ))

        XCTAssertEqual(capture.contents.map(\.kind), [.text])
        let accessed = requestedTypes.withLock { $0 }
        XCTAssertFalse(accessed.contains(.tiff), "Redundant TIFF should be skipped when PNG is present")
        XCTAssertFalse(accessed.contains(extraType), "Remaining non-text types must not be read after budget overflow")
    }

    func testHTMLPlainTextStripsScriptsStylesAndDecodesEntitiesOffMainThread() async throws {
        let html = """
        <html>
          <head><meta charset="utf-8"><title>Ignored Title</title><style>body { color: red; }</style>
          <body>
            <!-- hidden comment -->
            <script>const secret = "1 < 2";</script>
            <p>Hello &amp; welcome&#33;</p>
            <div data-title="a > b">Line &#x32;&nbsp;here</div>
          </body>
        </html>
        """
        let extracted = await Task.detached(priority: .utility) {
            ClipboardHistoryPasteboard.plainTextFromHTML(Data(html.utf8))
        }.value

        XCTAssertEqual(extracted, "Hello & welcome!\nLine 2 here")
        XCTAssertEqual(
            ClipboardHistoryPasteboard.plainTextFromHTML(Data("<!-- trailing comment -->OK".utf8)),
            "OK"
        )
        XCTAssertEqual(
            ClipboardHistoryPasteboard.plainTextFromHTML(Data("<p>One&#160;Two&#0;!</p>".utf8)),
            "One Two!"
        )

        let evenLengthLatin1 = Data("<p>caf".utf8) + Data([0xE9]) + Data("!</p>".utf8)
        XCTAssertEqual(ClipboardHistoryPasteboard.plainTextFromHTML(evenLengthLatin1), "café!")

        let utf16LENoBOM = Data("<p>UTF16LE</p>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        XCTAssertEqual(ClipboardHistoryPasteboard.plainTextFromHTML(utf16LENoBOM), "UTF16LE")

        let utf16BEWithBOM = Data([0xFE, 0xFF])
            + Data("<p>UTF16BE</p>".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        XCTAssertEqual(ClipboardHistoryPasteboard.plainTextFromHTML(utf16BEWithBOM), "UTF16BE")
    }

    private func configuration(
        maxItemBytes: Int = 1_024,
        ignoredTypes: Set<String> = []
    ) -> ClipboardPasteboardCaptureConfiguration {
        ClipboardPasteboardCaptureConfiguration(
            maxItemBytes: maxItemBytes,
            sourceBundleIdentifier: "org.example.source",
            capturedAt: Date(timeIntervalSince1970: 1),
            ignoredTypes: ignoredTypes
        )
    }
}
