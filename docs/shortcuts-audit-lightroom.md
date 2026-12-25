# Photos mode shortcut audit (Lightroom Classic keys)

Every row of the Lightroom section of `docs/shortcuts.md`, checked against Photon's Lightroom
mode (Lightroom Classic, Mac keys). "Before" is what the keys did when the audit started
(2026-12-17, master at 37452f0); "Now" is after the shortcut pass.

Status words: **works** (was already right), **fixed** (the key did something else or nothing;
it now does the Lightroom thing), **new feature** (the feature behind the key was built for it),
**n/a** (not applicable, with why).

How it's wired: `LRShortcuts` (`Sources/PhotonCore/LightroomShortcuts.swift`) holds every row as
key bindings with a scope (brush, crop, masking, grid, global; the most specific wins).
`LRKeys` (`Sources/Photon/Lightroom/LRKeys.swift`) handles every one of them, ⌘ keys included,
from the window's key monitor, before the menus see the event, so they work the same from the
keyboard, from posted events (the harness) and whatever window is in front. Compose never
reaches `LRKeys` (it goes to `PSKeys`), and `LRKeys` is never asked in Compose. Tests
(`LightroomShortcutsTests`) read `docs/shortcuts.md` and check every Lightroom row is in the
table in order, every key row has bindings, no two bindings collide in a scope, and every
action has a key.

## Views and panels
| Keys | Action | Before | Now |
|---|---|---|---|
| G | Grid view (Library) | missing (G picked the Linear Gradient tool) | **new feature**: Library Grid of the filtered photos: numbered cells with stars, flag, label, stack and Quick Collection marks; click / ⌘-click / ⇧-click select; double-click, E or Return = Loupe; D = Develop; Thumbnails slider; filter bar (\\) |
| E | Loupe view | wrong (Mask Eraser) | fixed |
| C | Compare view | wrong (Crop tool) | fixed |
| N | Survey view | works | works (now also switches to Library) |
| O (Library) | People view | missing | **new feature** |
| D | Develop | wrong (mask paint colour) | fixed |
| ⌥⌘1 / ⌥⌘2 | Library / Develop module | missing | **new feature**: Library module = Grid/Loupe with library panels in the docks (Catalog with All Photographs and Quick Collection, Folders; Histogram, Metadata, Keywording); Develop = the editing layout as before |
| Tab | Hide/show side panels | works | works |
| ⇧Tab | Hide/show all panels | works | works |
| F5 | Top panel (module picker) | missing | fixed: hides the window toolbar with the mode picker |
| F6 | Filmstrip | works (menu) | works (now also from the key monitor) |
| F7 / F8 | Left / right panels | works (menu) | works (now also from the key monitor) |
| T | Toolbar | missing | fixed: the toolbar above the photo (options bar) and the Grid's toolbar |
| L | Lights out (cycle) | missing | **new feature**: on → dim (80%) → off; everything but the photo darkens |
| F | Full-screen preview | wrong (fit ↔ 100%) | **new feature**: the photo alone on black; F or Esc returns |
| ⇧F | Cycle screen modes | missing | **new feature**: normal → full screen → full screen with panels hidden |
| I / ⌘I | Cycle info overlay / show info overlay | wrong (Eyedropper / Invert Mask) | **new feature**: Info 1 (name, capture time, cropped size) / Info 2 (name, exposure, lens, camera) from EXIF |
| ⌘/ | Module shortcuts help | missing | **new feature**: the module's keys from the table, over the photo |

