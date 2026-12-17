# Photos mode: mouse and trackpad audit against Lightroom Classic

Keyboard parity lives in `docs/shortcuts.md`. This list covers what a Lightroom Classic (Mac) user
does with the mouse: right-click menus, double-clicks, ⌥ modifiers, hover, drags. Ordered roughly by
how soon a Lightroom user hits it. Harness flags that prove each fix are in the last column.

Status: **done** (fixed in this pass), **had** (Photon already did it), **left** (not done, why given).

## Context menus (right-click / ⌃-click)

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Grid cell: Open in Loupe, Show in Finder, Edit In ▸, Set Flag/Rating/Color Label ▸, Add Keyword, Quick Collection, Stacking ▸, Create Virtual Copy, Develop Settings ▸ (presets, Auto, Copy/Paste/Previous, Reset), Rotate Left/Right, Export ▸, Remove Photo… | Rating/flag/label, Loupe/Develop, QC, stack, Finder, Remove | **done**: the full menu, one builder shared by grid, filmstrip and Loupe | `--lr-context-menu grid`, `--lr-right-click` |
| Filmstrip thumbnail: same menu as the grid | Rating/flag/label, Edit in Compose, Virtual Copy | **done** | `--lr-context-menu filmstrip` |
| Loupe photo (Library and Develop): same photo menu; outside the photo, Background Options | none | **done** (Background: Black, Dark Gray, Medium Gray, Light Gray, White) | `--lr-context-menu loupe`, `--lr-right-click` |
| Presets: Update with Current Settings, Rename, Show in Finder, Export…, Delete | Update, Rename, Delete (user presets); nothing on Photon's own | **done**: + Apply, Show in Finder, Export…; built-ins get Apply | `--lr-context-menu preset:<name>` |
| Snapshots: Update with Current Settings, Rename, Delete | had | **had** (+ Apply) | `--lr-context-menu snapshot` |
| History step: Copy History Step Settings to Before, Clear History Above This Step | none | **done**: Clear History Above This Step, Clear All, New Snapshot from this step. *Copy to Before* **left**: Photon's Before is always the unedited photo (no separate Before state to copy into) | `--lr-context-menu history` |
| Mask / local adjustment: Rename, Duplicate, Duplicate and Invert, Invert, Hide/Show, Delete | Duplicate, Delete | **done** | `--lr-context-menu layer` |
| Panel header: panel list to show/hide, Solo Mode, Expand All, Collapse All | Move/Float/Collapse/Close | **done** | `--lr-context-menu panel:basic` |
| Tone curve point: Delete Control Point; curve: Flatten Curve, Linear / Medium / Strong Contrast | none | **done** | `--lr-context-menu curve`, unit tests |
| Histogram: Show Info | none (camera info always shown) | **done**: Show Info toggle, clipping indicators | `--lr-context-menu histogram` |
| Point Color swatch: Delete | − button only | **done** | — |

## Double-click

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Slider or slider name: reset | had (`DoubleClickReset.swift`) | **had** | `--dblclick-sliders` |
| Group label (Tone, Presence, Sharpening, Grain…): reset the group | no group labels for Presence, nothing on double-click | **done** | `--lr-group-reset`, unit tests |
| Grid cell: Loupe | had | **had** | — |
| Filmstrip thumbnail (Library): Loupe | nothing | **done** | `--lr-dblclick-filmstrip` |
| Tone curve point: delete it | nothing (drag off only) | **done** | unit tests |
| Crop overlay: double-click commits the crop | Return only | **done** | `--lr-dblclick-loupe` |
| Snapshot / mask name: rename | right-click only | **done** (double-click a mask renames; snapshots via menu, as in Lightroom) | — |
| Loupe: Lightroom zooms on a *single* click (below) | double-click toggled fit at the centre | **done** | — |

## ⌥ (Option)

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Section labels turn into Reset buttons: Tone → Reset Tone, Presence, White Balance, Hue/Saturation/Luminance, Sharpening, Noise Reduction, Post-Crop Vignetting, Grain, Region | none | **done** | `--lr-option-labels` |
| ⌥-drag Exposure/Whites/Blacks, Detail sliders: threshold view | had | **had** | — |
| ⌥ on Develop's Copy… / Sync… buttons skips the dialog | no Copy… / Paste / Previous / Reset / Sync buttons | **done**: Copy… / Paste under the left panel, Previous / Reset (Sync… with several selected) under the right, ⌥ → Copy / Sync | `--lr-option-labels` |
| ⌥-click a panel header: Solo Mode; ⌘-click: expand/collapse all | none | **done** | `--lr-panel-click` |

## Hover, scrubbing, fields

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Hover a slider, ↑/↓ (⇧ ×10…) moves it | only . , focus + = − | **done** | `--lr-hover-arrows` |
| Drag the number left/right to scrub | no (type only) | **done** | — |
| Click the number to type, Return commits, Esc reverts | type and Return | **done** (Esc reverts) | — |
| Histogram: drag a region (Blacks, Shadows, Exposure, Highlights, Whites) | none | **done** | `--lr-histogram-drag`, unit tests |
| Hover the clipping triangles: temporary clipping view | click toggles only | **done** | — |

## Grid, filmstrip, Loupe, comparison

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| ⌘-click / ⇧-click multi-select | had | **had** | — |
| Grid cell: click the flag, click a star, rotate arrows on hover, edited badge opens Develop | display only | **done** | `--lr-grid-badges` |
| Loupe: click zooms to 1:1 at that point, click again fits; hold and drag from Fit zooms temporarily | double-click fit/1:1 at the centre | **done** | `--lr-click-zoom` |
| Drag to pan when zoomed, Space-drag | had | **had** | — |
| Survey: click picks the active photo, × deselects | had | **had** | — |
| Compare: click a side to make it active | had | **had** | — |
| Custom sort: drag thumbnails to reorder | no custom sort order | **left**: Photon sorts by name/capture; a custom order needs a stored sort field first | — |
| Drag photos out to Finder / other apps | Lightroom can't either | n/a | — |

## Tone curve and Targeted Adjustment Tool

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Click to add, drag, drag off to delete | had | **had** | — |
| ⌥-drag a point: fine adjust | no | **done** | unit tests |
| Targeted Adjustment Tool: drag up/down on the photo for the Tone Curve (⌥⇧⌘T), Hue (⌥⇧⌘H), Saturation (⌥⇧⌘S), Luminance (⌥⇧⌘L), B&W Mix (⌥⇧⌘G); ⌥⇧⌘N off | none | **done** (target buttons in Tone Curve and HSL, keys in the shortcut table) | `--lr-tat`, unit tests |

## Other first-hour items

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| WB selector dismisses itself after a click | had (one click) | **had** | — |
| Preset hover preview in the Loupe | none | **left**: a full render per hovered row is too slow on big RAWs without a preview cache | — |
| Navigator panel (click to pan) | no Navigator | **left**: a missing panel, not a mouse gap | — |

## CLI / MCP

Group resets are a command too: `photon-cli reset-group <photo> tone|presence|…` (MCP `reset_group`).
