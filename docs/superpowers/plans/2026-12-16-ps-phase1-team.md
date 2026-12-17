# Photoshop mode phase 1: team brief

Spec: `docs/superpowers/specs/2026-12-16-photoshop-documents-design.md` (read it first; phase 1 section and everything it relies on).

## Rules for every agent

- Repo: Photon, a native macOS photo editor (SwiftPM; Swift 6.3, language mode 5, macOS 15; SwiftUI + Core Image/Metal). Targets: PhotonCore, Photon (app), PhotonAgent, photon-cli, photon-mcp. Tests: Swift Testing in `Tests/PhotonCoreTests` and `Tests/PhotonAgentTests`.
- You work in your own git worktree on your own branch. Commit in small steps with plain one-line messages in Ishan's style ("Layers panel shows …"). **Never add a Co-Authored-By or any Claude/AI trailer to a commit. Never push.**
- Own only the files listed for you. You may create new files under the folders named for you. If you truly must touch a file owned by someone else, keep the edit tiny and say so in your report.
- The shared groundwork (do not change its public shape; additive helpers are fine if you say so): `Sources/PhotonCore/Document.swift`, `DocumentPackage.swift`, `VectorPath.swift`; `Sources/Photon/Photoshop/DocumentModel.swift` (per-document state + history: use `change(label:)`, `beginGesture/live/endGesture`), `DocumentSession.swift` (open documents, active doc, tool, colours, sheets), `PSTool.swift`, `CanvasTools.swift` (CanvasMapping, CanvasEvent, CanvasToolHandler, routing), `PSHarness.swift`.
- Stubs with fixed names live in the owner files below; implement them, keep the names/signatures (you may add parameters with defaults and add more API).
- Non-destructive recipes, Photoshop behaviour and Photoshop shortcuts. Speed matters: a document should feel as live as Lightroom mode.
- `swift build` and `swift test` must pass before you finish. Add tests for core logic.
- Screenshots: the harness is `.build/debug/Photon --harness --open <folder> --mode photoshop … --snapshot out.png --quit`, ALWAYS with env `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950`. Never take over the screen or click in the user's other apps; never run the app without that env var. Use a scratch folder of copies for photos (e.g. copy from `~/Desktop/ishaninit/pictures/*.jpg`); never write into original photo folders.
- Your harness flags go in your own `extension PSHarness` (see PSHarness.swift's list).
- Finish with a short report: what works, what you verified (and how), what is left or shaky, files you touched outside your ownership.
