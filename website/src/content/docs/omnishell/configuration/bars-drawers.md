---
title: Bars, popouts, and drawers
description: Arrange OmniShell bar lanes, configure widget options, and reuse popouts in edge drawers.
sidebar:
  order: 2
---

Bar widgets and popouts use the same widget package. `render(ctx)` supplies the bar slot; `popout(ctx)` supplies its panel. A drawer combines several widgets’ popouts at a display edge. Start with [Build your first widget](/omnishell/guides/first-widget/) or [Build a menu](/omnishell/guides/menus/) to create one.

## Bar lanes

`leading`, `center` and `trailing` are the bar's three groups, in order; widgets in a split bar's active island come from `leading` and `center`. With **Full Width** on, the bar spans the screen edge and the groups sit at its start, center and end; **Notch Mode** then picks where `center` goes on a notched display.

When a full-width bar is too crowded, widgets never draw over each other, nor under the notch when **Notch Mode** places `center` beside it. The gaps between widgets tighten first. `priority` lists widgets from most to least important, and the least important widget on the crowded side then gives way. On a horizontal bar, a widget whose root row scrolls, such as the bundled `workspaces`, keeps the room that is left and scrolls inside it: its clipped edge fades and it keeps the focused workspace in view. A plain row of items drops whole items, keeping its start, or its end in `trailing`. A widget with a marquee outside `trailing` is shortened to the room that is left. Any other widget is hidden. On a vertical bar the widget that gives way is cut by just the amount that doesn't fit, keeping its start, or its end in `trailing`, and is hidden when even that isn't enough. Widgets missing from the list rank after it, from the outer edges inward, then `center`.

An enabled full-width bar requests macOS menu-bar auto-hide only at **Overlapping Menu Bar**; **Below Menu Bar** and — **Unreleased — available when building from `main`** — **Bottom**, **Left** and **Right** leave the preference alone. Moving the last requesting bar to another position, disabling it or quitting OmniWM normally restores the previous preference if it still matches the value OmniWM applied. Another display's full-width bar over the menu bar can keep automatic hiding active because the preference is system-wide. See [Full Width](/features/workspace-bar/#layout-and-appearance-options) for manual hiding and crash recovery. At overlapping top placement, the bar stays above the native menu bar. The themed presets reserve their occupied space for tiled windows; **Reserve Space for Workspace Bar** controls this, and an automatically hidden workspace bar does not reserve space.

**Settings > Styles & Widgets > Bar** edits them for the selected style: drag to reorder, select **Add Widget…** to choose a group, and select a widget for its options or **Remove from Bar**. Under **Priority**, drag widgets into the order they keep their place on a crowded bar. **Use Style Layout…** restores all three groups and the style's priority together. Right-click a widget on the bar to move it, take it off the bar or open these settings; when the widget uses right-click itself, Option + right-click opens the same menu. Your own widgets in `widgets/` are listed there to add.

```toml
# In ~/.config/omniwm/shell/shell.toml, for the default profile:
profiles.default.leading = ["omniwm", "workspaces", "scratchpads"]
profiles.default.center = ["clock"]
profiles.default.trailing = ["volume", "system-stats"]
profiles.default.priority = ["workspaces", "clock", "volume", "omniwm", "system-stats"]
```

