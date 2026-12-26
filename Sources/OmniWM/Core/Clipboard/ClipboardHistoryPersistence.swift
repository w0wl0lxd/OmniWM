// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

struct ClipboardHistoryPersistence: Sendable {
    static let externalThreshold = 4 * 1024

    let fileURL: URL
    private var externalIDs: Set<UUID> = []
    private var hasBlobHistory = false

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private var payloadURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("clipboard-history-items", isDirectory: true)
    }

    private var blobURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("clipboard-history-blobs", isDirectory: true)
    }

    mutating func load() throws -> [ClipboardHistoryItem] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            externalIDs.removeAll()
            return []
        }
        let data = try Data(contentsOf: fileURL)
        if data.first == UInt8(ascii: "{") {
            let items = try ClipboardBlobHistory.items(in: data, blobsAt: blobURL)
            hasBlobHistory = true
            externalIDs.removeAll()
            return items
        }
        var items = try JSONDecoder().decode([ClipboardHistoryItem].self, from: data)
        hasBlobHistory = FileManager.default.fileExists(atPath: blobURL.path)
        let url = payloadURL
        let references = items.indices.filter { Self.isReference(items[$0]) }
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            if !references.isEmpty {
                Log.clipboard.error("Clipboard history item directory is missing")
                items.removeAll { Self.isReference($0) }
            }
            externalIDs.removeAll()
            return items
        }
        let folder = try ClipboardHistoryDirectory(url)
        var loaded = Set<UUID>(minimumCapacity: references.count)
        for index in references.reversed() {
            do {
                try Self.restore(&items[index], from: folder)
                loaded.insert(items[index].id)
            } catch let error as POSIXError where error.code == .ENOENT {
                Log.clipboard.error("Clipboard history item file is missing")
                items.remove(at: index)
            }
        }
        try folder.removeUnreferenced(keeping: loaded)
        externalIDs = loaded
        return items
    }

    private static func isReference(_ item: borrowing ClipboardHistoryItem) -> Bool {
        guard item.byteCount > 0 else { return false }
        if item.contents.isEmpty { return true }
        guard item.contents.count == 1 else { return false }
        return item.contents[0].data.isEmpty
    }

    private static func restore(
        _ item: inout ClipboardHistoryItem,
        from directory: borrowing ClipboardHistoryDirectory
    ) throws {
        if item.contents.isEmpty {
            let data = try directory.read(item.id, expectedSize: nil)
            let parts = try PropertyListDecoder().decode([ClipboardHistoryContent].self, from: data)
            guard parts.count > 1, parts.reduce(0, { $0 + $1.data.count }) == item.byteCount
            else { throw CocoaError(.fileReadCorruptFile) }
            item.contents = parts
        } else {
            item.contents[0].data = try directory.read(item.id, expectedSize: item.byteCount)
        }
    }

    mutating func save(_ items: [ClipboardHistoryItem]) throws {
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard chmod(parent.path, S_IRWXU) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var next = Set<UUID>()
        for index in items.indices where items[index].byteCount >= Self.externalThreshold {
            if next.isEmpty { next.reserveCapacity(externalIDs.count) }
            next.insert(items[index].id)
        }
        let encoder = JSONEncoder()
        let index: Data
        if next.isEmpty {
            index = try encoder.encode(items)
        } else {
            encoder.dataEncodingStrategy = .custom { data, encoder in
                var value = encoder.singleValueContainer()
                try value.encode(data.count >= Self.externalThreshold ? "" : data.base64EncodedString())
            }
            index = try encoder.encode(Index(items: items))
        }
        if next == externalIDs {
            try writeIndex(index)
        } else {
            try storeChanges(items, next: next, index: index)
            externalIDs = next
        }
        if hasBlobHistory { removeBlobHistory() }
    }

    private mutating func removeBlobHistory() {
        do {
            try FileManager.default.removeItem(at: blobURL)
            hasBlobHistory = false
        } catch CocoaError.fileNoSuchFile {
            hasBlobHistory = false
        } catch {
            Log.clipboard.error("Failed to remove replaced clipboard data: \(error.localizedDescription)")
        }
    }

    private func writeIndex(_ data: Data) throws {
        try data.write(to: fileURL, options: .atomic)
        if chmod(fileURL.path, S_IRUSR | S_IWUSR) != 0 {
            Log.clipboard.error("Failed to restrict clipboard history index permissions")
        }
    }

    private func storeChanges(_ items: [ClipboardHistoryItem], next: Set<UUID>, index: Data) throws {
        let url = payloadURL
        if mkdir(url.path, S_IRWXU) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let folder = try ClipboardHistoryDirectory(url)
        do {
            for position in items.indices where items[position].byteCount >= Self.externalThreshold {
                let id = items[position].id
                if externalIDs.contains(id) { continue }
                let parts = items[position].contents
                let data = parts.count == 1 ? parts[0].data : try PropertyListEncoder().encode(parts)
                try folder.replace(id.uuidString, with: data)
            }
            try writeIndex(index)
        } catch {
            for id in next where !externalIDs.contains(id) { folder.remove(id.uuidString) }
            throw error
        }
        for id in externalIDs where !next.contains(id) { folder.remove(id.uuidString) }
    }

    private struct Index: Encodable {
        let items: [ClipboardHistoryItem]

        func encode(to encoder: Encoder) throws {
            var rows = encoder.unkeyedContainer()
            for index in items.indices {
                if items[index].byteCount >= externalThreshold, items[index].contents.count > 1 {
                    var metadata = items[index]
                    metadata.contents = []
                    try rows.encode(metadata)
                } else {
                    try rows.encode(items[index])
                }
            }
        }
    }
}

