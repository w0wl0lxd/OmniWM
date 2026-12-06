-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")

function render(ctx)
    local data = ctx.data.nightShift
    if not data or not data.available then
        return ui.box{ w = 0, h = 0 }
    end
    local scale = look.scale(ctx)
    local help = omniwm.l10n("Night Shift") .. ": " .. (if data.enabled then omniwm.l10n("On") else omniwm.l10n("Off"))
    return look.bar(ctx, {
        onClick = if data.enabled then "night-shift off" else "night-shift on",
        onRightClick = "brightness settings",
        help = help,
        look.barGlyph(ctx, { name = if data.enabled then "sun.horizon.fill" else "sun.horizon", size = 14 * scale,
            color = if data.enabled then "accent" else "foreground" }) })
end
