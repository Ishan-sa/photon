# Compose shortcut audit (Photoshop keys)

Generated from `Sources/PhotonCore/PSShortcutTable.swift` (run `PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable`
to refresh). One line per row of docs/shortcuts.md's Photoshop section; the keys are Adobe Photoshop's Mac defaults.

Status: **works** (bound before this pass and checked), **fixed** (was wrong or missing, now bound),
**new feature** (built for the shortcut), **not applicable** (Photon has no such feature; why is in the note).
Keys in Compose never reach the Photos mode's handlers and vice versa: Compose's key handler
takes them first and the Photos menus aren't installed in Compose.
The menus show the same keys, but they don't run them: SwiftUI menu shortcuts didn't fire from posted
events, so one key handler (PSKeys) runs every dispatched row before the menus see it. SwiftUI keeps
one menu item per key, so after a mode switch a few items show no key (⌘, stays on Settings…,
⌥⌘S on Lightroom's Sync); the keys still do the Photoshop command. Checked on the LG with
`--ps-shortcut-suite` (real key events through the app's event queue, 171 checks).

Rows: 233 — works 100, fixed 13, new feature 120, not applicable 0

## Tools

| Keys | Action | Status | Notes |
|---|---|---|---|
| V | Move / Artboard | new feature | The Artboard tool is new: drag to make an artboard, drag its edges to resize it, the + beside it adds another (⌥ copies it); ⇧V cycles Move and Artboard. |
| M | Rectangular / Elliptical Marquee | works | ⇧M cycles the two; Single Row / Single Column Marquee share the group without a key, as in Photoshop. |
| L | Lasso / Polygonal Lasso / Magnetic Lasso | new feature | The Magnetic Lasso is new: it snaps to the composite's edges (Width, Contrast, Frequency, tablet pressure). ⇧L cycles all three. |
| W | Object Selection / Quick Selection / Magic Wand | works |  |
| C | Crop / Perspective Crop / Slice / Slice Select | new feature | Slice and Slice Select are new (Save for Web exports the slices); Perspective Crop squares up something seen at an angle. ⇧C cycles the four. |
| K | Frame Tool | new feature | Draws frames: empty ones wait for a photo, one drawn over a smart object shows it through the frame. |
| I | Eyedropper / Color Sampler / Ruler / Note / Count | works | ⇧I cycles to the Color Sampler (up to 10 samplers, read out in the Info panel) and the Ruler, with Straighten Layer, then Note (its text is in the Notes panel) and Count. |
| J | Spot Healing / Healing / Patch / Content-Aware Move / Red Eye / Remove | new feature | Patch, Content-Aware Move and Red Eye are new (Patch and Red Eye land on the Retouch layer, Content-Aware Move on a new layer); ⇧J cycles all six. |
| B | Brush / Pencil / Mixer Brush | new feature | The Mixer Brush is new (Wet, Load, Mix, Flow, load / clean after each stroke). Color Replacement doesn't exist. |
| S | Clone Stamp Tool | works | Pattern Stamp doesn't exist. |
| Y | History Brush | new feature | Paints the History panel's source state or snapshot back, non-destructively: strokes on a pixel layer draw its earlier pixels; on other layers a History Brush layer paints the old composite. Art History Brush doesn't exist. |
| E | Eraser / Background Eraser / Magic Eraser | works | ⇧E cycles. The Background and Magic Eraser make pixels transparent without losing them, and turn a Background into “Layer 0”. |
| G | Gradient / Paint Bucket | works |  |
| O | Dodge / Burn / Sponge | new feature | Built non-destructively: Dodge and Burn paint white/black onto a 50% grey Overlay layer; Sponge paints the mask of a Hue/Saturation layer. ⇧O cycles. |
| P | Pen / Freeform Pen | works | Curvature Pen doesn't exist. |
| T | Horizontal / Vertical Type and Type Mask | new feature | The Type Mask tools are new: what you type becomes a selection. ⇧T cycles the four. |
| A | Path Selection / Direct Selection | works |  |
| U | Rectangle / Ellipse / Triangle / Polygon / Line / Custom Shape | new feature | Triangle (Photoshop 2021's, a live shape with a corner radius) and Custom Shape (Photon's own built-in shapes plus those made with Edit ▸ Define Custom Shape…) are new; ⇧U cycles all six. |
| H | Hand Tool | works |  |
| R | Rotate View Tool | fixed | R after H kept the Hand (they share a tool-bar group); now R always picks Rotate View. |
| Z | Zoom Tool | works |  |
| D | Default Foreground/Background Colors | works |  |
| X | Swap Foreground/Background Colors | works |  |
| Q | Quick Mask | works |  |
| F | Cycle Screen Modes | fixed | Standard → Full Screen with Menu Bar (the window fills the screen, panels stay) → Full Screen (panels and bars hidden too); ⇧F goes back. |
| Space | Temporary Hand | works |  |
| ⌘Space / ⌥Space / ⌥⌘Space | Temporary Zoom In / Temporary Zoom Out | new feature | Hold and click (or drag) to zoom. macOS takes ⌘Space for Spotlight unless that shortcut is changed in System Settings. |
| Hold a tool key | Spring-Loaded Tools | new feature | Hold any tool's key (Z, R, H, B, M, L…) to use that tool, let go to get the tool you were on back. A quick tap switches for good. |
| Hold H + press | Bird's Eye View | new feature | Zoomed in: hold H and press the mouse — the whole image with a frame for the view; let go and it zooms back in where the frame is. |
| Double-click Hand / Zoom tool | Fit on Screen / 100% | new feature | In the tool bar: the Hand fits the image on screen, the Zoom tool goes to 100%. |
| ⌥-scroll / ⌥⇧-scroll | Zoom with the scroll wheel | new feature | ⌥⇧ zooms in finer steps. |
| ⌘-scroll | Scroll left or right | new feature | ⇧ with a mouse wheel too. |
| X (Crop tool) | Crop: swap portrait / landscape | new feature | With a crop box up; otherwise X swaps the colours. |
| O / ⇧O / H / P / / (Crop tool) | Crop: overlay, orientation, cropped area, Classic Mode, shield | new feature | With a crop box up. ⌘-drag straightens, ⌘Z takes back the box's last change, Return commits, Esc cancels. |
| Space while dragging | Move a marquee or shape while drawing it | new feature |  |
| ⇧-drag (painting tools) | Paint a horizontal or vertical line | new feature | The axis the drag sets off along; ⇧-click still draws a straight line from the last point. |
| ⌘-click / ⌥-click (Hand tool) | Zoom from the Hand tool | new feature | Zoom in / out; drag to scrub. |
| Hold ⌘ | Temporary Move Tool | new feature | With the painting and retouching tools, the gradient and the paint bucket: hold ⌘ and drag to move the layer (⌘⌥ drags a copy). With the selection tools: ⌘-drag inside the selection moves the selected pixels (⌘⌥ copies them). |
| No key (M group) | Single Row / Single Column Marquee | new feature | Click: a 1-pixel row or column across the canvas; ⇧ adds, ⌥ subtracts, ⇧⌥ intersects. Feather doesn't apply. |
| [ / ] (Magnetic Lasso) | Magnetic Lasso: Width −1 / +1 | new feature | Caps Lock shows the Width as the cursor. |
| Delete / Return / Esc (Magnetic Lasso) | Magnetic Lasso: remove last point / close / cancel | new feature | Double-click or clicking the start also closes; ⌥-Return / ⌥-double-click closes with a straight segment. ⌥-drag draws freehand, ⌥-click straight segments. |
| No key (Blur group) | Blur / Sharpen / Smudge | new feature | Their own group under the Gradient, without a key as in Photoshop. Each stroke is kept as one stroke in a pixel layer (a new one above anything that isn't pixels). |
| ⌥ (Blur / Sharpen / Smudge) | Blur ↔ Sharpen / Smudge's Finger Painting | new feature |  |
| ⌥-click (Mixer Brush) | Mixer Brush: load paint from the canvas | new feature | Load Solid Colors Only (the load swatch's menu) loads the average colour. |

## File

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌘N | New… | works |  |
| ⌘O | Open… | works |  |
| ⌥⇧⌘O | Open As… | fixed | The Open panel; Photon reads the format from the file. |
| ⌘W | Close | works |  |
| ⌥⌘W | Close All | works |  |
| ⌥⌘P | Close Others | new feature |  |
| F12 | Revert | new feature | The document as it was last saved, as one step undo takes back. |
| ⌥⇧⌘I | File Info… | new feature |  |
| ⌘S | Save | works |  |
| ⇧⌘S | Save As… | works |  |
| ⌥⌘S | Save a Copy as PSD… | works |  |
| ⌥⇧⌘S | Save for Web (Legacy)… | new feature | Exports the slices as separate JPEG or PNG images (All User Slices, All Slices or the selected ones), into an “images” folder. |
| ⌥⇧⌘W | Export As… | works |  |
| ⌘P | Print… | new feature | Prints the flattened composite through the macOS print panel. |
| ⌥⇧⌘P | Print One Copy | new feature | On the printer used last, without the panel. |
| ⌘Q | Quit | works | The app menu's Quit. |

## Edit

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌘Z | Undo | works |  |
| ⇧⌘Z | Redo | works |  |
| ⇧⌘F | Fade… | new feature | Right after a filter, a paint stroke, a fill or an Image ▸ Adjustments command: Opacity and Mode for it over what was there before. Photon keeps the fade on the stroke or fill, the filter's Blending Options or the adjustment layer, so it stays editable. |
| ⌥⌘Z | Toggle Last State | fixed | Was a second Undo; now undoes the last step, and pressed again redoes it. |
| ⌘X / ⌘C / ⌘V | Cut / Copy / Paste | new feature | Copies the selected pixels of the active layer, then hides them through the layer's mask (non-destructive). The active layer inside the selection's bounds (the whole canvas without one), as a PNG on the pasteboard. A new layer, centred on the view (images and photo files). |
| ⇧⌘C | Copy Merged | new feature | Like Copy, from the visible composite. |
| ⇧⌘V | Paste in Place | new feature | Back at the spot it was copied from. |
| ⌥⇧⌘V | Paste Into | new feature | A new layer with a mask from the selection (the selection is dropped, as in Photoshop). |
| ⌘F | Search… | new feature | Finds a command, a tool or a layer by name and runs or picks it. |
| ⇧F5 / ⇧Delete | Fill… | new feature |  |
| Delete (with a selection) | Clear | new feature | Hides the selected area through the layer's mask. On the Background, which can't have a hole, it opens Fill set to Content-Aware. |
| ⌥Delete | Fill with Foreground | works |  |
| ⌘Delete | Fill with Background | works |  |
| ⇧⌥Delete / ⇧⌘Delete | Fill with Foreground, Preserve Transparency / Fill with Background, Preserve Transparency | fixed | Was the plain fill; now only where the layer already has pixels. |
| ⌘T | Free Transform | works |  |
| ⇧⌘T | Transform Again | works |  |
| ⌥⇧⌘C | Content-Aware Scale | new feature | Seam carving of the active layer: drag the handles, Return commits a new pixel layer (the original is hidden), Esc cancels. Protect: a saved selection or skin tones. |
| ⌘K | Preferences… | new feature | Compose's preferences: units, ruler units, history states, guide and grid colours. (Photon Settings stays in the app menu.) |
| ⇧⌘K | Color Settings… | new feature | Blend RGB Colors Using Gamma and Blend Text Colors Using Gamma, for every document. While type is edited ⇧⌘K is All Caps, as in Photoshop. |
| ⌥⇧⌘K | Keyboard Shortcuts… | new feature | Every menu command and tool with its key, to change, add or take away; the user's sets are files in Photon's support folder. |
| ⌥⇧⌘M | Menus… | new feature | The same dialog's other side: which menu commands show, and their colours. |

## Image

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌘L | Levels… | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). |
| ⌘M | Curves… | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). |
| ⌘U | Hue/Saturation… | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). |
| ⌘B | Color Balance… | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). |
| ⌥⇧⌘B | Black & White… | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). |
| ⌘I | Invert | new feature | Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway). With the mask targeted it inverts the mask, as in Photoshop. |
| ⇧⌘U | Desaturate | new feature | A clipped Hue/Saturation layer at Saturation −100. |
| ⇧⌘L | Auto Tone | new feature | A clipped Levels layer: each channel's black and white points clip 0.1% of the composite (Enhance Per Channel Contrast). |
| ⌥⇧⌘L | Auto Contrast | new feature | A clipped Levels layer: one black and white point for all channels (Enhance Monochromatic Contrast). |
| ⇧⌘B | Auto Color | new feature | A clipped Levels layer: per-channel points plus gammas that pull the midtones neutral (Find Dark & Light Colors, Snap Neutral Midtones). |
| ⌥⌘I | Image Size… | works |  |
| ⌥⌘C | Canvas Size… | works |  |
| ⇧⌘M | Record Measurements | new feature | Image ▸ Analysis: the selection, the Ruler's line or the counted markers, into Window ▸ Measurement Log. |

