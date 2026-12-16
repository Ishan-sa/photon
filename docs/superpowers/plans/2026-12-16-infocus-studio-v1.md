# Infocus Studio v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a native Mac photo finisher for Ishan's listing photos. It covers folder
browsing, Lightroom-style Transform with guided upright, crop, basic light and colour, Sony RAW,
non-destructive sidecar edits, and Full-res and MLS (logo, ≤2000 KB) exports.

**Architecture:** A SwiftPM package with three targets:
- `StudioCore`: all image maths, the pipeline and export. No UI, unit-tested.
- `InfocusStudio`: the SwiftUI app.
- `studio-cli`: a headless render/export tool, used to verify output without the UI.

Core Image does every pixel operation. Custom kernels are compiled at runtime with
`CIKernel.kernels(withMetalString:)` (it needs `[[stitchable]]` functions, verified on this
Mac). The same pipeline feeds the Metal preview and the export.

**Tech Stack:**
- Swift 6.3 and SwiftUI on macOS 27, using Core Image, Metal/MetalKit and ImageIO
- Swift Testing for tests
- No third-party dependencies

**Spec:** `docs/superpowers/specs/2026-12-16-infocus-studio-design.md`

## Global Constraints

- **Originals:** never modified or moved. Exports go only to `<folder> - Export` (Full-res) or
  `<folder> - MLS`.
- **MLS export:**
  - logo visible width `558/6000·W`, right gap `44/6000·W`, bottom gap `55/6000·W`
  - bytes ≤ `2,000,000` (Settings value × 1000), JPEG quality 80–95
  - if a photo won't fit, step the width down: 5400, 4800, 4200, 3600, 3000, 2400
- **Full-res export:** JPEG quality 95 (Apple encoder, 4:2:0), full resolution.
- **Every export:** colour profile and EXIF kept, orientation set to 1, DPI 300.
- **Transform maths:** exactly as the spec's section 7, ported from
  `~/Desktop/my-apps/tools/perspective-fix/index.html`.
- **Slider ranges:**
  - Transform: V/H ±100, Aspect ±50, Rotate ±10°, Scale 50–150, Offset ±30
  - Light: Exposure ±5 EV; all others ±100
- **Sidecar:** `<photo filename>.infocus.json`, written only once a photo has been edited. Plain
  writes, no extended attributes. The app is not sandboxed.
- **Unedited photos:** an unedited JPEG exports pixel-close to its original, so no filter runs
  when a value is 0.
- **RAW:** opens with defaults tuned to match the camera JPEG, and exports in sRGB.
- **Naming:** `X - straightened( N).jpg` exports as `X.jpg`. RAW+JPEG pairs show as one photo,
  with the RAW being edited.
- **No network** of any kind.

## Review Focus

1. **Very wide or tall output after a strong transform.** Auto-scale must never leave empty
   corners. Covered by the `autoScaleNoEmptyCorners` test, run across a grid of V/H/rotate
   values in Task 1.
2. **Folder can't be written to, or the T7 is unplugged mid-session.** The app must show an
   error message rather than crash. Covered by the `sidecarSaveReadOnlyThrows` test in Task 3
   and the export error path in Task 7.
3. **A photo that won't fit under 2 MB even at 2400 px.** The export must report it and carry on
   with the other photos. Covered by the `capFailureReported` test in Task 7.
4. **Portrait and EXIF-rotated photos.** Orientation must be applied before any edit, with guides
   in the oriented space. Covered by the `orientedSourceSize` test in Task 5.
5. **Two sources that export to the same name** (`X.jpg` and `X - straightened.jpg`). The
   straightened one wins and the summary reports the skip. Covered by the `straightenedWins` test
   in Task 4.

---

### Task 1: Package and transform geometry

**Files:**
- Create: `Package.swift`
- Create: `Sources/StudioCore/Matrix3.swift`
- Create: `Sources/StudioCore/TransformGeometry.swift`
- Test: `Tests/StudioCoreTests/GeometryTests.swift`

