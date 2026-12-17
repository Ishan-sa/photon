# Photoshop mode phase 4 (+ Lightroom library): team brief

Rules: exactly as in `2026-12-16-ps-phase1-team.md` (read it): own worktree/branch, small plain commits, **never any Co-Authored-By/AI trailer, never push**, own only your files, `swift build` + `swift test` green, harness only with `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950`, scratch copies of photos (never write into original photo folders), report at the end. Merge `master` into your branch before you finish. Every feature also ships in photon-cli + photon-mcp (`Sources/PhotonAgent/`, add a new file per feature + one registration line).

Spec: `docs/superpowers/specs/2026-12-16-photoshop-documents-design.md` (phase 4 list). Shortcuts: `docs/shortcuts.md` — exact keys.

Everything from phases 1–3 is merged: documents/package/factory, compositor (`DocumentRenderer`, `LayerRaster`, `PaintRaster`, `LayerStyleRender`, distortion warp kernel), layers/masks/selections/paths/type/shapes/paint/styles, Camera Raw window, Photoshop chrome (`Photoshop/Chrome/`: `PSCommands` menus+keys, `PSBars` options bar with `PSOptionsBar.register`, `PSToolBar`, `DocCanvasView`, `PSDock`), files (`Photoshop/Files/`), CLI/MCP `doc` commands.

Model additions go into `Sources/PhotonCore/Document.swift` (or a new model file of yours) as additive, leniently decoded fields; touch only the struct you're told to, to keep merges clean. Menu items: only your own section of `Chrome/PSCommands.swift`.
