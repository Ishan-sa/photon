# Infocus Studio: design (v1)

Working name. It's a small native Mac photo editor for Ishan's real-estate listing photos.
Date: 2026-12-16. Status: reviewed, awaiting Ishan's approval.

## 1. Why this exists

Ishan shoots real-estate listings (Infocus Creations) and cancelled his Photoshop and Lightroom
subscriptions. His editor (Trang) does the main edit of each shoot. Ishan does the last steps
himself:

- straightening verticals (perspective)
- putting the Infocus logo on and exporting MLS copies under 2 MB
- now and then, editing Sony RAW files (.ARW) himself

On 2026-12-15 two throwaway tools covered those steps, and he liked both ("amazing"):

- `~/Desktop/my-apps/tools/perspective-fix`: a browser tool (Python server plus WebGL) with
  Lightroom-style Transform sliders and guided upright.
- `~/Desktop/my-apps/tools/listing-export/watermark.py`: the MLS export (logo bottom-right,
  2000 KB cap).

He wants one basic Mac app that does these jobs and the basic Lightroom/Photoshop adjustments,
then gains features over time. In his words: "Let's start with the basic one, then gradually
we'll keep adding more features."

**What success looks like:** he opens a listing folder, fixes the few photos that need it,
exports the MLS folder in one click, and never misses Lightroom for this job.

## 2. Goals (v1)

1. **Browse a folder.** Open a folder (any drive, including the exFAT T7). Show a filmstrip of
   JPEG, HEIC, TIFF, PNG and Sony ARW files, then a large view of the selected photo with fit and
   100% zoom.