**Interfaces:**
- Produces:
  - `struct Matrix3 { var m: [Double] }` (9 values, row-major), with:
    - `*` (multiply)
    - `inverse() -> Matrix3`
    - `apply(_ x: Double, _ y: Double) -> (x: Double, y: Double, w: Double)`
  - `struct TransformParams: Codable, Equatable`, with fields `vertical`, `horizontal`, `rotate`,
    `aspect`, `scale` (percent, default 100), `offsetX`, `offsetY`, and `constrainCrop`
    (default true)
  - `enum Geometry`, with:
    - `buildH(_ p: TransformParams, width: Double, height: Double, s: Double) -> Matrix3`
    - `fits(...) -> Bool`
    - `autoScale(...) -> Double`
    - `effectiveScale(_ p:, width:, height:) -> Double`
    - `outputMatrix(_ p:, width:, height:) -> Matrix3`, which is `buildH` with
      `effectiveScale`

- [ ] **Step 1:** Write the tests. All of them are top-left pixel space.
  - `identity`: default params give `outputMatrix == identity` within 1e-9.
  - `inverseRoundTrip`: `H · H⁻¹ ≈ I`.
  - `proxyScaling`: `buildH(w·k, h·k) == K·buildH(w,h)·K⁻¹`.
  - `autoScaleNoEmptyCorners`: for v,h ∈ {−100,−50,0,50,100} and rot ∈ {−10,0,10}, every output
    corner (0.5 px inset) maps inside the source.
- [ ] **Step 2:** Run `swift test` and confirm it fails.
- [ ] **Step 3:** Implement the geometry, ported from `buildH`, `fits` and `autoScale` in
  `index.html`.
  - Binary search between 0.05 and 20, 50 iterations.
  - `effectiveScale`: if `constrainCrop`, use `autoScale · max(1, scale/100)`; otherwise
    `scale/100`.
- [ ] **Step 4:** Run `swift test` and confirm it passes. Then `git init` and commit.

### Task 2: Guided upright solver

**Files:**
- Create: `Sources/StudioCore/Upright.swift`
- Test: `Tests/StudioCoreTests/UprightTests.swift`

**Interfaces:**
- Produces:
  - `struct Guide: Codable, Equatable { x1, y1, x2, y2: Double; var isVertical: Bool }`, in
    source pixels
  - `enum Upright { static func solve(_ p: TransformParams, guides: [Guide], width: Double, height: Double) -> TransformParams }`

- [ ] **Step 1:** Write the test `wallsBecomeVertical`.
  - Input: a 6000×4000 frame with guides (1790,730)-(1727,1230) and (4330,800)-(4390,1240).
  - Expected: `vertical ≈ 30.5 ± 0.5` and `|rotate| < 0.2`.
  - Both guides must be within 0.01° of vertical after `buildH(s:1)`.
- [ ] **Step 2:** Write the test `oneGuideOnlyRotates`: a single vertical guide changes only
  `rotate`.
- [ ] **Step 3:** Implement Nelder-Mead exactly as `solve()` in `index.html`.
  - Fit keys: rot, plus v when there are 2 or more vertical guides, plus h when there are 2 or
    more horizontal guides.
  - Soft limit penalty; 600 iterations; tolerance 1e-14.
  - Round the results to 0.01.
- [ ] **Step 4:** Run `swift test` and confirm it passes. Commit.

### Task 3: Edit settings and sidecar

**Files:**
- Create: `Sources/StudioCore/EditSettings.swift`
- Create: `Sources/StudioCore/Sidecar.swift`
- Test: `Tests/StudioCoreTests/SidecarTests.swift`

