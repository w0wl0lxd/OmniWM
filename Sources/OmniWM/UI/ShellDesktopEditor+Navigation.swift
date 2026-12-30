// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ShellDesktopEditor {
    @discardableResult
    func selectStyle(_ name: String) async -> Bool {
        guard name != selectedStyle else { return true }
        return await request(.style(name))
    }

    @discardableResult
    func selectWidget(_ name: String?) async -> Bool {
        guard name != selectedWidget else { return true }
        return await request(.widget(name))
    }

    @discardableResult
    func selectSurface(_ next: Surface) async -> Bool {
        guard next != surface else { return true }
        return await request(.surface(next))
    }

    @discardableResult
    func selectComponent(_ id: String?) async -> Bool {
        guard id != selectedComponent else { return true }
        return await request(.component(id))
    }

    @discardableResult
    func selectDrawer(_ id: String?) async -> Bool {
        guard id != selectedDrawer else { return true }
        return await request(.drawer(id))
    }

    var destination: Destination {
        Destination(
            surface: surface, widget: selectedWidget, component: selectedComponent, group: group, drawer: selectedDrawer
        )
    }

    func open(_ route: SettingsRoute) async {
        guard route.section == .styles else { return }
        let next: Destination
        if route.tab == "island" {
            next = Destination(
                surface: .island, widget: selectedWidget, component: route.itemID, group: route.anchor,
                drawer: selectedDrawer
            )
        } else if route.tab == "drawers" {
            next = Destination(
                surface: .drawers, widget: selectedWidget, component: selectedComponent,
                drawer: route.itemID ?? selectedDrawer
            )
        } else if route.itemID != nil || route.tab != nil {
            next = Destination(
                surface: .bar, widget: route.itemID, component: selectedComponent, group: route.tab,
                drawer: selectedDrawer
            )
        } else { return }
        guard next != destination else { return }
        guard next.surface != surface || next.widget != selectedWidget || next.component != selectedComponent
            || next.drawer != selectedDrawer
        else {
            group = next.group
            return syncRoute()
        }
        _ = await request(.destination(next))
    }

    @discardableResult
    func useStyle() async -> Bool {
        await request(.useStyle)
    }

    func focus(_ widget: String) {
        guard drafts.values.allSatisfy({ !$0.dirty || $0.key.widget == widget }) else { return }
        selectedWidget = widget
        syncRoute()
    }

    func focusComponent(_ id: String) {
        guard surface == .island, drafts.values.allSatisfy({ !$0.dirty || $0.key.component == id }) else { return }
        selectedComponent = id
        group = nil
        syncRoute()
    }

    func focusDrawer(_ id: String) {
        guard drafts.values.allSatisfy({ !$0.dirty }) else { return }
        selectedDrawer = drawerID(id)
        syncRoute()
    }

    func syncRoute() {
        guard navigation?.section == .styles else { return }
        let route = switch surface {
        case .bar: SettingsRoute(section: .styles, itemID: selectedWidget)
        case .island: SettingsRoute(
                section: .styles, tab: "island", anchor: selectedComponent == nil ? group : nil,
                itemID: selectedComponent
            )
        case .drawers: SettingsRoute(section: .styles, tab: "drawers", itemID: selectedDrawer)
        }
        navigation?.reflect(route)
    }

    func openPermissions(_ role: ShellWidgetPrincipal.Role, _ name: String) {
        navigation?.request(SettingsRoute(section: .network, anchor: NetworkPermissionsPage.anchor(role, name)))
    }
}
