// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

// Layout: a small metadata index at fileURL plus one payload blob per content digest in a sibling
// directory. Metadata-only changes rewrite only the index; a new copy writes one blob plus the index.
// The index replaces the legacy single-file format (a JSON array of full items) at the same path.
// A legacy file is migrated by writing every blob, staging and verifying the new index, and only
// then renaming it over the legacy file, so an interrupted migration leaves the legacy file intact.
struct ClipboardHistoryPersistence: Sendable {
    static let blobDirectoryName = "clipboard-history-blobs"
    static let blobExtension = "json"
    static let indexVersion = 2

    let fileURL: URL
    private let writeObserver: (@Sendable (Int) -> Void)?
    private var knownBlobs: Set<String> = []
    private var isWriteProtected = false

    init(fileURL: URL, writeObserver: (@Sendable (Int) -> Void)? = nil) {
        self.fileURL = fileURL
        self.writeObserver = writeObserver
    }

    var blobDirectoryURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(Self.blobDirectoryName, isDirectory: true)
    }

    private var stagingURL: URL {
        fileURL.appendingPathExtension("migrating")
    }

    mutating func load() -> [ClipboardHistoryItem] {
        knownBlobs = listBlobs()
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        if let items = readItems(fromIndex: data, blobsAt: blobDirectoryURL) {
            return items
        }
        guard let legacy = try? JSONDecoder().decode([ClipboardHistoryItem].self, from: data) else {
            quarantineUnrecognizedFile()
            return []
        }
        let items = legacy.map(Self.withValidDigest)
        do {
            try migrate(items)
        } catch {
            Log.clipboard.error("Failed to migrate clipboard history: \(error.localizedDescription)")
        }
        return items
    }

    mutating func save(_ items: [ClipboardHistoryItem]) throws {
        guard !isWriteProtected else { throw CocoaError(.fileWriteVolumeReadOnly) }
        try prepareDirectories()
        try writeMissingBlobs(for: items)
        try write(encodedIndex(for: items), to: fileURL)
        removeUnreferencedBlobs(keeping: items)
    }

    static func blobFileName(digest: String) -> String? {
        guard !digest.isEmpty, digest.count <= 128, digest.allSatisfy(\.isHexDigit) else { return nil }
        return "\(digest).\(blobExtension)"
    }

    private static func withValidDigest(_ item: ClipboardHistoryItem) -> ClipboardHistoryItem {
        guard blobFileName(digest: item.digest) == nil else { return item }
        var item = item
        item.digest = ClipboardHistoryStore.digest(for: item.contents)
        return item
    }

    private func prepareDirectories() throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: S_IRWXU]
        )
        chmod(directory.path, S_IRWXU)
        try FileManager.default.createDirectory(
            at: blobDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: S_IRWXU]
        )
        chmod(blobDirectoryURL.path, S_IRWXU)
    }

    private func write(_ data: Data, to url: URL) throws {
        try SettingsFileAccess.replacePrivately(data, at: url)
        writeObserver?(data.count)
    }

    private func encodedIndex(for items: [ClipboardHistoryItem]) throws -> Data {
        try JSONEncoder().encode(Index(version: Self.indexVersion, items: items.map(IndexEntry.init)))
    }

    private mutating func writeMissingBlobs(for items: [ClipboardHistoryItem]) throws {
        for item in items {
            guard let name = Self.blobFileName(digest: item.digest) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            guard !knownBlobs.contains(name) else { continue }
            try write(
                JSONEncoder().encode(item.contents),
                to: blobDirectoryURL.appendingPathComponent(name, isDirectory: false)
            )
            knownBlobs.insert(name)
        }
    }

    private mutating func removeUnreferencedBlobs(keeping items: [ClipboardHistoryItem]) {
        let referenced = Set(items.compactMap { Self.blobFileName(digest: $0.digest) })
        for name in knownBlobs.subtracting(referenced) {
            let url = blobDirectoryURL.appendingPathComponent(name, isDirectory: false)
            do {
                try FileManager.default.removeItem(at: url)
                knownBlobs.remove(name)
            } catch CocoaError.fileNoSuchFile {
                knownBlobs.remove(name)
            } catch {
                Log.clipboard.error("Failed to remove clipboard blob: \(error.localizedDescription)")
            }
        }
    }

    private func listBlobs() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: blobDirectoryURL.path)) ?? []
        return Set(names.filter { name in
            name.hasSuffix(".\(Self.blobExtension)")
                && Self.blobFileName(digest: String(name.dropLast(Self.blobExtension.count + 1))) == name
        })
    }

    private func readItems(fromIndex data: Data, blobsAt directory: URL) -> [ClipboardHistoryItem]? {
        guard let index = try? JSONDecoder().decode(Index.self, from: data),
              index.version == Self.indexVersion
        else {
            return nil
        }
        return index.items.compactMap { entry in
            guard let name = Self.blobFileName(digest: entry.digest),
                  let blob = try? Data(contentsOf: directory.appendingPathComponent(name, isDirectory: false)),
                  let contents = try? JSONDecoder().decode([ClipboardHistoryContent].self, from: blob)
            else {
                Log.clipboard.error("Dropping clipboard history item with unreadable payload")
                return nil
            }
            return entry.makeItem(contents: contents)
        }
    }

    // A non-empty file that is neither a version-2 index nor a legacy array (a newer or corrupt index)
    // must not be overwritten, and its blobs must not be swept as unreferenced. Move it aside and stop
    // tracking the existing blobs so a later save neither replaces the file nor deletes them. When the
    // move fails, refuse every save instead.
    private mutating func quarantineUnrecognizedFile() {
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = fileURL.appendingPathExtension("unreadable-\(stamp)")
        Log.clipboard.errorPrivate(
            "Failed to load clipboard history; moving unrecognized file aside",
            detail: aside.lastPathComponent
        )
        knownBlobs = []
        if rename(fileURL.path, aside.path) != 0 {
            isWriteProtected = true
        }
    }

    private mutating func migrate(_ items: [ClipboardHistoryItem]) throws {
        try prepareDirectories()
        try writeMissingBlobs(for: items)
        do {
            try write(encodedIndex(for: items), to: stagingURL)
            guard let data = try? Data(contentsOf: stagingURL),
                  readItems(fromIndex: data, blobsAt: blobDirectoryURL) == items
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard rename(stagingURL.path, fileURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
    }

    private struct Index: Codable {
        var version: Int
        var items: [IndexEntry]
    }

    private struct IndexEntry: Codable {
        var id: UUID
        var title: String
        var sourceBundleIdentifier: String?
        var firstCopiedAt: Date
        var lastCopiedAt: Date
        var numberOfCopies: Int
        var digest: String
        var byteCount: Int
        var kind: ClipboardContentKind
        var pinnedAt: Date?
        var derivedText: String?
        var recognizedText: String?

        init(_ item: ClipboardHistoryItem) {
            id = item.id
            title = item.title
            sourceBundleIdentifier = item.sourceBundleIdentifier
            firstCopiedAt = item.firstCopiedAt
            lastCopiedAt = item.lastCopiedAt
            numberOfCopies = item.numberOfCopies
            digest = item.digest
            byteCount = item.byteCount
            kind = item.kind
            pinnedAt = item.pinnedAt
            derivedText = item.derivedText
            recognizedText = item.recognizedText
        }

        func makeItem(contents: [ClipboardHistoryContent]) -> ClipboardHistoryItem {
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
