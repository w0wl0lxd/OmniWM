-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")
local audio = require("../lib/audio")

-- An empty option keeps today's behaviour. "mute" and "settings" are shortcuts for "volume mute" and "sound settings".
local function command(value): string?
    if type(value) ~= "string" or value == "" then
        return nil
    end
    return if value == "mute" then "volume mute" elseif value == "settings" then "sound settings" else value
end

function render(ctx)
    local m = audio.state(ctx)
    local behaviour = { onClick = ui.popout, onScroll = audio.scroll, help = omniwm.l10n("Volume"),
        onRightClick = command(ctx.select("settings", "rightClick")) }
    local middle = command(ctx.select("settings", "middleClick"))
    if middle then
        -- The primary action also receives a middle click. popout = true opens the popout for a left click only.
        behaviour.onClick = function(_, event)
            if event.button == "middle" then
                omniwm.run(middle)
            end
        end
        behaviour.popout = true
    end
    local button = look.volumeBar and look.volumeBar(ctx, m)
    if not button then
        local scale = look.scale(ctx)
        local vertical = ctx.data.bar.style.vertical
        local props = table.clone(behaviour)
        props.gap = if vertical then 1 else 5 * scale
        props[1] = look.barGlyph(ctx, { name = m.symbol, size = 14 * scale })
        if m.volume then
            props[2] = look.text{ text = if vertical then tostring(m.volume) else m.percent,
                size = (if vertical then 10 else 13) * scale,
                reserve = if vertical then "100" else ctx.format.percent(1) }
        end
        button = look.bar(ctx, props)
    end
    for key, value in behaviour do
        button[key] = value
    end
    return button
end

function popout(ctx)
    local m = audio.model(ctx)
    return look.audioPanel and look.audioPanel(ctx, m)
        or look.panel(ctx, { w = look.width + 28, audio.content(ctx, nil, m) })
end
