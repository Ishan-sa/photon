# Compose cursor audit (Photoshop cursors)

Every Compose tool's canvas cursor, checked against Photoshop's (Mac, default preferences:
Painting Cursors "Normal Brush Tip", Other Cursors "Standard"). The art is our own, drawn in code
(`Sources/PhotonCore/PSCursorArt.swift`): black shapes with a white halo, crisp at 2x, cached. No
Adobe bitmaps were copied.

## How it works

- **Which cursor**: `PSCursorLogic.spec` (PhotonCore) maps a tool, the modifier keys, the options
  bar's selection mode and a few facts about what's under the pointer to a glyph + badge. Each
  canvas tool handler's `cursor(_:doc:session:)` (in `CanvasTools.swift`) fills in what it knows
  about the pointer (inside the selection, handles, Pen hits, text under the pointer).
- **The badge** is the op a click would do: the options bar's New / Add / Subtract / Intersect,
  overridden by the keys held: ⇧ add (+), ⌥ subtract (−), ⇧⌥ intersect (×).
- **Live**: one local `flagsChanged` monitor (`PSModifierMonitor`, `Chrome/PSCursors.swift`)
  re-picks the cursor the moment ⇧ ⌥ ⌘ ⌃ or Caps Lock change, whatever has keyboard focus. The
  canvas also observes the tool's state (`withObservationTracking`), so changing the tool or the
  options bar's mode updates the cursor without moving the mouse. Space / ⌘Space go back to the
  tool's own cursor when released (they used to leave the system arrow).
- **During a drag** the cursor and the op stay as they were at mouse-down (Photoshop: ⇧ pressed
  mid-drag on a marquee constrains instead of changing the op). The marquee's handler already
  locked the op and only lets ⇧/⌥ constrain once they have been released and pressed again;
  the Lasso keeps its op for the whole polygon. Checked by `--ps-cursor-live`.
- **Caps Lock** gives Photoshop's precise cursor (a crosshair with an open centre and a dot) for
  the lassos, wand, Object/Quick Selection, painting and retouch tools, eyedroppers, bucket, Pen,
  Crop, Patch, Content-Aware Move and Red Eye. The brush outlines drawn over the canvas hide while
  it's on (`BrushOutline`, Select and Mask's ring), as with Photoshop's precise painting cursor.
- **Brush tips**: the ring is drawn over the canvas (as before); the system cursor is a small
  centre cross, Photoshop's "Show Crosshair in Brush Tip" look.
- **Preferences ▸ Cursors ▸ Show Only Crosshair While Painting** (off by default, dimmed unless
  Painting Cursors is Normal or Full Size Brush Tip, like Show Crosshair in Brush Tip): while a
  stroke is painted (button down) the pointer is the precise crosshair instead of the tip, and a
  tip too big for a cursor isn't outlined over the canvas; the tip is back on release
  (`PSBrushTip.choose(painting:onlyCrosshairWhilePainting:)`, `PaintingStroke`). Adobe's help
  page couldn't be fetched (it refuses automated requests); the behaviour is Photoshop's as its
  Preferences describe it ("improves performance with large brushes").

## Checking it

```
swift build
PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon --harness --open <scratch folder with a jpg> \
  --mode photoshop --new-doc 1200x800 --ps-cursor-sheet <out.png> --ps-cursor-live --quit
```

- `--ps-cursor-sheet out.png`: a contact sheet of every tool × (none, ⇧, ⌥, ⇧⌥, ⌘, Caps Lock),
  through the canvas's real resolution code, then the pointer-dependent states (inside a
  selection, options bar modes, transform handles, Pen states, text, zoom limits, samplers…).
  Each cursor on a light and a dark half; the red dot is the hot spot. The table is printed too.
- `--ps-cursor-live`: posts real `flagsChanged` events with a stand-in pointer over the canvas and
  checks the cursor follows them, follows the options bar, stays put during a drag and comes back
  after Space; also checks the real hit test over the canvas finds the canvas (56 checks).
- `swift test --filter PSCursorTests`: the op for every modifier combination and mode, the badge
  for every selection tool, Caps Lock, the other tools' ⌥/⌘ states, every tool showing a tool
  cursor, hot spots and art inside the image, badges clear of the hot spot, handle angles.

