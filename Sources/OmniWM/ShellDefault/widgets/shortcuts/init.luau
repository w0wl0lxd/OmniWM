-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")

local KEYS_WIDTH = 104

-- Shortcuts keep the order of Settings > Hotkeys, grouped by category.
local function groups(hotkeys)
    local order = {}
    local byCategory = {}
    for _, hotkey in hotkeys do
        local list = byCategory[hotkey.category]
        if not list then
            list = {}
            byCategory[hotkey.category] = list
            table.insert(order, hotkey.category)
        end
        table.insert(list, hotkey)
    end
    return order, byCategory
end

function render(ctx)
    local scale = look.scale(ctx)
    return look.bar(ctx, {
        onClick = ui.popout,
        help = omniwm.l10n("Keyboard Shortcuts"),
        look.barGlyph(ctx, { name = "keyboard", size = 14 * scale }) })
end

function popout(ctx)
    local width = look.width
    local order, byCategory = groups(ctx.data.hotkeys or {})
    local rows = { w = width, gap = 4, center = false }
    for _, category in order do
        rows[#rows + 1] = look.text{ text = category, size = 11, color = "secondaryForeground", maxWidth = width }
        for _, hotkey in byCategory[category] do
            rows[#rows + 1] = ui.row{ w = width, gap = 8,
                look.text{ text = hotkey.name, size = 13, w = width - KEYS_WIDTH - 8 },
                look.text{ text = hotkey.keys, size = 13, color = "secondaryForeground", w = KEYS_WIDTH } }
        end
    end
    if #order == 0 then
        rows[#rows + 1] = look.text{ text = omniwm.l10n("No shortcuts assigned"), size = 13,
            color = "secondaryForeground" }
    else
        rows.h = 360
        rows.scroll = true
    end
    return look.panel(ctx, { w = width + 28,
        look.heading(omniwm.l10n("Keyboard Shortcuts"), width),
        ui.column(rows) })
end
