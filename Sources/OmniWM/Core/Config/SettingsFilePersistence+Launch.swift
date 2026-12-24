// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsFilePersistence {
    nonisolated static var fileURL: URL {
        defaultDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    private static var evaluatedDefaultDocument: SettingsLuauDocument?

    static func defaultDocument() throws -> SettingsLuauDocument {
        if let evaluatedDefaultDocument { return evaluatedDefaultDocument }
        let document = try SettingsLuauDocument(SettingsLuauDocument.initialSource(SettingsExport.defaults()))
        evaluatedDefaultDocument = document
        return document
    }

    static func validate(_ export: SettingsExport, monitorProvider: () -> [Monitor]) throws {
        try OverviewInputSettingsValidation.validate(
            mouseButton: export.overview.mouseButton,
            hyperTrigger: export.systemHyperTrigger,
            hotkeyBindings: export.hotkeyBindings
        )
        try GestureSettingsValidation.validate(export, monitorProvider: monitorProvider)
    }
}

extension SettingsFilePersistence {
    static let lastWorkingFileName = "last-working-settings.luau"

    func keepLastWorkingCopy(of export: SettingsExport) {
        guard let lastWorkingCopyURL else { return }
        var export = export
        export.shellPermissions = ShellPermissionDecisions()
        do {
            let source = try SettingsLuauDocument.initialSource(export)
            guard (try? Data(contentsOf: lastWorkingCopyURL)) != source else { return }
            try SettingsFileAccess.replacePrivately(source, at: lastWorkingCopyURL)
        } catch {
            Log.config.error("Failed to keep a copy of the working settings: \(error.localizedDescription)")
        }
    }

    func loadLastWorkingCopy() -> SettingsExport? {
        guard let lastWorkingCopyURL, let source = try? Data(contentsOf: lastWorkingCopyURL) else { return nil }
        do {
            let table = try LuauTableDocument(SettingsLuauDocument.read(source, at: nil))
            let export = try SettingsLuauDocument.decodeExport(table.sourceValue) { _ in }
            try Self.validate(export, monitorProvider: { [] })
            return export
        } catch {
            Log.config.error("Ignoring the copy of the working settings: \(error.localizedDescription)")
            return nil
        }
    }
}
