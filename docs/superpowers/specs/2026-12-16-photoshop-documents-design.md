# Photoshop mode: real documents with a full layer system

Date: 2026-12-16. Status: draft for Ishan's approval.

## Why

Ishan wants Photon to replace both Lightroom and Photoshop for every kind of photo. Today the Photoshop mode is the same photo editor with the panels rearranged. It even shows the Lightroom colour sliders in its Photography workspace. What he asked for:

- Switching to Photoshop mode should feel like stepping into a different application.
- Photoshop mode has no Lightroom / Camera Raw sliders in its panels.
- It is built around what Photoshop is known for: the layer system, layer masks, vector masks, clipping, groups "and whatnot". He wants all of it.
- He chose **option B**: a real canvas document that holds several images, text and shapes, rather than one photo with layers on top.

## Goals

- A **document** that is separate from the photo: a canvas of any size, holding a tree of layers, saved as its own file.
- Photoshop's layer system, with Photoshop's behaviour and shortcuts:
  - layer kinds: image (smart object), paint, adjustment, fill, text, shape, group;
  - layer and group masks, vector masks and clipping masks;
  - blend modes, opacity and Fill, locks and layer styles.
- Photoshop's ways of working: selections, the Pen tool and paths, Move and Free Transform, painting.
- Camera Raw lives behind *Filter ▸ Camera Raw Filter…*, per image layer, as in Photoshop.
- Photoshop mode has its own chrome:
  - document tabs;
  - an options bar;
  - Photoshop's tool bar with grouped tools and colour swatches;
  - Photoshop's menus (File, Edit, Image, Layer, Type, Select, Filter, View, Window);
  - a status bar;
  - no filmstrip.
- Lightroom mode keeps working exactly as today. Hand-off between the modes works the way Lightroom → Photoshop does (⌘E).
- Every feature also ships in photon-cli and the photon-mcp agent tools (standing rule).

## Non-goals (for now)

CMYK and print separations, 3D, video and timeline, actions, third-party plug-ins, artboards, and generative AI fill (Ishan had Gen AI removed earlier). PSD import/export and smart filters are in the last phase, not the first.

## Anti-goals: failure even if it technically works

- Lightroom sliders leaking into Photoshop-mode panels.
- Touching the original photo or its Lightroom sidecar when a document is edited.
- A document that reopens looking different from how it was saved.
- Photoshop mode feeling slower than Lightroom mode on the same photo.
- Photoshop shortcuts that do something different from what a Photoshop user expects.

## Constraints

- **Stack:** Swift 6.3 (language mode 5), macOS 15, SwiftUI with Core Image/Metal, and the existing targets PhotonCore, Photon, PhotonAgent, photon-cli and photon-mcp.
- **Reuse the existing code:**
  - `Pipeline.render` for image layers;
  - `Adjustment` (the 18 kinds) for adjustment layers;
  - `Mask`/`MaskRenderer`/AI masks for layer masks;
  - `ImageWriter`/`Exporter` for flattened export;
  - the workspace and dock system for panels.
- **Non-destructive by design**, like the rest of Photon. Content is stored as recipes (strokes, paths, settings), not pixels. The only exceptions are merge/stamp/paste results, which are embedded as image assets, exactly as Photoshop rasterises.
- **Working practices:**
  - small commits with plain messages (no co-author trailers), pushed to `Ishan-sa/photon`;
  - all tests passing;
  - verification only on the LG screen (`PHOTON_WINDOW_SCREEN=LG`), never on the Dell.
- **Risk to note, not solved here:** the UI uses the names "Lightroom" and "Photoshop". Before open-sourcing, Ishan may want neutral names (for example "Develop" and "Compose") to avoid trademark trouble. The code should keep those labels in one place so renaming is one change.

## Approaches considered

**What a document is:**
- **A:** one photo with a layer stack on top.
- **B:** a real canvas holding many layers. **Ishan picked B.**

**How content is stored (my call):**
1. **Recipes plus a render cache (chosen).**
   - Every layer is data: source asset plus develop settings, paint strokes, paths, text runs, adjustment parameters.
   - A compositor renders the tree, caching each layer's render.
   - It matches how Photon already works, files stay small, and everything stays editable.
   - Long paint sessions make big stroke lists; merge/stamp gives users the escape hatch.
