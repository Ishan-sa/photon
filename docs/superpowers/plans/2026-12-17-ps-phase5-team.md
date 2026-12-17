# Photoshop mode phase 5 (Photoshop gaps): team brief

Rules: exactly as in `2026-12-16-ps-phase1-team.md` (read it): own worktree/branch, small plain commits, **never any Co-Authored-By/AI trailer, never push**, own only your files, `swift build` + `swift test` green, harness only with `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950`, scratch copies of photos (never write into original photo folders), report at the end. Merge `master` into your branch before you finish. Every feature also ships in photon-cli + photon-mcp (`Sources/PhotonAgent/`, add a new file per feature + one registration line).

Spec: `docs/superpowers/specs/2026-12-16-photoshop-documents-design.md` (what is not built yet; docs/shortcuts-audit.md lists the n/a rows). Shortcuts: `docs/shortcuts.md` — exact keys.

Everything from phases 1–3 is merged: documents/package/factory, compositor (`DocumentRenderer`, `LayerRaster`, `PaintRaster`, `LayerStyleRender`, distortion warp kernel), layers/masks/selections/paths/type/shapes/paint/styles, Camera Raw window, Photoshop chrome (`Photoshop/Chrome/`: `PSCommands` menus+keys, `PSBars` options bar with `PSOptionsBar.register`, `PSToolBar`, `DocCanvasView`, `PSDock`), files (`Photoshop/Files/`), CLI/MCP `doc` commands.

Model additions go into `Sources/PhotonCore/Document.swift` (or a new model file of yours) as additive, leniently decoded fields; touch only the struct you're told to, to keep merges clean. Menu items: only your own section of `Chrome/PSCommands.swift`.

Phase 4 + shortcut parity are merged too: PSD export/import (`PSD*.swift`), smart filters (`SmartFilter*`, `Photoshop/Filters/`), warp (`Warp*.swift`), Select and Mask (`RefineEdge*`, `Photoshop/SelectAndMask/`), patterns/linked/nested smart objects, the Lightroom library + Grid, and one shortcut table per mode (`PhotonCore/PSShortcutTable.swift`, `LightroomShortcuts.swift`) with tests that read `docs/shortcuts.md` — when you add a shortcut, add it to the table (and the doc row if it's new) so those tests stay green.
