// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import OmniWMShellCore

extension CommandPaletteShellPresenter {
    private struct VisibleRow {
        let index: Int
        let key: UInt64
        let top: Float
    }

    func applied() {
        hasTree = true
        let current = drawsPublishedList()
        drawn = current ? published : nil
        windowChanged = recordViewport() || windowChanged
        if current {
            windowChanged = measureRows() || windowChanged
            revealIfRequested()
        }
        applying = false
        if windowChanged {
            windowChanged = false
            onWindowChange?()
        }
        restoreQueryFocusIfNeeded()
        surface.scene.releaseCommits()
        onTree?()
    }

    func redraw() {
        guard !closed, !lastNodes.isEmpty else { return }
        let anchor = visibleAnchor()
        let inputs = surface.readOnlyInputStates()
        applying = true
        drawn = nil
        surface.scene.holdCommits()
        surface.reset(text: text)
        surface.sequence = lastSequence
        guard surface.apply(lastNodes, text: text, keeping: anchor) else {
            applying = false
            surface.scene.releaseCommits()
            fail()
            return
        }
        surface.restoreReadOnlyInputStates(inputs)
        applied()
    }

    func visibleAnchor() -> ShellScrollAnchor? {
        guard let container = surface.layout.handle(forKey: Self.resultsKey) else { return nil }
        let row = firstVisibleRow(in: container)
        return ShellScrollAnchor(
            container: Self.resultsElement,
            item: row?.key,
            top: row?.top ?? 0,
            offset: surface.layout.core.scrollOffset(of: container)
        )
    }

    func scrolled() {
        guard !closed, recordViewport(), !coversViewport() else { return }
        if applying {
            windowChanged = true
        } else {
            onWindowChange?()
        }
    }

    private func firstVisibleRow(in container: ElementHandle) -> VisibleRow? {
        let offset = surface.layout.core.scrollOffset(of: container)
        var index = 0
        var found: VisibleRow?
        surface.layout.core.forEachChild(of: container) { child, key in
            guard found == nil, key != Self.beforeKey, key != Self.afterKey else { return }
            let frame = surface.layout.core.layoutFrame(of: child)
            if frame.y + frame.height > offset { found = VisibleRow(index: index, key: key, top: frame.y - offset) }
            index += 1
        }
        return found
    }

    private func revealIfRequested() {
        guard revealedRequest != revealRequest, let selected = published?.selected else { return }
        if !selected.isEmpty {
            surface.reveal(key: selected, within: Self.resultsKey)
        }
        revealedRequest = revealRequest
    }

    private func coversViewport() -> Bool {
        guard let published, rowWindow.viewport > 0 else { return false }
        let view = rowWindow.viewport
        var bottom = Float(published.before)
        for row in published.rows {
            bottom += rowWindow.advance(of: row.id)
        }
        let coversTop = published.first == 0 || Float(published.before) <= max(rowWindow.offset - view / 2, 0)
        let coversBottom = published.first + published.rows.count >= published.total
            || bottom >= rowWindow.offset + view * 3 / 2
        return coversTop && coversBottom
    }

    private func recordViewport() -> Bool {
        guard let container = surface.layout.handle(forKey: Self.resultsKey) else { return false }
        let viewport = rowWindow.record(
            viewport: surface.layout.core.layoutFrame(of: container).height,
            offset: surface.layout.core.scrollOffset(of: container),
            gap: surface.layout.core.layoutStyle(of: container).gap
        )
        var id: String?
        var top: Float = 0
        if let rows = drawn?.rows, let row = firstVisibleRow(in: container), row.index < rows.count {
            id = rows[row.index].id
            top = row.top
        }
        let anchor = rowWindow.record(anchor: id, top: top)
        return viewport || anchor
    }

    private func measureRows() -> Bool {
        guard let rows = published?.rows, let container = surface.layout.handle(forKey: Self.resultsKey) else {
            return false
        }
        let gap = surface.layout.core.layoutStyle(of: container).gap
        var changed = false
        var index = 0
        surface.layout.core.forEachChild(of: container) { child, key in
            guard key != Self.beforeKey, key != Self.afterKey else { return }
            guard index < rows.count else { return }
            let height = surface.layout.core.layoutFrame(of: child).height
            changed = rowWindow.record(advance: height + gap, for: rows[index].id) || changed
            index += 1
        }
        return changed
    }

    func drawsPublishedList() -> Bool {
        guard let published, let container = surface.layout.handle(forKey: Self.resultsKey) else { return false }
        let leading = published.before > 0 ? 1 : 0
        let count = leading + published.rows.count + (published.after > 0 ? 1 : 0)
        var position = 0
        var matches = true
        surface.layout.core.forEachChild(of: container) { child, key in
            defer { position += 1 }
            guard matches, position < count else {
                matches = false
                return
            }
            let row = position - leading
            if row < 0 {
                matches = key == Self.beforeKey
                    && surface.layout.core.layoutFrame(of: child).height == Float(published.before)
            } else if row < published.rows.count {
                let item = published.rows[row]
                matches = key == ShellWidgetLayout.elementKey(item.id)
                    && (item.cells.isEmpty || draws(item.cells, in: child))
            } else {
                matches = key == Self.afterKey
                    && surface.layout.core.layoutFrame(of: child).height == Float(published.after)
            }
        }
        return matches && position == count
    }

    private func draws(_ cells: [ShellCommandPaletteData.Row], in row: ElementHandle) -> Bool {
        var index = 0
        var matches = true
        surface.layout.core.forEachChild(of: row) { _, key in
            matches = matches && index < cells.count && key == ShellWidgetLayout.elementKey(cells[index].id)
            index += 1
        }
        return matches && index == cells.count
    }
}
