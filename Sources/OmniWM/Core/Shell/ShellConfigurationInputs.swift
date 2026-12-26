// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ShellConfigurationInputs: Sendable {
    struct MetadataScope: Equatable {
        let directories: [URL]
        let root: String?

        init(_ config: ShellConfig) {
            directories = config.directories
            root = config.island?.root
        }
    }

    struct Prepared: Sendable {
        let config: ShellConfig
        let problems: [String]
        let versions: SettingsFileVersions?
    }

    private let directory: URL
    private let excludedRoot: URL
    let files: [String: SettingsFileAccess.Fingerprint]
    let paths: [URL]
    let recursivePaths: [URL]
    let widgets: [String]

    let metadata: [String: SettingsFileAccess.Fingerprint]

    var sources: [String: SettingsFileAccess.Fingerprint] {
        files.filter { $0.key != directory.appendingPathComponent("shell.luau").path }
    }

    static func helperPaths(
        _ files: Set<URL>,
        excludedRoot: URL = SettingsFileObservationDirectories.defaultExcludedRoot
    ) -> Set<URL> {
        files.union(SettingsFileObservationDirectories.linkParents(for: files, excludedRoot: excludedRoot))
    }

    init(
        directory: URL,
        config: ShellConfig,
        excludedRoot: URL = SettingsFileObservationDirectories.defaultExcludedRoot
    ) throws {
        let recursivePaths = Set([directory] + config.directories)
        var paths = SettingsFileObservationDirectories.paths(for: directory, excludedRoot: excludedRoot)
        paths.insert(directory)
        let directory = try SettingsFileAccess.canonicalURL(for: directory)
        paths.formUnion([directory, directory.deletingLastPathComponent()])
        let prefix = directory.standardizedFileURL.path + "/"
        let directories = try config.directories.compactMap { url -> URL? in
            paths.formUnion(SettingsFileObservationDirectories.paths(for: url, excludedRoot: excludedRoot))
            do { return try SettingsFileAccess.canonicalURL(for: url) }
            catch let error as POSIXError where error.code == .ENOENT { return nil }
        }
        let roots = Set([directory] + directories.filter { !$0.path.hasPrefix(prefix) })
        var scan = DirectoryScan(paths: paths, recursivePaths: recursivePaths, excludedRoot: excludedRoot)
        for root in roots { scan.include(root) }
        for folder in Array(config.directories.dropFirst()) + ShellConfig.widgetFolders(in: directory) {
            let receipt = folder.appendingPathComponent(ShellStyleInstaller.receiptName)
            if let fingerprint = SettingsFileAccess.currentFingerprint(at: receipt) {
                scan.files[receipt.path] = fingerprint
                scan.paths.insert(receipt)
            }
        }
        let helpers = Self.helperPaths(config.helperFiles, excludedRoot: excludedRoot)
        scan.paths.formUnion(helpers)
        scan.recursivePaths.formUnion(helpers)
        for file in config.helperFiles {
            scan.files[file.path] = SettingsFileAccess.currentFingerprint(at: file)
        }
        self.directory = directory
        self.excludedRoot = excludedRoot
        files = scan.files
        metadata = scan.files.filter {
            let url = URL(fileURLWithPath: $0.key)
            switch url.lastPathComponent {
            case ShellStyleInstaller.receiptName: return true
            case ShellRootSettings.fileName,
                 ShellComponentCatalog.manifestName:
                return url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "widgets"
            default:
                return url.lastPathComponent == "init.luau" || url.lastPathComponent == "component.luau"
            }
        }
        self.paths = Self.filteredPaths(scan.paths, excludedRoot: excludedRoot)
        self.recursivePaths = scan.recursivePaths.sorted { $0.path < $1.path }
        widgets = scan.widgets.sorted()
    }

    private struct DirectoryScan {
        var paths: Set<URL>
        var recursivePaths: Set<URL>
        let excludedRoot: URL
        var files: [String: SettingsFileAccess.Fingerprint] = [:]
        var widgets: Set<String> = []

        mutating func include(_ directory: URL, ancestors: Set<URL> = []) {
            guard let target = try? SettingsFileAccess.canonicalURL(for: directory),
                  !ancestors.contains(target)
            else { return }
            paths.insert(directory)
            let ancestors = ancestors.union([target])
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: target, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for entry in entries {
                guard var values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                else { continue }
                let file = directory.appendingPathComponent(
                    entry.lastPathComponent,
                    isDirectory: values.isDirectory == true
                )
                paths.insert(file)
                if values.isSymbolicLink == true {
                    recursivePaths.insert(file)
                    paths.formUnion(SettingsFileObservationDirectories.paths(for: file, excludedRoot: excludedRoot))
                    guard let resolved = try? SettingsFileAccess.canonicalURL(for: file),
                          let targetValues = try? resolved.resourceValues(forKeys: [.isDirectoryKey])
                    else { continue }
                    values = targetValues
                }
                if values.isDirectory == true {
                    if file.deletingLastPathComponent().lastPathComponent == "widgets" {
                        widgets.insert(file.lastPathComponent)
                    }
                    include(file, ancestors: ancestors)
                } else {
                    files[file.path] = SettingsFileAccess.currentFingerprint(at: file)
                }
            }
        }
    }

    func updatingConfiguration() -> Self {
        var files = files
        for path in files.keys where !path.contains("/widgets/") {
            let url = URL(fileURLWithPath: path)
            if url.lastPathComponent == ShellStyleManifest.fileName || url.lastPathComponent == "shell.luau" ||
                url.deletingLastPathComponent().lastPathComponent == "themes"
            {
                files[path] = SettingsFileAccess.currentFingerprint(at: url)
            }
        }
        let rootFile = directory.appendingPathComponent("shell.luau")
        files[rootFile.path] = SettingsFileAccess.currentFingerprint(at: rootFile)
        let shouldAddRootFile = files[rootFile.path] != nil
            && !paths.contains(rootFile)
            && !SettingsFileObservationDirectories.isExcludedLocation(rootFile, excludedRoot: excludedRoot)
        let paths = shouldAddRootFile ? (paths + [rootFile]).sorted { $0.path < $1.path } : paths
        return Self(
            directory: directory, excludedRoot: excludedRoot, files: files, metadata: metadata,
            paths: paths, recursivePaths: recursivePaths, widgets: widgets
        )
    }

    private init(
        directory: URL, excludedRoot: URL, files: [String: SettingsFileAccess.Fingerprint],
        metadata: [String: SettingsFileAccess.Fingerprint],
        paths: [URL], recursivePaths: [URL], widgets: [String]
    ) {
        self.directory = directory
        self.excludedRoot = excludedRoot
        self.files = files
        self.metadata = metadata
        self.paths = paths
        self.recursivePaths = recursivePaths
        self.widgets = widgets
    }

    static func recoveryPaths(
        _ directory: URL,
        config: ShellConfig,
        previous: Self?,
        attempted: Set<URL> = [],
        excludedRoot: URL = SettingsFileObservationDirectories.defaultExcludedRoot
    ) -> (paths: [URL], recursivePaths: [URL]) {
        let profiles = ShellProfiles.names(in: directory).map { directory.appendingPathComponent($0) }
        let helpers = helperPaths(config.helperFiles.union(attempted), excludedRoot: excludedRoot)
        let recursivePaths = Set((previous?.recursivePaths ?? []) + [directory] + config.directories + profiles)
        var paths = Set(previous?.paths ?? [])
        for directory in recursivePaths {
            let file = directory.appendingPathComponent("shell.luau")
            paths.formUnion(SettingsFileObservationDirectories.paths(for: file, excludedRoot: excludedRoot))
            paths.formUnion([directory, file])
        }
        return (
            filteredPaths(paths.union(helpers), excludedRoot: excludedRoot),
            recursivePaths.union(helpers).sorted { $0.path < $1.path }
        )
    }

    private static func filteredPaths(_ paths: Set<URL>, excludedRoot: URL) -> [URL] {
        paths
            .filter { !SettingsFileObservationDirectories.isExcludedLocation($0, excludedRoot: excludedRoot) }
            .sorted { $0.path < $1.path }
    }

    static func load(in directory: URL, profile: String? = nil) throws -> Prepared {
        var problems: [String] = []
        var inputs = ShellConfig.SourceFiles(versions: [:])
        guard let value = ShellConfig.load(directory, profile: profile, problems: &problems, inputs: &inputs) else {
            throw ShellBarLayout.Unreadable(problem: problems.last ?? "shell.luau", helperFiles: inputs.helpers)
        }
        return Prepared(config: value, problems: problems, versions: inputs.versions)
    }

    static func loadSelectedStyle(in directory: URL) throws -> Prepared {
        let loaded = try load(in: directory)
        if let selected = try ShellProfiles.selected(in: directory),
           let problem = ShellProfiles.problem(selecting: selected, in: directory)
        {
            throw ShellBarLayout.Unreadable(problem: problem)
        }
        return loaded
    }
}
