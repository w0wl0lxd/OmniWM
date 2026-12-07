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

-- Every space-separated word of the query must appear, ignoring case, in the name, category or keys.
local function matches(hotkey, words: { string }): boolean
    local haystack = string.lower(hotkey.name .. "\n" .. hotkey.category .. "\n" .. hotkey.keys)
    for _, word in words do
        if not string.find(haystack, word, 1, true) then
            return false
        end
    end
    return true
end

local function filtered(hotkeys, query: string)
    local words = {}
    for word in string.gmatch(string.lower(query), "%S+") do
        words[#words + 1] = word
    end
    if #words == 0 then
        return hotkeys
    end
    local kept = {}
    for _, hotkey in hotkeys do
        if matches(hotkey, words) then
            kept[#kept + 1] = hotkey
        end
    end
    return kept
end

function render(ctx)
    local scale = look.scale(ctx)
    return look.bar(ctx, {
        -- Opening the popout starts from the unfiltered list. popout = true opens it for a left click only.
        onClick = function(next, event)
            if event.button ~= "middle" then
                next.state.filter = nil
            end
        end,
        popout = true,
        help = omniwm.l10n("Keyboard Shortcuts"),
        look.barGlyph(ctx, { name = "keyboard", size = 14 * scale }) })
end

function popout(ctx)
    local width = look.width
    local all = ctx.data.hotkeys or {}
    local query = ctx.state.filter or ""
    local order, byCategory = groups(filtered(all, query))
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
        rows[#rows + 1] = look.text{ text = if #all == 0 then omniwm.l10n("No shortcuts assigned")
            else omniwm.l10n("No matching shortcuts"), size = 13, color = "secondaryForeground" }
    else
        rows.h = 360
        rows.scroll = true
    end
    local panel = { w = width + 28, look.heading(omniwm.l10n("Keyboard Shortcuts"), width) }
    if #all > 0 then
        panel[#panel + 1] = ui.input{ key = "shortcut-filter", w = width, h = 24, size = 13, color = "foreground",
            placeholder = omniwm.l10n("Filter shortcuts"), text = query, focus = true, maxLength = 64,
            onChange = function(next, event)
                if event.text ~= nil then
                    next.state.filter = event.text
                end
            end }
    end
    panel[#panel + 1] = ui.column(rows)
    return look.panel(ctx, panel)
end
