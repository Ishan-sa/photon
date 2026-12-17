# Lightroom mode shortcut audit

Every row of the Lightroom section of `docs/shortcuts.md`, checked against Photon's Lightroom
mode (Lightroom Classic, Mac keys). "Before" is what the keys did when the audit started
(2026-12-17, master at 37452f0).

Status words: **works** (already right), **wrong** (the key did something else), **missing**
(nothing happened), **partial**.

## Views and panels
| Keys | Action | Before |
|---|---|---|
| G | Grid view (Library) | missing: no grid view; G picked the Linear Gradient tool |
| E | Loupe view | wrong: Mask Eraser tool |
| C | Compare view | wrong: Crop tool |
| N | Survey view | works (toggled Survey) |
| D | Develop | wrong: reset the mask paint colour |
| ⌥⌘1 / ⌥⌘2 | Library / Develop module | missing: no modules |
| Tab | Hide/show side panels | works |
| ⇧Tab | Hide/show all panels | works |
| F5 | Top panel (module picker) | missing |
| F6 | Filmstrip | works (Window menu) |
| F7 / F8 | Left / right panels | works (Window menu) |
| T | Toolbar | missing |
| L | Lights out (cycle) | missing |
| F | Full-screen preview | wrong: fit ↔ 100% |
| ⇧F | Cycle screen modes | missing |
| I / ⌘I | Cycle info overlay / show info overlay | wrong: I = Eyedropper, ⌘I = Invert Mask |
| ⌘/ | Module shortcuts help | missing |

## Zoom and navigation
| Keys | Action | Before |
|---|---|---|
| Z or Space | Toggle zoom (fit ↔ 1:1) | wrong: Z = Zoom tool; Space only held for the hand |
| ⌘= / ⌘− | Zoom in / out | works (menu) |
| Space-drag | Pan | works |
| ← / → | Previous / next photo | works (filtered set) |
| ⌘← / ⌘→ | Previous / next photo (Develop) | missing (⌘ arrows ignored) |
| Home / End | First / last photo | missing |

## Rating, flags, labels
| Keys | Action | Before |
|---|---|---|
| 0–5 | Rating none–5 stars | works |
| ] / [ | Increase / decrease rating | works |
| P | Pick | works |
| X | Reject | works (but also fired in Crop, where X should swap orientation) |
| U | Unflag | works |
| \` | Toggle pick | works |
| ⌘↑ / ⌘↓ | Raise / lower flag status | works |
| 6 / 7 / 8 / 9 | Red / yellow / green / blue label | works |
| ⇧+rating/flag/label key | Set and move to the next photo | works |
| Caps Lock | Auto-advance after rating/flagging | works |
| B | Add to Quick Collection | missing: B picked the Mask Brush; no Quick Collection |
| ⌘B | Show Quick Collection | missing |

## Selection and library
| Keys | Action | Before |
|---|---|---|
| ⌘A | Select all | works (menu) |
| ⌘D | Select none | missing |
| ⌘' | Create virtual copy | wrong: Show Grid (virtual copy was ⌥⌘V) |
| ⌘G / ⇧⌘G | Group into stack / unstack | missing: no stacks |
| S | Collapse/expand stack | wrong: Clone Stamp tool |
| ⌘R | Show in Finder | missing |
| ⌘F | Find (library filter text) | works (menu) |
| \ | Library filter bar (Grid) | missing: no grid |
| ⌘L | Enable/disable filters | works (menu) |
| ⌘K / ⇧⌘K | Add / edit keywords | missing: no keywords |
| ⌘[ / ⌘] | Rotate left / right | works (menu) |
| ⇧⌘I | Import | missing (Open Folder was ⇧⌘O) |
| Delete | Remove photo | missing (only removed a guide or a layer) |

## Develop
| Keys | Action | Before |
|---|---|---|
| \ | Before / after | partial: held for Before instead of toggling |
| Y | Before/after left-right | partial: toggled Before/After in whatever arrangement was last used |
| ⌥Y | Before/after top-bottom | missing |
| ⇧Y | Before/after split screen | missing |
| J | Clipping indicators | wrong: Healing Brush (clipping was ⌥J) |
| ⌥-drag slider | Clipping preview (Exposure, Whites, Blacks, sharpening, masking) | missing |
| Double-click slider name | Reset slider | works |
| ⇧-double-click slider | Auto value (Whites/Blacks) | missing |
| . / , | Next / previous Basic slider | missing |
| = / − (⇧ for larger) | Increase / decrease the selected slider | missing |
| V | Convert to black and white | missing |
| W | White balance selector | missing |
| ⌘U | Auto tone | missing (only the Auto button) |
| ⇧⌘U | Auto white balance | works |
| ⇧⌘R | Reset all settings | works |
| R | Crop overlay | wrong: Rotate View tool |
| A | Crop: lock aspect | missing |
| X | Crop: swap orientation | wrong: rejected the photo |
| ⇧A | Crop: auto straighten | missing |
| ⌘-drag (crop) | Straighten tool | missing |
| O | Crop: cycle guide overlays | missing (O was the mask overlay only) |
| ⇧O | Crop: cycle guide overlay orientation | missing |
| ⇧T | Guided Upright | works |
| Q | Remove / spot healing | works |
| H | Hide/show spot pins | wrong: Hand tool |
| ⇧W | Masking panel | missing |
| K | Brush mask | missing |
| M | Linear gradient mask | wrong: Radial Gradient tool |
| ⇧M | Radial gradient mask | missing |
| ⇧J | Range mask | missing |
| O (masking) | Mask overlay | works |
| ⇧O | Cycle mask overlay colour | missing |
| [ / ] | Brush size | works |
| ⇧[ / ⇧] | Brush feather | missing |
| ⌥ (brush) | Erase | wrong: ⌥-drag resized the brush |
| ⌘N | New snapshot | wrong: was ⌥⌘N |
| ⇧⌘N | New preset | missing |
| ⌘C / ⇧⌘C | Copy settings / copy settings (dialog) | partial: ⌘C works, no dialog |
| ⌘V | Paste settings | works |
| ⌥⌘V | Paste from previous | wrong: Create Virtual Copy |
| ⇧⌘S | Sync settings (dialog) | wrong: Straighten with Guides |
| ⌥⌘S | Sync settings (no dialog) | works |
| ⌘Z / ⇧⌘Z | Undo / redo | works |

## Export and other apps
| Keys | Action | Before |
|---|---|---|
| ⇧⌘E | Export | works |
| ⌥⇧⌘E | Export with previous | missing |
| ⌘E | Edit in Photoshop (here: Photoshop mode) | works |
| ⌥⌘E | Edit in other application | missing |