## Zoom and navigation
| Keys | Action | Before | Now |
|---|---|---|---|
| Z or Space | Toggle zoom (fit ↔ 1:1) | wrong (Z = Zoom tool; Space only held for the hand) | fixed: Z and a Space tap toggle; Space held still pans; in Grid they open Loupe |
| ⌘= / ⌘− | Zoom in / out | works (menu) | works (in Grid: thumbnail size) |
| Space-drag | Pan | works | works |
| ← / → | Previous / next photo | works | works (filtered set; Compare's candidate in Compare) |
| ⌘← / ⌘→ | Previous / next photo (Develop) | missing | fixed |
| Home / End | First / last photo | missing | fixed (filtered set) |

## Rating, flags, labels
| Keys | Action | Before | Now |
|---|---|---|---|
| 0–5 | Rating none–5 stars | works | works |
| ] / [ | Increase / decrease rating | works | works (size the brush when a brush tool is in use) |
| P | Pick | works | works |
| X | Reject | works | works (in the crop overlay X swaps orientation instead; it no longer swaps the mask brush's paint) |
| U | Unflag | works | works |
| \` | Toggle pick | works | works |
| ⌘↑ / ⌘↓ | Raise / lower flag status | works | works |
| 6 / 7 / 8 / 9 | Red / yellow / green / blue label | works | works |
| ⇧+rating/flag/label key | Set and move to the next photo | works | works (checked: ⇧3 rated and moved on) |
| Caps Lock | Auto-advance after rating/flagging | works | works (checked: Caps+P flagged and moved on) |
| B | Add to Quick Collection | missing (Mask Brush) | **new feature**: Quick Collection per photo in the sidecar's library metadata; toggles like Lightroom (a mixed selection all goes in) |
| ⌘B | Show Quick Collection | missing | **new feature**: the filmstrip and Grid show only the Quick Collection; again for All Photographs |

## Selection and library
| Keys | Action | Before | Now |
|---|---|---|---|
| ⌘A | Select all | works (menu) | works |
| ⌘D | Select none | missing | fixed (the current photo stays as the active one, as in Lightroom) |
| ⌘' | Create virtual copy | wrong (Show Grid; virtual copy was ⌥⌘V) | fixed (Loupe grid moved to ⌥⌘O, Lightroom's) |
| ⌘G / ⇧⌘G | Group into stack / unstack | missing | **new feature**: stacks in library metadata, the current photo on top, collapsed; "2 of 3" badges in Grid and filmstrip |
| S | Collapse/expand stack | wrong (Clone Stamp) | **new feature**: a collapsed stack shows only its top photo |
| ⇧S | Move to top of stack | missing | **new feature** |
| ⇧[ / ⇧] | Move up / down in stack | wrong (rated and moved on) | **new feature** |
| ⌘R | Show in Finder | missing | fixed |
| ⌘S | Save metadata to file | missing | fixed: writes the `.xmp` beside the photo |
| ⌃⌥I | Enhance… | missing | **new feature**: Photo ▸ Enhance… dialog (Denoise with Amount, Raw Details, Super Resolution, Create Stack, estimated time, 100 % preview loupe); writes `-Enhanced-NR.dng` and friends beside the original, stacked; models installed separately (scripts/enhance-models/install.sh) |
| ⌘F | Find (library filter text) | works (menu) | works (also opens the Grid's filter bar; the text now also finds keywords) |
| \ | Library filter bar (Grid) | missing | fixed: shows/hides the filter bar over the Grid |
| ⌘L | Enable/disable filters | works (menu) | works (checked from posted events) |
| ⌘K / ⇧⌘K | Add / edit keywords | missing | **new feature**: keywords in library metadata (read from XMP `dc:subject` too); ⌘K adds to the selection, ⇧⌘K edits the photo's; Keywording panel in Library |
| ⌥1–⌥9 / ⌥0 / ⌥⇧0 | Keyword from the keyword set / next set / previous set | missing | **new feature**: keyword sets in the Keywording panel (Library) |
| ⇧K / ⌥⇧⌘K | Add / set the keyword shortcut | missing | **new feature** (Library) |
| ⌥⌘K | Enable painting | missing | **new feature**: the Painter in the Grid's toolbar |
| ⌘[ / ⌘] | Rotate left / right | works | works |
| ⇧⌘I | Import | missing | fixed: opens a folder (Photon reads photos in place, so Import = open folder) |
| Delete | Remove photo | missing | **new feature**: asks Move to Trash (files, sidecars, virtual copies go to the Trash, never deleted outright) or Remove from View; a lone virtual copy asks as before. With a guide or (in Develop) a mask selected, Delete removes that first |

## Develop
| Keys | Action | Before | Now |
|---|---|---|---|
| \ | Before / after | partial (held) | fixed: toggles Before in Loupe; leaves the Before/After view |
| Y | Before/after left-right | partial | fixed: side by side left/right; Y again = Loupe |
| ⌥Y | Before/after top-bottom | missing | fixed |
| ⇧Y | Before/after split screen | missing | fixed |
| ⌥⇧⌘← / ⌥⇧⌘→ | Copy After's Settings to Before / Before's to After | missing | fixed |
| ⌥⇧⌘↑ | Swap Before and After Settings | missing | fixed |
| J | Clipping indicators | wrong (Healing Brush; was ⌥J) | fixed |
| ⌥-drag slider | Clipping preview (Exposure, Whites, Blacks, sharpening, masking) | missing | **new feature**: Exposure/Whites show black with only clipped channels lit, Blacks white with only crushed channels dark, sharpening sliders an edge mask |
| Double-click slider name | Reset slider | works | works |
| ⇧-double-click slider | Auto value (Whites/Blacks) | missing | fixed: Auto Tone's value for that slider |
| . / , | Next / previous Basic slider | missing | **new feature**: Exposure → Saturation with a focus ring (opens Basic) |
| = / − (⇧ for larger) | Increase / decrease the selected slider | missing | **new feature**: Exposure ±0.1 (⇧ ⅓), others ±5 (⇧ 20); keypad + − too |
| V | Convert to black and white | missing | fixed |
| W | White balance selector | missing | fixed: the eyedropper on the photo itself; W again puts it away |
| ⌘U | Auto tone | missing | fixed |
| ⇧⌘U | Auto white balance | works | works |
| ⇧⌘R | Reset all settings | works | works |
| R | Crop overlay | wrong (Rotate View) | fixed |
| A | Crop: lock aspect | missing | fixed: locked (to the photo's ratio) ↔ free |
| X | Crop: swap orientation | wrong (rejected the photo) | fixed: turns the crop about its centre, keeping its aspect, inside the photo |
| ⇧A | Crop: auto straighten | missing | **new feature**: levels from the photo's strongest near-level/near-plumb edges (`AutoStraighten`) |
| ⌘-drag (crop) | Straighten tool | missing | **new feature**: the line drawn becomes level (or plumb) |
| O | Crop: cycle guide overlays | missing | **new feature**: Thirds, Grid, Diagonal, Triangle, Golden Ratio, Golden Spiral |
| ⇧O | Crop: cycle guide overlay orientation | missing | **new feature** (Triangle, Golden Spiral) |
| ⇧T | Guided Upright | works | works |
| Q | Remove / spot healing | works | works (Q again puts it away) |
| A (Remove) | Visualize Spots | missing | **new feature** |
| H | Hide/show spot pins | wrong (Hand) | fixed: hides the Remove strokes and gradient handles on the photo |
| ⇧W | Masking panel | missing | fixed: shows/hides the masks (Layers) panel |
| K | Brush mask | missing | fixed (Mask Brush; the first stroke makes a mask when none is selected) |
| M | Linear gradient mask | wrong (Radial) | fixed |
| ⇧M | Radial gradient mask | missing | fixed |
| ⇧J | Range mask | missing | fixed: adds a luminance range to the selected mask |
| O (masking) | Mask overlay | works | works |
| ⇧O | Cycle mask overlay colour | missing | **new feature**: red, green, white, black |
| [ / ] | Brush size | works | works |
| ⇧[ / ⇧] | Brush feather | missing | fixed (feather = the other side of hardness, 10 a step) |
| ⌥ (brush) | Erase | wrong (⌥-drag resized the brush) | fixed: ⌥ while painting a mask erases; ⌃⌥-drag still resizes |
| ⌘N | New snapshot | wrong (was ⌥⌘N) | fixed |
| ⇧⌘N | New preset | missing | fixed: the New Preset dialog |
| ⌘C / ⇧⌘C | Copy settings / copy settings (dialog) | partial | fixed: ⇧⌘C asks which groups (remembered) |
| ⌘V | Paste settings | works | works (pastes only the chosen groups after ⇧⌘C) |
| ⌥⌘V | Paste from previous | wrong (Create Virtual Copy) | fixed: the previously active photo's settings |
| ⇧⌘S | Sync settings (dialog) | wrong (Straighten with Guides) | fixed: asks which groups go to the other selected photos |
| ⌥⌘S | Sync settings (no dialog) | works | works |
| ⌥⇧⌘A | Auto Sync on / off | nothing | new feature (2026-12-21); the key is from Adobe's shortcut list as quoted by a web search and by Julieanne Kost |
| ⌘Z / ⇧⌘Z | Undo / redo | works | works |

The Before/After keys above (\, Y, ⌥Y, ⇧Y and the three ⌥⇧⌘-arrow Settings commands) were checked on
2026-12-20. Adobe's "Keyboard shortcuts for Lightroom Classic" page refuses automated fetches (HTTP 403), so
the source is Julieanne Kost's (Adobe) Lightroom Classic Before & After tip on jkost.com; every key matched.

## Export and other apps
| Keys | Action | Before | Now |
|---|---|---|---|
| ⇧⌘E | Export | works | works |
| ⌥⇧⌘E | Export with previous | missing | fixed: the last export's settings and folder, no dialog (the dialog opens if there were none or files of the same names are there) |
| ⌘E | Edit in Photoshop (here: Compose) | works | works |
| ⌥⌘E | Edit in other application | missing | fixed: choose an app (remembered), the photo opens in it (Lightroom's "Edit Original") |

## Not applicable / limits
- No row is n/a: every key does its Lightroom job.
- Temp and Tint aren't in the . / , cycle: for RAW they're Kelvin sliders outside the settings key paths the cycle steps through.
- ⇧F's macOS full screen is skipped by the harness (it would take over a Space); the panel-hiding step is checked.
- ⌥-erase painting couldn't be driven from the harness (synthetic drags don't reach the brush on master either); it was checked in the code.
- ⌥⇧⌘E wasn't pressed in the harness: it exports to the last real export folder.
- Keywords are kept in Photon's sidecars and read from XMP; they're not written back to XMP.
- Lightroom's B adds to a catalog-wide Quick Collection; Photon's is the folder's (no catalog).
