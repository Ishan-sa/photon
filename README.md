# Photon

Photon is a native Mac photo editor that does the everyday jobs of both Lightroom and Photoshop: RAW develop, light and colour, perspective and crop, adjustment layers with masks, and exports, including a watermarked under-2 MB preset for listing photos.

## Use it

Open **Photon** from Applications, then open a listing folder with ⌘O (on the T7 too).

| Key | What it does |
| --- | --- |
| ← / → | Previous or next photo |
| Hold `\` | See the photo before your edits |
| U | Draw guides. Drag along edges that should be straight, then press **Straighten** |
| R | Crop. Drag the corners or the box, and press Return when done |
| G | Grid |
| Z, or double-click | Switch between fit and 100% |
| ⌘Z / ⇧⌘Z | Undo / redo (per photo) |
| ⌘C / ⌘V | Copy and paste settings (light and transform) |
| ⌥⌘S | Sync this photo's settings to the selected photos |
| ⌘E | Export (MLS or Full-res) |
| ⌘, | Settings: watermark logo, MLS size cap |

You can double-click any slider's name to reset it.

**Edits never touch your originals.**
- Settings for each edited photo are saved in a small `<photo>.photon.json` file next to it, like Lightroom's .xmp files.
- Exports go to a new folder next to the one you opened: `<folder> - MLS` or `<folder> - Export`.

**MLS export:**
- puts your watermark logo at the bottom right, matching the old Lightroom preset
- keeps each file at or under 2000 KB at JPEG quality 80 or better (on Lightroom's scale)
- makes a photo slightly smaller only if it can't fit at full size

**RAW:** Sony `.ARW` opens directly. A RAW and JPEG with the same name show as one photo, and you edit the RAW. The starting look matches the camera's own JPEG.

## Build

```bash
scripts/build-app.sh            # release build, install to /Applications
scripts/test-exfat.sh           # tests, including a real exFAT volume check
swift test                      # tests only
```

There's also a command-line tool, which is handy for batch jobs:

```bash
.build/release/photon-cli export "<folder>" mls      # or fullres; uses each photo's saved edits
```

## How it's built

- **Structure:** SwiftPM with three targets:
  - `PhotonCore`: image maths, pipeline and export, all tested
  - `Photon`: the SwiftUI app
  - `photon-cli`: the command-line tool
- **Pipeline:** Core Image throughout. The custom Metal kernels (tone and bicubic perspective warp) are compiled at runtime, so the preview and the export use the same code.
- **Transform maths:** ported from `../tools/perspective-fix`.
- **MLS rules:** ported from `../tools/listing-export/watermark.py`.
- **Spec and plan:** `docs/superpowers/`.
