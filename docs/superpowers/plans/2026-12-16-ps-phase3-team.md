# Photoshop mode phase 3: team brief

Rules: exactly as in `2026-12-16-ps-phase1-team.md` (read it): own worktree/branch, small plain commits, **never any Co-Authored-By/AI trailer, never push**, own only your files, `swift build` + `swift test` green, harness only with `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950`, scratch copies of photos, report at the end. Merge `master` into your branch before you finish.

Spec: `docs/superpowers/specs/2026-12-16-photoshop-documents-design.md`, phase 3. Shortcuts: `docs/shortcuts.md` (Photoshop) — exact keys.

Merged so far (phases 1–2): documents and package, compositor (`DocumentRenderer`, `LayerRaster` — already renders text, shapes, paint, fills, gradients, Drop Shadow), layer ops and Layers/Properties panels (`Photoshop/Layers/`), Move/Free Transform/Crop/Image menu, masks + gestures + clipping, selections (`DocumentSelection*`, `Selection.swift`, `Selection/`), smart selections, Pen/paths/vector masks (`PenTools.swift`, `Paths/`, `PhotonCore/PathEditing*.swift`), Camera Raw window, Photoshop chrome (`Chrome/`: canvas, options bar `PSOptionsBar.register`, tool bar, `PSCommands` menus/keys, dock), files, CLI/MCP `doc` commands.

Phase 3 groundwork (just committed): `PSTool.shippedPhase = 3`; routing in `CanvasTools.swift` — Brush/Pencil/Eraser/Gradient → `PaintToolHandler` (stub forwards to `MaskPaintToolHandler`), Paint Bucket → `PaintBucketToolHandler`, Type → `TypeToolHandler`, shapes → `ShapeToolHandler`; stubs in `Photoshop/TypeTool.swift`, `ShapeTools.swift`, `PaintTools.swift` (+ `PSColorPickerSheet`), `LayerStyles.swift` (`LayerStyleSheet`); `PSSheet.layerStyle(id)` and `.colorPicker(foreground:)` presented; harness hooks `typeTool`, `shapes`, `painting`, `styles`.

Menus/keys live in `Chrome/PSCommands.swift`; keep your edits there to your own menu items, small and self-contained.
