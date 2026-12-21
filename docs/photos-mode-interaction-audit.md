# Photos mode: mouse and trackpad audit against Lightroom Classic

Keyboard parity lives in `docs/shortcuts.md`. This list covers what a Lightroom Classic (Mac) user
does with the mouse: right-click menus, double-clicks, ⌥ modifiers, hover, drags. Ordered roughly by
how soon a Lightroom user hits it. The last column names the harness flags that prove each fix
(`Sources/Photon/Lightroom/LRMouseHarness.swift` documents them) or the unit tests
(`Tests/PhotonCoreTests/PhotosInteractionTests.swift`).

Status: **done** (fixed in this pass), **had** (Photon already did it), **left** (not done, why given).

## Context menus (right-click / ⌃-click)

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Grid cell: Open in Loupe, Show in Finder, Edit In ▸, Set Flag/Rating/Color Label ▸, Add Keyword, Quick Collection, Stacking ▸, Create Virtual Copy, Develop Settings ▸ (presets, Auto, Copy/Paste/Previous, Reset), Rotate Left/Right, Export ▸, Remove Photo… | Rating/flag/label, Loupe/Develop, QC, stack, Finder, Remove | **done**: the full menu, one builder (`LRContextMenus.swift`) for grid, filmstrip and Loupe; acts on the selection when the photo is in it | `--lr-context-menu grid`, `--lr-right-click`, `--lr-context-run` |
| Filmstrip thumbnail: the same menu | Rating/flag/label, Edit in Compose, Virtual Copy | **done** | `--lr-context-menu filmstrip` |
| Loupe photo (Library and Develop): the photo menu; round the photo, Background Options | none (and a right-click zoomed the photo) | **done** (Black, Dark Gray, Medium Gray, Light Gray, White); right/⌃-clicks never reach the tools | `--lr-right-click` on and off the photo |
| Presets: Update with Current Settings, Rename, Show in Finder, Export…, Delete | Update, Rename, Delete on your own presets; nothing on Photon's | **done**: + Apply, Apply to Selected Photos, Show in Finder, Export…; Photon's own get Apply | `--lr-context-menu preset:<name>` |
| Snapshots: Update with Current Settings, Rename, Delete | had | **had** (+ Apply) | `--lr-context-menu snapshot` |
| History step: Copy History Step Settings to Before, Clear History Above This Step | none | **done**: Clear History Above This Step, Clear All. Copy to Before **left**: Photon's Before is always the unedited photo, there is no Before state to copy into | `--lr-context-menu history`, unit test |
| Mask / local adjustment: Rename, Duplicate, Duplicate and Invert, Invert, Hide/Show, Delete | Duplicate, Delete | **done** | `--lr-context-menu layer`, `--lr-context-run "layer>Duplicate and Invert"` |
| Panel header: the side's panels to show/hide, Solo Mode, Expand All, Collapse All | the header's drag area swallowed right-clicks | **done** (then Move/Float/Collapse/Close) | `--lr-right-click` on a header, `--lr-context-menu panel:basic` |
| Tone curve: Delete Control Point on a point; Flatten Curve; point curve presets | none | **done** (Linear, Medium Contrast, Strong Contrast) | `--lr-right-click` on a point, unit tests |
| Histogram: Show Info | none | **done**: Show Info, Show Clipping | `--lr-right-click` on the histogram |
| Point Color swatch: Delete | − button only | **done** | — |

## Double-click

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Slider or slider name: reset | had (`DoubleClickReset.swift`) | **had** | `--dblclick-sliders` |
| Group label (Tone, Presence, Sharpening, Grain…): reset the group | no Presence label, nothing on double-click | **done** | `--lr-queue --lr-click x,y:2` on "Tone", unit tests |
| Grid cell: Loupe | had | **had** | — |
| Filmstrip thumbnail (Library): Loupe | nothing | **done** | `--lr-click x,y:2` |
| Tone curve point: delete it | nothing (drag off only) | **done** (never the end points) | `--lr-click x,y:2` on a point, `--lr-print-curve` |
| Crop overlay: commits the crop | Return only | **done** | `--lr-keys "d r" --lr-click x,y:2` |
| Mask name: rename | right-click ▸ nothing | **done** | — |
| Snapshot name: rename | right-click ▸ Rename | **had** (Lightroom renames from the menu too) | — |
| Loupe: Lightroom zooms on a *single* click (below) | double-click toggled Fit/1:1 at the centre | **done** | — |