2. **Pixel buffers per layer, as Photoshop does.** Painting is simple, but transforms and develop become destructive, files are huge, and it throws away Photon's whole model. Rejected.
3. **Hybrid: recipes, with paint layers stored as pixels.** Two systems to maintain for one benefit. Rejected for now; it can return if stroke lists prove too slow.

## The document

**File and location**
- A package directory `Name.photon`, registered as a document type so Finder shows it as one file. It contains:
  - `document.json`;
  - `assets/<uuid>.<ext>`: embedded copies of placed files, so a document never breaks when the originals move. Remove's fill images are copied in too;
- `masks/<uuid>.png`: frozen image-derived masks (see Coordinates);
  - `preview.jpg`: a flattened preview, used by the filmstrip and Quick Look.
- **Where it's saved:**
  - Edit in Photoshop from a photo saves next to that photo as `<photo name>.photon`. If that name exists, it becomes `<photo name>-2.photon`.
  - New documents ask on first save (⌘S).
  - **Opening an ordinary photo in Photoshop mode** (⌘O, dropping it on the start screen, Open With) does the same as Edit in Photoshop: it makes a document saved next to the photo. ⌘S never writes over a photo.

**`document.json`**
- `version`
- `canvas`: width and height in px, ppi (default 300), colour space (sRGB by default; Display P3 an option)
- `source`: the photo the document was made from, if any, so it sits beside the right photo in the filmstrip (RAW+JPEG pairs included)
- `layers`: bottom-to-top, matching today's `edit.layers` order; each node is a layer tree node
- `guides`
- `savedSelections`: Select ▸ Save Selection, stored as `Mask`
- Lenient decoding everywhere, like `EditSettings`: unknown layer kinds are skipped, not fatal.
- The folder scanner skips `.photon` packages, so embedded copies never show up as photos.

**Coordinates**
- Canvas pixels with a top-left origin for transforms, paths and text.
- **Linked masks** (the default, as in Photoshop) live in the layer's own space: normalised to the layer's untransformed content bounds. Moving or transforming the layer moves the mask with it, and Canvas Size, Crop, Trim, Rotate Canvas and Image Size never rewrite them.
- **Unlinked masks and selections** live in canvas space, normalised to 0–1. Canvas operations convert them once.
- Either way, `MaskRenderer` renders them at any scale; the compositor maps layer space to canvas with the layer's transform.
- **Image-derived results are frozen when made, as in Photoshop.** This covers AI masks (Subject, Sky, People, Object), Color Range, luminance range, Magic Wand / Object Selection, and selections turned into masks. Each one is stored as a raster in `masks/<uuid>.png` inside the package, alongside its recipe. A *Recompute* command re-runs the recipe on demand. So moving a lower layer never re-runs Vision, and a document reopens the same on any Mac. Brush strokes, gradients and paths stay as recipes.

**Saving and recovery**
- Photoshop-style: a dirty dot on the tab, ⌘S to save, a prompt on close.
- Autosave to a recovery copy in `~/Library/Application Support/Photon/Recovery`, offered back after a crash.
- If the document file changes on disk while open (CLI/agents) and has no unsaved edits, it reloads. Otherwise a banner offers to reload.

## Layers

**Every layer has:**
- `id` and `name`, with a double-click to rename;
- `visible`;
- `opacity` and `fill`. Fill does not fade layer styles; Opacity does.
- `blend`: all 27 of Photoshop's layer modes (Dissolve, Darker/Lighter Color, Linear Burn/Dodge, Vivid/Linear/Pin Light, Hard Mix, Subtract and Divide included), plus Pass Through for groups; paint strokes carry the brush's own Mode (or Behind);
- locks: transparency, pixels, position, all;
- a colour label;
- `clipped` (clips to the layer below);
- an optional layer mask (`Mask`, plus `enabled` and `linked`);
- an optional vector mask (a path, plus density, feather and `enabled`);
- `styles`, a list.

**Kinds**

