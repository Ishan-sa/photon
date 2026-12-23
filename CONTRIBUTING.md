# Contributing to Photon

Thanks for helping. This page covers building, testing, checking a change in the app with the test harness, and how commits are written.

## Build

You need macOS 15 or later on Apple silicon and Xcode 26.4 or later (Swift 6.3). There are no dependencies to fetch.

```bash
swift build --jobs 4          # debug build: Photon, photon-cli, photon-mcp
scripts/build-app.sh --no-install   # release Photon.app in build/, ad-hoc signed
```

`--jobs 4` keeps a build from taking the whole machine; drop it if you like.

Running `.build/debug/Photon` skips the app bundle, so there's no Dock icon and Finder doesn't know the `.photon` document type; `scripts/build-app.sh` makes the real app, with `photon-cli` and `photon-mcp` inside it (`Photon.app/Contents/MacOS/`).

## Project layout

One Swift package (`Package.swift`), no dependencies:

| Path | What's there |
| --- | --- |
| `Sources/PhotonCore/` | Everything that can be tested without a window: the develop pipeline, adjustment layers and masks, the `.photon` document model and renderer, PSD import and export, selections, paths, type, warps, AI mask and engine plumbing, export, sidecars, and both shortcut tables |
| `Sources/Photon/` | The SwiftUI app. `Lightroom/` and `Library/` are Photos mode; `Photoshop/` is Compose, one folder per area (Layers, Masks, Selection, Paint, Type, Filters, PSD…); the files at the top are the shared window, panels and develop sections |
| `Sources/PhotonAgent/` | The operations `photon-cli` and `photon-mcp` share: one file per feature, each registering its MCP tools and CLI commands |
| `Sources/photon-cli/`, `Sources/photon-mcp/` | The two thin executables |
| `Tests/PhotonCoreTests/`, `Tests/PhotonAgentTests/` | Swift Testing suites for the two libraries |
| `Resources/` | `Info.plist` and the icon artwork |
| `scripts/` | `build-app.sh`, `release.sh`, `test-exfat.sh` and the icon generators |
| `docs/` | The guide, the CLI and MCP reference, shortcut lists and audits, screenshots, and `superpowers/` (the design specs and the plans each feature was built from) |

