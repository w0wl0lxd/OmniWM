// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsSearchIndex {
    // TOML keys come from website/src/content/docs/config/settings-reference.md.
    static let layoutSettings: [SettingsSearchEntry] = [
        setting("Layout", section: .layouts, tab: "spacing", anchor: "Layout"),
        setting("Inner Gaps", section: .layouts, tab: "spacing", anchor: "Inner Gaps", keywords: ["gaps.size"]),
        setting(
            "Outer Margins",
            section: .layouts,
            tab: "spacing",
            anchor: "Outer Margins",
            keywords: ["gaps.outer", "gaps.outer.left", "gaps.outer.right", "gaps.outer.top", "gaps.outer.bottom"]
        ),
        setting("Left", section: .layouts, tab: "spacing", anchor: "Left", keywords: ["gaps.outer.left"]),
        setting("Right", section: .layouts, tab: "spacing", anchor: "Right", keywords: ["gaps.outer.right"]),
        setting("Top", section: .layouts, tab: "spacing", anchor: "Top", keywords: ["gaps.outer.top"]),
        setting("Bottom", section: .layouts, tab: "spacing", anchor: "Bottom", keywords: ["gaps.outer.bottom"]),
        setting(
            "Keep Outer Margins in Full Screen",
            section: .layouts,
            tab: "spacing",
            anchor: "Outer Margins",
            keywords: ["gaps.fullscreenUsesOuterGaps"]
        ),
        setting("Niri Layout", section: .layouts, tab: "niri", anchor: "Niri Layout"),
        setting(
            "Visible Containers",
            section: .layouts,
            tab: "niri",
            anchor: "Visible Containers",
            keywords: ["niri.visibleContainerCount"]
        ),
        setting(
            "Infinite Loop Navigation",
            section: .layouts,
            tab: "niri",
            anchor: "Infinite Loop Navigation",
            keywords: ["niri.infiniteLoop"]
        ),
        setting(
            "Center Focused Column",
            section: .layouts,
            tab: "niri",
            anchor: "Center Focused Column",
            keywords: ["niri.centerFocusedColumn"]
        ),
        setting(
            "Always Center Single Column",
            section: .layouts,
            tab: "niri",
            anchor: "Always Center Single Column",
            keywords: ["niri.alwaysCenterSingleColumn"]
        ),
        setting(
            "Keep Strip Ends on Screen",
            section: .layouts,
            tab: "niri",
            anchor: "Keep Strip Ends on Screen",
            keywords: ["niri.keepStripEndsOnScreen"]
        ),
        setting("Kept Sizes", section: .layouts, tab: "niri", anchor: "Kept Sizes"),
        setting(
            "Keep Existing Window Sizes",
            section: .layouts,
            tab: "niri",
            anchor: "Keep Existing Window Sizes",
            keywords: ["niri.keepExistingWindowWidth"]
        ),
        setting(
            "Keep Size When Pulling Out or Gathering", section: .layouts, tab: "niri",
            anchor: "Keep Size When Pulling Out or Gathering", keywords: ["niri.keepSizeOnUnstack"]
        ),
        setting(
            "Keep Sizes When Moving a Workspace to Another Display", section: .layouts, tab: "niri",
            anchor: "Keep Sizes When Moving a Workspace to Another Display",
            keywords: ["niri.keepSizesOnDisplayMove"]
        ),
        setting(
            "Keep Sizes When Layout Settings Change", section: .layouts, tab: "niri",
            anchor: "Keep Sizes When Layout Settings Change", keywords: ["niri.keepSizesOnSettingsChange"]
        ),
        setting(
            "Focus Clicked Windows Without Scrolling", section: .layouts, tab: "niri",
            anchor: "Focus Clicked Windows Without Scrolling"
        ),
        setting(
            "Allow Overscroll",
            section: .layouts,
            tab: "niri",
            anchor: "Allow Overscroll",
            keywords: ["niri.allowOverscroll"]
        ),
        setting(
            "Overscroll Visible Strip",
            section: .layouts,
            tab: "niri",
            anchor: "Overscroll Visible Strip",
            keywords: ["niri.overscrollVisibleStripPercent"]
        ),
        setting(
            "Gaps at Screen Edges",
            section: .layouts,
            tab: "niri",
            anchor: "Gaps at Screen Edges",
            keywords: ["niri.edgeGaps"]
        ),
        setting(
            "Stack Moved Window Into Adjacent Column",
            section: .layouts,
            tab: "niri",
            anchor: "Stack Moved Window Into Adjacent Column", keywords: ["niri.moveWindowStacksIntoColumn"]
        ),
        setting(
            "Shrink Columns to Fit",
            section: .layouts,
            tab: "niri",
            anchor: "Shrink Columns to Fit",
            keywords: ["niri.shrinkToFit"]
        ),
        setting(
            "Single Window",
            section: .layouts,
            tab: "niri",
            anchor: "Niri Layout",
            keywords: ["niri.singleWindowFit"]
        ),
        setting(
            "Resize Increment",
            section: .layouts,
            tab: "niri",
            anchor: "Resize Increment",
            keywords: ["niri.resizeStepPercent"]
        ),
        setting(
            "Peripheral Vision",
            section: .layouts,
            tab: "niri",
            anchor: "Peripheral Vision",
            keywords: ["niri.edgePeekPercent"]
        ),
        setting("Undo", section: .layouts, tab: "niri", anchor: "Undo"),
        setting("Redo", section: .layouts, tab: "niri", anchor: "Redo"),
        setting(
            "Default New Container Primary Span",
            section: .layouts,
            tab: "niri",
            anchor: "Default New Container Primary Span", keywords: ["niri.defaultContainerPrimarySpan"]
        ),
        setting("Span Mode", section: .layouts, tab: "niri", anchor: "Span Mode"),
        setting("Custom Span", section: .layouts, tab: "niri", anchor: "Custom Span"),
        setting(
            "Container Primary Span Presets",
            section: .layouts,
            tab: "niri",
            anchor: "Container Primary Span Presets", keywords: ["niri.containerPrimarySpanPresets"]
        ),
        setting("Add Preset", section: .layouts, tab: "niri", anchor: "Add Preset"),
        setting("Reset Cycle Presets", section: .layouts, tab: "niri", anchor: "Reset Cycle Presets"),
        setting("Dwindle Layout", section: .layouts, tab: "dwindle", anchor: "Dwindle Layout"),
        setting(
            "Smart Split",
            section: .layouts,
            tab: "dwindle",
            anchor: "Smart Split",
            keywords: ["dwindle.smartSplit"]
        ),
        setting(
            "Move to Root: Stable",
            section: .layouts,
            tab: "dwindle",
            anchor: "Move to Root: Stable",
            keywords: ["dwindle.moveToRootStable"]
        ),
        setting(
            "Default Split Ratio",
            section: .layouts,
            tab: "dwindle",
            anchor: "Default Split Ratio",
            keywords: ["dwindle.defaultSplitRatio"]
        ),
        setting(
            "Split Width Multiplier",
            section: .layouts,
            tab: "dwindle",
            anchor: "Split Width Multiplier",
            keywords: ["dwindle.splitWidthMultiplier"]
        ),
        setting(
            "Single Window",
            section: .layouts,
            tab: "dwindle",
            anchor: "Dwindle Layout",
            keywords: ["dwindle.singleWindowFit"]
        ),
        setting(
            "Use Global Gap Settings",
            section: .layouts,
            tab: "dwindle",
            anchor: "Use Global Gap Settings",
            keywords: ["dwindle.useGlobalGaps"]
        ),
        setting("Dwindle Gaps", section: .layouts, tab: "dwindle", anchor: "Dwindle Gaps"),
        setting("Inner Gap", section: .layouts, tab: "dwindle", anchor: "Dwindle Gaps")
    ]
}
