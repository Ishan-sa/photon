# Overnight team (2026-12-20)

Ishan said "go ahead with all, one by one until 3, keep working all night". Three phases:

1. **Quality:** pixel layers keep the document's colour space and bit depth (16 bits/channel), and the
   rendering intents do what Photoshop's do.
2. **Shortcuts the last team took:** Puppet Warp outline mesh; Save for Web preview/GIF/PNG-8; slices in PSD;
   New Document Artboards checkbox; Lightroom Before/After keys checked against Adobe; `DocKernels.constant` crop
   bug; Grid drag-reorder; Show Only Crosshair While Painting; Mixer Brush presets and mixing; Blur/Sharpen/Smudge
   strength.
3. **Open-source readiness:** README, licence, CI, scrub of personal/local data, signing and notarization script,
   speed and memory on big catalogues and 100 MP files.

Tracks P1, A, B and C run at once (four agents). D starts after P1 is merged (it works on the same pixel buffers).
Phase 3 runs last, on the merged tree.

## Rules for every agent (strict)

The rules in `2026-12-18-leftovers-team.md` ("Rules for every agent") all apply: exact Photoshop / Lightroom Classic
behaviour looked up rather than guessed, plain commits with **no Co-Authored-By or AI trailer**, never push, small
additive edits to shared files, CLI + MCP for every document operation, Swift Testing tests, `--jobs 4`, the app
only as the hidden harness (`PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950 … --harness … --quit`), never
computer-use or screen control, photos only as scratch copies, no downloads, no real keys, no Adobe assets, and a
report at the end.

## Tracks

**P1. Pixels at full quality (Compose).** Today every bitmap a pixel layer holds (`PaintLayer.bitmapAssetID`, written
by `DocumentPackage.addAsset(image:)` as 8-bit PNG, ~20 callers: paint, merge/stamp, paste, pixel move, fade,
content-aware, refine edge, history brush, PSD import, colour conversion, CLI pixel brush) is 8-bit and read as
sRGB, so wide-gamut documents clip and band. Make it Photoshop's model:
- `DocCanvas.bitDepth` (8 / 16; 32 only if it falls out naturally), Image ▸ Mode ▸ 8 Bits/Channel /
  16 Bits/Channel with Photoshop's checkmarks and conversion (16→8 dithers as Photoshop's default), New Document's
  bit-depth field, Image Size / Info / title bar showing "RGB/16" like Photoshop's tab title ("… @ 50% (Layer 1,
  RGB/16)").
- Bitmaps written in the document's colour space at its depth (16-bit PNG, ICC-tagged) and read back in that
  space; every writer and reader goes through one place. Old 8-bit sRGB assets keep reading correctly.
- Painting / brush / filter / pixel-move buffers carry 16-bit (or half-float) values in 16-bit documents.
- Edit in Compose from Photos opens raw files as 16-bit in the chosen space (Lightroom's External Editing default
  is ProPhoto RGB, 16 bit; check Photon's existing choice and match Lightroom's preference fields).
- PSD export/import at 16 bits/channel (PSD depth 16, layer and composite data), with the ICC profile.
- Rendering intents: find out exactly what Photoshop's Adobe (ACE) engine does for these matrix profiles (sRGB,
  Display P3, Adobe RGB, ProPhoto). Absolute Colorimetric must skip white-point adaptation (D65 sources into D50
  ProPhoto show the tint); Black Point Compensation as Photoshop applies it; if Photoshop's Perceptual/Saturation
  fall back to Relative for matrix profiles, keep that and document the source, else implement what it does.
  Fix the comment in `DocumentColorProfile.swift` accordingly.
- CLI/MCP: `doc mode --bits 8|16`, bit depth in `doc info`, intents in `convert-profile`.
- Tests: a ProPhoto 16-bit document round-trips a colour outside sRGB through paint → save → reopen → PSD without
  clipping; a smooth gradient stays free of 8-bit steps; old documents still open identically.

**A. Puppet Warp mesh (Compose).** Replace the grid of cells with Photoshop's mesh: triangulated from the layer's
opaque outline (alpha contour, holes kept), Density (Fewer Points / Normal / More Points) and Expansion (px) as
Photoshop, Show Mesh. The ARAP solver stays; pins, Rigid/Normal/Distort, pin depth and rotate keep working, and the
smart-filter form on smart objects keeps re-rendering. CLI `doc puppet-warp` gains density/expansion. Files: the
Puppet Warp code (`Track3Harness.swift`, PhotonCore puppet files) only.

**B. Save for Web, slices in PSD, Artboards checkbox (Compose).** File ▸ Export ▸ Save for Web (Legacy)…: the
dialog's preview (Original / Optimized / 2-Up / 4-Up tabs, file size and download time under each, zoom), GIF and
PNG-8 (colours, palette reduction Perceptual/Selective/Adaptive/Restrictive, dither, transparency, matte), PNG-24,
JPEG quality presets; per-slice settings. Slices saved in PSD (image resource 1050, the slices resource, as
Photoshop writes it) and read back. File ▸ New's Artboards checkbox (creates the document as one artboard as
Photoshop does). CLI/MCP for the export formats. Files: Save for Web, slices, artboards, PSD resource code.

**C. Checks and small fixes.** (1) Lightroom Classic's Before/After commands and keys: get them from Adobe's
Lightroom Classic keyboard shortcuts page (if the site refuses automated fetches, use another reliable source and
say which); fix any that differ. (2) `DocKernels.constant` reportedly isn't bounded when cropped (solid-colour fill
layers): write a failing test first; fix only if it fails. (3) Photos Grid drag-to-reorder (User Order): add a
harness flag that posts a real drag in the hidden window and checks the order changed and persisted. (4)
Preferences ▸ Cursors ▸ "Show Only Crosshair While Painting" as Photoshop. Files: those areas only.

**D. (after P1) Mixer Brush and Blur/Sharpen/Smudge.** Mixer Brush presets as Photoshop's (Dry, Moist, Wet, Very
Wet and their Light/Heavy Load/Mix variants with the Wet/Load/Mix/Flow numbers Adobe uses), Load Brush / Clean
Brush menu and the auto-load/clean toggles, Sample All Layers, and a paint-mixing model closer to Photoshop's
(reservoir + pickup); Blur / Sharpen / Smudge strength curves checked against Photoshop's behaviour at 25/50/100%
and Finger Painting. Built on P1's 16-bit buffers.

**Phase 3 (after all merges).** README (what Photon is, build/run, CLI/MCP, screenshots made with the hidden
harness), LICENSE (MIT), CONTRIBUTING, GitHub Actions CI on a macOS runner (`swift build` + `swift test`, skipping
GPU-only tests where the runner has no Metal, with the reason), scrub of personal/local data (absolute paths,
scratch paths, test-photo names, emails, keys) from source, tests and docs; a `scripts/release.sh` that signs with a
Developer ID and notarizes (`notarytool`) when Ishan's identity and keychain profile are present, and only prints
what's missing otherwise; speed and memory measurements (a 5,000-photo synthetic catalogue: import, grid scroll,
filter; a 100 MP file: open, develop render, Edit in Compose, 16-bit document with 20 layers) with fixes for
anything slow or over budget, results in `docs/performance.md`. The repo is not made public: Ishan does that.
