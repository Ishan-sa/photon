<p align="center"><img src="Resources/icon/photon.svg" width="160" alt="Photon"></p>

# Photon

Photon is a native Mac photo editor that covers the everyday jobs of Lightroom and Photoshop in one app:
- RAW develop
- light and colour
- perspective and crop
- Photoshop-style adjustment layers with masks
- export

## Use it

Open **Photon** from Applications, then open photos with ⌘O: one photo, several, or a whole folder (⇧⌘O). You can also drop photos or folders on the window, or use **Open With ▸ Photon** in Finder.

The window has four parts:

- **Left:** the tool bar.
- **Above the photo:** the tool's options.
- **Right:** the Layers panel. The bottom row, **Develop**, is the photo itself: Basic, Transform and Crop. Every layer above it is an adjustment layer with its own blend mode, opacity and mask.
- **Bottom:** the filmstrip.

### Tools

| Key | Tool |
| --- | --- |
| H | Hand: drag to move around (or hold Space with any tool) |
| Z | Zoom: click to zoom in, ⌥-click to zoom out, drag left or right to zoom smoothly |
| R | Rotate View: drag to turn the canvas, Shift snaps to 15°. Only the view turns, not the photo |
| C | Crop |
| U | Upright guides: drag along edges that should be straight, then press **Straighten** |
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
| Colour | Vibrance, Hue/Saturation (with colour ranges and Colorize), Color Balance, Black & White, Photo Filter, Channel Mixer, Selective Color |
| Special | Invert, Posterize, Threshold, Gradient Map |
| Local develop | Light & Color: the Basic sliders as a layer |
| Fill | Solid Color |

Mask sources:
- brush strokes
- linear and radial gradients
- **Select Subject** (Apple Vision)
- luminance range
- colour range

Each mask can be inverted and has a density setting.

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
| ⌘E | Export |

You can double-click any slider's name to reset it.

**Edits never touch your originals.** Everything is saved in a small `<photo>.photon.json` file next to the photo, like Lightroom's .xmp files. Masks are stored as strokes and shapes, so the files stay small.

**Export** options:
- format: JPEG, HEIC, PNG or TIFF
- quality
- resize: long edge, short edge, width or height
- an optional file-size limit
- an optional watermark from any image you pick
- sRGB or Display P3
- removing location info
- adding a suffix to file names

Exports go to an `Exports` folder inside the photo folder, or to any folder you choose.

**RAW:** camera RAW files open directly. A RAW and JPEG with the same name show as one photo, and you edit the RAW. The starting look matches the camera's own JPEG.

## Build

```bash
scripts/build-app.sh            # release build, install to /Applications
scripts/test-exfat.sh           # tests, including a real exFAT volume check
swift test                      # tests only
```

There's also a command-line tool for batch exports with each photo's saved edits:

```bash
.build/release/photon-cli export "<folder>" --format jpeg --long-edge 2048 --max-kb 1500
```

## How it's built

- **Structure:** SwiftPM with three targets:
  - `PhotonCore`: image maths, layers, masks, pipeline and export, all tested
  - `Photon`: the SwiftUI app
  - `photon-cli`: the command-line tool
- **Pipeline:** Core Image throughout, with custom Metal kernels for tone, perspective warp, every adjustment layer and mask algebra. The preview and the export run the same code.
- **Design notes:** `docs/superpowers/specs/`.