| Kind | Holds | Notes |
|---|---|---|
| Image (smart object) | asset id, `EditSettings` (its own Camera Raw settings, including that photo's local adjustment layers and crop), transform (x, y, scale x/y, rotation, flip; skew/distort/perspective in phase 3), erase strokes | Transforms re-render from the source, so scaling down and up loses nothing. The Eraser on an image layer adds erase strokes. |
| Paint | strokes: colour, `BrushStroke`, paint or erase; bucket fills | Created by New Layer (⇧⌘N). Brush, Eraser, Bucket and Gradient work here. |
| Adjustment | one of the 18 existing `Adjustment` kinds | Created with a white mask, as in Photoshop, so the Brush paints its mask straight away. |
| Retouch | today's Retouch (spot heal, heal, clone, Remove fills) | The layer that Spot Healing, Healing, Clone Stamp and Remove paint onto, with "sample all layers". Heal and clone stay live recipes; Remove fills are stored images, as today. |
| Fill | solid colour, or a gradient (linear/radial/angle/reflected, stops, angle, scale) | Pattern fill comes later. |
| Text | text runs (font, size, colour, tracking, leading, kerning, baseline), point or paragraph box, alignment, transform | Rendered with Core Text. |
| Shape | a vector path (or a live rectangle/ellipse/polygon/line with editable radii), fill (none/solid/gradient), stroke (colour, width, inside/centre/outside, dash), transform | |
| Group | children, collapsed state | Pass Through by default. Groups can have masks and blend modes. |

- A Photoshop-style **Background** layer: documents made from a photo start with it locked. Clicking the lock turns it into a normal layer.
- **New Document** offers a background of white, black, transparent or a colour.

## How a document renders

A compositor in PhotonCore: `DocumentRenderer.render(document, assets, scale) -> CIImage`. Its extent is the canvas at `scale`. It is used by the preview, by thumbnails, by export and by the CLI.

**Order and rules (must match Photoshop):**
- Layers composite bottom to top onto a transparent canvas. The checkerboard is drawn by the view, never baked in.
- Each layer's content:
  - image: `Pipeline.render` at the size the transform needs, then transformed into the canvas;
  - paint, fill, text and shape: rasterised;
  - adjustment: applied to what is below it, inside its group or clipping set.
- Then, in order:
  1. erase strokes;
  2. Fill opacity;
  3. layer styles (their own opacity, not faded by Fill);
  4. layer mask × vector mask;
  5. blend mode and Opacity.
- **Clipping set:** a base layer plus the clipped layers directly above it. The clipped layers composite onto the base, limited to the base's alpha. The whole set then blends into what is below using the base layer's blend mode and opacity.
- **Groups:**
  - Pass Through: children composite straight onto what is below. The group's mask and opacity then mix between before and after.
  - Any other mode: children composite in isolation on transparency, and the result blends in like one layer.
- **What a mask "sees":** a mask that reads the image (luminance, colour range, subject/sky/people, AI masks) reads the layer's own pixels on image layers, and the composite below on every other kind.
- **Blending** happens in gamma-encoded space, so results match Photoshop's.
- **Speed:**
  - Each layer's render is cached by a hash of its data and the scale.
  - Image layers cache their developed raster per (asset, settings, size). Moving a layer does not re-develop it.
  - Editing a top adjustment layer re-composites without re-developing anything.
  - **Target:** on a document with 4 image layers of 24 MP and 20 other layers, slider drags and moves feel as live as today's Develop sliders.

## Photoshop-mode screen

**Layout**
- **Top:**
  - the mode switch;
  - document tabs (dirty dot; ⌃Tab cycles tabs);
  - below them, an options bar that changes with the tool. For example, Move has auto-select and align/distribute; Brush has size, hardness, opacity and flow; Type has font, size and colour.
- **Left:** a single-column tool bar with Photoshop's groups and flyouts (long press or right-click), foreground/background swatches (D, X), Quick Mask (Q) and screen mode (F).
- **Right:** a dock with Properties, Layers, Adjustments, Paths, Character/Paragraph (phase 3), History and Histogram. Docks collapse to an icon strip, like Photoshop.
- **Bottom:** a status bar with zoom %, canvas size and ppi.
- **Look:** a slightly darker chrome than Lightroom mode, with blue selection highlights and compact rows. The look must change enough to read as a different app at a glance.

**Panels**
- Panels are registered per mode. Photoshop mode never lists Basic, Tone Curve, HSL, Detail, Lens, Effects, Calibration, Color Grading, Point Color, Presets or Snapshots. Neither do its Window menu or its workspaces.
- The Photoshop "Photography" workspace is redefined without them.

**Menus**
- Photoshop mode shows File, Edit, Image, Layer, Type, Select, Filter, View, Window and Help.
- Lightroom mode keeps its current menus.

**Start screen**
- Photoshop mode with no document open shows:
  - New Document, with presets: Photo size, A4 300 ppi, Instagram 1080×1350, Story 1080×1920, 1920×1080 and Custom;
  - Open;
  - Recent documents.

## Working between the modes

- **Photo ▸ Edit in Photoshop Mode (⌘E in Lightroom mode):**
  - creates a document the size of the photo's cropped output, with one image layer: the photo, embedded, carrying a copy of its current settings;
  - the photo becomes the locked Background;
  - the app switches to Photoshop mode with it open.
- **Documents in the filmstrip:** documents appear in Lightroom mode's filmstrip next to their source photo, using `preview.jpg` and a "PS" badge.
  - Opening one switches to Photoshop mode.
  - Lightroom Develop does not edit documents (my call, phase 1).
- **Placing images:**
  - *File ▸ Place Embedded…* adds an image layer;
  - dragging files from Finder, or photos from the filmstrip, onto the canvas also adds image layers;
  - ⌘V with an image on the clipboard adds an image layer (pasted bitmaps are embedded as PNG);
  - a placed image fits inside the canvas and starts in Free Transform.
- **Camera Raw Filter:** *Filter ▸ Camera Raw Filter…* (⇧⌘A), or double-clicking an image layer's thumbnail, opens a large window with the existing Develop panels bound to that layer's settings. It has its own preview, OK and Cancel. This is the only place those sliders appear in Photoshop mode.
- **Shortcut change in Lightroom mode:** Export moves from ⌘E to ⇧⌘E (Lightroom's own shortcut), so ⌘E can be Edit in Photoshop Mode.
- **Camera Raw Filter scope:** Phase 1 has every Develop panel, Presets, the white-balance dropper and Before/After, with its own zoomable preview. Two things stay out of the window for now: the photo's own crop, and its photo-level layers and retouching. A layer made from an already-edited photo keeps rendering them; they become editable in that window in phase 4. In Photoshop mode, cropping and local edits are done with document layers instead.
- **Export:**
  - *File ▸ Export ▸ Export As…* (⌥⇧⌘W) exports flattened JPEG/PNG/TIFF/HEIC through the existing writer and sheet;
  - *Quick Export as PNG*;
  - PSD in phase 4.

## Feature list and Photoshop behaviour, by phase

Each phase ships on its own, with tests, CLI and MCP.

### Phase 1: documents, image layers, groups, the Photoshop shell

Photoshop mode must never be able to do less than it does today. So adjustment layers, the mask features that already exist and the retouch tools all move into documents in this phase. When phase 1 ships, the old photo-based Photoshop mode goes away. Saved Photoshop-mode workspaces are migrated: Lightroom-only panels are dropped from them.

**Carried over from today, now working on documents**
- Adjustment layers (all 18 kinds), with blend modes and opacity.
- Layer masks as they exist today:
  - Brush and Eraser on the mask;
  - linear and radial gradients;
  - Select Subject / Sky / Background / People / Object;
  - luminance and colour range;
  - invert, density, and the red overlay.
- Spot Healing, Healing and Remove share Photoshop's J group. Clone Stamp is on S. They paint onto a Retouch layer.
- Q becomes Quick Mask in phase 2. Remove moves into the J group.

**Documents**
- the document model, codec, package, assets and recovery;
- the compositor with groups, blend modes, opacity, Fill, the cache and the Background layer;
- New / Open / Save / Save As / Close, the tabs and the start screen;
- Edit in Photoshop Mode; Place Embedded, drag and paste; flattened Export.

**Layers panel**
- Rows show the eye, a live thumbnail, the name, lock, clip and fx badges, and colour labels.
- Selection: multi-select (⌘/⇧-click); drag to reorder, and into and out of groups.
- Top bar: blend mode, Opacity, Fill and locks.
- Bottom bar: fx, mask, new fill/adjustment, group, new layer and delete.
- Shortcuts and commands:
  - ⌘G / ⇧⌘G group and ungroup;
  - ⌘J duplicate;
  - ⇧⌘N new layer;
  - ⌘[ / ⌘] move down/up;
  - ⇧⌘[ / ⇧⌘] send to bottom/top;
  - ⌘E merge down, ⇧⌘E merge visible, ⌥⇧⌘E stamp visible, Flatten. These render to an embedded asset.
- Context menu.

**Moving and transforming**
- Move tool (V): auto-select, arrow nudges (⇧ ×10), align/distribute.
- Free Transform (⌘T): handles; proportional scale by default, with ⇧ to free it; rotate outside the box; ⌥ from the centre. X/Y/W/H/angle fields; flip; rotate 90. Enter commits and Esc cancels.

**Image menu**
- Image Size (⌥⌘I) and Canvas Size (⌥⌘C, with anchor), Rotate Canvas, Trim, Reveal All.
- The Crop tool (C) crops the canvas.

**Camera Raw and the shell**
- The Camera Raw Filter window.
- Per-mode panels, menus, the options bar, the tool bar groups, the status bar and the new chrome.
- The History panel, with ⌘Z / ⇧⌘Z / ⌥⌘Z and 50 steps.

### Phase 2: masks, selections, paths, clipping

**Layer masks: the rest of Photoshop's gestures**
- Add Mask makes a reveal-all mask, or a mask from the selection. ⌥-click makes a hide-all mask.
- Each row shows a mask thumbnail. Clicking it targets the mask, and the Brush, Eraser and Gradient then paint the mask in grey values.
- On the mask thumbnail:
  - ⌥-click views the mask alone;
  - ⇧-click disables it (red X);
  - ⌘-click loads it as a selection;
  - dragging moves it to another layer, and ⌥-drag copies it.
- The chain icon links the mask to the layer, so it moves and transforms with it.
- \ shows the red overlay.
- In Properties: Density, Feather, Color Range, Invert, Apply Mask and Delete Mask.
- *Select and Mask* comes later.

**Vector masks**
- A second thumbnail on the row.
- Layer ▸ Vector Mask ▸ Reveal All / Hide All / Current Path.
- ⌘-click the vector mask thumbnail to load it as a selection; density, feather and disable, as above.
- Rasterise merges it into the layer mask.

**Clipping masks**
- ⌥⌘G, or ⌥-click the line between two layers.
- Clipped rows are indented with an arrow, and the base layer's name is underlined.
- Release with ⌥⌘G again.

**Selections**
- A selection is a `Mask` in canvas space, shown with marching ants.
- Tools:
  - Rectangular and Elliptical Marquee (M);
  - Lasso and Polygonal Lasso (L);
  - Magic Wand and Object Selection (W). Object Selection uses the existing `.object` AI mask.
- Combining: ⇧ adds, ⌥ subtracts, ⇧⌥ intersects.
- *Select* menu:
  - All (⌘A), Deselect (⌘D), Reselect (⇧⌘D), Inverse (⇧⌘I);
  - Subject, Sky and Color Range;
  - Modify: Expand, Contract, Feather (⇧F6), Smooth and Border;
  - Save and Load Selection; Quick Mask (Q).
- **What a selection does to layers:**
  - ⌘J copies the selection to a new layer: a duplicate of the image layer with a mask from the selection;
  - Delete hides the selected area on the targeted mask or layer;
  - ⇧F5 fills and Stroke strokes onto a paint layer;
  - Crop to Selection.
- **New mask shapes** are needed for this: a path shape (lasso and marquee), plus mask-level feather and expand/contract.

**Paths**
- Tools:
  - Pen (P), Freeform Pen, Add/Delete Anchor, Convert Point;
  - Path Selection and Direct Selection (A).
- A Paths panel with the Work Path and saved paths.
- Actions: make a selection from a path, fill or stroke a path, and make a vector mask from a path.
- **Path model:** subpaths of anchors with in/out handles, each corner or smooth, open or closed, in canvas px.

### Phase 3: text, shapes, paint, styles

- **Text:** the Type tool (T). Click for point text, drag for a paragraph box. Text is edited on the canvas. Character and Paragraph panels.
- **Shapes:** Rectangle, Ellipse, Polygon and Line (U), with live properties in Properties and fill/stroke in the options bar.
  - In Photoshop mode U is Shapes; Guides/Upright stays on U in Lightroom mode only.
- **Painting:**
  - paint layers with Brush (B), Eraser (E), Paint Bucket/Gradient (G) and Eyedropper (I) for the foreground colour;
  - [ and ] change brush size, and ⌃⌥-drag resizes on the canvas as today;
  - a colour picker.
- **Layer styles:** Drop Shadow, Inner Shadow, Outer Glow, Inner Glow, Stroke, Color Overlay, Gradient Overlay and basic Bevel & Emboss.
  - The Layer Style dialog, and copy/paste styles.
- **More Free Transform:** Skew, Distort and Perspective (⌘-drag corners).

### Phase 4: later

PSD export (then import), smart filters on image layers, Blend If, linked (non-embedded) placed files, Select and Mask, pattern fills and warp text.

## Agent tools (CLI and MCP), each phase

photon-cli gets `doc` subcommands, and photon-mcp mirrors them as tools:

- `doc new` (`--width/--height/--background`, or `--from <photo>`);
- `doc info` (the layer tree, as JSON);
- `doc add-layer`: image, adjustment, fill, text, shape or group;
- `doc set <layer> key=value`: opacity, fill, blend, visible, transform, clipped, and develop paths such as `develop.light.exposure`;
- `doc mask <layer> <spec>`, reusing `MaskSpec`;
- `doc vector-mask <layer> rect:/ellipse:/svg:`;
- `doc move-layer`, `doc group`, `doc delete-layer`;
- `doc render --out --size`;
- `doc export`.

Layers are addressed by id or name. The open app picks up agent changes through the file watch described above.

## Testing

**Unit tests (PhotonCore, Swift Testing):**
- codec round trip and lenient decoding;
- compositor pixel checks against hand-computed values:
  - Normal over with opacity;
  - Fill vs Opacity with a style;
  - Multiply;
  - Pass Through vs Normal groups;
  - an adjustment inside a group only touching the group;
  - clipping alpha;
  - layer mask × vector mask;
  - transform placement;
- merge down equals the composite;
- path rasterisation;
- selection modify operations.

**Harness flags for screenshots:** `--doc <file>`, `--new-doc WxH`, `--place <file>`, `--select-layer <name>`, `--ps-tool <tool>`. Verified on the LG.

## Decisions I made (Ishan to check)

1. Option B is built in four phases. Phase 1 alone already gives real documents with images and groups.
2. Documents are `.photon` packages saved next to the source photo, with embedded copies of placed images.
3. Saving is Photoshop-style (⌘S and a dirty dot) with crash recovery, unlike Lightroom mode's always-saved sidecars.
4. Image layers are always smart objects. Painting happens on paint layers, and the Eraser on an image layer is non-destructive.
5. New adjustment layers come with a white mask (Photoshop behaviour).
6. Lightroom Develop doesn't edit documents. Documents show in the filmstrip and open in Photoshop mode.
7. In Photoshop mode, U is Shapes; Guides stays on U in Lightroom mode.
8. Camera Raw Filter is a separate window per image layer, the only home for the Develop sliders in Photoshop mode. It has every Develop panel, Presets and the WB dropper, but not the photo's own crop or retouching until phase 4.
9. Phase 1 carries over everything today's Photoshop mode does: adjustment layers, existing masks, heal/clone/remove. Nothing gets worse; the old photo-based Photoshop mode is then retired.
10. Image-derived masks (AI, colour/luminance range, wand, selections) are frozen into the document when made, with a Recompute command, as in Photoshop.
11. Linked masks move with their layer and live in its space. Unlinked masks and selections live in canvas space.
12. Opening a plain photo in Photoshop mode makes a document next to it; ⌘S never overwrites a photo.
13. In Lightroom mode Export becomes ⇧⌘E, freeing ⌘E for Edit in Photoshop Mode.

## Left to the builder

- Exact file splits and how the compositor caches internally.
- How thumbnails are made.
- Marching-ants rendering.
- Flyout and options-bar visuals, within "reads as a different app".
- Whether Magic Wand tolerance uses RGB or Lab distance.
- The internal format of embedded paste assets.