## Layer

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⇧⌘N | New Layer… | new feature | The New Layer dialog: name, colour, mode, opacity, use previous layer to create clipping mask. |
| ⌥⇧⌘N | New Layer | fixed |  |
| ⌘J | Layer via Copy | works |  |
| ⇧⌘J | Layer via Cut | works |  |
| ⇧⌘' | Quick Export as PNG | new feature | The selected layers, each as a file of its own. |
| ⌥⇧⌘' | Export As… | new feature | The selected layers, each as a file of its own. |
| ⌘G / ⇧⌘G | Group Layers / Ungroup Layers | works |  |
| ⌥⌘G | Create/Release Clipping Mask | works |  |
| ⌘] / ⌘[ | Bring Forward / Send Backward | works |  |
| ⇧⌘] / ⇧⌘[ | Bring to Front / Send to Back | works |  |
| ⌘E | Merge Down / Merge Layers | works |  |
| ⇧⌘E | Merge Visible | works |  |
| ⌥⇧⌘E | Stamp Visible | works |  |
| ⌘/ | Lock Layers | new feature | Toggles Lock All on the selected layers. |
| ⌘, | Hide Layers | new feature | Hides the selected layers (again: shows them). In Compose ⌘, no longer opens Photon's Settings (the app menu item still does); Photoshop's Preferences are ⌘K. |
| ⌥⌘A | Select All Layers | works |  |
| ⌥⇧⌘F | Find Layers | new feature | Shows the Layers panel filtered by name, with the keyboard in the field. |
| ⌥] / ⌥[ | Select Next Layer (up) / Select Previous Layer (down) | new feature |  |
| ⇧⌥] / ⇧⌥[ | Add Next Layer to Selection / Add Previous Layer to Selection | new feature |  |
| ⌥. / ⌥, | Select Top Layer / Select Bottom Layer | new feature |  |
| 1–0 (non-painting tool) | Layer Opacity 10%…100% | works | Two quick digits set an exact value. |
| ⇧1–0 | Layer Fill 10%…100% | works |  |
| ⇧+ / ⇧− | Next Blend Mode / Previous Blend Mode | new feature | On the selected layers; with the Brush or Pencil, the brush's Mode in the options bar instead, as in Photoshop. |
| ⇧⌥N, M, S, O, F, H, D, B, K, G, E, X, U, T, C, Y | 16 blend modes | new feature | On the selected layers; with the Brush or Pencil, the brush's Mode in the options bar instead, as in Photoshop. |
| ⇧⌥I, A, W, V, J, Z, L | 7 blend modes | new feature | On the selected layers; with the Brush or Pencil, the brush's Mode in the options bar instead, as in Photoshop. |
| ⇧⌥Q / ⇧⌥R | Brush Mode: Behind / Clear | new feature | Brush and Pencil only (Photoshop's brush-only modes): Behind paints under the layer's pixels, Clear erases. |
| / | Lock Transparent Pixels | new feature | Toggles the lock on the selected layers. |

## Masks (Layers panel gestures)

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌥-click mask thumbnail | View Mask Only | works |  |
| ⇧-click mask thumbnail | Disable/Enable Mask | works |  |
| ⌘-click thumbnail | Load as Selection | works |  |
| ⇧⌘-click / ⌥⌘-click / ⇧⌥⌘-click | Add / Subtract / Intersect with Selection | works |  |
| ⌥-click Add Mask | Hide-All Mask | works |  |
| \ | Mask Overlay (rubylith) | works |  |
| ⌘\ | Target Layer Mask | works |  |
| ⌘2 | Target Layer (RGB) | works |  |
| ⌘3–⌘9 | Select Channel | new feature | Red, Green, Blue, then the alpha channels, as the Channels panel lists them (in a Grayscale document ⌘3 is the first alpha channel). |
| ⌥⌘2–⌥⌘9 | Load Channel as Selection | new feature | ⌥⌘2: the composite's brightness; then the channels in ⌘3–⌘9's order. |
| ⌥-click line between layers | Create/Release Clipping Mask | works |  |
| ⌥-click eye | Show Only This Layer | works |  |
| Drag fx icon / Effects row to a layer | Move Effects | works |  |
| ⌥-drag fx icon / Effects row to a layer | Copy Effects | works |  |
| Drag / ⌥-drag one effect row to a layer | Move / Copy One Effect | works |  |
| Drag down the eye column | Show/Hide Layers in One Stroke | new feature | Each row passed takes the state the first eye set; one History step for the stroke. |
| ⌥-click New Layer | New Layer Dialog | new feature | ⌥⌘-click: the dialog, then the layer goes below the active one. |
| ⌘-click New Layer | New Layer Below | new feature | Under a clipped layer it joins the clipping mask; never under the Background. |
| ⌥-click New Group | New Group Dialog | new feature | Name, Color, Mode (Pass Through) and Opacity. |
| ⌥-click Trash / drag layers to Trash | Delete Without Asking | new feature | A plain Trash click now asks “Delete the layer …?” (Don't show again), or Group and Contents / Group Only for a group. The Delete key never asks. |
| ⌥-drag a layer | Duplicate Layer by Dragging | new feature | The ⌥ state at the drop decides; plain drag still reorders. |
| ⌥-click group triangle | Expand/Collapse Nested Groups | new feature |  |
| ⌘-click group triangle | Expand/Collapse All Groups | new feature |  |
| ⌥-click fx triangle | Expand/Collapse All Effects | new feature |  |
| Double-click thumbnail / empty area | Layer Style / Layer Settings | fixed | Adjustment layers and the Background used to beep: adjustment and fill layers now show their settings (Pattern: Pattern Fill), the Background becomes a layer. |
| Double-click layer name | Rename Layer | works |  |

## Select

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌘A | All | works |  |
| ⌘D | Deselect | works |  |
| ⇧⌘D | Reselect | works |  |
| ⇧⌘I | Inverse | works |  |
| ⌥⌘R | Select and Mask… | works |  |
| ⇧F6 | Feather… | works |  |
| ⇧ / ⌥ / ⇧⌥ while selecting | Add / Subtract / Intersect | works |  |
| Arrows (selection tool) | Nudge the Selection Outline | works |  |

## Filter

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⇧⌘A | Camera Raw Filter… | works |  |
| ⌥⇧⌘A | Adaptive Wide Angle… | new feature | Opens the Adaptive Wide Angle window: lines and polygons drawn along what should be straight; OK adds a smart filter (double-click its row to edit it). |
| ⇧⌘X | Liquify… | new feature | Opens the Liquify workspace; OK adds a Liquify smart filter (double-click its row to edit the mesh). |
| ⇧⌘R | Lens Correction… | new feature | Opens Lens Correction (Remove Distortion, fringes, vignette, perspective, angle, scale, edge) as a smart filter; no lens-profile database. |
| ⌥⌘V | Vanishing Point… | new feature | Opens the Vanishing Point window: planes, Marquee, Stamp, Brush, Transform and Measure in perspective; no DXF, 3DS or After Effects export. |
| ⌃⌘F | Last Filter | works |  |

## View

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⌘+ / ⌘− | Zoom In / Zoom Out | works |  |
| ⌘0 | Fit on Screen | works |  |
| ⌘1 | 100% | works |  |
| ⌘Y | Proof Colors | new feature | The Photos mode's soft proof on the canvas (sRGB until set up). |
| ⇧⌘Y | Gamut Warning | new feature | Colours outside the proof profile's gamut show in the Photos mode's warning colour. |
| ⌘R | Rulers | new feature | Along the canvas top and left in the Preferences' units; drag from one to make a guide. |
| ⌘H | Extras | new feature | Shows/hides guides, grid and the selection edges together. Hide Photon moves to ⌃⌘H, as in Photoshop. |
| ⌘' | Grid | new feature |  |
| ⌘; | Guides | new feature |  |
| ⇧⌘; | Snap | new feature | Moving, transforming, shapes, Marquee and Crop land on guides, the grid, other layers, slices and the canvas edges and centre: View ▸ Snap To picks which. ⌃ held during a drag turns it off. |
| ⌥⌘; | Lock Guides | new feature |  |

## Panels and screen

| Keys | Action | Status | Notes |
|---|---|---|---|
| Tab | Hide Panels and Tool Bar | fixed | Was ⇧Tab's job; Tab now hides the tool bar and options bar too. |
| ⇧Tab | Hide Panels, Keep the Tool Bar | fixed |  |
| F5 | Brush Settings | new feature | The Brush Settings panel: the tip, Shape Dynamics, Scattering, Texture, Dual Brush, Color Dynamics, Transfer, Brush Pose, the ticks and their locks, and the stroke. |
| F6 | Color | new feature | The Color panel: cubes, the wheel, or Grayscale, RGB, HSB, Lab and Web Color sliders. It was the foreground Color Picker, which a click on the panel's active box opens. |
| F7 | Layers | fixed | Was the Photos mode's Left Panel. |
| F8 | Info | new feature | The Info panel: RGB/HSB/Lab under the pointer, X/Y in the ruler units, the selection's or transform's W/H, colour samplers, the document size and the tool's hint. |
| ⌥F9 | Actions | new feature | The Actions panel: record document commands, play them on the active document, or File ▸ Automate ▸ Batch on a folder (also photon-cli doc action). |
| ⌃Tab / ⌃⇧Tab | Next Document / Previous Document | works |  |

## Painting and brushes

| Keys | Action | Status | Notes |
|---|---|---|---|
| [ / ] | Brush Size | works |  |
| ⇧[ / ⇧] | Brush Hardness | works |  |
| ⌃⌥-drag | Resize and Hardness | works |  |
| 1–0 | Tool Opacity 10%…100% | works |  |
| ⇧1–0 | Tool Flow | works |  |
| ⇧-click | Straight Line from the Last Point | works |  |
| ⌥ (brush) | Temporary Eyedropper | works |  |
| ⌥-click (clone/heal) | Set the Source | works |  |
| ⌥⇧ (clone/heal) | Show the Clone Source Overlay | new feature | Over the picture while the keys are down, whatever Show Overlay says. |
| ⌥⇧-arrows (clone/heal) | Nudge the Clone Source | new feature |  |
| ⌥⇧[ / ⌥⇧] (clone/heal) | Scale the Clone Source | new feature |  |
| ⌥⇧< / ⌥⇧> (clone/heal) | Rotate the Clone Source | new feature |  |
| ⌥-drag (eraser) | Erase to History | works |  |
| , / . | Previous Brush Preset / Next Brush Preset | new feature | Steps through the Brush Settings panel's presets (Photoshop's General Brushes). |

## Free Transform

| Keys | Action | Status | Notes |
|---|---|---|---|
| Return / Enter | Commit / Commit Puppet Warp | new feature |  |
| Esc | Cancel / Cancel Puppet Warp / Cancel Perspective Warp | new feature |  |
| ⇧-drag handle | Free (Non-Proportional) Scale | works |  |
| ⌥-drag | From the Centre | works |  |
| ⌘-drag corner | Distort | works |  |
| ⇧⌘-drag side | Skew | works |  |
| ⌥⇧⌘-drag corner | Perspective | works |  |
| ⇧-rotate | Rotate in 15° Steps | works |  |
| ⌥-click (Warp) | Split Warp at a Point | new feature | Splits the warp crosswise where clicked, or across a split line when the click is on one; the options bar's Split buttons arm a split for the next click, and the canvas menu's Split Warp items split where it was opened. |
| ⌥-click pin | Puppet Warp: Delete Pin | new feature |  |
| ⌥-drag near a pin | Puppet Warp: Rotate Pin | new feature | Turns the mesh around the pin and sets its Rotate to Fixed (⇧ snaps to 15°); the ring shows the angle. |
| ⇧-click pin | Puppet Warp: Select Several Pins | new feature |  |
| Delete (Puppet Warp) | Puppet Warp: Delete Selected Pins | new feature |  |
| H (Puppet Warp) | Puppet Warp: Hide / Show Mesh | new feature |  |
| Return / Enter (Perspective Warp) | Perspective Warp: from Layout to Warp, then Commit | new feature |  |
| L (Perspective Warp) | Perspective Warp: Layout | new feature |  |
| W (Perspective Warp) | Perspective Warp: Warp | new feature |  |
| H (Perspective Warp) | Perspective Warp: Hide / Show Grid | new feature |  |
| Delete (Perspective Warp) | Perspective Warp: Delete Plane | new feature |  |
| Arrows / ⇧arrows (Perspective Warp) | Perspective Warp: Nudge the Pin 1 / 10 px | new feature |  |
| ⇧-click side (Warp) | Perspective Warp: Straighten a Side, or Free It | new feature | The side turns upright or level, whichever is nearer, and stays so (yellow) while pins are dragged. |
| ⇧-drag side (Layout) | Perspective Warp: Make a Plane Longer or Shorter | new feature |  |

## Move tool

| Keys | Action | Status | Notes |
|---|---|---|---|
| Arrows / ⇧arrows | Nudge 1 / 10 px | works |  |
| ⌥-drag | Duplicate and Move | works |  |
| ⌘-click | Auto-Select Toggle | works |  |
| ⇧-drag | Constrain | works |  |

## Type (while editing)

| Keys | Action | Status | Notes |
|---|---|---|---|
| ⇧⌘L / ⇧⌘C / ⇧⌘R | Align Left / Align Center / Align Right | fixed | Aligned the whole layer before per-paragraph settings. Acts on the paragraphs the caret or selection touches (each paragraph has its own Paragraph panel settings); with the layer selected, the Paragraph panel sets every paragraph. |
| ⇧⌘J | Justify Last Left | fixed | Acts on the paragraphs the caret or selection touches (each paragraph has its own Paragraph panel settings); with the layer selected, the Paragraph panel sets every paragraph. |
| ⇧⌘F | Justify All | fixed | Acts on the paragraphs the caret or selection touches (each paragraph has its own Paragraph panel settings); with the layer selected, the Paragraph panel sets every paragraph. |
| ⇧⌘> / ⇧⌘< | Font Size +2 pt / Font Size −2 pt | works |  |
| ⇧⌘K / ⇧⌘H | All Caps / Small Caps | works |  |
| ⇧⌘U / ⇧⌘/ | Underline / Strikethrough | works |  |
| ⇧⌘B / ⇧⌘I | Faux Bold / Faux Italic | works |  |
| ⌥← / ⌥→ | Tracking −20 / +20 | works |  |
| ⌥↑ / ⌥↓ | Leading −2 / +2 pt | works |  |

## Type on a path

| Keys | Action | Status | Notes |
|---|---|---|---|
| Click on a path (Type tools) | Type on or in a path | works |  |
| ⇧-click | Ordinary type over a path | works |  |
| Drag × or ○ (A) | Move the start or end mark | works |  |
| Drag the text (A) | Move along the path, or flip | works |  |