## ⌥ (Option)

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Section labels turn into Reset buttons: Reset Tone, Presence, White Balance, Hue/Saturation/Luminance, B&W Mix, Sharpening, Noise Reduction, Post-Crop Vignetting, Grain, Region | none | **done** | `--lr-option --snapshot` |
| ⌥-drag Exposure/Whites/Blacks, Detail sliders: threshold view | had | **had** | — |
| Develop's Copy… / Paste and Previous / Reset (Sync… with several selected); ⌥ turns Copy… / Sync… into Copy / Sync, no dialog | no such buttons | **done** | `--lr-option --snapshot` |
| ⌥-click a panel header: Solo Mode; ⌘-click: expand/collapse all | none | **done** | `--lr-mods opt\|cmd --lr-click`, `--lr-print-collapsed`, unit tests |
| ⌥-drag a tone curve point: fine adjust | no | **done** | unit test |

## Hover, scrubbing, fields

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Pointer over a slider, ↑/↓ (⇧ for more) moves it | only . , then = − | **done** (5 / 20; Exposure 0.1 / ⅓ EV) | `--lr-hover x,y --lr-hover-keys "up shift+up"`, unit tests |
| Drag the number left/right to scrub | no (type only) | **done** | `--lr-drag` on a value, unit tests |
| Click the number to type, Return sets, Esc reverts | Esc kept the typed text | **done** | — |
| Tab from one number to the next | Tab moved between the always-on fields | **left**: numbers are text until clicked now (so they can be scrubbed); Tab commits and leaves | — |
| Histogram: drag a region (Blacks, Shadows, Exposure, Highlights, Whites), hover names it | none | **done** | `--lr-drag` on the histogram, unit tests |
| Hover a clipping triangle: clipping shows until the pointer leaves | click toggles only | **done** | — |

## Grid, filmstrip, Loupe, comparison

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| ⌘-click / ⇧-click multi-select | had | **had** | — |
| Grid cell: click the flag, click a star, rotate arrows on hover, edited badge opens Develop, keyword badge | display only | **done** (each acts on that photo) | `--lr-grid-badge` (SwiftUI taps inside the grid's scroll view don't take posted clicks, so this runs what each click runs) |
| Loupe: click zooms to 1:1 at that point, click again fits; press-and-drag from Fit looks round and goes back to Fit | double-click Fit/1:1 at the centre | **done** | `--lr-click`, `--drag` with `PHOTON_TRACE_MOUSE` |
| Drag to pan when zoomed, Space-drag | had | **had** | — |
| Survey: click picks the active photo, × deselects | had | **had** | — |
| Compare: click a side to make it the active photo (keys rate it) | no click; Swap and Make Select buttons | **left**: Photon's Compare has no "active" photo apart from the Select; the buttons and ← → cover it | — |
| White Balance selector (W) puts itself away after a click | stayed on | **done** | — |
| Custom sort: drag thumbnails to reorder | no custom sort order | **done**: drag in the Grid or filmstrip: an insertion bar stands in the gap nearest the pointer (a cell's left half: before it, right half: after it; past a row's last cell: after it; below the grid / past the strip's end: the end), the drop lands there with the selection moving together in its order; from any sort View ▸ Sort becomes User Order (Lightroom switches to Custom Order on a drag), kept in `user-order.json` | `--lr-grid-drag a.jpg>c.jpg[:after]`, `--lr-filmstrip-drag …`, `--lr-drag-hold --snapshot out.png` (with `PHOTON_LIBRARY_DIR=<scratch>`), `LibraryDropSpotTests`, `LibraryUserOrderTests`; `photon_sort --move … --after …` |
| Drag photos out to Finder / other apps | Lightroom can't either | n/a | — |

## Tone curve and the Targeted Adjustment Tool

| Lightroom Classic | Photon before | After | Proof |
|---|---|---|---|
| Click to add, drag, drag off to delete | had | **had** | — |
| Targeted Adjustment Tool: drag up/down on the photo for the Tone Curve (⌥⇧⌘T), Hue (⌥⇧⌘H), Saturation (⌥⇧⌘S), Luminance (⌥⇧⌘L), B&W Mix (⌥⇧⌘G); ⌥⇧⌘N off | none | **done**: target buttons in Tone Curve, HSL and B&W Mix, View ▸ Target Adjustment, the keys (in `docs/shortcuts.md`), Esc or Done to stop | `--lr-keys "d opt+shift+cmd+s" --lr-drag`, unit tests |

## Left, and why

| Lightroom Classic | Why not |
|---|---|
| Preset hover preview in the Loupe | a full render per hovered row is too slow on big RAWs without a preview cache |
| Navigator panel (click to pan) | a missing panel rather than a mouse gap |
| Preset groups (drag presets into folders) | Photon's presets have no folders yet |
| Mask pins on the photo (double-click, right-click) | Photon draws only the last gradient's handles; masks are edited in the Layers panel |

## CLI / MCP

New commands for the new abilities: `photon-cli reset-group <photo> <group>` (MCP `reset_group`) and
`photon-cli target-adjust <photo> <kind> --at x,y --amount n` (MCP `targeted_adjust`).
