-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("./look")

local brightness = {}
local PRECISE_POINTS_PER_STEP = 12
local STEP_PERCENT = 6.25

-- Moves every display that macOS lets OmniWM write. A display without an id is the main display.
local function scrollAll(ctx, steps: number)
    for _, display in brightness.displays(ctx) do
        if display.available then
            if display.id then
                -- Track the value we wrote, so two scrolls before the host republishes both count.
                local pending = ctx.state.brightnessPending or {}
                ctx.state.brightnessPending = pending
                local entry = pending[display.id]
                local base = if entry and entry.seen == display.value then entry.target else display.value
                local target = math.clamp(math.round(base + steps * STEP_PERCENT), 0, 100)
                pending[display.id] = { seen = display.value, target = target }
                omniwm.run(string.format("brightness display %s set %d", display.id, target))
            else
                for _ = 1, math.abs(steps) do
                    omniwm.run(if steps > 0 then "brightness up" else "brightness down")
                end
            end
        end
    end
end

-- One step is the host's own brightness step (6.25 percent). With all set, every display moves by that step.
function brightness.scroll(ctx, event, all: boolean?)
    local delta = if event.precise then event.dy / PRECISE_POINTS_PER_STEP else event.dy
    local total = ctx.state.scroll or 0
    if total * delta < 0 then
        total = 0
    end
    total += delta
    local steps = if total >= 0 then math.floor(total) else math.ceil(total)
    ctx.state.scroll = total - steps
    steps = math.clamp(steps, -16, 16)
    if all then
        if steps ~= 0 then
            scrollAll(ctx, steps)
        end
        return
    end
    for _ = 1, math.abs(steps) do
        omniwm.run(if steps > 0 then "brightness up" else "brightness down")
    end
end

-- The displays that macOS lets OmniWM read. A host without per-display data gets one main row.
function brightness.displays(ctx)
    local data = ctx.data.brightness
    local displays = data and data.displays or {}
    if data and data.available and not data.mainDisplayId then
        displays = table.clone(displays)
        table.insert(displays, 1, { name = omniwm.l10n("Main Display"), value = data.value, available = true })
    end
    return displays
end

function brightness.slider(ctx, display, width: number)
    local id = display.id or "main"
    local drag = ctx.state.brightnessDrag
    local level = if drag and drag.id == id then drag.level else display.value / 100
    local command = if display.id then "brightness display " .. display.id else "brightness"
    return ui.row{ w = width, gap = 8,
        look.glyph{ name = "sun.max", w = 18, h = 18 },
        ui.slider{ key = "display-brightness-" .. id, value = level, w = width - 76, h = 16,
            color = "accent", help = display.name, onChange = function(owner, event)
                local value = event.value and math.clamp(event.value, 0, 1)
                if event.phase == "ended" or event.phase == "cancelled" then
                    owner.state.brightnessDrag = nil
                    if event.phase == "ended" and value then
                        omniwm.run(string.format("%s set %d", command, math.round(value * 100)))
                    end
                elseif value then
                    owner.state.brightnessDrag = { id = id, level = value }
                end
            end },
        look.text{ text = ctx.format.percent(level), size = 12, w = 42, reserve = ctx.format.percent(1) } }
end

function brightness.rows(ctx, width: number, unavailable: string)
    local displays = brightness.displays(ctx)
    local rows = { w = width, gap = 8, center = false }
    for _, display in displays do
        local control = if display.available then brightness.slider(ctx, display, width) else
            look.text{ text = unavailable, size = 13, color = "secondaryForeground" }
        rows[#rows + 1] = ui.column{ w = width, gap = 4, center = false,
            look.text{ text = display.name, size = 13, maxWidth = width }, control }
    end
    if #displays == 0 then
        rows[#rows + 1] = look.text{ text = unavailable, size = 13, color = "secondaryForeground" }
    elseif #displays > 5 then
        rows.h = 240
        rows.scroll = true
    end
    return ui.column(rows)
end

return table.freeze(brightness)
