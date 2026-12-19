# Leftovers team (2026-12-18)

Ishan said "do all of this": every known gap in Compose (Adobe Photoshop's behaviour, internally `.photoshop`/PS*) and
Photos (Lightroom Classic's, internally `.lightroom`/LR*). Each agent owns one track below, in its own worktree/branch.

## Rules for every agent (strict)

- **Exactness:** match Photoshop / Lightroom Classic's behaviour, keys, menu placement, dialog fields and wording.
  Look it up (Adobe's help pages) rather than guess; where Adobe doesn't document something, say so in your report.
- **Git:** small plain commits on your branch. Commit messages plain: **never** a Co-Authored-By line or any AI
  trailer. Never push. Merge `master` into your branch before you finish if it moved.
- **Files:** stay in your track's area. Shared files (`PSTool.swift`, `PhotonCore/PSCursorArt.swift`,
  `CanvasTools.swift`'s handler switch, `PhotonCore/PSShortcutTable.swift`, `docs/shortcuts.md`, the menu files,
  `LRShortcuts`) get small additive edits only, so the branches merge cleanly. Regenerate the audit with
  `PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable` whenever you touch the table or docs/shortcuts.md.
- **CLI/MCP:** every feature that's a document or library operation also ships in photon-cli and photon-mcp
  (`Sources/PhotonAgent/`: a new file per feature + one registration line), with tests in `Tests/PhotonAgentTests/`.
- **Tests:** testable logic in PhotonCore with Swift Testing tests. `swift build` and `swift test` green. The three
  render-cache counter tests (cachedRendersMatchFreshOnes, vectorMasksAreDrawnOnce…, styleRendersAreCached…) are
  flaky under load: rerun them alone. Four agents build at once on an 18 GB Mac: use `swift build -j 4` /
  `swift test -j 4` style limits (`--jobs 4`) and don't run more than one build at a time yourself.
- **Running the app:** ONLY as the harness: `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon
  --harness … --quit`. Ishan is on his MacBook alone (no LG connected); with that env var set and no LG, every
  window is invisible and click-through, so nothing shows on his screen. Never launch Photon any other way, never
  `open` the app, never use computer-use or screen control, never approve permission prompts. Don't claim anything
  was checked "on the LG". Add harness flags for your features (see existing `PSHarness` extensions,
  `--ps-shortcut-suite`, `LayersHarness.swift`, `Debug.run`) and check them that way; `--snapshot out.png` works
  while hidden.
- **Data:** photos only as copies in a scratch dir (e.g. `sips` copies of `~/Desktop/ishaninit/pictures/*.jpg`);
  never write into original photo folders (the T7 drive, ptest originals). No downloads; no real API keys; tests
  never touch the Keychain service `com.ishansachdeva.photon.api-keys`. Never copy Adobe assets (cursors, .lcp).
- **Report** at the end: branch, commits, each item done / partly done / skipped (and why), CLI/MCP additions,
  test and harness results, anything Ishan should look at in real use.

## Tracks

1. **Pixels & colour (Compose):** Edit ▸ Convert to Profile… and Assign Profile… (sRGB ↔ Display P3, plus what
   `DocColorSpace` can grow to sensibly, e.g. Adobe RGB / ProPhoto if the renderer can carry them); the Move tool
   moving *selected pixels* when there is a selection (cut to a floating move, ⌥ duplicates the pixels, arrows
   nudge them, as Photoshop) — then add the selection tools to `PSCursorLogic.commandBorrowsMove` so ⌘-drag with a
   marquee/lasso moves the pixels; Select ▸ Transform Selection; Edit ▸ Fade… (⇧⌘F: opacity + blend mode of the
   last filter / paint stroke / adjustment applied to pixels).
2. **New tools + cursors (Compose):** Magnetic Lasso (edge-snapping, Width/Contrast/Frequency options, ⌥ toggles
   to polygonal/freehand as Photoshop), Single Row / Single Column Marquee, Blur / Sharpen / Smudge (Strength,
   Sample All Layers, Finger Painting), Mixer Brush (Wet/Load/Mix/Flow, load/clean options) — each in Photoshop's
   tool-bar group with its key and ⇧-cycling, options bar, cursor. The painting tools' brush tip as the real
   cursor (Photoshop draws the tip outline as the pointer, crosshair in it with Show Crosshair, falls back to the
   precise cursor when huge) instead of an overlay; Liquify's tool cursors.
3. **Warps & layer commands (Compose):** Edit ▸ Puppet Warp (pins, mesh, Rigid/Normal/Distort, density,
   expansion, pin depth, rotate) and Split Warp in Free Transform's Warp options; Edit ▸ Define Custom Shape…
   (and the Custom Shape tool it needs in the shape tools' group); Link Layers / Select Linked Layers (chain icon
   in the Layers panel); Layer ▸ Layer Style ▸ Rasterize / Rasterize Layer Style; then add them to the canvas and
   Layers context menus where Photoshop has them.
4. **Photos leftovers (Lightroom Classic):** Import copies XMP/sidecar files with their photos and handles a
   JPEG imported later for a RAW already in the library (Lightroom's "Treat JPEG files next to raw files as
   separate photos" preference, default off: the JPEG becomes the RAW+JPEG sidecar, no duplicate); Navigator panel
   (Develop + Library, zoom presets, drag the frame); custom sort order (drag in Grid/filmstrip, "User Order");
   preset hover preview (hover a preset → the photo previews it, as Lightroom does); preset folders (groups,
   new/rename/delete, show/hide); mask pins (show on hover/always/never, select/move a pin); Copy History Step to
   Before (right-click a History step); Tab / ⇧Tab moving to the next / previous number field in the Develop panels.
5. **Artboards & Slice (Compose, wave 2):** the Artboard tool (V group) and artboards in `.photon` documents
   (Layer ▸ New ▸ Artboard, artboards from groups, presets, export artboards, PSD round trip if feasible); the
   Slice / Slice Select tools (C group) with Export ▸ Save for Web-style slice export.
6. **Subject engines & selection leftovers (wave 2):** agent-written `doc mask subject` and CLI masks honour the
   Select Subject engine choice (with the same fallback + notice); Photos mode Object Selection and Select Sky use
   the engine where one fits (cloud BiRefNet for subjects; Sky stays Vision unless an engine does sky); Color
   Range's Cancel puts its shared settings back as they were when it opened.
