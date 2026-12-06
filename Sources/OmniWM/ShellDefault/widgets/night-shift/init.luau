-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")
local nightShift = require("../lib/night-shift")

function render(ctx)
    local data = ctx.data.nightShift
    if not data or not data.available then
        return ui.box{ w = 0, h = 0 }
    end
    local scale = look.scale(ctx)
    local help = omniwm.l10n("Night Shift") .. ": " .. (if data.enabled then omniwm.l10n("On") else omniwm.l10n("Off"))
    -- With warmthSlider on, a click opens the popout when macOS reports a warmth value. The popout has the switch too.
    local slider = ctx.select("settings", "warmthSlider") == true and nightShift.hasStrength(ctx)
    local toggle = if data.enabled then "night-shift off" else "night-shift on"
    return look.bar(ctx, {
        onClick = if slider then ui.popout else toggle,
        onRightClick = "brightness settings",
        help = help,
        look.barGlyph(ctx, { name = if data.enabled then "sun.horizon.fill" else "sun.horizon", size = 14 * scale,
            color = if data.enabled then "accent" else "foreground" }) })
end

function popout(ctx)
    local data = ctx.data.nightShift
    local width = look.width
    local enabled = data ~= nil and data.enabled
    return look.panel(ctx, { w = width + 28,
        look.heading(omniwm.l10n("Night Shift"), width),
        ui.row{ w = width, gap = 8, hover = look.hover,
            onClick = if enabled then "night-shift off" else "night-shift on",
            look.glyph{ name = if enabled then "sun.horizon.fill" else "sun.horizon", w = 22, h = 16,
                color = if enabled then "accent" else "secondaryForeground" },
            look.text{ text = omniwm.l10n("Night Shift"), size = 13, grow = 1 },
            look.text{ text = if enabled then omniwm.l10n("On") else omniwm.l10n("Off"), size = 13,
                color = "secondaryForeground" } },
        nightShift.slider(ctx, width) })
end