// Reads the version 2 index that earlier builds of this fork wrote. The next save replaces it.
private struct ClipboardBlobHistory: Decodable {
    let version: Int
    let items: [Entry]

    static func items(in data: Data, blobsAt directory: URL) throws -> [ClipboardHistoryItem] {
        let history = try JSONDecoder().decode(Self.self, from: data)
        guard history.version == 2 else { throw CocoaError(.fileReadCorruptFile) }
        return try history.items.compactMap { entry -> ClipboardHistoryItem? in
            guard !entry.digest.isEmpty, entry.digest.allSatisfy(\.isHexDigit) else {
                Log.clipboard.error("Clipboard history item has an invalid digest")
                return nil
            }
            do {
                let blob = try Data(contentsOf: directory.appendingPathComponent("\(entry.digest).json"))
                return try entry.item(contents: JSONDecoder().decode([ClipboardHistoryContent].self, from: blob))
            } catch CocoaError.fileReadNoSuchFile {
                Log.clipboard.error("Clipboard history item file is missing")
                return nil
            } catch is DecodingError {
                Log.clipboard.error("Clipboard history item file is unreadable")
                return nil
            }
        }
    }

    struct Entry: Decodable {
        let id: UUID
        let title: String
        let sourceBundleIdentifier: String?
        let firstCopiedAt: Date
        let lastCopiedAt: Date
        let numberOfCopies: Int
        let digest: String
        let byteCount: Int
        let kind: ClipboardContentKind
        let pinnedAt: Date?
        let derivedText: String?
        let recognizedText: String?

        func item(contents: [ClipboardHistoryContent]) -> ClipboardHistoryItem {
            ClipboardHistoryItem(
                id: id,
                contents: contents,
                title: title,
                sourceBundleIdentifier: sourceBundleIdentifier,
                firstCopiedAt: firstCopiedAt,
                lastCopiedAt: lastCopiedAt,
                numberOfCopies: numberOfCopies,
                digest: digest,
                byteCount: byteCount,
                kind: kind,
                pinnedAt: pinnedAt,
                derivedText: derivedText,
                recognizedText: recognizedText
            )
        }
    }
}