## Tools

Status: **new** (Photon showed the system crosshair/arrow or an SF Symbol before), **fixed**
(had a cursor, now Photoshop's states), **works** (already right), **gap** (not done; why).

| Tool | Photoshop's cursor and states | Photon now | Status |
|---|---|---|---|
| Move | Black arrow with the move cross; ⌥ black + white arrow (drag copies); over a transform control's handle the resize arrow; over a guide the guide-move arrows | Same; handle arrows turn with the box; guides only when one is under the pointer (ruler bands keep the tool cursor) | new |
| Artboard | Arrow with a small artboard; over a selected artboard's edge or corner handle: resize arrows; over a + : arrow | Same (our own drawing of the artboard mark) | new |
| Rectangular / Elliptical Marquee | Thin crosshair; + / − / × badge for ⇧ / ⌥ / ⇧⌥ or the options bar mode; inside the selection in New mode with no keys: white arrow with a dotted box (drag moves the outline) | Same | fixed |
| Single Row / Column Marquee | Crosshair + badges | — | gap: Photon has no such tools |
| Lasso | Lasso rope, hot spot at the rope's end; badges; inside selection: move-selection arrow; Caps Lock precise | Same; while a polygon is clicked out it shows the polygonal lasso with the op it started with | new |
| Polygonal Lasso | Polygon lasso icon; badges; Caps Lock precise | Same | new |
| Magnetic Lasso | Magnet lasso icon | — | gap: Photon has no Magnetic Lasso |
| Object Selection | Arrow with a dotted box; badges; on a mask only ⌥ (−) | Same | new |
| Quick Selection | Brush ring with + in the centre (−: ⌥ or Subtract mode); Caps Lock precise | Ring (overlay) + centre sign as the cursor, so it follows ⌥ live (the overlay used to draw only the options-bar sign) | fixed |
| Magic Wand | Wand with sparkle, hot spot at the sparkle; badges | Same (was an SF Symbol with the hot spot on the wrong end of the wand art) | fixed |
| Crop | Crop icon (hot spot at the inner corner); handles: resize arrows; inside an active box: arrow (drag moves); outside: curved rotate arrow, before anything is dragged too; Straighten and ⌘: crosshair; Caps Lock precise | Same | new |
| Slice | Knife (hot spot at the blade tip); Caps Lock precise; ⌘: Slice Select's cursor | Same | new |
| Slice Select | Arrow with a small knife; over the selected slice's handles: resize arrows | Same | new |
| Perspective Crop | A ruled sheet seen from the side (hot spot at its near corner); on a corner: white arrowhead, on a side: resize arrow, inside: arrow (drag moves), outside: curved rotate arrow; Caps Lock precise | Same | new |
| Frame | Crosshair; over the selected frame's handles: resize arrows, inside it: arrow (drag moves) | Same | new |
| Note | A sheet with its corner turned (hot spot at its top left corner); over a note: arrow; Caps Lock precise | Same | new |
| Count | A crosshair with a 1; over a marker: arrow to move it, ⌥ scissors to delete it; Caps Lock precise | Same | new |
| Eyedropper | Eyedropper, tip hot spot (bottom left); Caps Lock precise | Same | fixed (art, Caps Lock) |
| Color Sampler | Eyedropper with a target; over a sampler: arrow to move it, ⌥ scissors to delete it | Same | new |
| Spot Healing / Healing Brush / Remove | Brush tip; Healing ⌥: target cursor for the source | Brush ring + centre cross; Healing and Clone ⌥: target | new |
| Patch | Patch icon; badges (it draws a selection first) | Patch icon beside a small cross (hot spot) with badges | new |
| Content-Aware Move | Its icon; badges | Same pattern | new |
| Red Eye | Eye with crosshair | Same | new |
| Brush / Pencil | Brush tip; ⌥ eyedropper (samples the foreground); Caps Lock precise | Same | new |
| Mixer Brush / Color Replacement | — | — | gap: not in Photon |
| Clone Stamp | Brush tip; ⌥ target | Same | new |
| History Brush | Brush tip | Same | new |
| Eraser | Brush tip (Block: square) | Same; Block's square stays the overlay | new |
| Gradient | Thin crosshair | Same (Caps Lock leaves it) | works |
| Paint Bucket | Bucket, hot spot at the drip; ⌥ eyedropper | Same (was an SF Symbol drop with a guessed hot spot) | fixed |
| Dodge / Burn / Sponge | Brush tip | Same | new |
| Blur / Sharpen / Smudge | Brush tip | — | gap: not in Photon |
| Pen | Nib with * (new path), + (add on a segment), − (delete on an anchor), o (close), / (continue an end); ⌥ on an anchor/handle: convert caret; ⌘ Direct Selection arrow | Same; now follows ⌥ / ⌘ as they're pressed (it only changed on the next mouse move) and ⌘ shows the white arrow (was the system arrow) | fixed |
| Freeform Pen | Nib with a squiggle | Same | fixed (art) |
| Add / Delete Anchor Point | Nib with + / − | Same (+ / − always, like their tool icons) | fixed |
| Convert Point | Caret ^ | Same | fixed (art) |
| Path Selection | Black arrow; ⌥ + (drag copies the path) | Same | new |
| Direct Selection | White arrow; ⌥ + (click takes the whole path) | Same | fixed |
| Horizontal Type | I-beam with a dotted box (new text) / plain over existing text; baseline mark at the hot spot; paragraph handles: resize arrows | Same (was the system I-beam) | fixed |
| Vertical Type | The I-beam turned | Same | fixed |
| Rectangle / Ellipse / Polygon / Line | Thin crosshair; with a shape layer active, ⇧ (or the options bar's combine op) shows + / − / × | Same | new |
| Custom Shape | — | — | gap: not in Photon |
| Hand | Open hand, closed while dragging | System hands | works |
| Rotate View | Rotate cursor | Curved arrow with a compass needle | fixed (art) |
| Zoom | Magnifier +; ⌥ −; empty at the zoom limit; ⌘Space / ⌥⌘Space the same | Same | fixed |
| Free Transform | Resize arrows on handles (turned with the box); curved arrow outside (rotate); black arrowhead inside (move); ⌘ white arrowhead (distort); ⇧⌘ on a side: skew arrow; ⌥⇧⌘ on a corner: perspective arrowhead; reference point: its own cursor | Same, mirroring exactly what a mouse-down would do; reference point uses the target cursor | new |
| Select and Mask brushes (Quick Selection, Brush, Refine Edge) | Ring with + / −, ⌥ flips | Same, the sign is the cursor and follows ⌥ live; ring hides with Caps Lock | fixed |
| Select and Mask Lasso / Object Selection / Zoom | Their icons with + / − | Same | fixed |
| Color Range pick (Select ▸ Color Range on a mask) | Eyedropper + ; ⌥ − | Same | new |
| Lens Correction dialog's Zoom | Magnifier + / − | Same art | fixed (art) |

## Not sure / left

- **Magic Wand's orientation**: drawn with the sparkle at the top left (the hot spot) and the stick
  down to the right; Photoshop's own icon may lean the other way. The hot spot is at the sparkle
  either way.
- **Badge positions** follow Photoshop's habit (lower right of the pointer) where the icon leaves
  room; the wand's badge sits at the top right, Patch / Content-Aware Move's at the lower left.
- **Painting tips**: Photoshop draws the brush outline as the system cursor; Photon keeps drawing it
  over the canvas (so it can trail a fast pointer by a frame) with a small centre cross as the
  cursor. Making the ring itself the NSCursor (sized from brush × zoom) would match Photoshop
  exactly; not done because the overlays also serve the harness snapshots.
- **⌘ with the selection and painting tools**: Photoshop switches to the Move tool while ⌘ is held
  (cursor included). Photon has no temporary Move tool, so the cursor doesn't change either.
- **Move ⌘** (Auto-Select toggle): Photoshop shows no cursor change; neither does Photon.
- **Liquify**: the brush tools show the brush ring as the cursor (precise crosshair with the outline on the canvas when it's too big), Hand and Zoom theirs; the Face tool (A) is the arrow, and the double arrow along the drag over a feature's handle (Photoshop's diagonal double arrow).
