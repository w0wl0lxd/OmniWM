-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("./look")

local nightShift = {}

-- True when macOS reports a warmth value. Without it the slider stays hidden.
function nightShift.hasStrength(ctx): boolean
    local data = ctx.data.nightShift
    return data ~= nil and data.available and data.strength ~= nil
end

-- The warmth slider, or nil when this macOS version has no warmth control.
function nightShift.slider(ctx, width: number)
    if not nightShift.hasStrength(ctx) then
        return nil
    end
    local drag = ctx.state.nightShiftDrag
    local level = if drag then drag.level else ctx.data.nightShift.strength / 100
    return ui.row{ w = width, gap = 8,
        look.glyph{ name = "thermometer.medium", w = 18, h = 18 },
        ui.slider{ key = "night-shift-strength", value = level, w = width - 76, h = 16, color = "accent",
            help = omniwm.l10n("Warmth"), onChange = function(owner, event)
                local value = event.value and math.clamp(event.value, 0, 1)
                if event.phase == "ended" or event.phase == "cancelled" then
                    owner.state.nightShiftDrag = nil
                    if event.phase == "ended" and value then
                        omniwm.run(string.format("night-shift strength %d", math.round(value * 100)))
                    end
                elseif value then
                    owner.state.nightShiftDrag = { level = value }
                end
            end },
        look.text{ text = ctx.format.percent(level), size = 12, w = 42, reserve = ctx.format.percent(1) } }
end

return table.freeze(nightShift)