**Interfaces:**
- Produces:
  - `struct LightParams: Codable, Equatable`, with `exposure`, `contrast`, `highlights`,
    `shadows`, `whites`, `blacks`, `temperature`, `tint`, `vibrance` and `saturation`; all
    default 0
  - `struct CropRect: Codable, Equatable`:
    - `x, y, w, h` are normalised to the transformed output; default (0,0,1,1)
    - `ratio: CropRatio`
  - `enum CropRatio: String, Codable, CaseIterable`, with `free`, `original`, `r3x2`, `r4x3`,
    `r16x9` and `r1x1`
  - `struct EditSettings: Codable, Equatable`:
    - `version = 1`, `light`, `transform`, `guides: [Guide]`, `crop`
    - `var isDefault: Bool`
  - `enum Sidecar`, with:
    - `url(for photo: URL) -> URL`
    - `load(for:) -> EditSettings?`
    - `save(_:for:) throws`
    - `save` deletes the sidecar when the settings are default
- [ ] **Step 1:** Write the tests:
  - `roundTrip`
  - `defaultDeletesFile`
  - `noXattrs`: `listxattr` on the written file returns 0 bytes
  - `sidecarSaveReadOnlyThrows`: a chmod 555 directory makes the save throw
- [ ] **Step 2:** Implement. Encode as pretty-printed JSON with sorted keys, written with
  `FileManager.createFile` and no attributes.
- [ ] **Step 3:** Run `swift test` and confirm it passes. Commit.

### Task 4: Folder scan and export naming

**Files:**
- Create: `Sources/StudioCore/PhotoScanner.swift`
- Create: `Sources/StudioCore/ExportNaming.swift`
- Test: `Tests/StudioCoreTests/ScanTests.swift`

**Interfaces:**
- Produces:
  - `struct PhotoItem: Identifiable, Hashable`:
    - `id: URL` (the master file), `master: URL`, `companion: URL?`
    - `isRAW: Bool`, `displayName: String`
  - `enum PhotoScanner { static func scan(_ folder: URL) throws -> [PhotoItem] }`
    - Raster extensions: jpg, jpeg, heic, tif, tiff, png.
    - RAW extensions: arw, dng, cr2, cr3, nef, raf, orf, rw2.
    - Skip hidden files and `._*` files. Sort by name, case-insensitive and numeric.
    - A RAW and a raster with the same base name become one item, with the RAW as master.
  - `enum ExportNaming`:
    - `outputName(for item: PhotoItem) -> String`: base name with ` - straightened( N)` removed,
      plus `.jpg`
    - `plan(_ items: [PhotoItem]) -> (keep: [PhotoItem], skipped: [(PhotoItem, String)])`: on a
      clash, the item whose name contains "straightened" wins
    - `exportFolder(for folder: URL, preset: ExportPreset) -> URL`
  - `enum ExportPreset { case fullRes, mls }`
- [ ] **Step 1:** Write the tests:
  - `pairsRawAndJpeg`
  - `skipsAppleDouble`
  - `stripsStraightened`
  - `straightenedWins`
  - `exportFolderNames`: `/a/B` → `/a/B - Export` and `/a/B - MLS`
- [ ] **Step 2:** Implement, run `swift test` and confirm it passes. Commit.

### Task 5: Render pipeline

**Files:**
- Create: `Sources/StudioCore/Kernels.swift` (Metal source strings and lazy compiled kernels)
- Create: `Sources/StudioCore/SourceImage.swift`
- Create: `Sources/StudioCore/Pipeline.swift`
- Test: `Tests/StudioCoreTests/PipelineTests.swift`

**Interfaces:**
- Produces:
  - `final class SourceImage`
    - `init(url: URL, isRAW: Bool) throws`
    - `var size: CGSize`: oriented, full resolution
    - `var colorSpace: CGColorSpace`
    - `func image(light: LightParams, maxDimension: CGFloat?) -> CIImage`
      - RAW: goes through `CIRAWFilter`, with `scaleFactor` set when `maxDimension` is given,
        exposure and white balance, and the tuned defaults.
      - Raster: an ImageIO thumbnail for the proxy, or the full `CIImage` with orientation
        applied.
  - `enum Pipeline`
    - `static func render(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?, crop: Bool = true) -> CIImage`
    - The result has its origin at (0,0) and is sized to the (cropped) output in the proxy's
      scale.
    - Order: light → tone kernel → warp → crop.
    - `static func outputSize(_ src: SourceImage, _ e: EditSettings) -> CGSize`