Use the active profile’s name instead of `default`. In that profile folder’s own `shell.toml`, omit `profiles.<name>.`. Profile settings and precedence are explained in [Profiles and palettes](/omnishell/configuration/profiles-palettes/#profile-settings).

## Widget options

**Add Widget…** also offers `launcher`, `active-window`, `input-source`, `wifi`, `wifi-networks`, `bluetooth`, `battery-details`, `world-clock`, `privacy`, `control-center`, `brightness`, `night-shift` and `shortcuts`. **Unreleased:** `brightness`, `night-shift`, `shortcuts` and `wifi-networks` are available when building from `main`. `wifi-networks` is `wifi` with a list of nearby networks in its popout: click a Known Network or an open network to join it. Long lists scroll. Unsaved secured and enterprise networks, and any network OmniWM cannot join directly, open Wi-Fi Settings, where OmniWM uses Accessibility to select the exact network and start Apple's join flow. It only does so when the row's security in Settings matches the network you clicked. Any password or identity is entered only in macOS; OmniWM does not read credential fields. If the network cannot be selected safely within eight seconds, Settings stays open for a manual join and the widget reports the failed handoff. The handoff continues if its popout closes.

With **Transparent Background** and **Show Item Backgrounds** both on, the default widgets draw their own capsules and palette popouts.

Select a widget to change supported choices visually. Options follow the actual widget implementation in the selected style; a style that does not use an option does not show it. World Clock provides a location list, and Weather provides city or coordinates, units, and refresh interval. The default widgets also read these values from `profiles.<profile>.widgets.<name>` in `shell.toml`:

| Widget | Settings |
|---|---|
| `workspaces` | `indicator`: `"pills"`, `"underline"`, `"dots"`, `"numbers"` or `"minimal"`; the label, colour, size and click options are listed under [Workspaces widget options](#workspaces-widget-options) |
| `clock` | `formatHorizontal`, `formatVertical`, `tooltipFormat`: ICU date patterns such as `"HH:mm EEE, MMM dd"`. An empty value (default) keeps the standard output. Setting a format makes the clock re-render every second, because the pattern may show seconds. `formatVertical` writes a new line as `\n`, one label for each line. |
| `stats` | `variant`: `"meters"`, `"gauge"` or `"graph"`; `showCpu` and `showMemory` (default `true`); `showDisk`, `showCpuTemp`, `showGpuTemp`, `showNetwork` and `compact` (default `false`). A temperature that macOS does not report hides its meter. `compact` shows the icon and the number only. |
| `world-clock` | `zones`: a list of `{ label = "Tokyo", zone = "Asia/Tokyo" }`; `bar`: how many to show on the bar |
| `launcher` | `mode`: a command palette mode such as `"windows"`; `symbol`: an SF Symbol |
| `active-window` | `display`: `"icon_and_text"`, `"icon_only"` or `"text_only"`; `maxWidth`; `scrolling`: `"always"` (default), `"hover"` (the title scrolls while the pointer rests on it) or `"never"` |
| `volume` | `step`; `middleClick` and `rightClick`: an `omniwmctl command`, `"mute"` (runs `volume mute`) or `"settings"` (opens Sound in System Settings). An empty value (default) does nothing. A left click still opens the popout. |
| `battery-details` | `percent`: `"beside"`, `"inside"` or `"off"` |
| `control-center` | `tab`: `"overview"`, `"audio"`, `"displays"`, `"media"`, `"calendar"`, `"weather"` or `"system"` |
| `brightness` | `showPercent`: `true` (default) or `false`; `applyToAllMonitors`: `false` (default) or `true`, which makes the wheel move every display that accepts brightness writes by one step. The wheel changes brightness by one step of 6.25 percent. The popout has a slider for each display where macOS exposes brightness control. |
| `shortcuts` | None. A click opens a scrollable cheat sheet of your assigned hotkeys, grouped by category in the order of **Settings > Hotkeys**. It updates when you change a hotkey. A filter field above the list keeps the shortcuts that contain every typed word in the name, category or keys, ignoring case. Bind the **Toggle shortcuts** action to open the popout from the keyboard. |
| `night-shift` | `warmthSlider`: `false` (default) or `true`. A click turns Night Shift on or off, and a right-click opens Displays in System Settings. With `warmthSlider`, a click opens a popout with the switch and a warmth slider. macOS 26 offers the slider through a private CoreBrightness call that OmniWM checks at run time. Without it, the slider stays hidden and a click toggles. The widget stays empty when macOS does not offer Night Shift. |

### Workspaces widget options

**Unreleased:** these options are available when building from `main`. Each default keeps the behaviour of earlier builds.

| Option | Values | Effect |
|---|---|---|
| `labelMode` | `"name"` (default), `"index"`, `"none"` | Shows the workspace name, its position in the bar, or no label. |
| `characterCount` | `0` to `8` (default `0`) | Cuts each label to that many characters. `0` keeps the whole label. |
| `showLabelsOnlyWhenOccupied` | `false` (default) | When `true`, only workspaces with windows keep their label. |
| `fontWeight` | `"auto"` (default), `"regular"`, `"medium"`, `"semibold"`, `"bold"` | Sets the label weight. `auto` uses semibold for the focused workspace and medium for the rest. |
| `pillSize` | `0.5` to `2` (default `1`) | Scales the pill height. The bar height is the upper limit. |
| `iconScale` | `0.5` to `2` (default `1`) | Scales the app icons. |
| `focusedColor`, `occupiedColor`, `emptyColor` | A palette token such as `"accent"` or a hex colour such as `"#FF9500FF"` | Fills the focused, occupied and empty pills. An empty value keeps the style colour. |
| `scrollSwitch` | `false` (default) | When `true`, the wheel switches to the previous or next workspace. |
| `scrollWrap` | `false` (default) | With `scrollSwitch`, wraps from the last workspace to the first and back. |
| `scrollReverse` | `false` (default) | With `scrollSwitch`, swaps the two directions. |
| `colorizeIcons` | `false` (default) | When `true`, app icons take the colour of their workspace state. |
| `inactiveOpacity` | `-1` (default), or `0` to `1` | Sets the opacity of icons that are not focused. `-1` follows the bar setting `inactiveIconOpacity`. |
| `rightClick` | Any `omniwmctl command`, such as `"switch-workspace next"` | Runs when you right-click a pill. It replaces the workspace menu of the pill. App icons keep their own menu. |
| `middleClick` | Any `omniwmctl command`, such as `"switch-workspace back-and-forth"` | Runs when you middle-click a pill. A left click still focuses the workspace. |

One wheel notch moves one workspace. A trackpad swipe moves one workspace for the whole gesture, and its momentum does nothing. A strip that is wider than its room scrolls its content, and the wheel stays with that scrolling instead of switching workspaces. Themed strips that draw their own workspace group ignore `scrollSwitch`, `rightClick` and `middleClick`.

The Control Center’s **Displays** tab adjusts brightness for each display where macOS exposes that control, toggles Night Shift when available, shows the warmth slider when macOS reports a warmth value, and links to Displays in System Settings.

`hiddenBarWidget` and `systemStatsWidget` name the widgets that draw the Hidden Bar drawer and the System Stats popout. The profile supplies defaults; GUI changes are saved as that profile’s overrides. Workspace Bar’s master enable switch, excluded apps and icon overrides stay global. Enabling **System Stats Button** also places the configured stats widget on the bar if it was removed.

For your own widgets, place `settings.toml` beside the effective `init.luau` to declare **Options** controls. Values arrive in `ctx.data.settings`. See the [widget tutorial](/omnishell/guides/first-widget/) and [settings schema reference](/omnishell/reference/components-configuration/).

## Popouts

An element with `onClick = ui.popout` opens its widget’s `popout(ctx)`. You can also use `popout = true`, or run `omniwmctl shell toggle <widget>`. On the focused display, the panel opens beneath the bar slot; a widget with no visible slot uses the top-right edge. Only one popout or drawer is open at a time.

Use stable element keys for interactive controls. The [UI elements](/omnishell/reference/ui-elements/) and [input reference](/omnishell/reference/input-motion/) describe callbacks and native controls. The [menu tutorial](/omnishell/guides/menus/) builds a popout with action rows and a submenu.

## Drawers

Configure drawers under **Settings > Styles & Widgets > Drawers**: add a drawer, choose its edge and widgets, arrange them, and adjust hover, close, hover area, and background behavior. **Configure Shortcut…** opens the registered Toggle action; enable the bar or island first if the drawer has not been loaded.

A `[drawer.<id>]` stacks the popouts of its widgets in one panel on a screen edge, like a control center. Open it with `shell toggle <id>`, from a click, with **Settings > Keyboard Shortcuts > Toggle \<id\>**, or by moving the pointer to that edge when `hover = true`. Only one drawer or popout is open at a time. `width = 900` limits the hover to that stretch of the edge's middle, and `reach = 10` lets the pointer open it from up to 10 points away from the edge. `close = "leave"` closes it as soon as the pointer leaves it; opened by a click or hotkey, it stays until the pointer has been inside and left. `chrome = false` drops the panel's own background, padding and slide, so the widget draws the whole panel flush against the edge, beside the bar, with room to overshoot.

```toml
# In ~/.config/omniwm/shell/shell.toml:
[profiles.default.drawer.controls]
edge = "right"
widgets = ["volume", "media", "calendar"]
hover = true
```

In a profile folder’s `shell.toml`, use `[drawer.controls]`. A drawer widget supplies `popout(ctx)`, so the same custom menu can run as a bar popout and inside a drawer without a second implementation. Use distinct drawer and widget names: `shell toggle` resolves a matching drawer first.

`present = "island"` hands the drawer to the island root instead of opening a panel, so the island can draw it in its own glass and let its pieces melt into it. It opens and closes on the same hover, toggle, shortcut and `close` rules. While it is open, `ctx.data.island.drawer` holds its id on that display, and `widgets` may be left out. With `close = "leave"`, it stays open while the pointer is over the island's own content and closes after the pointer leaves both the island and the edge, never while a button is held.

## Hidden Bar menus

Hidden Bar app menus use the `hidden-bar-menu` widget, which opens beneath the clicked icon while the icon strip stays visible. Its `ctx.data.hiddenBar.menu` contains the current menu's `title`, optional `backID`, and `rows` with `id`, `title`, `enabled`, `mark`, `shortcut`, `submenu`, and `separator`. The widget sends `hidden-bar-menu <id>` to enter a submenu, go back, or execute a command. IDs are valid only for the displayed page. OmniWM temporarily exposes the selected native status item while acquiring and using its menu, then conceals it again when the menu ends. Like other widgets, its appearance can be customized in the selected profile’s `widgets/hidden-bar-menu/init.luau`.

`ctx.data.hiddenBar.items` stays current while the drawer is closed, so a bar widget can put hidden apps inline, beside the system controls:

```luau
-- In ~/.config/omniwm/shell/widgets/menu-extras/init.luau:
function render(ctx: Context)
    local row = { gap = 2 }
    for _, item in ipairs(ctx.data.hiddenBar.items) do
        row[#row + 1] = ui.stack{ key = item.id, w = math.ceil(item.w) + 8, h = 22, help = item.name,
            onClick = "hidden-bar activate " .. item.id,
            if item.image then ui.image{ image = item.image, w = item.w, h = item.h }
            else ui.symbol{ name = "app.dashed", w = 16, h = 16 } }
    end
    return ui.row(row)
end
```

See [Hidden Bar](/features/hidden-bar/) for concealment setup and Full Disk Access requirements, and the [context and data reference](/omnishell/reference/context-data/) for menu field types.
