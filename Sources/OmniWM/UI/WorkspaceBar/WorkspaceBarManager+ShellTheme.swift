// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceBarManager {
    func appTheme() -> ShellTheme {
        guard let shellHost else { return appThemeFallbackTheme() }
        return ShellWidgetHost.paletteTheme(
            config: shellHost.config,
            accent: shellHost.barColors.accent,
            foreground: shellHost.barColors.foreground
        )
    }

    func offerAppTheme(to service: AppThemeService) {
        if shellHost != nil {
            service.setTheme(appTheme())
        } else {
            updateShellTheme(commandPaletteConfig)
            service.setFallbackTheme { [weak self] in self?.appThemeFallbackTheme() ?? .native }
        }
    }

    func stopShellThemeObservationIfUnused() {
        guard shellHost == nil, !usesShellThemeWithoutHost else { return }
        shellConfiguration.stopObserving(for: .shellTheme)
        stopWallpaperPalette()
    }

    func appThemeFallbackTheme() -> ShellTheme {
        ShellWidgetHost.paletteTheme(
            config: commandPaletteConfig,
            accent: controller?.settings.workspaceBar.accentColor,
            foreground: controller?.settings.workspaceBar.textColor
        )
    }

    func updateShellTheme(_ config: ShellConfig, needed: Bool = true) {
        guard !isQuittingShell else { return }
        if needed, shellHost == nil {
            shellConfiguration.startObserving(for: .shellTheme)
        } else {
            shellConfiguration.stopObserving(for: .shellTheme)
        }
        guard needed, config.themeName == ShellWallpaperPalette.themeName else {
            stopWallpaperPalette()
            return
        }
        if let wallpaperPalette {
            wallpaperPalette.setScheme(config.wallpaperScheme)
            return
        }
        let destination = shellConfiguration.shellDirectory
            .appendingPathComponent("themes/\(ShellWallpaperPalette.themeName).luau")
        let writer = makeWallpaperPalette(destination, config.wallpaperScheme) { [weak self] problem in
            guard let self else { return }
            if let shellHost {
                guard !shellHost.configProblems.contains(problem) else { return }
                ShellConfig.report(problem, &shellHost.configProblems)
                shellHost.publishToggleNames()
            } else {
                Log.shell.error(problem)
            }
        }
        writer.onWrite = { [weak self] in
            guard let self else { return }
            if let shellHost {
                shellHost.reloadConfig()
            } else {
                shellConfiguration.requestRefresh()
            }
        }
        wallpaperPalette = writer
        writer.start()
    }

    var usesShellThemeWithoutHost: Bool {
        commandPaletteResources != nil || controller?.appThemeService != nil
    }

    func stopWallpaperPalette() {
        wallpaperPalette?.onWrite = nil
        wallpaperPalette?.stop()
        wallpaperPalette = nil
    }
}