2. **Transform panel.** This ports perspective-fix exactly:
   - sliders for Vertical, Horizontal, Rotate, Aspect, Scale, Offset X and Offset Y
   - a Constrain crop toggle that zooms in automatically so no empty corners show
   - a grid overlay
   - before/after (hold `\`)
   - guided upright: draw two or more guide lines on edges that should be straight, then press
     Straighten
3. **Crop.** Free crop or a locked ratio (original, 3:2, 4:3, 16:9, 1:1), applied after the
   transform.
4. **Basic light and colour**, Lightroom's Basic panel:
   - Exposure, Contrast, Highlights, Shadows, Whites, Blacks
   - Temperature, Tint, Vibrance, Saturation
   - Auto white balance and Auto tone buttons are optional for v1 (see section 8)
5. **RAW files.** Sony .ARW opens through Apple's RAW decoder (`CIRAWFilter`). The sliders act on
   the RAW data, and white balance starts "As shot".
6. **Edits never touch the original.** Each photo's settings are saved and reload when he comes
   back. Reset all and per-panel resets are included. Copy/paste settings and "sync to selected"
   cover a run of similar shots.
7. **Export.** There are two presets in v1, run on the selected photos or the whole folder:
   - **Full-res JPEG:**
     - full resolution, quality 95, 4:4:4 chroma
     - colour profile and EXIF kept, orientation reset to 1
   - **MLS** (the Lightroom preset he used to have):
     - the Infocus logo bottom-right
     - files at most 2000 KB, with quality never below 80
     - a photo that doesn't fit at q80 steps down in width (5400, 4800, 4200, 3600, 3000,
       2400 px) until it does
     - output to a new sibling folder named `<folder> - MLS`, with matching file names
   - Exports run in parallel with a progress bar and end with Show in Finder.

## 3. Non-goals for v1

These will probably come later, one at a time:

- ratings, flags, keywords, or a catalog across many folders
- local adjustments (brush, gradient, masks) and healing/clone
- HSL or colour mixer, tone curve, sharpening, noise reduction, lens-profile corrections
- presets beyond the two export presets, HDR merge, panorama
- AI features of any kind
- iPhone or iPad versions

## 4. Anti-goals (failing these means failure, even if it "works")

- **Originals are never modified or moved.** Exports always go to new files.
- **No ugly exports.** No visible JPEG blocking: the quality floor is 80, and the app shrinks
  the photo before it crushes it. Colour must match what he saw: ICC profile kept, no shift
  between preview and export.
- **No regrading.** The app adds no "look", auto-enhancement or saturation by default. A photo
  with no edits exports looking identical to the original.
- **No subscriptions, accounts or network calls.**
- **No surprise clutter.** No AppleDouble `._` files or caches dumped into his listing folders
  (they live on exFAT). The small edit sidecars (approved, section 8) are the only exception.

## 5. Constraints

- **Machine:** macOS 27.2 on Apple Silicon, Xcode 26.4, Swift 6.3. Verified on 2026-12-15: a
  SwiftPM probe built, read a T7 JPEG, decoded a Sony ARW (7008×4672 from `DSC03866.ARW`), and
  ad-hoc signed.
- **Personal use only:** ad-hoc signing, no App Store, no notarisation needed.
- **File access:** files are opened through the normal Open panel (folder picker), so no extra
  privacy permissions are needed. Remember recent folders with security-scoped bookmarks if the
  app is sandboxed. Not sandboxing is fine too (builder's call).
- **Image sizes:** typical JPEGs are 6000×4000. Sony ARW is 7008×4672. Preview must stay smooth
  (slider drag ≥ 30 fps) at these sizes.
- **Watermark logo:** `/Volumes/4TB T7/Line logo infocus@4x.png`, a 2239×291 white RGBA PNG. An
  identical copy is at `~/Desktop/Infocus Creations/Logos/Line logo infocus@4x.png`. The T7 isn't
  always plugged in, so the app copies the chosen logo into its own Application Support folder on
  first use, and the logo can be changed in Settings.

## 6. Approaches considered

1. **Native SwiftUI + Core Image (picked by Ishan, 2026-12-15).**
   - For: Metal-backed live preview; Apple's own RAW decoder handles his Sony files; a real Mac
     app in the Dock; no server to start; normal folder access.
   - Against: everything in the two tools has to be ported from Python/JS to Swift.
2. **Grow the browser tool** (Python server plus WebGL).
   - For: fastest to extend.
   - Against: needs a server running; browsers can't decode Sony RAW; the Claude preview
     launcher already hit drive-permission trouble with the T7; it never feels like an app.
3. **Electron or Tauri wrapper around the web tool.**
   - For: an app icon.
   - Against: a heavy bundle, and RAW decoding still needs a native bridge. It costs more than
     option 1 and gives less.

## 7. How it works (decided parts)

### Processing order, per photo

1. Decode: `CIImage` for raster files, `CIRAWFilter` for ARW. EXIF orientation is applied first.
2. Light and colour:
   - RAW: exposure and white balance go through `CIRAWFilter`'s own properties.
   - All files: Core Image filters (exposure, highlight/shadow, temperature/tint, vibrance,
     colour controls). Whites and Blacks are a tone curve.
3. Transform: one projective warp (homography), as below.
4. Crop.
5. Watermark (MLS export only).

### Transform maths

Port this from `perspective-fix/index.html` (`buildH`, `fits`, `autoScale`, `solve`). It's
proven on DSC03868: guides on two walls came out within 0.003° of vertical.

- `H = T(cx,cy) · S(s) · T(ox·W, oy·H) · R(rot) · A · P · T(−cx,−cy)`, mapping source to output
  pixels.
- `P = [[1,0,0],[0,1,0],[gx,gy,1]]`, with `gy = (v/100)·0.6/(H/2)` and `gx = −(h/100)·0.6/(W/2)`.
- `A` scales y by `1 + a/100`. Rotation is in degrees. Offsets are percentages of W and H.
- **Constrain crop:** binary search for the smallest scale `s` at which every output corner,
  mapped back through `H⁻¹`, lands inside the source (0.5 px inset, `w > 0`). The Scale slider
  multiplies on top of that, but never below it.
- **Guided upright:** Nelder-Mead over `rot` (always), `v` (when there are 2 or more vertical
  guides) and `h` (2 or more horizontal guides). The cost is the sum of squared guide angles
  after the transform, plus a soft penalty beyond the slider limits (±10° rotate, ±100
  otherwise). A guide is vertical if it's closer to vertical than horizontal. Guides are stored
  in source-pixel coordinates.
- **Slider ranges** match the web tool: V/H ±100, Aspect ±50, Rotate ±10°, Scale 50–150%,
  Offset ±30%.

### Rendering

- The warp is applied with a custom `CIWarpKernel` (or a Metal kernel) using `H⁻¹`, so the
  preview and the export use the same code path. `CIPerspectiveTransform` is acceptable only if
  it matches the custom warp to within a pixel at 6000 px.
- Interpolation must be bicubic or better on export.
- **Preview:** render through a Metal-backed `CIContext` into an `MTKView` at screen resolution,
  from a cached downscaled source (about 3000 px long edge). Show full resolution at 100% zoom.
- **Export:** full resolution in a wide-gamut working space, written with `CGImageDestination`
  using the source's colour profile (Display P3 or sRGB as the source has it).
  - JPEG chroma: 4:4:4 for Full-res, 4:2:0 for MLS.
  - DPI 300.

### MLS export rules

Port these exactly from `watermark.py`.

- **Logo:** trimmed to its visible bounds, then:
  - visible width = `558/6000 × image width`
  - right gap = `44/6000 × width`, bottom gap = `55/6000 × width`
  - scaled with Lanczos (or Core Image's Lanczos), then alpha-composited
- **Size cap:** binary search on JPEG quality (80–95) for the highest quality whose bytes are
  ≤ `2,000,000` (decimal). If even q80 is too big, try the next smaller width and repeat. The cap
  can be changed in Settings (default 2000 KB).
- **File names:** `X - straightened.jpg` becomes `X.jpg` (leftovers from the web tool). Hidden
  `._*` files are skipped.
- **Reference output:** the Python tool's export of `7670 156 St (Left Side) - Edit` is at
  `/Volumes/4TB T7/Listing Data/Tony Gill/7670 156 St/7670 156 St (Left Side) - MLS`.
  - 20 photos stayed at 6000×4000.
  - Shrunk to 3600 px: DSC03868, 03874, 03877, 03880.
  - DSC03940 went to 4200 px and DSC03943 to 4800 px.
  - Shrunk to 5400 px: DSC03949, 03967, 03979, 03985.
  - DSC03958 went to 3000 px.
  - Swift's JPEG encoder differs from Pillow's, so exact sizes will differ. Each file must still
    be ≤ 2,000,000 bytes and at q ≥ 80.

### Edit storage

Ishan approved this on 2026-12-16. Each photo gets a JSON sidecar next to it, named
`<filename>.infocus.json`. It holds a version number, all slider values, the guides and the
crop. This is like Lightroom's XMP files: it travels with the folder and survives renames of
the parent folders. A sidecar is written only once a photo has been edited.

### Window layout

```
┌──────────────────────────────────────────────────────────────┬──────────────┐
│  [Open Folder]  7670 156 St (Left Side) - Edit   [Export ▾]  │  Basic       │
│                                                              │  Exposure ─o─│
│                                                              │  Contrast ─o─│
│                     large photo view                         │  …           │
│                 (grid / guides drawn on top)                 │  Transform   │
│                                                              │  Vertical ─o─│
│                                                              │  [Straighten]│
│                                                              │  Crop        │
├──────────────────────────────────────────────────────────────┴──────────────┤
│  ▢ ▢ ▢ ▣ ▢ ▢ ▢ ▢ ▢   filmstrip (multi-select for sync / export)            │
└─────────────────────────────────────────────────────────────────────────────┘
```

- Dark UI, like Lightroom and the web tool.
- **Keyboard:**
  - ←/→ for the next or previous photo
  - `\` for before/after
  - G for the grid
  - ⌘C/⌘V to copy/paste settings
  - ⌘E to export
  - ⌘Z for undo

### Undo

Undo/redo works per photo, covering every slider change, guide and crop.

## 8. Decisions after the reviewer check

### Ishan's answers (2026-12-16)

1. **Edits are saved in a small sidecar file next to each photo.**
   - Name: `<filename>.infocus.json`, written as plain files with no extended attributes.
   - For a RAW+JPEG pair, one sidecar sits next to the RAW.
   - If the folder can't be written to, show a clear message. Don't fall back silently.
2. **An unedited Sony RAW should look like the camera's own JPEG.**
   - Pick fixed `CIRAWFilter` defaults (boost, sharpness, noise reduction, local tone map, plus
     As Shot white balance) so the result matches the camera JPEG as closely as possible.
   - Tune against real pairs from his folder, starting with `DSC03866.ARW` / `DSC03866.JPG` in
     `Tony Gill/7670 156 St/RAW Data/Pictures/Sony/Left Side`.
   - These are the zero point of every slider. RAW files without a camera JPEG use the same
     defaults.
   - Measured 2026-12-16 on four pairs: Apple's own defaults (boost 1.0, exposure 0, Apple's
     sharpening and noise reduction) were already the closest match (MAE 5.7/255), so they are
     kept as they are.
   - RAW exports are written in sRGB, which matches his edited JPEGs.

### My calls (Ishan can override)

- **JPEG encoder.** Use Apple's encoder (`CGImageDestination`), with no third-party
  dependency. Apple always writes 4:2:0 chroma, so the Full-res preset is 4:2:0 at quality 95
  instead of 4:4:4. The difference can't be seen at q95. MLS was 4:2:0 already. File sizes and
  shrink steps will differ slightly from the Python reference, but the rules still hold: each
  file ≤ 2,000,000 bytes and q ≥ 80.
- **Full-res export location.** Full-res goes to a sibling folder `<folder> - Export`, and MLS
  to `<folder> - MLS`. Nothing is ever written into the source folder.
- **Existing export folder.** If the export folder already exists, ask once per export:
  "Replace files with the same name" or "Cancel". There are no `- MLS 2` folders.
- **RAW+JPEG pairs** (e.g. `DSC03866.ARW` + `DSC03866.JPG`):
  - They show as one photo, with the RAW as the one being edited, like Lightroom's default.
  - A small "RAW+JPG" badge marks the thumbnail.
  - Export writes one file per photo.
- **Name clashes after the rename.** If both `X.jpg` and `X - straightened.jpg` exist, export
  `X - straightened.jpg` as `X.jpg`, since it's the finished version. The other one is skipped,
  and the export summary lists it.
- **Auto buttons.** Auto white balance is in v1 for RAW and JPEG alike (`CIRAWFilter` has no auto
  mode, so it's a gray-world estimate run off the main thread). Auto tone is deferred to v1.1.
- **Edit storage design.** The edit-storage choice must not use extended attributes. Writing
  them to exFAT creates `._` files, so the app is not sandboxed.

## 9. Left to the builder

- Project setup: an Xcode project, or SwiftPM plus a script that bundles the `.app`. The
  2026-12-15 probe used SwiftPM.
- Whether to sandbox.
- Internal structure, the exact Core Image filter choices for each slider, and the thumbnail
  cache.
- **Tests:**
  - Port the guided-upright test: guides (1790,730)-(1727,1230) and (4330,800)-(4390,1240) on a
    6000×4000 frame should give v ≈ 30.5, rot ≈ 0 and both lines within 0.01° of vertical.
  - Constrain-crop: no empty corners.
  - MLS export: placement constants and the size cap.
  - An unedited photo must export pixel-close to its original.
- **App location:** builds to `~/Desktop/my-apps/infocus-studio`, and the app is installed to
  `/Applications`.

## 10. Later roadmap (not v1, in rough order)

1. Ratings and pick/reject flags, with filtering
2. Tone curve and HSL
3. Lens corrections (distortion, vignette, chromatic aberration)
4. Presets (save and apply slider sets)
5. Spot healing or clone for small blemishes
6. Brush and gradient masks
7. Window pull and HDR merge for interiors
