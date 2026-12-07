-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")
local brightness = require("../lib/brightness")

local function symbol(level: number): string
    return if level < 34 then "sun.min" else "sun.max"
end

function render(ctx)
    local data = ctx.data.brightness
    if not data or not data.available then
        return ui.box{ w = 0, h = 0 }
    end
    local settings = ctx.data.settings or {}
    local scale = look.scale(ctx)
    local vertical = ctx.data.bar.style.vertical
    local props = { onClick = ui.popout, onScroll = brightness.scroll, help = omniwm.l10n("Brightness"),
        gap = if vertical then 1 else 5 * scale }
    if settings.applyToAllMonitors == true then
        props.onScroll = function(ctx, event)
            brightness.scroll(ctx, event, true)
        end
    end
    props[1] = look.barGlyph(ctx, { name = symbol(data.value), size = 14 * scale })
    if settings.showPercent ~= false then
        props[2] = look.text{ text = if vertical then tostring(math.round(data.value)) else ctx.format.percent(data.value / 100),
            size = (if vertical then 10 else 13) * scale, reserve = if vertical then "100" else ctx.format.percent(1) }
    end
    return look.bar(ctx, props)
end

function popout(ctx)
    return look.panel(ctx, { w = look.width + 28,
        look.heading(omniwm.l10n("Brightness"), look.width),
        brightness.rows(ctx, look.width, omniwm.l10n("Unavailable")) })
end