- **Tone kernel:**
  - A `[[stitchable]]` CIColorKernel in perceptual space (linear^(1/2.2)).
  - Exposure is applied as linear `×2^ev` first.
  - Contrast around 0.5.
  - Highlights, shadows, whites and blacks use smoothstep luminance masks, with weights
    0.25, 0.25, 0.15 and 0.15 per 100.
  - The new luminance is applied as a ratio, capped at 8.
  - Saturation and vibrance push the colour away from luminance. Vibrance is weighted by
    (1 − chroma).
  - The kernel is skipped entirely when all of its inputs are 0.
- **Temperature and tint:**
  - RAW: `neutralTemperature = asShot · 2^(−t/100)` and
    `neutralTint = asShotTint + tint · 1.5`. Verify that +t warms (R/B rises) and flip the sign
    if not.
  - Raster: `CITemperatureAndTint` with neutral (6500,0) and target `(6500·2^(t/100), tint)`.
    Same direction check.
- **Warp:**
  - A `[[stitchable]]` general CIKernel with 16-tap Catmull-Rom bicubic sampling through
    `H⁻¹`.
  - Matrices are converted to CI's y-up space: `F·H·F` with `F = [[1,0,0],[0,−1,h],[0,0,1]]`.
  - The ROI is the whole source extent. Output extent is `[0,W]×[0,H]` and transparent outside
    the source.
  - Skipped when `outputMatrix` is the identity.
- [ ] **Step 1:** Write the tests:
  - `zeroEditsIdentity`: a synthetic 600×400 gradient renders with a max channel difference
    ≤ 1/255.
  - `warpMatchesHomography`: a white dot at source (150,100) on black lands within 1.5 px of
    `outputMatrix.apply` after rotate 5, vertical 40.
  - `warmerIsWarmer`: on raster, +50 temperature raises the R/B mean.
  - `toneKernelExposure`: +1 EV doubles linear mid-grey within 2%.
  - `orientedSourceSize`: an EXIF orientation-6 JPEG reports its rotated size.
- [ ] **Step 2:** Implement, run `swift test` and confirm it passes. Commit.

### Task 6: RAW defaults tuned to the camera JPEG

**Files:**
- Create: `Sources/studio-cli/main.swift`, with a `tune-raw <arw> <jpg>` subcommand
- Modify: `Sources/StudioCore/SourceImage.swift` (the `RAWDefaults` constants)

- [ ] **Step 1:** `tune-raw` renders the ARW at 800 px with a grid of settings:
  - boostAmount {0, .25, .5, .75, 1}
  - localToneMapAmount {0, .5, 1}
  - exposure offsets −.5…+.5 in steps of .25

  It reports the mean absolute difference (sRGB, 0–255) against the camera JPEG scaled to the
  same size, and the best combination.
- [ ] **Step 2:** Run it on these pairs and take the best combination that works across them:
  - `/Volumes/4TB T7/Listing Data/Tony Gill/7670 156 St/RAW Data/Pictures/Sony/Left Side/DSC03866.ARW`
    with its `.JPG`
  - plus two more pairs from the same folder

  Store the result as `RAWDefaults`. Sharpness and noise-reduction defaults stay at Apple's
  values.
- [ ] **Step 3:** Commit, with the measured MAE in the commit message.

### Task 7: Export

