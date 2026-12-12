// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsFileObservationTests: XCTestCase {
    func testRetargetedAncestorDirectoryLinkLoadsTheNewConfig() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try makeDirectory("first", in: root)
        let second = try makeDirectory("second", in: root)
        let firstConfig = try makeDirectory("omniwm", in: first)
        let secondConfig = try makeDirectory("omniwm", in: second)
        try writeSettings(17, in: firstConfig)
        try writeSettings(23, in: secondConfig)
        let base = root.appendingPathComponent("config-home", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: base.path, withDestinationPath: "first")
        let persistence = SettingsFilePersistence(directory: base.appendingPathComponent("omniwm"), deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        await expectReload(23, from: persistence) { try replaceLink(base, destination: "second") }
        await expectReload(29, from: persistence) { try writeSettings(29, in: secondConfig, atomic: true) }
    }

    func testRetargetedConfigDirectoryLoadsAndWatchesTheNewDirectory() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try makeDirectory("first", in: root)
        let second = try makeDirectory("second", in: root)
        try writeSettings(17, in: first)
        try writeSettings(23, in: second)
        let config = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: first)
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        await expectReload(19, from: persistence) { try writeSettings(19, in: first) }
        await expectReload(23, from: persistence) { try replaceLink(config, destination: second.path) }
        await expectReload(29, from: persistence) { try writeSettings(29, in: second) }
        await expectReload(31, from: persistence) { try writeSettings(31, in: second, atomic: true) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: config.path), second.path)
    }

    func testDeletedExternalSettingsTargetIsWatchedAfterRecreation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        let external = try makeDirectory("external", in: root)
        try writeSettings(17, in: external)
        let target = external.appendingPathComponent(SettingsFilePersistence.fileName)
        let link = config.appendingPathComponent(SettingsFilePersistence.fileName)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        await expectReload(19, from: persistence) { try writeSettings(19, in: external) }
        try await expectObservation(from: persistence, watching: [link, external]) {
            !FileManager.default.fileExists(atPath: target.path)
        } edit: {
            try FileManager.default.removeItem(at: target)
        }
        await expectReload(23, from: persistence) { try writeSettings(23, in: external) }
        await expectReload(29, from: persistence) { try writeSettings(29, in: external, atomic: true) }
        await expectReload(31, from: persistence) { try writeSettings(31, in: external) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testRemovedConfigDirectoryLinkCanBeRecreated() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try makeDirectory("first", in: root)
        let second = try makeDirectory("second", in: root)
        try writeSettings(17, in: first)
        try writeSettings(23, in: second)
        let config = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: first)
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        try await expectObservation(from: persistence, watching: [config, root]) {
            !FileManager.default.fileExists(atPath: config.path)
        } edit: {
            try FileManager.default.removeItem(at: config)
        }
        await expectReload(23, from: persistence) {
            try FileManager.default.createSymbolicLink(at: config, withDestinationURL: second)
        }
        await expectReload(29, from: persistence) { try writeSettings(29, in: second, atomic: true) }
    }

    func testRelativeSymlinkChainRetargetsAndRecoversItsExternalTarget() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        let aliases = try makeDirectory("aliases", in: root)
        let first = try makeDirectory("first", in: root)
        let second = try makeDirectory("second", in: root)
        let nested = try makeDirectory("nested", in: second)
        try writeSettings(17, in: first)
        try writeSettings(23, in: second)
        let directoryLink = root.appendingPathComponent("directory-link")
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: nested)
        let intermediate = aliases.appendingPathComponent("current.luau")
        try FileManager.default.createSymbolicLink(
            atPath: intermediate.path, withDestinationPath: "../first/\(SettingsFilePersistence.fileName)"
        )
        let settings = config.appendingPathComponent(SettingsFilePersistence.fileName)
        try FileManager.default.createSymbolicLink(
            atPath: settings.path, withDestinationPath: "../aliases/current.luau"
        )
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        await expectReload(23, from: persistence) {
            try replaceLink(intermediate, destination: "../directory-link/../\(SettingsFilePersistence.fileName)")
        }
        let target = second.appendingPathComponent(SettingsFilePersistence.fileName)
        try await expectObservation(from: persistence, watching: [settings, second]) {
            !FileManager.default.fileExists(atPath: target.path)
        } edit: {
            try FileManager.default.removeItem(at: target)
        }
        await expectReload(29, from: persistence) { try writeSettings(29, in: second, atomic: true) }
        await expectReload(31, from: persistence) { try writeSettings(31, in: second) }
    }

    func testDeletedTargetDirectoriesCanBeRecreatedInStages() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        let external = try makeDirectory("external", in: root)
        let nested = try makeDirectory("nested", in: external)
        try writeSettings(17, in: nested)
        let settings = config.appendingPathComponent(SettingsFilePersistence.fileName)
        try FileManager.default.createSymbolicLink(
            at: settings, withDestinationURL: nested.appendingPathComponent(SettingsFilePersistence.fileName)
        )
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        XCTAssertEqual(persistence.load().gaps.size, 17)

        try await expectObservation(from: persistence, watching: [settings, nested, external, root]) {
            !FileManager.default.fileExists(atPath: external.path)
                && !persistence.observation.isWatchingDirectory(at: external)
        } edit: {
            try FileManager.default.removeItem(at: external)
        }
        try await expectObservation(from: persistence, watching: [root]) {
            persistence.observation.isWatchingDirectory(at: external)
        } edit: {
            _ = try makeDirectory("external", in: root)
        }
        try await expectObservation(from: persistence, watching: [external]) {
            persistence.observation.isWatchingDirectory(at: nested)
        } edit: {
            _ = try makeDirectory("nested", in: external)
        }
        await expectReload(23, from: persistence) { try writeSettings(23, in: nested) }
        await expectReload(29, from: persistence) { try writeSettings(29, in: nested, atomic: true) }
    }

    func testInitiallyDanglingAndCyclicLinksRecoverAfterReplacement() async throws {
        for destination in ["../external/\(SettingsFilePersistence.fileName)", "\(SettingsFilePersistence.fileName)"] {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let config = try makeDirectory("config", in: root)
            let external = try makeDirectory("external", in: root)
            let settings = config.appendingPathComponent(SettingsFilePersistence.fileName)
            try FileManager.default.createSymbolicLink(atPath: settings.path, withDestinationPath: destination)
            let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
            XCTAssertNotNil(persistence.loadOutcome().notice)
            XCTAssertTrue(persistence.settingsWritesBlocked)

            await expectReload(23, from: persistence) {
                try writeSettings(23, in: external)
                try replaceLink(settings, destination: "../external/\(SettingsFilePersistence.fileName)")
            }
            XCTAssertFalse(persistence.settingsWritesBlocked)
            await expectReload(29, from: persistence) { try writeSettings(29, in: external, atomic: true) }
        }
    }

    func testUnrelatedDirectoryChangesAndOwnSavesDoNotReload() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        let initialSize = 17.0
        let savedSize = 23.0
        let externalSize = 29.0
        try writeSettings(initialSize, in: config)
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        var export = persistence.load()
        XCTAssertEqual(export.gaps.size, initialSize)
        var reloads: [Double?] = []
        persistence.setExternalChangeHandler { reloads.append($0.export?.gaps.size) }

        let unrelated = root.appendingPathComponent("sibling")
        try await expectObservation(from: persistence, watching: [root]) {
            FileManager.default.fileExists(atPath: unrelated.path)
        } edit: {
            try Data("unrelated".utf8).write(to: unrelated)
        }
        persistence.handlePossibleSettingsFileChange()
        XCTAssertTrue(reloads.isEmpty)

        export.gaps.size = savedSize
        try await expectObservation(from: persistence, watching: [persistence.fileURL, config]) {
            (try? SettingsLuauDocument(Data(contentsOf: persistence.fileURL)).export.gaps.size) == savedSize
        } edit: {
            try persistence.saveImmediately(export)
        }
        persistence.handlePossibleSettingsFileChange()
        XCTAssertTrue(reloads.isEmpty)
        XCTAssertEqual(try SettingsLuauDocument(Data(contentsOf: persistence.fileURL)).export.gaps.size, savedSize)

        let reloaded = expectation(description: "External settings reload after filtered native events")
        reloaded.assertForOverFulfill = false
        persistence.setExternalChangeHandler { outcome in
            reloads.append(outcome.export?.gaps.size)
            if outcome.export?.gaps.size == externalSize { reloaded.fulfill() }
        }
        try writeSettings(externalSize, in: config)
        await fulfillment(of: [reloaded], timeout: failureBound)
        XCTAssertEqual(reloads, [externalSize])
    }

    func testObservationDescriptorsSetCloseOnExec() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        try writeSettings(17, in: config)
        let persistence = SettingsFilePersistence(directory: config, deferSaves: false)
        defer { persistence.observation.stop() }
        XCTAssertEqual(persistence.load().gaps.size, 17)

        let targetPath = persistence.fileURL.path
        var matched = false
        for fd in CInt(3) ..< CInt(4096) {
            let flags = fcntl(fd, F_GETFD)
            guard flags >= 0 else { continue }
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &pathBuffer) == 0 else { continue }
            let path = String(decoding: pathBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if path == targetPath || path == config.path {
                matched = true
                XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "Expected FD_CLOEXEC on \(path)")
            }
        }
        XCTAssertTrue(matched)
    }

    func testExcludedStoreDirectoriesAreSkippedWhileTraversingOutOfStoreLinks() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try makeDirectory("config", in: root)
        let external = try makeDirectory("external", in: root)
        try writeSettings(17, in: external)

        let nixDir = try makeDirectory("nix", in: root)
        let storeDir = try makeDirectory("store", in: nixDir)
        let pkgConfigDir = try makeDirectory("pkg-home/.config/omniwm", in: storeDir)
        let storeInnerLink = pkgConfigDir.appendingPathComponent(SettingsFilePersistence.fileName)
        let storeTopLink = storeDir.appendingPathComponent("hm-settings.luau")
        let externalSettings = external.appendingPathComponent(SettingsFilePersistence.fileName)
        let configSettings = config.appendingPathComponent(SettingsFilePersistence.fileName)

        try FileManager.default.createSymbolicLink(at: storeTopLink, withDestinationURL: externalSettings)
        try FileManager.default.createSymbolicLink(at: storeInnerLink, withDestinationURL: storeTopLink)
        try FileManager.default.createSymbolicLink(at: configSettings, withDestinationURL: storeInnerLink)

        let observedPaths = SettingsFileObservationDirectories.paths(for: configSettings, excludedRoot: storeDir)
        XCTAssertTrue(observedPaths.contains(config))
        XCTAssertTrue(observedPaths.contains(external))
        XCTAssertTrue(observedPaths.contains(nixDir))
        XCTAssertFalse(observedPaths.contains { $0.path == storeDir.path || $0.path.hasPrefix(storeDir.path + "/") })

        let linkParents = SettingsFileObservationDirectories.linkParents(for: [configSettings], excludedRoot: storeDir)
        XCTAssertTrue(linkParents.contains(config))
        XCTAssertFalse(linkParents.contains { $0.path == storeDir.path || $0.path.hasPrefix(storeDir.path + "/") })

        let nixStoreURL = SettingsFileObservationDirectories.defaultExcludedRoot
        let nixConfig = try makeDirectory("nix-config", in: root)
        let nixSettingsLink = nixConfig.appendingPathComponent(SettingsFilePersistence.fileName)
        let missingNixTarget = nixStoreURL
            .appendingPathComponent("00000000000000000000000000000000-omniwm-missing")
            .appendingPathComponent(SettingsFilePersistence.fileName)
        try FileManager.default.createSymbolicLink(
            atPath: nixSettingsLink.path,
            withDestinationPath: missingNixTarget.path
        )

        let defaultPaths = SettingsFileObservationDirectories.paths(for: nixSettingsLink)
        XCTAssertFalse(defaultPaths.contains { $0.path == "/nix/store" || $0.path.hasPrefix("/nix/store/") })
        let defaultLinkParents = SettingsFileObservationDirectories.linkParents(for: [nixSettingsLink])
        XCTAssertFalse(defaultLinkParents.contains { $0.path == "/nix/store" || $0.path.hasPrefix("/nix/store/") })

        let baselineStoreDescriptors = openStoreDescriptors(under: nixStoreURL.path)
        let persistence = SettingsFilePersistence(directory: nixConfig, deferSaves: false)
        defer { persistence.observation.stop() }
        XCTAssertFalse(persistence.observation.isWatchingDirectory(at: nixStoreURL))
        let newStoreDescriptors = openStoreDescriptors(under: nixStoreURL.path).subtracting(baselineStoreDescriptors)
        XCTAssertTrue(newStoreDescriptors.isEmpty, "Unexpected watch FDs under /nix/store: \(newStoreDescriptors)")

        if let existingNixFile = firstExistingRegularFile(in: nixStoreURL) {
            let liveNixConfig = try makeDirectory("live-nix-config", in: root)
            let liveNixLink = liveNixConfig.appendingPathComponent(SettingsFilePersistence.fileName)
            try FileManager.default.createSymbolicLink(at: liveNixLink, withDestinationURL: existingNixFile)
            let beforeLive = openStoreDescriptors(under: nixStoreURL.path)
            let liveObservation = SettingsFileObservation(directoryURL: liveNixConfig, fileURL: liveNixLink)
            defer { liveObservation.stop() }
            liveObservation.start()
            let newLive = openStoreDescriptors(under: nixStoreURL.path).subtracting(beforeLive)
            XCTAssertTrue(newLive.isEmpty, "Unexpected live /nix/store watch FDs: \(newLive)")
        }
    }

    func testLiveStoreFileAndDirectoryLinksOpenZeroExcludedFDsAndReloadOnRetarget() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storeRoot = try makeDirectory("fake-store", in: root)
        let storeAlias = root.appendingPathComponent("store-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: storeAlias, withDestinationURL: storeRoot)

        let generationA = try makeDirectory("gen-a", in: storeRoot)
        let generationB = try makeDirectory("gen-b", in: storeRoot)
        try writeSettings(17, in: generationA)
        try writeSettings(29, in: generationB)

        let configDir = try makeDirectory("config-file-link", in: root)
        let settingsLink = configDir.appendingPathComponent(SettingsFilePersistence.fileName)
        let targetA = generationA.appendingPathComponent(SettingsFilePersistence.fileName)
        let targetB = generationB.appendingPathComponent(SettingsFilePersistence.fileName)
        try FileManager.default.createSymbolicLink(at: settingsLink, withDestinationURL: targetA)

        let baseline = openStoreDescriptors(under: storeRoot.path)
        var observedChanges = 0
        let fileObservation = SettingsFileObservation(
            directoryURL: configDir,
            fileURL: settingsLink,
            excludedRoot: storeAlias
        )
        fileObservation.onPossibleChange = { _ in observedChanges += 1 }
        fileObservation.start()
        defer { fileObservation.stop() }
        XCTAssertTrue(
            openStoreDescriptors(under: storeRoot.path).subtracting(baseline).isEmpty,
            "File symlink into excluded store root must not open excluded FDs"
        )
        XCTAssertTrue(SettingsFileObservationDirectories.isExcluded(settingsLink, excludedRoot: storeAlias))

        try replaceLink(settingsLink, destination: targetB.path)
        let deadlineA = ContinuousClock.now + .seconds(2)
        while observedChanges == 0, ContinuousClock.now < deadlineA {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(observedChanges, 0, "Retargeted store file symlink must still notify")
        XCTAssertTrue(
            openStoreDescriptors(under: storeRoot.path).subtracting(baseline).isEmpty,
            "Retargeted store file symlink must not open excluded FDs"
        )

        let dirLink = root.appendingPathComponent("config-dir-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: generationA)
        var dirObservedChanges = 0
        let dirObservation = SettingsFileObservation(
            directoryURL: dirLink,
            fileURL: dirLink.appendingPathComponent(SettingsFilePersistence.fileName),
            excludedRoot: storeAlias
        )
        dirObservation.onPossibleChange = { _ in dirObservedChanges += 1 }
        dirObservation.start()
        defer { dirObservation.stop() }
        XCTAssertTrue(
            openStoreDescriptors(under: storeRoot.path).subtracting(baseline).isEmpty,
            "Directory symlink into excluded store root must not open excluded FDs"
        )

        try replaceLink(dirLink, destination: generationB.path)
        let deadlineB = ContinuousClock.now + .seconds(2)
        while dirObservedChanges == 0, ContinuousClock.now < deadlineB {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(dirObservedChanges, 0, "Retargeted store directory symlink must still notify")
        XCTAssertTrue(
            openStoreDescriptors(under: storeRoot.path).subtracting(baseline).isEmpty,
            "Retargeted store directory symlink must not open excluded FDs"
        )
    }

    private func firstExistingRegularFile(in directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for entry in entries.prefix(128) {
            let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true, values?.isSymbolicLink != true {
                return entry
            }
        }
        return nil
    }

    private func openStoreDescriptors(under rootPath: String) -> Set<CInt> {
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        var descriptors: Set<CInt> = []
        for fd in CInt(3) ..< CInt(4096) {
            guard fcntl(fd, F_GETFD) >= 0 else { continue }
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &pathBuffer) == 0 else { continue }
            let path = String(decoding: pathBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if path == rootPath || path.hasPrefix(prefix) {
                descriptors.insert(fd)
            }
        }
        return descriptors
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMSettingsObservationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try SettingsFileAccess.canonicalURL(for: root)
    }

    private func makeDirectory(_ name: String, in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func writeSettings(_ size: Double, in directory: URL, atomic: Bool = false) throws {
        var export = SettingsExport.defaults()
        export.gaps.size = size
        try SettingsLuauDocument.initialSource(export).write(
            to: directory.appendingPathComponent(SettingsFilePersistence.fileName),
            options: atomic ? .atomic : []
        )
    }

    private func replaceLink(_ link: URL, destination: String) throws {
        let replacement = link.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(atPath: replacement.path, withDestinationPath: destination)
        guard Darwin.rename(replacement.path, link.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func expectObservation(
        from persistence: SettingsFilePersistence,
        watching urls: [URL],
        ready: @escaping @MainActor () -> Bool,
        edit: () throws -> Void
    ) async throws {
        let processed = expectation(description: "Process native settings event for \(urls.map(\.path))")
        processed.assertForOverFulfill = false
        let paths = Set(urls.map(\.path))
        persistence.observation.onEventProcessed = { url in
            if paths.contains(url.path), ready() { processed.fulfill() }
        }
        defer { persistence.observation.onEventProcessed = nil }
        try edit()
        await fulfillment(of: [processed], timeout: failureBound)
    }

    private func expectReload(
        _ size: Double,
        from persistence: SettingsFilePersistence,
        file: StaticString = #filePath,
        line: UInt = #line,
        edit: () throws -> Void
    ) async {
        let changed = expectation(description: "Reload settings with gap size \(size)")
        changed.assertForOverFulfill = false
        persistence.setExternalChangeHandler { outcome in
            if outcome.export?.gaps.size == size { changed.fulfill() }
        }
        do {
            try edit()
        } catch {
            XCTFail("Failed to edit settings: \(error)", file: file, line: line)
            return
        }
        await fulfillment(of: [changed], timeout: failureBound)
    }
}
