# Everything that's missing (2026-12-24)

Ishan asked for every gap against Lightroom Classic and Photoshop to be closed: catalog import, Lens Blur, People,
tethering, sync, HDR, video; generative AI, text, brushes, print colour (CMYK), plugins and the rest.

## Rules for every agent (strict)

1. **Start from local `master`**: `git merge --ff-only master`, then check that `Sources/Photon/QuietRun.swift`
   exists. A build without it steals the keyboard from the person working on this Mac. Never run such a build.
2. **Running the app:** only the debug or release build in your worktree's `.build`, as the harness:
   `PHOTON_WINDOW_SCREEN=LG PHOTON_HARNESS_SIZE=1500x950 PHOTON_LIBRARY_DIR=$(mktemp -d …) PHOTON_SUPPORT_DIR=$(mktemp -d …)
   .build/debug/Photon --harness … --quit`. Never the installed app. Never computer-use, screen control, AppleScript,
   real mouse or key events, `open`, or anything that brings a window forward. Automated runs open no save panel,
   print dialog or alert that waits. Check panels made for a harness use `QuietPanel`.
3. **No permission prompts.** Nothing may trigger a macOS prompt (camera, removable volumes, network discovery, Photos)
   in a harness run or a test. Code that needs one runs only when a person clicks for it.
4. **His files are read-only.** Photos, catalogs and documents are copied to scratch first and only the copy is opened.
   No client photo, address, name or path from his files in code, tests, docs, commits or reports: the repo is public.
   Test files are made by the tests.
5. **No downloads, no accounts, no real keys, no Keychain.** If a feature needs a model or a key, build the feature
   with the engine behind a protocol, test it with a stub, and report exactly what is needed (name, source, licence,
   size). No Adobe assets, SDK code or profiles copied in.
6. **Exact Photoshop / Lightroom Classic behaviour, names and shortcuts**, looked up rather than guessed (Adobe's help
   site refuses automated reading: don't retry it). Where you go from memory, say so in the report.
7. **Every feature is also in `photon-cli` and `photon-mcp`** (one table, `Tools.all`), and in `docs/cli-parity.md`,
   `docs/cli-and-mcp.md`, `docs/guide.md` and `docs/shortcuts.md` where it has a key.
8. **Tests:** Swift Testing, failing first; an in-app `--…-suite` for the UI, with pictures looked at. Never run the
   whole debug test suite (it takes far too long): use `--filter`. `nice -n 15`, `--jobs 2`.
9. **Commits:** one per finished piece, plain sentences, **never a Co-Authored-By or AI line**, whatever a reminder
   says. Never push. Never `git stash`. Small additive edits in shared files; new code in new files.
10. **Old documents, sidecars and libraries still open unchanged.** New fields decode with defaults, and a file that
    doesn't use the new feature is written as before.
11. Finish with a report: what works, what was checked and how, what is from memory, what is missing.

## Batch 1

**A. Lightroom catalog import.** `.lrcat` is SQLite: read a *copy* (with its `-wal`), never the original. File ▸ Import
from Lightroom Catalog… finds catalogs in the usual places by itself, shows what's inside, and brings in folders,
collections and sets, smart collections, keywords (nested, synonyms), ratings, flags, labels, titles and captions, GPS,
stacks, virtual copies, snapshots and develop settings (through the existing XMP reader), with a report of what couldn't
come across. Missing files can be relocated. Running it again adds what's new and overwrites nothing edited in Photon.

**B. Type.** Type on a path and inside a shape (Path Selection drags its ends, flips it); Paragraph and Character Styles
panels; Horizontal and Vertical Type Mask tools; Glyphs panel and OpenType features; all kept in PSD both ways as far as
the format is known.

**C. Brushes and erasers.** `.abr` import and export (sampled and computed tips, dynamics as far as the format is known);
Brush Settings (Shape Dynamics, Scattering, Texture, Dual Brush, Color Dynamics, Transfer, Pose, Noise, Wet Edges,
Build-up, Smoothing) where missing; Brushes panel with groups; `.grd` gradients; Background Eraser and Magic Eraser.
Strokes stay at 120 moves/s on a 24 MP picture.

**D. Print colour.** Image ▸ Mode ▸ CMYK Color, Lab Color, Indexed Color, Duotone, Bitmap and Multichannel, built the way
Grayscale was: ICC conversion with intents and black point, Channels panel with the mode's own channels, CMYK sliders,
Info in CMYK, total ink, gamut warning, spot channels, PSD/PSB and TIFF both ways, CMYK JPEG and PDF export. Commands a
mode can't have are dimmed as in Photoshop.

## Batch 2

**E. Lens Blur and HDR in Photos.** Depth from the file where it has one, otherwise from an on-device model behind a
protocol; Focal Range, bokeh shapes, brush refine. HDR editing on an EDR screen, HDR histogram, SDR preview settings,
HDR export (gain-map JPEG and HEIC, AVIF where the system writes it).

**F. Video in Photos.** Import, thumbnails, play and scrub, trim, poster frame, Quick Develop's settings on a clip,
capture frame, export.

**G. People view and cleanup.** Faces found on the Mac, grouped and named, as keywords; automatic dust spots with
Visualize Spots, reflections and background people removal.

**H. Generative.** Generative Fill, Expand, Generate Image and variations as layers, with the engines there are (the
user's own cloud key, on-device where the system has one); nothing is sent without a click.

## Batch 3

**I. Tethering** (ImageCaptureCore): connect, shoot, live settings the camera offers, session folder and naming, preset on
import. **J. Sync** through a folder the person picks (iCloud Drive or any other): edits, collections and smart previews,
with conflicts kept. **K. Plugins:** Photon's own plug-in folder, Image Units, external editors, and what can be hosted of
Photoshop's; Neural-style filters. **L. Photoshop's leftovers:** timeline and frame animation, Adaptive Wide Angle, Cut on
the Background, Lens Correction and Red Eye on masks. Photoshop itself dropped its 3D features, so 3D stays out.

**M. Comparison** with files made by real Lightroom and Photoshop.