**Files:**
- Create: `Sources/StudioCore/Watermark.swift`
- Create: `Sources/StudioCore/JPEGWriter.swift`
- Create: `Sources/StudioCore/Exporter.swift`
- Modify: `Sources/studio-cli/main.swift` (an `export <folder> <fullres|mls> [--logo p] [--max-kb n] [--out dir]` subcommand)
- Test: `Tests/StudioCoreTests/ExportTests.swift`

**Interfaces:**
- Produces:
  - `struct Watermark`
    - `init(logoURL: URL) throws`: trims to the alpha bounding box
    - `func place(on image: CIImage) -> CIImage`: uses the Global Constraints fractions, Lanczos
      scaling, source-over compositing
    - `static func rect(forImageWidth: Double, imageHeight: Double, logoAspect: Double) -> CGRect`:
      top-left space
  - `enum JPEGWriter`
    - `static func encode(_ cg: CGImage, quality: Int, metadata: [CFString: Any]) -> Data`
    - `static func fitUnderCap(...) -> (data: Data, quality: Int, size: CGSize)?`: binary search
      on q 80…95 for each width step
  - `struct ExportJob { item: PhotoItem; settings: EditSettings }`
  - `struct ExportResult { name: String; size: CGSize; quality: Int; bytes: Int; error: String? }`
  - `final class Exporter`
    - `init(preset:, logoURL:, maxBytes: Int)`
    - `func run(_ jobs: [ExportJob], to folder: URL, progress: @Sendable (Int, Int) -> Void) async -> [ExportResult]`
    - Uses a TaskGroup with at most 4 concurrent jobs.
    - Renders full-res through `Pipeline`, into 8-bit `CGImage` in the source's colour space
      (sRGB for RAW).
    - Metadata: the source's EXIF/TIFF/GPS dictionaries, orientation 1, DPI 300.
- [ ] **Step 1:** Write the tests:
  - `watermarkRectMatchesReference`: width 6000 → x ≈ 5398, width 558, bottom gap 55.
  - `capRespected`: a 6000×4000 noisy synthetic image comes out ≤ 2,000,000 bytes, with
    q ≥ 80 or a smaller width.
  - `capFailureReported`: maxBytes 50,000 gives a result with `error != nil`, and the other
    jobs still complete.
  - `unchangedExportPixelClose`: an unedited JPEG at Full-res decodes with a mean difference
    of less than 1.5/255 from the original.
  - `metadataKept`: the output has the ICC profile name, DPI 300 and orientation 1.
- [ ] **Step 2:** Implement, run `swift test` and confirm it passes.
- [ ] **Step 3:** Run a real check:
  `studio-cli export "<Tony Gill Edit folder>" mls --out <scratch>`.
  - Every file must be ≤ 2,000,000 bytes, with q ≥ 80.
  - Spot-check the watermark against the reference crop.
  - Then commit.

### Task 8: App shell

**Files:**
- Create: `Sources/InfocusStudio/InfocusStudioApp.swift` (App, menus/commands, Settings scene)
- Create: `Sources/InfocusStudio/LibraryModel.swift` (`@Observable` folder, items, selection,
  current settings, undo stacks, sidecar autosave with debounce, thumbnail cache)
- Create: `Sources/InfocusStudio/MetalPreview.swift` (an `NSViewRepresentable` `MTKView` that
  draws a `CIImage` aspect-fit, Display P3)
- Create: `Sources/InfocusStudio/ContentView.swift` (toolbar, preview with overlay, right-hand
  panel, filmstrip)
- Create: `Sources/InfocusStudio/Filmstrip.swift`

**Behaviour:**
- **Open Folder:** ⌘O opens an `NSOpenPanel` that picks a directory. The last folder reopens at
  launch.
- **Navigation:** ←/→ select the previous/next photo. Click selects, ⌘-click toggles, ⇧-click
  selects a range.
