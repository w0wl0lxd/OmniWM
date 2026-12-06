-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")

local SCROLLING = { always = true, hover = true, never = true }
-- The pointer must rest on the title for this long before it scrolls, and leave it for this long before it stops.
local HOVER_DELAY = 0.1
local HOVER_GRACE = 0.15

local function hover(ctx, event)
    if event.phase == "began" then
        ctx.state.hovering = true
    elseif event.phase == "ended" then
        ctx.state.hovering = false
    end
end

local function model(ctx)
    local data = ctx.data
    if data.app == "" then
        return nil
    end
    local settings = data.settings or {}
    local display = settings.display or "icon_and_text"
    local showText = display ~= "icon_only" and not data.bar.style.vertical
    local scrolling = if SCROLLING[settings.scrolling] then settings.scrolling else "always"
    return { app = data.app, bundle = data.bundle, display = display,
        title = if data.title ~= "" then data.title else data.app,
        help = if data.title ~= "" then data.app .. " — " .. data.title else data.app,
        showIcon = display ~= "text_only" or not showText, showText = showText,
        maxWidth = tonumber(settings.maxWidth) or 260, scrolling = scrolling,
        marquee = scrolling == "always" or (scrolling == "hover" and ctx.state.hovering == true) }
end

function render(ctx)
    local m = model(ctx)
    if not m then
        -- No node means no `ended` hover event, so a stale hover must not survive the gap.
        ctx.state.hovering = false
        return ui.box{ w = 0, h = 0 }
    end
    local behaviour = { onClick = "open-command-palette windows", help = m.help }
    if m.scrolling == "hover" then
        behaviour.onHover = hover
        behaviour.hoverDelay = HOVER_DELAY
        behaviour.hoverGrace = HOVER_GRACE
    end
    local button = look.activeWindowBar and look.activeWindowBar(ctx, m)
    if not button then
        local scale = look.scale(ctx)
        local props = table.clone(behaviour)
        if m.showIcon then
            props[#props + 1] = ui.icon{ app = m.bundle, w = 18 * scale, h = 18 * scale, placeholder = "app.dashed" }
        end
        if m.showText then
            if m.scrolling == "never" then
                props[#props + 1] = look.text{ text = m.title, size = 13 * scale, weight = "medium",
                    maxWidth = m.maxWidth }
            else
                props[#props + 1] = ui.row{ scroll = true, marquee = m.marquee, maxWidth = m.maxWidth,
                    look.text{ text = m.title, size = 13 * scale, weight = "medium" } }
            end
        end
        button = look.bar(ctx, props)
    end
    for key, value in behaviour do
        button[key] = value
    end
    return button
end
