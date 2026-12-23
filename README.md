<p align="center"><img src="Resources/icon/photon.svg" width="160" alt="Photon"></p>

# Photon

Photon is a native Mac photo editor that covers the everyday jobs of Lightroom and Photoshop in one app:
- RAW develop
- light and colour
- perspective and crop
- Photoshop-style adjustment layers with masks
- export

It has two modes, switched at the top of the window:

- **Photos:** your photos and their develop settings (Library and Develop), always saved next to each photo.
- **Compose:** layered documents (`.photon`): image, adjustment, fill, text, shape and pixel layers, with masks, selections, layer styles and smart filters. ⌘E opens the current photo in Compose.

The keyboard shortcuts match Lightroom Classic in Photos and Photoshop in Compose, so muscle memory carries over.

It's written in Swift with SwiftUI, Core Image and Metal, and it also comes with:

- **`photon-cli`**, a command-line tool whose commands print JSON, and **`photon-mcp`**, a [Model Context Protocol](https://modelcontextprotocol.io) server. Both run the same operations as the app (develop settings, masks, presets, import, export, and layered `.photon` documents), so an AI agent or a script can edit photos the way you do.
- **AI masks and removal** that run on your Mac by default: Apple's Vision framework is built in, and two open models (BiRefNet for Select Subject, LaMa for Remove) are optional downloads. Cloud engines (fal.ai, Replicate, Leonardo.Ai, OpenAI, Google Gemini or your own server) work with API keys you bring yourself. Keys are kept in the macOS Keychain and never written to settings files, sidecars or the repo.

Photon is in active development; see [Status and known gaps](#status-and-known-gaps).

<p align="center">
  <img src="docs/images/photos-develop.jpg" width="900" alt="Photos mode, Develop: a before/after split of a lake at dusk with the Basic panel on the right">
</p>
<p align="center">
  <img src="docs/images/photos-library.jpg" width="440" alt="Photos mode, Library: a grid of eight landscapes with ratings, flags and labels">
  <img src="docs/images/compose.jpg" width="440" alt="Compose mode: a poster with an image, Curves and Hue/Saturation layers, a masked fill layer and a text group">
</p>

*Screenshots come from the app's test harness, on generated scenes.*

## Requirements

- macOS 15 (Sequoia) or later
- A Mac with Apple silicon
- Xcode 26.4 or later, or another Swift 6.3 toolchain (`swift --version` should say 6.3 or newer)

Photon has no third-party dependencies: everything is Apple frameworks, so `swift build` works offline.

## Build and run

```bash
git clone <this repo> photon && cd photon
swift build                       # debug build of the app, photon-cli and photon-mcp
.build/debug/Photon               # run the app straight from the build
scripts/build-app.sh              # release build, Photon.app (ad-hoc signed) installed to /Applications
scripts/build-app.sh --no-install # the same, but leaves the app in build/Photon.app
```

Running `.build/debug/Photon` skips the app bundle, so there's no Dock icon artwork and Finder doesn't know the `.photon` document type; `scripts/build-app.sh` makes the real app. It puts `photon-cli` and `photon-mcp` inside it (`Photon.app/Contents/MacOS/`).

`scripts/release.sh` makes a signed and notarized build for distribution; it needs a Developer ID (it explains what's missing when run without one).

## Tests

```bash
swift test                                       # every test (Swift Testing), a few minutes
swift test --filter DocumentRenderTests          # one suite
scripts/test-exfat.sh                            # every test plus a check on a scratch exFAT volume
PHOTON_TEST_RAW=/path/to/photo.ARW swift test --filter BasicPanelTests   # RAW white-balance tests on your own RAW
PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable                 # rewrite docs/shortcuts-audit.md
```

The tests never touch your API keys, presets, installed models or settings: they use a test Keychain service or in-memory keys, temporary folders and a fake HTTP server. Tests that need a real RAW file skip themselves when there isn't one. On CI (`CI` set) a few tests are skipped because the runner lacks what they need; [CONTRIBUTING.md](CONTRIBUTING.md) lists them.

## Use it

Open **Photon** from Applications, then open photos with ⌘O: one photo, several, or a whole folder (⇧⌘O). You can also drop photos or folders on the window, or use **Open With ▸ Photon** in Finder.

To bring in photos from a memory card, a drive or any folder, use **File ▸ Import Photos…** (⇧⌘I), like Lightroom's Import:

- **Source:** choose a folder (recent ones are listed; **Include Subfolders** reaches into a card's DCIM folders) or pick individual photos.
- **Pick the photos:** every photo has a check mark. Click to leave one out, ⇧-click for a range, ⌘A or **Check All** / **Uncheck All**. Sort by capture time or file name.
- **Add** uses the photos where they are. **Copy** copies them into a destination folder first, optionally into `yyyy/yyyy-mm-dd` subfolders by capture date, and skips suspected duplicates (same name and size already there). Copying only reads the source: nothing on the card is moved, changed or deleted, and no file in the destination is replaced. Photos edited in Photon already bring their edits, virtual copies and Remove fills along.
- **RAW + JPEG:** a RAW shot with a JPEG is one photo, marked **RAW**. The RAW is what you edit; only it is copied unless you tick **Also copy the JPEG next to each RAW**.
- **Import** then shows just the imported photos ("Previous Import"), or adds them to the ones already open.

Which file you're editing is always shown: a pair's thumbnail says **RAW** (hover for "Editing DSC09305.ARW · DSC09305.JPG is its JPEG partner"), and the panel header reads "RAW + JPEG partner".

The window has four parts:

- **Left:** the tool bar.
- **Above the photo:** the tool's options.
- **Right:** the Layers panel. The bottom row, **Develop**, is the photo itself: Presets, Basic, HSL / Color, Detail, Lens Corrections, Transform, Effects and Crop, under a live histogram. Click a section's title to fold it away. Every layer above it is an adjustment layer with its own blend mode, opacity and mask.
- **Bottom:** the filmstrip. Its thumbnails, and the Grid's, show each photo as edited, crop and turns included.

### Develop panels

- **Histogram:** red, green and blue at the top of the panel, with the camera settings underneath. The corner triangles light up when shadows or highlights clip; click one (or press ⌥J) to see clipped areas on the photo, blue for crushed shadows and red for blown highlights.
- **Presets:** six built-in looks (Clean & Bright, Soft Matte, Punchy, Moody, B&W Classic, B&W High Contrast) and your own. Click to apply; **+** saves the current settings, picking which groups to include. Right-click your own presets to update, rename or delete them. They're stored in `~/Library/Application Support/Photon/Presets`.
- **Basic:**
  - *Treatment* (Color or Black & White, with a B&W Mix that replaces HSL / Color in B&W) and *Profile* (Color, Neutral, Vivid, Landscape, Portrait and monochrome looks, each with an Amount).
  - *White balance:* RAW files show real Kelvin (the camera's as-shot value, 2,000–50,000 K) and Lightroom's tint, with As Shot, Auto, Daylight, Cloudy, Shade, Tungsten, Fluorescent and Flash, and a dropper to click something neutral. JPEGs keep relative sliders.
  - Then exposure, contrast, highlights, shadows, whites, blacks, Texture, Clarity, Dehaze, vibrance and saturation. **Auto** next to Tone sets the tone sliders for the photo, as Lightroom's Auto does.
  - *Texture* brings out or smooths fine detail, *Clarity* adds or softens midtone punch, and *Dehaze* cuts through haze and fog (or adds it). They also work in Light & Color layers.
- **HSL / Color:** change the hue, saturation or luminance of one colour (red, orange, yellow, green, aqua, blue, purple, magenta) without touching the rest. Neighbouring colours blend smoothly, and greys are left alone.
- **Detail:**
  - *Sharpening:* Amount, Radius, Detail (low stops halos, high brings out texture) and Masking (high sharpens edges only, so skin and skies stay smooth).
  - *Noise Reduction:* Luminance smooths grain while keeping edges. Color removes coloured speckles without letting colours bleed across edges.
  - Judge both at 100% (⌘1). The fitted view is a smaller preview where fine detail doesn't show.
- **Tone Curve:** Lightroom's parametric curve (Highlights, Lights, Darks, Shadows and three split points) plus point curves for RGB, Red, Green and Blue.
- **Point Color:** click *Pick a colour*, then a colour on the photo, and shift its hue, saturation and luminance; *Range* sets how far it reaches. Up to 8 colours.
- **Color Grading:** shadow, midtone, highlight and global wheels (drag for hue and saturation, a slider for luminance), with Blending and Balance.
- **Calibration:** shadows tint and the red, green and blue primaries.
- **Snapshots and History** (bottom of the panel): save named versions of a photo's settings, kept in its sidecar, and click any step in History to go back to it.
- **Lens Corrections:** *Enable Profile Corrections* uses the camera's lens data for RAW files (on by default); *Remove Chromatic Aberration* removes colour fringes along edges by itself. The Manual tab has the controls for doing it by hand: *Defringe* takes purple and green fringes away, each with an *Amount* (0–20) and a range of hues, and its eyedropper sets them from a click on the fringe; *Red / Cyan* and *Blue / Yellow* line the colours up again where fringes widen towards the corners. *Distortion* fixes barrel or pincushion, filling the frame automatically; *Vignetting* and *Midpoint* brighten or darken the lens's own corners.
- **Transform:** *Upright* straightens a photo by the lines in it. **Vertical** makes door frames, windows and wall corners upright, **Level** only turns the photo, **Full** also squares up the wall ahead, and **Auto** balances the three. Furniture, stairs and plants are ignored, and a photo with no strong lines is left alone and says so. With **Guided** (⇧T) you draw two to four lines yourself. Choosing a mode starts the crop and the Transform sliders over (⌥-click keeps them); **Update** finds the lines again after a change to Lens Corrections; **Constrain Crop** keeps empty corners out of the picture. The sliders work on top of it.
- **Quick Develop** (Library, on the right): arrows that make every selected photo brighter, warmer and so on *from where it is*, so a set keeps its differences; also a preset, crop ratio, treatment, white balance and Auto for all of them. Hold ⌥ for Sharpening and Saturation. One ⌘Z takes a click back from every photo.
- **Auto Sync:** with several photos selected, the switch on the **Sync** button (⌥⇧⌘A) makes every change go to all of them, as one undo step. Only what you change goes: move Exposure and only Exposure changes on the others. An orange banner and orange frames in the filmstrip show it's on; it's off again when Photon next opens.
- **Effects:** *Post-Crop Vignetting* (Amount, Midpoint, Roundness, Feather, Highlights) shapes the final frame, and *Grain* (Amount, Size, Roughness) adds film-like grain that looks the same at 100% as in the export.

### Tools

| Key | Tool |
| --- | --- |
| H | Hand: drag to move around (or hold Space with any tool) |
| Z | Zoom: click to zoom in, ⌥-click to zoom out, drag left or right to zoom smoothly |
| R | Rotate View: drag to turn the canvas, Shift snaps to 15°. Only the view turns, not the photo |
| C | Crop |
| U | Upright guides: drag along two to four edges that should be straight, and the photo follows |
| Q | Remove: paint over something and let go; the chosen engine fills it |
| J | Healing Brush: ⌥-click a source and paint, or just paint and it finds a source |
| S | Clone Stamp: ⌥-click a source, then paint (Aligned keeps the offset) |
| B | Mask brush |
| E | Mask eraser |
| G | Linear gradient mask |
| M | Radial gradient mask (hold ⌥ for an ellipse) |
| I | Eyedropper: on Develop it sets white balance; on a layer it adds a colour range to the mask |

How masks work:
- White reveals a layer and black hides it. **X** swaps the two and **D** resets to black.
- **[ / ]** change the brush size and **O** shows the mask as a red overlay.
- Resize a brush the Photoshop way: hold **⌃⌥** and drag (or **⌥** and right-drag). Left and right change the size, up and down the hardness. On the mask brush, eraser and Remove a plain **⌥**-drag does it too.

Hover over any tool to see its name, key and what it does.

### AI masks

On any layer's mask, **Select ▾** offers *Subject*, *Sky*, *Background*, *People…* (pick people and parts: face, skin, hair, eyebrows, eyes, lips, teeth, clothes) and *Object…* (drag a box around it). On a layer that already has a mask, the same choices can add to it, subtract from it or intersect it. Sky, People and Object run on your Mac with Apple's Vision framework; Subject and Background use the Select Subject engine below.

### Select Subject: Cloud or Device

Like Photoshop's *Select Subject and Remove Background* preference, **Photon ▸ Settings ▸ AI & Remove ▸ Select Subject** chooses where the subject is worked out: **Cloud (Detailed results)** or **Device (Quicker results)**. Compose's options bar has the same choice in the menu beside its Select Subject button, and so does Select and Mask.

| Engine | Where | Needs | Notes |
| --- | --- | --- | --- |
| Apple Vision | Device | nothing | Built in, offline. What Select Subject always used |
| BiRefNet (downloaded) | Device | a one-time download of about 95 MB | BiRefNet_lite as Core ML (`metaclass/birefnet-lite-coreml`, MIT): sharper edges than Vision, still private and offline. *Use a Model File…* takes any Core ML segmentation model with one image input and a one-channel mask output |
| fal.ai BiRefNet v2 | Cloud | your fal key (the one Generative Fill uses) | `fal-ai/birefnet/v2`, asked for the mask only. The BiRefNet variant (General Use, Portrait, Matting…) is a setting |
| Replicate | Cloud | your Replicate API token | `851-labs/background-remover` (InSPyReNet, MIT), pinned to a version |
| Leonardo.Ai remove-bg | Cloud | your Leonardo.Ai API key | remove.bg's background removal, which moved to Leonardo.Ai in December 2026, asked for the alpha matte |
| Your own server | Cloud | a URL (optional bearer token) | `POST {"image": "<base64 PNG>"}`, answers `{"mask": "<base64 PNG>"}` (white = subject) or the PNG itself |

How it chooses and what it sends:
- With nothing chosen, Select Subject uses the cloud when a cloud service is set up, otherwise the device (the BiRefNet model if it's installed, else Apple Vision).
- Only the photo goes out, scaled down to the service's size (2048 px; 1024 for Replicate), to the service you picked, with your key. Keys stay in the macOS Keychain.
- If the cloud fails (offline, a bad key, no credit) Photon falls back to the device and says why: in Compose's status bar, or as a message over the photo in Photos.
- In Photos, the subject is worked out once when you make the mask (with a progress message) and kept for that photo and its framing, so slider drags and exports reuse it and never call the network. Choosing Apple Vision again goes back to Vision's subject.
- In Compose, Select ▸ Subject, the options bar's Select Subject, Select and Mask's Select Subject, the Properties panel's Select ▸ Subject / Background and Recompute all use the chosen engine; the result is frozen into the document as before.

### Views, versions and proofing

- **Before / After (Y):** side by side or split, left/right or top/bottom, zoom and pan in sync.
- **Reference View:** a fixed reference photo beside the one you're editing. Drag one from the filmstrip onto it.
- **Compare:** the current photo and a candidate; ← → step the candidate, with Swap and Make Select.
- **Survey (N):** all selected photos in a grid.
- **Virtual copies:** Photo ▸ Create Virtual Copy (⌥⌘V) adds a second, independent edit of the same photo to the filmstrip. Each copy has its own sidecar and exports as `name-copy-1`.
- **Soft proofing:** View ▸ Soft Proofing (⌥⌘P) shows how the photo will look in sRGB, Display P3, Adobe RGB or a printer's ICC profile, with Perceptual or Relative intent, paper and ink simulation, and a magenta gamut warning.

### Moving around the photo

| Do this | What it does |
| --- | --- |
| Pinch on the trackpad | Zoom in or out at the pointer |
| Twist two fingers | Rotate the view |
| Scroll / two-finger swipe | Move around when zoomed in |
| ⌥-scroll or ⌘-scroll | Zoom with a mouse wheel |
| Hold Space and drag | Hand tool, whatever tool is active |
| ⌘+ / ⌘− | Zoom in / out in Photoshop's steps |
| ⌘0 / ⌘1 | Fit on screen / 100% |
| F | Switch between Fit and 100% |
| ⇧Esc | Reset the view rotation |
| Esc | Back to Fit |
- Painting while Develop is selected starts a new *Light & Color* layer: a local adjustment, as in Lightroom.

### Adjustment layers

| Group | Layers |
| --- | --- |
| Tone | Brightness/Contrast, Levels, Curves, Exposure |
| Colour | Vibrance, Hue/Saturation (with colour ranges and Colorize), Color Balance, Black & White, Photo Filter, Channel Mixer, Selective Color, Color Lookup (in Compose: `.cube` and `.3dl` files, kept in the document) |
| Special | Invert, Posterize, Threshold, Gradient Map |
| Local develop | Light & Color: the Basic sliders as a layer |
| Fill | Solid Color |

**Filter ▸ Blur ▸ Blur Gallery** has Field Blur, Iris Blur, Tilt-Shift, Path Blur and Spin Blur: click the picture to add a pin, drag the ring round it to set its blur, Return when done. Spin Blur turns what is inside its ellipse, for wheels (⌥-drag the pin when the hub isn't in the middle); Path Blur smears along a curve you click out point by point. It stays a smart filter, so double-clicking its row brings the pins back.

**The Ruler** (I group) measures: drag for a length and an angle, ⌥-drag from an end for the angle between two lines; the options bar and the Info panel read it out. Draw it along something that should be level, then **Straighten Layer** turns the layer, or **Image ▸ Image Rotation ▸ Arbitrary…**, which opens with that angle, turns the whole canvas.

**Smart Guides** show while you move or resize a layer or draw a shape: lines where edges and centres meet, and the distances when layers are evenly spaced. It snaps to them; **View ▸ Snap To** picks what counts, and ⌃ held during a drag turns snapping off. With the Move tool, hold ⌘ over another layer to see how far away it is. **Layer ▸ Align** and **Distribute** line several layers up or space them evenly. A painted layer counts as big as what's painted on it, here and in Free Transform, and Auto-Select clicks through its empty parts.

Compose's **Image ▸ Adjustments** also has Shadows/Highlights (a smart filter, so it can be changed later), Replace Color, Match Color and Equalize. **Image ▸ Apply Image** blends a layer, the merged image or a single channel into the active layer or its mask, with Photoshop's Add and Subtract (Scale and Offset): frequency separation and luminosity masks. **Image ▸ Calculations** blends two channels into a new one: a channel (saved selection), a new document or the selection.

**Edit ▸ Sky Replacement…** in Compose finds the sky, also between branches and wires and through a room's windows, and puts in one of 13 skies drawn by Photon or your own: the gear in the sky picker adds a folder of photos. New Layers gives an editable group. Clear Blue, Wispy Blue and Soft Overcast, the first three, pass for photographs; the clouds in the others look drawn next to a real house, so use a photo of your own for those. A large pale area that could be sky or a wall is left as it is, and the dialog says so (“1 area left out: paint it with the Sky Brush if it's sky”). In a burnt-out exposure, where a white house and the sky are both pure white, check the edges: part of a wall can still be taken for sky, and the Sky Brush takes it out again.

Mask sources:
- brush strokes
- linear and radial gradients
- **Select Subject** (Apple Vision, the BiRefNet model or a cloud service: see *Select Subject: Cloud or Device*)
- luminance range
- colour range

Each mask can be inverted and has a density setting. The **±** beside each part of a mask sets whether it adds, subtracts or intersects, or inverts that part.

**Intersect Mask With** (right-click a mask or its pin, or **Select ▾**) keeps a mask only where a second one is too, as in Lightroom: the subject, but only on the left side of a gradient. It offers Select Subject, Sky, Background, People and Object, Brush, Linear and Radial Gradient, Color Range and Luminance Range. With the brush, all your strokes together are what the mask is kept within, until you pick a mask tool again.

### Remove and Generative Fill

The Remove tool (Q) works with any of these engines, picked in its options bar:

| Engine | Needs | Prompts | Notes |
| --- | --- | --- | --- |
| Content-Aware | nothing | no | Built in, no AI, offline. Best on texture: sky, grass, walls, floors |
| LaMa (on this Mac) | a one-time download of about 220 MB | no | Open-source AI removal (Apache 2.0) on your own Mac: free, private, offline |
| OpenAI / Google Gemini / fal.ai FLUX Fill | your own API key | yes | Type what to add ("a plant") or leave the prompt blank to remove |
| Custom server | a URL | yes | Your own model, e.g. a self-hosted inpainting server |

Set the engines up in **Photon ▸ Settings ▸ AI & Remove**. Keys stay in the macOS Keychain.

How engines handle your photo:
- Only the area around the selection goes to an engine. It is scaled to the engine's size, filled, and blended back into the full-resolution photo.
- Fills are saved as images in a hidden `.<photo>.photon` folder next to the photo, so they're undoable and they export.

A custom server receives `POST` JSON in this form:

```json
{ "image": "<base64 PNG>", "mask": "<base64 PNG, white = fill>", "prompt": "optional" }
```

It should reply with the image itself, or with JSON like `{ "image": "<base64>" }`.

### Other keys

| Key | What it does |
| --- | --- |
| ← / → | Previous or next photo |
| Hold `\` | See the photo before your edits |
| ⌘[ / ⌘] | Rotate 90° left / right |
| ⌘' | Grid |
| ⌘J | Duplicate layer |
| ⌘I | Invert the layer's mask |
| ⌘Z / ⇧⌘Z | Undo / redo (per photo) |
| ⌘C / ⌘V | Copy and paste settings (Develop and layers) |
| ⌥⌘S | Sync this photo's settings to the selected photos |
| ⌥⇧⌘A | Auto Sync on or off |
| ⌘E | Export |

You can double-click any slider's name to reset it. The mouse works as in Lightroom Classic too: right-click menus on photos, panels, presets, history and curve points, ⌥ for "Reset Tone" and friends, ↑ / ↓ over a slider, scrubbing the numbers, the Targeted Adjustment Tool; `docs/photos-mode-interaction-audit.md` has the list.

**Edits never touch your originals.** Everything is saved in a small `<photo>.photon.json` file next to the photo, like Lightroom's .xmp files. Masks are stored as strokes and shapes, so the files stay small.

**Export** options:
- format: JPEG, HEIC, PNG or TIFF
- quality
- resize: long edge, short edge, width, height, both, megapixels or percentage, with Don't Enlarge and resolution
- an optional file-size limit
- an optional watermark from any image you pick
- sRGB, Display P3, Adobe RGB (1998) or ProPhoto RGB, the profile embedded; PNG and TIFF in 8 or 16 bits
- file names from a template (sequence, date, custom text, dimensions…)
- output sharpening for screen, matte or glossy paper
- which metadata goes along, and removing location and people

Save them as presets, and tick several to export all of them at once, each into its own folder. Photon comes with presets for property listings (MLS, website, brochure, print) and social media; `docs/export.md` says where their sizes come from. Exports go to an `Exports` folder inside the photo folder, or to any folder you choose.

**Brackets:** Photo ▸ Stacking ▸ Auto-Stack by Capture Time… stacks a folder by the time between photos, or one stack per exposure bracket. With several stacks selected, Photo ▸ Photo Merge ▸ HDR… (⌃H) merges each of them with the last settings, in the background.

**RAW:** camera RAW files open directly. A RAW and JPEG with the same name show as one photo, and you edit the RAW. The starting look matches the camera's own JPEG.

## Keyboard shortcuts

Photos uses Lightroom Classic's Mac keys and Compose uses Photoshop's. [docs/shortcuts.md](docs/shortcuts.md) lists every one, by mode and area. Two audits say, row by row, what each key does in Photon and where a feature is missing: [docs/shortcuts-audit-lightroom.md](docs/shortcuts-audit-lightroom.md) for Photos and [docs/shortcuts-audit.md](docs/shortcuts-audit.md) for Compose (generated from the shortcut table; `PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable` refreshes it). The mouse and cursor behaviour has its own audits: [docs/photos-mode-interaction-audit.md](docs/photos-mode-interaction-audit.md) and [docs/compose-cursor-audit.md](docs/compose-cursor-audit.md).

## Optional on-device models

Nothing is downloaded unless you ask. Without either model, Select Subject uses Apple Vision and Remove uses Content-Aware fill.

| Model | Used by | Size | Install |
| --- | --- | --- | --- |
| BiRefNet_lite, Core ML (`metaclass/birefnet-lite-coreml`, MIT, pinned to one revision) | Select Subject on the device | about 95 MB | **Settings ▸ AI & Remove ▸ Download**, or `photon-cli install-subject-model` |
| LaMa, Core ML (`mlboydaisuke/LaMa-CoreML`, Apache 2.0) | Remove on the device | about 220 MB | **Settings ▸ AI & Remove**, or `photon-cli install-lama` |

Both download from Hugging Face and are compiled and checked before they're installed in `~/Library/Application Support/Photon/Models`. To use a model you already have, pass its file: `photon-cli install-subject-model MyModel.mlpackage` takes any Core ML segmentation model with one image input and a one-channel mask output, and `photon-cli install-lama LaMa.mlpackage` takes a LaMa conversion.

**Photo ▸ Enhance… (⌃⌥I)** uses two more, which come as PyTorch weights from their authors and are converted to Core ML on your Mac. `scripts/enhance-models/install.sh` downloads them from the authors' GitHub releases (checked against SHA-256), converts them in a temporary Python environment (torch 2.7, coremltools 9; needs `uv` or Python 3.10–3.12) and runs `photon-cli install-enhance-models`. Raw Details needs no model.

| Model | Used by | Download | Install |
| --- | --- | --- | --- |
| SCUNet, `scunet_color_real_psnr` (Kai Zhang et al., [cszn/SCUNet](https://github.com/cszn/SCUNet), Apache 2.0), trained for real camera noise | Enhance ▸ Denoise | 72 MB (Core ML about 36 MB) | `scripts/enhance-models/install.sh`, or `photon-cli install-enhance-models <folder of .mlpackage>` |
| SwinIR-S ×2, `002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2` (Jingyun Liang et al., [JingyunLiang/SwinIR](https://github.com/JingyunLiang/SwinIR), Apache 2.0) | Enhance ▸ Super Resolution | 17 MB (Core ML about 2 MB) | the same |

Enhance writes a new photo beside the original, as Lightroom does: `<name>-Enhanced-NR.dng` (Denoise, which includes Raw Details), `-Enhanced-RD.dng`, `-Enhanced-SR.dng` or `-Enhanced-NR-SR.dng`. RAWs (Bayer and X-Trans, as macOS decodes them) are worked on as scene-referred linear data and saved as a linear DNG (16-bit float) that opens as a RAW again, with the original's develop settings (Denoise sets manual Noise Reduction to 0), rating, label and keywords; Create Stack stacks it with the original, the new photo on top. A JPEG, TIFF, HEIC or PNG takes only Super Resolution and becomes a 16-bit `-Enhanced-SR.tif`. Denoise of a 24-megapixel RAW takes about 20 seconds on an M3 Pro (Neural Engine and GPU together); Super Resolution about a minute.

## Use it from an AI agent

Photon can be driven by an AI agent through `photon-mcp`, a [Model Context Protocol](https://modelcontextprotocol.io) server, or through `photon-cli`, whose commands print JSON. Both run the same operations.

Every edit goes into the photo's `<photo>.photon.json` sidecar, like an edit made in the app, so it stays non-destructive.

No command writes over an original: an `out` that is the photo itself, a camera RAW or a photo with edits of its own is refused. Several commands on one photo or document (two terminals, two agents) take turns, and edits saved in the app while a command runs are kept; if both changed the same setting, the command says so and saves nothing. A sidecar or library file that can't be read whole (damaged, or from a newer Photon) is copied to `….bak` before a new one is saved.

If Photon is open, an agent's edits show up there as they're saved, even on the photo you're looking at:
- Each outside change is one step you can undo with ⌘Z.
- If you change a photo in the app at the same moment, your own change wins.

### Register the MCP server

`photon-mcp` is a stdio server with no arguments. `scripts/build-app.sh` puts it (and `photon-cli`) inside the app; to use a build instead, run `swift build -c release --product photon-mcp` and use `.build/release/photon-mcp` in place of the app path below.

Claude Code:

```bash
claude mcp add photon -- /Applications/Photon.app/Contents/MacOS/photon-mcp
```

Claude Desktop, Cursor and most other clients take a JSON entry (for Claude Desktop, in `~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "photon": { "command": "/Applications/Photon.app/Contents/MacOS/photon-mcp" }
  }
}
```

The server describes each of its tools itself, so the client lists them once it's connected. `photon-cli` needs no setup:

```bash
.build/release/photon-cli list ~/Pictures/Shoot
.build/release/photon-cli export ~/Pictures/Shoot --format jpeg --long-edge 2048 --max-kb 1500
```

### Tools

| MCP tool | `photon-cli` command | What it does |
| --- | --- | --- |
| `list_photos` | `list <folder>` | Photos in a folder (RAW+JPEG pairs as one, virtual copies included), with which have edits |
| `photon_import` | `import <folder or photos> [--to <dest>] [--only names] [--subfolders] [--by-date] [--with-jpeg] [--allow-duplicates] [--dry-run]` | Lightroom's Import. Without `--to`, lists what would be imported (RAW+JPEG pairs as one, the RAW edited). With it, copies them there: the RAW only unless `--with-jpeg`, into `yyyy/yyyy-mm-dd` with `--by-date`, skipping files already there; the source is only read |
| `photo_info` | `info <photo>` | Sizes, camera details, a RAW's as-shot white balance, copies, snapshots, layers and the current settings |
| `get_settings` / `set_settings` | `get-settings <photo>` / `set-settings <photo> [json] [--set key=value] [--curve rgb=x,y;…]` | Read or change Develop settings: Basic (with presence, white balance, profile, treatment), Tone Curve, HSL / Color, Point Color, Color Grading, Detail, Calibration, Lens Corrections, Effects, transform, crop, layers |
| `list_layer_kinds` | `kinds` | Every adjustment layer kind with its default values |
| `add_layer` / `update_layer` / `remove_layer` | `add-layer <photo> <kind>`, `update-layer`, `remove-layer` | Adjustment layers with masks, opacity and blend modes |
| `auto_white_balance` | `auto-wb <photo> [--mode auto\|asShot\|daylight…] [--at x,y]` | White balance: Auto, As Shot, a light source (RAW), or neutral at a point. RAWs get Kelvin |
| `auto_tone` | `auto-tone <photo>` | The Basic panel's Auto: exposure, contrast, highlights, shadows, whites, blacks |
| `histogram` | `histogram <photo> [--view original] [--proof srgb\|p3\|adobe\|profile.icc]` | Clipping, luminance percentiles and means, so an agent can judge exposure; with a proof, the share of pixels out of gamut |
| `add_color_swatch` / `remove_color_swatch` | `add-swatch <photo> --at x,y [--hue-shift n]` / `remove-swatch <photo> <n>` | Point Color: pick a colour on the photo and shift the colours near it |
| `detect_people` | `people <photo>` | The people the people mask finds, numbered left to right, with their boxes |
| `list_presets` / `apply_preset` | `presets [photo]` / `apply-preset <photo> <name>` | Built-in and user presets, with the groups each sets |
| `save_preset` / `delete_preset` | `save-preset <photo> <name> [--group light …]` / `delete-preset <name>` | Save a photo's look as a preset; delete user presets (built-ins stay) |
| `straighten` | `straighten <photo> --guide x1,y1,x2,y2 …` | Upright with guides |
| `photon_upright` | `upright <photos…> off\|auto\|level\|vertical\|full\|guided\|update [--keep-crop] [--constrain-crop true\|false]` | Transform's Upright: straightens each photo by its own lines, or says it found none |
| `photon_quick_develop` | `quick-develop <photos…> --change exposure=+0.33 shadows=+20` | Quick Develop: moves each photo from where it is; also `--wb`, `--treatment`, `--ratio`, `--auto-tone` |
| `photon_auto_sync` | `auto-sync <photos…> --set exposure=0.3` | Auto Sync: one change on several photos, everything else on each stays |
| `rotate` | `rotate <photo> cw\|ccw` | Turn 90° |
| `list_engines` / `remove_object` | `engines` / `remove <photo> --rect x,y,w,h [--engine id]` | Remove things with Content-Aware, LaMa or a cloud engine |
| `list_subject_engines` | `subject-engines` | Select Subject's engines (vision, model, fal, replicate, leonardo, custom), which are ready, the Cloud / Device setting and what `auto` uses now |
| `subject_mask` | `subject-mask <photo> [--engine auto\|cloud\|device\|vision\|model\|fal\|…] [--out mask.png]` | Runs Select Subject on the photo and keeps the result for it, so its subject and background masks and exports use it |
| `photon_enhance` | `enhance <photo> [--denoise 50] [--raw-details] [--super-resolution] [--stack] [--out file]` | Photo ▸ Enhance…: a denoised / Raw Details / 2× Super Resolution copy beside the photo (`-Enhanced-NR.dng` …), with its settings, stacked on request. Denoise 50 when nothing is named |
| `photon_install_enhance_models` | `install-enhance-models [folder or .mlpackage] [--kind denoise\|super-resolution]` | Installs Enhance's converted Core ML models; without a path, says what's installed and how to get them |
| `render_preview` | `render <photo> [--view edited\|original\|guides] [--long-edge 1024] [--proof p3 --gamut-warning] [--out file]` | An image of the result, so the agent can look at it, optionally soft-proofed |
| `export` | `export <photos or folder>` | Full-quality export, same options as above. A file already there with the same name is kept and the new one numbered (`--existing rename`, the default; or `replace`, `skip`) |
| `list_copies` / `create_copy` / `remove_copy` | `copies <photo>` / `create-copy <photo> [--from original]` / `remove-copy <photo.copy-N>` | Virtual copies; every tool takes a copy's id (`photo.jpg.copy-1`) as the photo |
| `list_snapshots` / `create_snapshot` / `apply_snapshot` / `delete_snapshot` | `snapshots`, `create-snapshot <photo> [name]`, `apply-snapshot <photo> <name>`, `delete-snapshot` | Named versions of all settings, kept in the sidecar |
| `reset` | `reset <photo>` | Remove all edits; a sidecar that holds snapshots stays, with default settings |
| `sync_settings` | `sync-settings <from> <to…> [--group light …]` | Copy, Paste and Sync Settings: one photo's develop settings onto others, all or some groups; Upright is worked out for each |
| `crop_photo` | `crop <photo> [4:5] [--rect x,y,w,h] [--swap] [--reset]` | Crop to a shape, a rectangle, or portrait ↔ landscape |
| `auto_straighten` | `auto-straighten <photo> [--line x1,y1,x2,y2]` | Level the photo from its own edges, or from a line |
| `retouch_photo` | `retouch <photo> --stroke '{"points": [[0.4,0.5]], "size": 0.03}' [--tool clone --source x,y]` | Healing Brush and Clone Stamp strokes on a Retouch layer |
| `arrange_layer` | `arrange-layer <photo> <layer> up\|down\|top\|bottom\|duplicate\|duplicate-inverted` | Reorder or copy adjustment layers |
| `update_snapshot` / `update_preset` | `update-snapshot <photo> <snapshot> [name] [--current-settings]` / `update-preset <preset> [name] [--from-photo p] [--export-to file]` | Rename or update a snapshot or preset; export a preset |
| `photon_rate` / `photon_flag` / `photon_label` / `photon_keywords` | `rate`, `flag`, `label`, `keywords <photos…> <value>` | Stars, flags, colour labels and keywords; `list` filters by them |
| `photon_auto_stack` | `auto-stack <folder> [--by time\|bracket] [--seconds 60] [--keep-stacks] [--dry-run]` | Photo ▸ Stacking ▸ Auto-Stack by Capture Time: by the time between photos, or one stack per exposure bracket |
| `photon_merge_stacks` | `merge-stacks <folder or photos…> [--deghost low] [--again]` | Photo Merge ▸ HDR on many stacks, one after another, each result on top of its stack; what's merged already is skipped |
| `photon_export_presets` | `export-presets [list\|show\|save\|rename\|remove\|import\|export] [name] [--from preset] [--set '{…}'] [--subfolder MLS]` | The Export dialog's presets; `export --preset` uses them, several at once |
| `photon_stack` / `photon_quick_collection` / `photon_quick_collection_all` | `stack`, `quick-collection`, `quick-collection-all <folder> list\|save\|clear` | Stacks and the Quick Collection |
| `photon_sort` / `photon_before` / `preset_group` | `sort <folder>`, `before <photo>`, `preset-group` | The folder's order, the Before state, preset folders |
| `photon_trash_photos` | `trash-photos <photos…> [--confirm]` | Move photos to the Trash with everything that's theirs. Without `--confirm`, says what would go |
| `reset_group` | `reset-group <photo> <group>` | Reset one Develop group (tone, presence, whiteBalance, hue, saturation, luminance, bwMix, sharpening, noiseReduction, vignette, grain, region), like Lightroom's ⌥-click on its label |
| `targeted_adjust` | `target-adjust <photo> <kind> --at x,y --amount n` | Lightroom's Targeted Adjustment Tool: the tone curve region (toneCurve) or HSL / B&W Mix bands (hue, saturation, luminance, bwMix) of what's at that point move by `amount` |
| `photon_collection` | `collection list\|create\|add\|remove\|rename\|duplicate\|move\|delete\|set-target\|show\|locate\|remove-missing [name] [photos…] [--set S] [--kind set] [--to N]` | Lightroom's collections and collection sets, the same ones as the app's Collections panel (kept in the library folder's `collections.json`, never in photo folders). `set-target` makes B add to it (`quick` for the Quick Collection). `locate --to <file or folder>` finds photos moved in the Finder |
| `photon_keyword_list` | `keyword-list list\|create\|edit\|move\|delete\|show\|purge\|import\|export [name] [--to New] [--inside Parent] [--synonyms "a, b"] [--export false] [--file keywords.txt]` | Lightroom's Keyword List: nesting, synonyms and export options, how many photos have each; renaming or deleting one changes every photo that has it. Import and Export use Lightroom's text file |
| `photon_smart_collection` | `smart-collection list\|create\|edit\|show\|export\|import [name] [--rules "rating >= 4; keywords contains beach"] [--match all\|any\|none] [--folder F] [--file x.lrsmcol]` | Smart collections: rules on one line (or `--rules-json`), groups as `any(…)`; `show` lists the matching photos in every folder the library knows; `export`/`import` use Lightroom's `.lrsmcol` (or Photon's JSON) |
| `photon_photo_merge` | `photo-merge hdr\|pano\|hdr-pano <photos…> [--deghost none\|low\|medium\|high] [--auto-align false] [--auto-settings false] [--create-stack] [--projection auto\|spherical\|cylindrical\|perspective] [--boundary-warp 0–100] [--fill-edges] [--auto-crop false] [--output file.dng] [--preview file.jpg]` | Photo ▸ Photo Merge: an HDR, panorama or HDR panorama as a 16-bit floating-point linear DNG beside the first photo (`<first>-HDR.dng`, `-Pano.dng`, `-HDR-Pano.dng`) that develops like a RAW with Exposure ±10 EV; Auto Settings (Auto Tone) and Auto Crop go in its sidecar, Create Stack stacks the sources under it |
| `photon_photo_merge_test_set` | `photo-merge-test-set bracket\|pano <photo or synthetic> <folder> [--evs -2,0,2] [--frames 6] …` | Makes Photo Merge test sets from one photo (or a drawn scene): brackets with clipping, noise, a handheld shift and a moving ball; panorama frames from a rotating camera |

`photon-cli <command> --help` shows each command's options; it can go at the end of a command already typed, and then only the help is shown.

Coordinates are fractions from 0 to 1, measured from the top-left corner:

- **`remove_object` and the white-balance point** use the edited view, as `render_preview` shows it.
- **Guides for `straighten`** use the `guides` view: the whole photo, upright, before transform and crop.
- **Masks** use the photo before crop.

For example:

```bash
photon-cli set-settings photo.jpg --set exposure=0.3 --set shadows=20
photon-cli set-settings photo.jpg --set saturation.blue=-30 --set sharpen=40 --set noise=20
photon-cli set-settings photo.jpg --set clarity=15 --set distortion=8 --set vignette=-20 --set grain=10
photon-cli apply-preset photo.jpg "Soft Matte"
photon-cli set-settings photo.jpg --curve "rgb=0,0;64,50;192,210;255,255" --set grading.shadows.hue=210 --set grading.shadows.saturation=25
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.3}' --mask sky
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.4}' --mask subject
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.4}' --mask subject --subject-engine cloud
photon-cli add-layer photo.jpg develop --params '{"exposure": -0.5}' --mask linear:0,0,0,0.45
photon-cli remove photo.jpg --rect 0.62,0.70,0.08,0.12
photon-cli render photo.jpg --out preview.jpg
photon-cli import /Volumes/Untitled/DCIM --subfolders                       # what's on the card
photon-cli import /Volumes/Untitled/DCIM --subfolders --to ~/Pictures/Shoots --by-date
photon-cli import /Volumes/Untitled/DCIM/100MSDCF --only DSC09305 --to ~/Pictures/Picks --with-jpeg
photon-cli photo-merge hdr DSC0101.ARW DSC0102.ARW DSC0103.ARW --deghost low --create-stack
photon-cli auto-stack ~/Pictures/Listing --by bracket                       # a listing: brackets to stacks,
photon-cli merge-stacks ~/Pictures/Listing                                  # each merged to HDR,
photon-cli export ~/Pictures/Listing --preset "MLS and Portals (2048 px)" --preset "Print, Full Size" --name-template "{text}-{seq:2}" --name-text 12-Maple-St
photon-cli photo-merge pano DSC0201.ARW DSC0202.ARW DSC0203.ARW --projection cylindrical --boundary-warp 50
```

Short keys for `--set`:
- **HSL / Color:** `saturation.blue`, `hue.orange` or `luminance.aqua`, or the long form `hsl.saturation.blue`. The bands are red, orange, yellow, green, aqua, blue, purple and magenta.
- **Detail:** `sharpen` (amount, 0–150), `sharpenRadius` (0.5–3), `sharpenDetail`, `sharpenMasking`, `noise` (luminance noise) and `colorNoise`. The last four run 0–100.
- **Presence:** `texture`, `clarity` and `dehaze`, ±100.
- **White balance, profile and treatment:**
  - `kelvin` (2,000–50,000) and `kelvinTint` (±150) set a RAW's absolute white balance. JPEG, HEIC and PNG photos use the relative `temperature` and `tint`.
  - `profile` is one of `color`, `neutral`, `vivid`, `landscape`, `portrait` or a monochrome look, and `profileAmount` runs 0–200.
  - `monochrome` turns Black & White on and off. `mix.<band>` sets the B&W mix, ±100.
- **Tone Curve:** `curve.highlights`, `curve.lights`, `curve.darks` and `curve.shadows` run ±100. The splits (`shadowSplit`, `midSplit`, `highlightSplit`) run 0–100 and stay in that order. `--curve red=0,10;255,245` sets a point curve for `rgb`, `red`, `green` or `blue`, with values 0–255.
- **Color Grading:** each wheel (`shadows`, `midtones`, `highlights` or `global`) has a hue (0–360), saturation (0–100) and luminance (±100), written like `grading.shadows.hue`. `blending` runs 0–100 and `balance` ±100.
- **Calibration:** `shadowsTint`, `redHue`, `redSaturation`, `greenHue`, `greenSaturation`, `blueHue` and `blueSaturation`, each ±100.
- **Point Color:** add swatches with `add-swatch`. Change one with `pointColor.swatches.<n>.hueShift`, `saturationShift` or `luminanceShift` (±100), or `range` (0–100).
- **Lens Corrections:**
  - `lensProfile` and `defringe` (removes chromatic aberration) are true or false. The lens profile only applies to RAW files whose decoder has one; `info` says whether it does.
  - `distortion` and `vignetting` run ±100, and `vignettingMidpoint` 0–100.
- **Effects:**
  - The post-crop vignette: `vignette` (amount) and `vignetteRoundness` run ±100. `vignetteMidpoint`, `vignetteFeather` and `vignetteHighlights` run 0–100.
  - Grain: `grain` (amount), `grainSize` and `grainRoughness`, each 0–100.
  - `vignetting` is the lens correction; `vignette` is this creative effect.

Mask specs are written like this:
- `subject`, `sky` or `background` (AI). `subject` and `background` use Select Subject's engine: `--subject-engine` (MCP: `subject_engine`) is `auto` (Photon's setting; a subject already worked out for the photo is reused), `cloud`, `device` or one engine id. A cloud engine that fails falls back to the device, and the result's `subjectNote` says why.
- `people`: everyone. `people:0,2` picks people by their number from `people <photo>`. `people:face+hair` or `people:1:eyes+teeth` picks parts: `body`, `face`, `skin`, `hair`, `eyebrows`, `eyes`, `lips`, `teeth` or `clothes`.
- `object:x,y,w,h`: the main object inside that box (AI)
- `linear:x1,y1,x2,y2`
- `radial:cx,cy,rx,ry[,feather]`
- `luminance:lo,hi[,feather]`
- `color:r,g,b[,range]`

Put `-` in front of a spec to subtract it, `&` to intersect (keep only what's in it too) or `!` for everything but it. Quote them for the shell: `--mask subject --mask '&linear:0,0,0.6,0'`. `&brush` specs one after the other are one brush.

### Compose documents

`photon-cli doc …` and the `photon_doc_*` MCP tools work on `.photon` documents: a canvas with a stack of layers. Each change saves `document.json` and a fresh `preview.jpg`, so a document open in Photon reloads with it. Name a layer by its id, its exact name, or `#n` in Layers-panel order (`#1` is the top row, and a group's layers follow it). `photon-cli doc --help` lists every command.

| MCP tool | `photon-cli doc` command | What it does |
| --- | --- | --- |
| `photon_doc_new` | `doc new <out.photon> --width W --height H [--background white\|black\|transparent\|#hex] [--ppi n]`, or `doc new --from <photo>` | A blank document (or a preset), or one made from a photo with its edits |
| `photon_doc_info` | `doc info <doc> [layer]` | The canvas and layer tree as JSON; with a layer, all of it (develop settings included) |
| `photon_doc_add_layer` | `doc add-layer <doc> --image <file> \| --adjustment <kind> [--json params] \| --fill <#hex> \| --paint \| --group \| --text "…" [--font name --size pt --color #hex --at x,y \| --box x,y,w,h --align left\|center\|right] \| --shape rect\|ellipse\|polygon\|line:x,y,w,h [--fill #hex\|none --stroke #hex,width,align --radius r --sides n --weight px] [--name n] [--above <layer>] [--in-group <group>] [--clipped]` | Add a layer, named and masked as the app makes them ("Curves 1", "Color Fill 1" with a white mask, "Layer 1", "Group 1"). Text sizes are points at the document's ppi; `--at` is the text's top-left corner. Shapes are live shapes in canvas px; a line runs from x,y to x+w,y+h |
| `photon_doc_set` | `doc set <doc> <layer> key=value…` | `name`, `visible`, `opacity`, `fill`, `blend`, `clipped`, `transform.x/y/scaleX/scaleY/rotation`, locks, mask switches, `text.content/size/font/color/tracking/leading/align` (text layers), `shape.fill/stroke/radius` (shape layers), `params.<field>` (adjustments) and `develop.<setting>` (image layers, same keys as `set-settings`) |
| `photon_doc_paint` | `doc paint <doc> <layer> stroke x1,y1,x2,y2,… [--color #hex --size px --hardness 0-100 --opacity --erase]`, `doc paint <doc> <layer> fill <area> [--color #hex]` | Brush strokes and fills on a pixel layer, canvas px. The area is `all`, `selection:<path>` or a path, or mask specs as fractions of the layer |
| `photon_doc_transform` | `doc transform <doc> <layer> distort x1,y1,…,x4,y4 \| skew h[,v] \| perspective top\|bottom\|left\|right,px \| none` | Free Transform's Distort (the corners, top-left first, canvas px), Skew (degrees) and Perspective (that side narrows by px at each end). `doc info` lists a distorted layer's corners |
| `photon_doc_mask` | `doc mask <doc> <layer> <words…>` | A layer mask. New: `reveal`, `hide`, `selection:<path>` (reveal inside a canvas-px shape; `-selection:` subtracts) or the mask specs below, as fractions of the layer's own content. Then, or on the mask it has: `enable`, `disable`, `link`, `unlink`, `invert`, `density=0.5`, `feather=4` (px), `apply` (bake it into a pixel layer) or `delete` |
| `photon_doc_vector_mask` | `doc vector-mask <doc> <layer> <path> \| reveal \| hide \| none [--linked false] [--feather px]` | A vector mask from a path in canvas px (see paths below) |
| `photon_doc_clip` | `doc clip <doc> <layer> [on\|off]` | Clipping mask (⌥⌘G): `on` clips to the layer below, `off` releases it and the clipped layers above it; toggles without a state |
| `photon_doc_path` | `doc path <doc> list`, `doc path <doc> add <name> <path> [--replace]`, `doc path <doc> delete <name>` | The Paths panel: saved paths in canvas px (`work` is the Work Path), listed with bounds and SVG path data |
| `photon_doc_arrange` | `doc move-layer <doc> <layer> --above <l> \| --below <l> \| --top \| --bottom \| --into <group>`, `doc arrange <doc> forward\|backward\|front\|back <layer>`, `doc group`, `doc ungroup`, `doc delete-layer`, `doc duplicate-layer` | Reorder (⌘] ⌘[ ⇧⌘] ⇧⌘[ too), group, ungroup, delete and duplicate, with the Layers panel's rules |
| `photon_doc_selection` | `doc selection <doc> save <name> <specs…> [--modify feather=4 …] [--op add]`, `list`, `delete`, `work-path` | Selections, saved in the document: shapes, Magic Wand (`wand:x,y,32`), Quick Selection, `color:#hex`, `subject`, `sky`, a layer's pixels, painted with `brush:`… combined with `-` and `&`. Every `selection` argument and `doc mask selection:` take them, or `saved:<name>` |
| `photon_doc_area` | `doc area <doc> <layer> copy-to-layer\|cut-to-layer\|clear\|mask-reveal\|mask-hide\|fill\|stroke\|bucket <specs…>` | What a selection does to a layer: ⌘J, ⇧⌘J, Delete, painting its mask, Fill, Stroke, Paint Bucket |
| `photon_doc_refine_mask` | `doc refine-mask <doc> <layer> radius=10 … [--selection specs] [--output new-layer …] [--decontaminate 50]` | Select and Mask, with all its outputs |
| `photon_doc_retouch` / `photon_doc_dodge_burn` | `doc retouch <doc> spot-healing\|healing\|clone\|remove\|red-eye <points>`, `doc dodge-burn <doc> dodge\|burn\|sponge <points>` | The healing tools and Remove, Dodge, Burn and Sponge, on layers of their own |
| `photon_doc_patch` / `photon_doc_content_aware_move` / `photon_doc_content_aware_scale` / `photon_doc_content_aware_fill` | `doc patch`, `doc content-aware-move <doc> --selection s --by dx,dy`, `doc content-aware-scale <doc> <layer> --width-percent 70`, `doc content-aware-fill` | Patch, Content-Aware Move and Extend, Scale and Fill |
| `photon_doc_crop` / `photon_doc_merge` / `photon_doc_auto` | `doc crop <doc> --rect x,y,w,h \| --ratio 16:9 \| --size 8.5x11in --resolution 300 \| --preset name \| --corners x1,y1,…,x4,y4 [--angle n \| --straighten x1,y1,x2,y2] [--delete-pixels] [--fill content-aware]`, `doc merge <doc> down\|visible\|stamp\|flatten`, `doc auto <doc> tone\|contrast\|color` | Crop, Perspective Crop (`--corners`), Trim, Reveal All; the merges; Auto Tone, Contrast and Color |
| `photon_doc_style` / `photon_doc_filter` / `photon_doc_liquify` / `photon_doc_lens_profiles` | `doc style`, `doc filter`, `doc liquify`, `doc lens-profiles` | Layer styles, smart filters (Photoshop's Filter menu: Blur, Distort, Noise, Pixelate, Render, Sharpen, Stylize, Other), Liquify, lens profiles. Box Blur, Motion Blur and Mosaic saved by earlier versions keep the look they had; `set <n> exact=on` gives them today's exact measure |
| `photon_doc_warp` / `photon_doc_puppet_warp` | `doc warp`, `doc puppet-warp` | Warp, Warp Text, Split Warp, Puppet Warp |
| `photon_doc_type` | `doc type <doc> <layer> style\|to-paragraph\|to-point\|work-path\|to-shape` | Style part of a text, and the Type menu's conversions |
| `photon_doc_pixel_brush` / `photon_doc_move_pixels` / `photon_doc_fade` | `doc pixel-brush`, `doc move-pixels`, `doc fade` | Blur, Sharpen, Smudge and Mixer Brush; moving selected pixels; Edit ▸ Fade |
| `photon_doc_copy` / `photon_doc_save_as` | `doc copy <doc> [to] [--layer l] [--selection s] [--into s]`, `doc save-as <doc> <out> [--merged]` | Copy and paste pixels between documents, Paste Into; Save As |
| `photon_doc_smart_object` / `photon_doc_place_linked` / `photon_doc_linked` / `photon_doc_relink` / `photon_doc_embed` | `doc smart-object`, `doc place-linked`, `doc linked`, `doc relink`, `doc embed` | Smart objects, nested and linked |
| `photon_doc_library` / `photon_doc_patterns` / `photon_doc_shapes` / `photon_doc_define_shape` / `photon_doc_custom_shape` | `doc library style\|gradient\|pattern\|shape`, `doc patterns`, `doc shapes`, `doc define-shape`, `doc custom-shape` | Saved styles, gradients, patterns and shapes |
| `photon_doc_link_layers` / `photon_doc_rasterize` / `photon_doc_blend_modes` | `doc link-layers`, `doc rasterize`, `doc blend-modes` | Linked layers, Layer ▸ Rasterize, the blend modes |
| `photon_doc_artboard` / `photon_doc_slice` / `photon_doc_guides` / `photon_doc_save_for_web` | `doc artboard`, `doc slice`, `doc guides`, `doc save-for-web` | Artboards, slices, guides, Save for Web |
| `photon_doc_mode` / `photon_doc_convert_profile` / `photon_doc_assign_profile` / `photon_doc_sample_color` | `doc mode`, `doc convert-profile`, `doc assign-profile`, `doc sample-color <doc> x,y` | Bit depth and profiles; the colour at a point |
| `photon_doc_frame` | `doc frame add\|place\|set\|fill\|fit\|clear\|from-layers\|convert\|remove\|list <doc> [layer] [--rect x,y,w,h --shape ellipse --file photo.jpg]` | Photoshop's Frame tool: a photo shown through a rectangle, an ellipse or a shape's outline, and swapped for another in its place |
| `photon_doc_note` / `photon_doc_count` | `doc note add\|set\|delete\|clear\|list <doc> [n] [--at x,y --text … --author … --color #rrggbb]`, `doc count add\|move\|delete\|clear\|add-group\|set-group\|delete-group\|list <doc> [x,y/x,y…] [--group …]` | Photoshop's Note and Count tools: remarks pinned to a spot, and numbered markers in groups. They're kept in the document and never export |
| `photon_doc_layer_comp` | `doc comp add\|apply\|update\|set\|list\|export… <doc> [comp] [--parts visibility,position,appearance] [--folder out --format jpg\|png\|tif\|psd\|pdf]` | Window ▸ Layer Comps: saved versions of the layers, and a file or PDF page per comp |
| `photon_doc_crop_straighten` | `doc crop-straighten <scan.jpg or scan.photon> [folder] [--selection s] [--layer l] [--find]` | File ▸ Automate ▸ Crop and Straighten Photos: prints scanned together become a straightened document each |
| `photon_doc_contact_sheet` | `doc contact-sheet <doc> <photos or folders…> [--columns 5] [--rows 6] [--width 8 --height 10 --units in] [--rotate] [--layers]` | File ▸ Automate ▸ Contact Sheet II: thumbnails with file names, a document per page |
| `photon_doc_export_psd` / `photon_doc_import_psd` / `photon_doc_action` | `doc export-psd`, `doc import-psd`, `doc action` | Layered Photoshop files; Actions and batches |
| `photon_doc_canvas` | `doc canvas-size <doc> --width --height [--anchor]`, `doc image-size <doc> --width \| --height \| --percent`, `doc rotate <doc> cw\|ccw\|180\|flip-h\|flip-v\|degrees` | Canvas Size, Image Size and Image Rotation |
| `photon_doc_align` | `doc align <doc> <layers> --align left\|horizontal-centers\|right\|top\|vertical-centers\|bottom [--to canvas]`, or `--distribute <edge>\|horizontally\|vertically` | Layer ▸ Align and Distribute |
| `photon_doc_measure` | `doc measure <doc> x1,y1,x2,y2[,x3,y3] [--straighten <layer>]` | The Ruler tool: length and angle, and Straighten Layer |
| `photon_doc_color_lookup` | `doc color-lookup <doc> <file.cube\|.3dl> [--layer l] [--data-order rgb\|bgr] [--table-order rgb\|bgr] [--dither false]` | A Color Lookup layer from a LUT file (copied into the document), or changes one |
| `photon_doc_shadows_highlights` | `doc shadows-highlights <doc> <layer> [--shadows 35 --shadow-tone 50 --shadow-radius 30] [--highlights …] [--color 20] [--midtone 0] [--black-clip --white-clip]` | Shadows/Highlights as a smart filter; again on the same layer changes it |
| `photon_doc_replace_color` | `doc replace-color <doc> <layer> --color #hex \| --at x,y [--fuzziness 40] [--hue --saturation --lightness] [--rasterize]` | Replace Color on a pixel layer |
| `photon_doc_match_color` | `doc match-color <doc> <layer> [source] [--source-layer l] [--luminance 100 --intensity 100 --fade 0] [--neutralize] [--save-statistics f \| --load-statistics f]` | Match Color with another document, a photo, or a layer of either (`self` for this document) |
| `photon_doc_equalize` | `doc equalize <doc> <layer> [--selection <path> [--whole]]` | Equalize |
| `photon_doc_apply_image` | `doc apply-image <doc> <layer> [source layer] [--source other.photon] [--channel rgb\|red\|green\|blue\|transparency\|mask\|<saved selection>] [--invert] [--blending multiply\|…\|add\|subtract] [--opacity 100] [--scale 1 --offset 0] [--preserve-transparency] [--target pixels\|mask] [--mask-layer l --mask-channel c --mask-invert]` | Apply Image: a layer, the merged image or a channel blended into a layer's pixels or its mask (frequency separation, luminosity masks) |
| `photon_doc_calculations` | `doc calculations <doc> [channel1] [channel2] [--layer1 l] [--layer2 l] [--source1 other.photon] [--source2 other.photon] [--invert1] [--invert2] [--blending multiply\|…\|add\|subtract] [--opacity 100] [--scale 1 --offset 0] [--mask-layer l --mask-channel c --mask-invert] [--name n \| --out new.photon]` | Calculations: two channels blended into a new channel, or a new document |
| `photon_skies` | `skies [--import <files or folder>] [--folder name] [--remove <sky>]` | Lists the skies, adds your own (the originals are only read), or moves one of them to the Trash |
| `photon_doc_sky_replace` | `doc sky-replace <doc> <sky \| image file> [--shift-edge --fade-edge] [--brightness --temperature --scale --flip --move dx,dy] [--lighting-mode multiply\|screen --foreground-lighting --edge-lighting --color] [--output new-layers\|duplicate-layer] [--brush add:x,y,…@size] [--mask-out f.png]` | Sky Replacement |
| `photon_doc_render` | `doc render <doc> [--size 1024] [--out file]` | An image of the composite, to look at |
| `photon_doc_export` | `doc export <doc> [--out file] [--format jpeg\|png\|tiff\|heic] [--quality q] [--size n] [--max-kb n] [--color-profile displayP3] [--bit-depth 16] [--existing replace]` | The flattened document, as Export As does. A file already there is kept and the new one numbered |

```bash
photon-cli doc new poster.photon --width 1080 --height 1350 --background "#101418"
photon-cli doc add-layer poster.photon --image photo.jpg
photon-cli doc set poster.photon "#1" transform.scaleX=0.8 transform.scaleY=0.8 develop.exposure=0.3
photon-cli doc add-layer poster.photon --adjustment curves --above "#1"
photon-cli doc mask poster.photon "Curves 1" subject --invert
photon-cli doc path poster.photon add Frame rect:90,90,900,1170,24
photon-cli doc vector-mask poster.photon "#2" path:Frame
photon-cli doc add-layer poster.photon --fill "#ff6a00" --above "#2" --name Tint --clipped
photon-cli doc mask poster.photon Tint selection:ellipse:200,300,680,680 feather=30
photon-cli doc add-layer poster.photon --text "SUMMER" --font HelveticaNeue-Bold --size 24 --color "#ffffff" --at 90,1180
photon-cli doc add-layer poster.photon --shape rect:90,1150,900,4 --fill "#ffffff"
photon-cli doc transform poster.photon "#3" perspective top,60
photon-cli doc render poster.photon --out poster-preview.jpg
```

Paths (for `doc path add`, `doc vector-mask` and `selection:` masks) are in canvas px, or fractions of the canvas with `--units fraction`:

- `rect:x,y,w,h[,radius]`, `ellipse:x,y,w,h`, `polygon:x1,y1,x2,y2,…`, or points like `10,10 90,10 50,80`
- `svg:<d>` or bare SVG path data: `M L H V C S Q Z`, absolute and relative (`doc path list` gives paths back in this form)
- `path:<name>`: a saved path (`path:work` for the Work Path)

Masks stay where they are on the canvas when they are linked or unlinked: a linked mask lives in the layer's own space and moves with it, an unlinked one stays put. A layer clipped to an adjustment or fill layer shows only where that layer's mask reveals.

[docs/cli-parity.md](docs/cli-parity.md) lists every command of the app with its tool, and what is left out and why.

AI masks (subject, sky, people…) are saved as recipes; the app works them out and freezes them when it opens the document.

Presets are the same files the app's Presets panel uses (`~/Library/Application Support/Photon/Presets`, or the folder in `PHOTON_PRESETS_DIR`).

Cloud Remove and Select Subject engines use the keys and settings from **Photon ▸ Settings**. The first time a tool reads a key, macOS asks whether it may use the Keychain item. `photon-cli install-subject-model [model.mlpackage]` installs the BiRefNet model (or your own) for on-device Select Subject.

## Project layout

One Swift package (`Package.swift`), no dependencies:

| Path | What's there |
| --- | --- |
| `Sources/PhotonCore/` | Everything that can be tested without a window: the develop pipeline, adjustment layers and masks, the `.photon` document model and renderer, PSD import and export, selections, paths, type, warps, AI mask and engine plumbing, export, sidecars, and both shortcut tables |
| `Sources/Photon/` | The SwiftUI app. `Lightroom/` and `Library/` are Photos mode; `Photoshop/` is Compose, one folder per area (Layers, Masks, Selection, Paint, Type, Filters, PSD…); the files at the top are the shared window, panels and develop sections |
| `Sources/PhotonAgent/` | The operations `photon-cli` and `photon-mcp` share: one file per feature, each registering its MCP tools and CLI commands |
| `Sources/photon-cli/`, `Sources/photon-mcp/` | The two thin executables |
| `Tests/PhotonCoreTests/`, `Tests/PhotonAgentTests/` | Swift Testing suites for the two libraries |
| `Resources/` | `Info.plist` and the icon artwork |
| `scripts/` | `build-app.sh`, `release.sh`, `test-exfat.sh` and the icon generators |
| `docs/` | Shortcut lists and audits, screenshots, and `superpowers/` (the design specs and the plans each feature was built from) |

How the pieces fit:
- **Pipeline:** Core Image throughout, with custom Metal kernels (compiled at run time from source in `PhotonCore`) for tone, perspective warp, every adjustment layer and mask algebra. The preview and the export run the same code.
- **Edits are files:** a photo's develop settings, layers and library metadata live in `<photo>.photon.json` beside it; a Compose document is a `.photon` package holding `document.json`, its bitmaps and a preview. The app, the CLI and the MCP server read and write the same files, and the app reloads when they change.
- **The test harness:** the app accepts `--harness` flags that open photos or documents, run commands and save a snapshot of the window, so features can be checked without anyone at the screen. [CONTRIBUTING.md](CONTRIBUTING.md) explains it.

## Status and known gaps

Photon is young and hasn't had outside testers yet. What's known to be missing or rough:

- **No signed release yet.** Build it from source; `scripts/release.sh` is ready for a Developer ID but hasn't been run.
- **Photos is folder-based, not a catalogue.** Edits and metadata live in sidecars next to the photos. Collections point to photos by path: one moved or renamed in the Finder is marked missing until you locate it (right-click the collection). There's none of Lightroom's Map, Book, Slideshow, Print or Web modules or publish services.
- **Compose is RGB only** (8 or 16 bits/channel, in sRGB, Display P3, Adobe RGB or ProPhoto RGB). CMYK, Lab, Grayscale and Indexed documents, 3D, video and timelines aren't there, and PSB, CMYK and Lab files open flattened.
- **RAW support is Apple's.** RAW files decode with macOS's own RAW engine, so a camera works if macOS supports it. Photon ships no lens profiles: Compose's Lens Correction reads Adobe `.lcp` profiles only where Camera Raw or Lens Profile Creator already installed them.
- **Shortcuts follow Adobe's Mac defaults** and can't be changed yet (Compose's Edit ▸ Keyboard Shortcuts… lists them); the audits above list the few rows marked not applicable.
- **Very large folders:** measured up to 5,000 photos and 100 MP files ([docs/performance.md](docs/performance.md), with what's still slow).
- **Cloud engines change often.** Model ids are editable in Settings because providers rename them; a provider that changes its API will need an update.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build, test, use the harness and write commits.

## License

MIT, see [LICENSE](LICENSE). The optional models keep their own licences (BiRefNet_lite: MIT, LaMa: Apache 2.0), and cloud services are used under your own accounts and their terms.