- **Before/after:** holding `\` shows the unedited render.
- **Preview:** render at a 2560 px proxy, cached for each photo. Re-render on settings change,
  coalesced to the display refresh.
- **Thumbnails:** ImageIO thumbnails at 240 px, made in the background.

- [ ] **Step 1:** Implement, then run `swift build` and confirm it is clean.
- [ ] **Step 2:** Launch the app with `--open <folder>` (a debug argument). Confirm it loads and
  that `--snapshot <png>` writes the window's rendered preview. Commit.

### Task 9: Panels and tools

**Files:**
- Create: `Sources/InfocusStudio/BasicPanel.swift`
- Create: `Sources/InfocusStudio/TransformPanel.swift`
- Create: `Sources/InfocusStudio/CropPanel.swift`
- Create: `Sources/InfocusStudio/OverlayView.swift` (grid, guides, crop handles; maps view ↔ output
  ↔ source through `outputMatrix`)
- Create: `Sources/StudioCore/AutoWhiteBalance.swift`

**Behaviour:**
- **Sliders:** double-click resets a slider. Each section has its own reset, and there is a
  Reset All.
- **Guides:** a "Guides" toggle lets you draw lines on the preview. Click a guide to select it
  and press ⌫ to delete it. Straighten runs `Upright.solve`.
- **Grid:** G toggles it, and the line count is adjustable.
- **Crop:** a crop mode with a ratio picker and draggable corners and body. Enter or the Done
  button applies it.
- **Auto WB:**
  - `AutoWhiteBalance.estimate(src, light) -> (temperature, tint)` uses a gray-world estimate
    on a 256 px render, with secant iterations on log(B/R) and on G/(R+B).
  - It works for RAW and raster.
- **Undo:** ⌘Z / ⇧⌘Z, per photo. A snapshot is pushed at the end of every gesture.
- **Copy and paste:** ⌘C / ⌘V copy and paste settings, except guides and crop. "Sync to
  Selected" pastes to every selected photo.
- [ ] **Step 1:** Write the test `autoWBNeutralises`: a synthetic image with a +blue cast comes
  out with |log(B/R)| < 0.05 after estimation.
- [ ] **Step 2:** Implement, then run `swift build` and `swift test` and confirm they pass.
  Commit.

### Task 10: Export UI and Settings

**Files:**
- Create: `Sources/InfocusStudio/ExportSheet.swift`
- Create: `Sources/InfocusStudio/SettingsView.swift`

**Behaviour:**
- **Export sheet (⌘E):**
  - Choose the preset (Full-res / MLS) and the scope (selected / all).
  - If the target folder exists, show the alert "Replace files with the same name" / "Cancel".
  - Show a progress bar, then a summary (count, any shrunk widths, skips and errors) with a
    Show in Finder button.
- **Settings:**
  - Watermark logo: Choose… copies the file to
    `~/Library/Application Support/Infocus Studio/logo.png`.
  - The default logo is copied on first run from `/Volumes/4TB T7/Line logo infocus@4x.png`,
    falling back to `~/Desktop/Infocus Creations/Logos/Line logo infocus@4x.png`.
  - MLS max size in KB, default 2000.
- [ ] **Step 1:** Implement, then run `swift build` and confirm it is clean. Commit.

### Task 11: Bundle, install, review

**Files:**
- Create: `scripts/build-app.sh`
- Create: `scripts/make-icon.swift`
- Create: `Resources/Info.plist`
- Create: `README.md`

- [ ] **Step 1:** Write `build-app.sh`:
  - `swift build -c release`
  - Assemble `build/Infocus Studio.app`, with the Info.plist and an icon generated by
    `make-icon.swift` through iconutil.
  - Sign with `codesign --force -s -`, then copy to `/Applications`.
- [ ] **Step 2:** Run it and confirm the app opens. Check that
  `/Applications/Infocus Studio.app/Contents/MacOS/InfocusStudio --open <Edit folder> --snapshot <png>`
  writes a correct-looking preview.
- [ ] **Step 3:** Have a fresh reviewer check the whole repo against the spec, then fix the
  findings. Commit.