How the pieces fit:
- **Pipeline:** Core Image throughout, with custom Metal kernels (compiled at run time from source in `PhotonCore`) for tone, perspective warp, every adjustment layer and mask algebra. The preview and the export run the same code.
- **Edits are files:** a photo's develop settings, layers and library metadata live in `<photo>.photon.json` beside it; a Compose document is a `.photon` package holding `document.json`, its bitmaps and a preview. The app, the CLI and the MCP server read and write the same files, and the app reloads when they change.
- **The test harness:** the app accepts `--harness` flags that open photos or documents, run commands and save a snapshot of the window, so features can be checked without anyone at the screen. See [the harness](#checking-a-change-in-the-app-the-harness).

## Where code goes

- **`Sources/PhotonCore/`**: anything that can be tested without a window. Image maths, the develop pipeline, layers, masks, the document model and renderer, file formats, shortcut tables. Put the logic of a new feature here and test it.
- **`Sources/Photon/`**: the SwiftUI app. Photos mode is `Lightroom/` and `Library/`; Compose is `Photoshop/`, one folder per area.
- **`Sources/PhotonAgent/`**: operations for `photon-cli` and `photon-mcp`. A feature that changes a photo, a document or the library should also be reachable here: add a file for it and one registration line, with tests in `Tests/PhotonAgentTests/`. Then add its commands to [docs/cli-parity.md](docs/cli-parity.md): `CommandParityTests` fails for a button, menu item or tool in the app that has neither a tool nor a reason there.

Photos mode copies Lightroom Classic and Compose copies Photoshop: the same keys, menu places, dialog fields and wording. Look the behaviour up in Adobe's documentation rather than guess, and say in the pull request where Adobe doesn't document something. Don't copy Adobe's assets (cursors, icons, lens profiles, presets).

## Tests

Tests use Swift Testing (`import Testing`, `@Test`, `#expect`).

```bash
swift test --jobs 4                                  # everything, a few minutes (release: add -c release -Xswiftc -enable-testing, seconds)
swift test --filter LayerStyleRenderTests            # one suite
swift test --filter 'DocumentRenderTests/cachedRendersMatchFreshOnes'   # one test
scripts/test-exfat.sh                                # plus a check on a scratch exFAT volume
PHOTON_TEST_RAW=/path/to/photo.ARW swift test --filter BasicPanelTests  # RAW white-balance tests on a RAW of yours
PHOTON_TEST_ROOMS=<folder of copies> swift test --filter realRoomsTilted   # Upright on your photos, tilted by known amounts
PHOTON_TEST_THUMBS=<folder of copies> swift test --filter proxySizes        # thumbnails against Develop, by proxy size
PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable                # after changing PSShortcutTable or docs/shortcuts.md
```

The readers of files from elsewhere (PSD, DNG, `.lrsmcol`, `.photonmesh`, `.lcp`, XMP, sidecars, documents) are fuzzed with seeded, broken inputs in `HostileFileTests`, 150 rounds each. After changing one, run it for longer, and with another seed:

```bash
PHOTON_FUZZ_SEED=7 PHOTON_FUZZ_ROUNDS=5000 PHOTON_FUZZ_LOG=/tmp/fuzz.log PHOTON_FUZZ_KEEP=/tmp/bad.psd swift test --filter HostileFileTests/fuzzPSD
PHOTON_FUZZ_FILE=/tmp/bad.psd swift test --filter HostileFileTests/fuzzPSD     # the input that failed, again
```

Rules the suite relies on:

- **Never touch the user's things.** No real API keys, no real Keychain service, no files in `~/Library/Application Support/Photon`, no real presets or settings. Core tests that use engines run in their own `EngineScope` (the `.isolatedEngines` trait: in-memory keys, a private `UserDefaults` suite, a fake HTTP server, temporary model folders). Agent tests go through `Sandbox` in `Tests/PhotonAgentTests/Support.swift`, which points everything at temporary folders.
- **No network.** Cloud engines are tested against `StubProtocol`, a fake server.
- **Make your own pictures.** Tests draw what they need (`TestImages`, `Sandbox.photo`). A test that needs a real file (a camera RAW) must skip itself when the file isn't there.

### Continuous integration

`.github/workflows/ci.yml` runs a release build with testing enabled and its tests (`swift build -c release --build-tests -Xswiftc -enable-testing`, then `swift test -c release -Xswiftc -enable-testing --skip-build`; the whole suite takes seconds that way instead of minutes) on GitHub's Apple silicon macOS runner, with the newest Xcode there that has Swift 6.3 or later. It first checks that the runner has a Metal device, because Core Image runs Photon's kernels on the GPU (GitHub's runners have a virtual one).

GitHub sets `CI=true`. A few tests need something a runner doesn't have, so they're disabled when `CI` is set and always run on your Mac:

| Test | Why it's skipped on CI |
| --- | --- |
| `CloudEngineTests` (whole suite: OpenAI, Gemini, fal.ai and custom-server requests) | Writes test keys to the login Keychain (under a test service), which a CI runner doesn't have unlocked |
| `presenceIsFastEnoughOnAPreview` | A speed budget (1.5 s for a 2560 px Texture/Clarity/Dehaze render) meant for a real Apple GPU; a runner's virtual GPU is far slower |
| `createLayersSplitsTheEffectsAndLooksTheSame` | On a runner's virtual GPU the bevel split into layers renders visibly apart from the live bevel; on Apple GPUs they match. Not yet explained; what was ruled out is in the comment above the test |

To gate another test, give it a reason and add it to this table:

```swift
@Test(.disabled(if: ContinuousIntegration.isRunning, "what the runner lacks"))
```

Run `CI=true swift test` to see what CI will skip. The exFAT check and the RAW tests skip themselves on CI already (no `IS_EXFAT_DIR`, no RAW file).

## Checking a change in the app: the harness

The app has a test harness: launch flags that open photos or documents, change settings, run commands, press keys, then save a picture of the window and quit. Use it to check a change, or to make screenshots, without the app taking over your screen.

Run it only like this:

```bash
PHOTON_WINDOW_SCREEN=HIDDEN PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon --harness <flags…> --snapshot out.png --quit
```

- **`--harness`** hosts the window without taking focus and stops settings and workspaces from being saved.
- **`PHOTON_WINDOW_SCREEN`** names the display the windows go to (any part of its name). If no connected display matches, every window is invisible and click-through, but still lays out and draws, so snapshots work and nothing appears on your screen. Use a name that matches none of yours, like `HIDDEN` here.
- **`PHOTON_SUPPORT_DIR`** moves `~/Library/Application Support/Photon` (untitled documents, recovery, patterns, styles, actions) and **`PHOTON_LIBRARY_DIR`** the library files (and the thumbnails kept on disk; `PHOTON_CACHE_DIR` moves just those), so a run never touches yours. With `PHOTON_SUPPORT_DIR` set, autosave and recovery work in the harness too (`--ps-autosave`, `--ps-recover`).
- **`PHOTON_HARNESS_SIZE`** is the window size in points. Keep `1500x950` so snapshots compare.
- **`--snapshot out.png`** saves the window as it is at the end of the run; **`--quit`** exits when done. Always pass `--quit`.

Don't launch the app any other way to check a change, and don't use screen-control tools to click through it. If a feature can't be reached by the existing flags, add flags for it: the flow is `Debug.run` in `Sources/Photon/PhotonApp.swift`, Photos-mode flags (`--lr-…`) are in `Sources/Photon/Library/LibraryHarness.swift`, and Compose flags (`--ps-…`, `--doc`, `--new-doc`) are in `Sources/Photon/Photoshop/PSHarness.swift` and its extensions. Add a `PSHarness` extension for a new Compose area, with its flags listed at the top, and one call in `PSHarness.run`.

Examples:

```bash
# Photos: Develop with some settings, in the Before / After split
PHOTON_WINDOW_SCREEN=HIDDEN PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon --harness -beforeAfterSplit YES \
  --mode lightroom --open ~/scratch/photos --select a.jpg --set exposure=0.3 --set shadows=35 \
  --layout beforeAfter --snapshot out.png --quit

# Photos: Library grid, rate the selection, then real key presses
PHOTON_WINDOW_SCREEN=HIDDEN PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon --harness \
  --mode lightroom --open ~/scratch/photos --lr-select a.jpg,b.jpg --lr-rate 4 --lr-keys "g cmd+=" \
  --snapshot out.png --quit

# Compose: open a document and select a layer
PHOTON_WINDOW_SCREEN=HIDDEN PHOTON_HARNESS_SIZE=1500x950 .build/debug/Photon --harness \
  --mode photoshop --open ~/scratch/photos --doc ~/scratch/poster.photon --ps-select-layer "Curves 1" \
  --snapshot out.png --quit
```

`--lr-audit-suite <scratch folder>` makes its own photos there and checks Photos-mode features together (merges, Enhance, collections, filters, marks, Undo, saving, Remove, Auto Sync, Upright, thumbnails, drags), printing PASS/FAIL lines; run it with `PHOTON_LIBRARY_DIR` set to a scratch folder.

`--lr-listing-suite <scratch folder>` does the same for a property listing: Auto-Stack, HDR on many stacks, and Export with presets; its snapshots are in `<folder>/snapshots`.

`--open <folder>` is always needed (it starts the flow); the harness writes sidecars next to the photos it opens, so point it at **copies** in a scratch folder, never at your originals. `photon-cli doc …` is the quickest way to build a test document (see the README).

Look at every snapshot you rely on: a passing run only means nothing crashed.

A brush stroke still being painted (`--ps-paint-live`) shows thin lines in a snapshot where its tiles meet. Only the snapshot has them: Core Animation, which draws the screen, joins the tiles exactly.

## Commits and pull requests

- **Small commits**, each building and passing tests. One change per commit.
- **Plain messages** that say what changed for someone using Photon, starting with the area, in the present tense:
  - `Free Transform: the right-click menu has Split Warp and Puppet Warp`
  - `Shortcut table and docs: V cycles Move / Artboard`
  - `Tests: the Presence speed budget is skipped on CI`
- **No trailers.** No `Co-Authored-By` or generated-by lines in commit messages.
- **Keep shared files merge-friendly.** `PSTool.swift`, `PSShortcutTable.swift`, `PSCursorArt.swift`, `CanvasTools.swift`, `docs/shortcuts.md`, the menu files and `LightroomShortcuts.swift` are edited by many changes: add to them in small, separate hunks rather than reorganising them.
- **Docs move with the code.** A new key goes in `docs/shortcuts.md` (then regenerate the audit), a new CLI command or MCP tool in the tables of `docs/cli-and-mcp.md`.
- Before opening a pull request: `swift build` and `swift test` pass, the README, the guide and the docs match, and harness snapshots of anything visible are attached or described.

## Releases

`scripts/release.sh` builds, signs with a Developer ID (hardened runtime), notarizes and staples. It needs `PHOTON_SIGN_IDENTITY` and `PHOTON_NOTARY_PROFILE`; run it without them to see what to set up. Only maintainers with the Developer ID can make a release.
