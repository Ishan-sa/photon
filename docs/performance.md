# Performance: big catalogues and 100 MP files

What Photon does with a 5,000-photo folder, 200 RAW files, a 100-megapixel 16-bit photo and a
16-bit document with 20 layers: how it was measured, the numbers before and after three rounds of
fixes, what was fixed, and what is still slow. The Photos round (the recycling Grid and RAW
decoding off the main thread) is [further down](#photos-round-a-recycling-grid-and-raws-decoded-off-the-main-thread),
and after it the [second Photos round](#photos-round-2-develop-panels-grid-cells-marks-on-500-photos-modules)
(Develop's panels, the Grid's cells, marks on many photos, switching modules) and the
[closed documents round](#closed-documents-round-what-kept-a-closed-documents-memory).

## Method

**Machine.** MacBook Pro, Apple M3 Pro (12 cores), 18 GB, macOS 27.2. Release build
(`swift build -c release`). Three other builds were running on the same Mac during the runs (load
average around 7, little free memory), so timings move by ±20% between runs and memory figures
more than that; every "before" and "after" below came from the same harness on the same data,
run back to back.

**Data** (generated, never real photo folders; the scripts are in `scripts/perf/`):

- 5,000 JPEGs, 1200 × 800, 310 MB in all: shapes and gradients with grain, EXIF capture dates
  spread over 2018–2026 and not in file-name order, five camera models, XMP ratings on most and
  colour labels on a fifth (`make-library.swift`).
- 200 Sony ARW files (24–33 MP, no JPEG partners): clones of four RAWs.
- A 12288 × 8192 (100 MP) photo, as a 16-bit TIFF (604 MB) and a JPEG (62 MB)
  (`make-100mp.swift`).
- A 6000 × 4000, 16 bits/channel, ProPhoto RGB document with 20 layers: white Background, four
  placed photos (two converted to smart objects), Curves, Levels, Hue/Saturation, Exposure and
  Vibrance adjustment layers, a colour fill and a gradient fill, three type layers, three Stamp
  Visible pixel layers, two empty pixel layers, and masks on four layers.

**The harness.** Everything runs in the hidden harness window (`PHOTON_WINDOW_SCREEN=LG
PHOTON_HARNESS_SIZE=1500x950 Photon --harness --open <folder> --perf-… --quit`), with the flags
in `Sources/Photon/PerfHarness.swift` and `PerfCompose.swift`:

| Flag | Measures |
|---|---|
| `--perf-library` | re-open (scan), thumbnails, Grid scroll, five Library Filter changes, Sort by Capture Time, clicking photos in the Grid, the thumbnail size slider, stepping through photos in Develop (`--perf-phases` picks some of thumbs, scroll, filter, sort, select, cellsize, develop; `marks`, `modules`, `edited` and `autosync` only when asked for) |
| `--perf-develop-steps n`, `--perf-develop-pause ms` | how many photos Develop steps through, and a pause on each (as a person looks at it); each step's main-thread busy time, split into the switch until drawn, until the photo has loaded, until its frame, and after it, with the busy time of an idle step for comparison (`MainBusy`: a run loop observer, wake to sleep) |
| `--perf-phases marks` | the rating, flag and label keys on 500 selected photos in the Grid, each until drawn, then back; once saved, ten of the sidecars are checked against the window (`diskMatches`). Writes sidecars: run it on a copy |
| `--perf-phases modules` | Library Grid → Develop → Grid, three times, each until drawn |
| `--perf-edit-during-load` | an Exposure change while the next photo loads: checks it lands on that photo and shows (`--perf-loading-snapshot out.png`: the photo area while a RAW loads) |
| `--perf-sample out.txt` | a profile of the main thread during `--perf-sample-phases a,b` (`PerfSampler`): return addresses by samples, for `atos`, and `out.txt.folded`, every stack with its samples (flame-graph input); `--perf-sample-part switch\|load\|after` profiles only that part of each Develop step |
| `--perf-slider` | an Exposure drag on the current photo, fitted and at 100%: each change until the GPU finished the frame showing it |
| `--perf-brush WxH` | Compose at 120 pointer moves a second, through the canvas's own mouse events: painting tools, selections, Move, Free Transform, sliders, zoom, scroll (`--perf-brush-only a,b` runs some of them; `--perf-brush-gray`, `--perf-brush-cmyk` and `--perf-brush-lab` do it in a document of that mode) |
| `--perf-photos-smooth` | Develop at 120 steps a second: sliders, a mask stroke, panning (`--perf-photos-only a,b`) |
| `--perf-export <dir>` | the current photo at full size (JPEG 90), and the folder's first 50 |
| `--perf-edit-in-compose`, `--perf-compose-open <file>` | Edit in Compose / File ▸ Open of a photo, until the canvas shows it |
| `--perf-layers20 WxH` | builds the 20-layer document above, step by step |
| `--perf-zoom` | zoom 25%…200% (until the canvas is up to date) and 60 pan steps at 100% |
| `--perf-save <dir>` | Save As `.photon`, PSD export, close, reopen |
| `--perf-close`, `--perf-idle ms` | close every document; memory once things settle (second by second, with malloc's own count and the dirty memory per VM tag) |
| `--perf-relief-steps` | during `--perf-idle`: the footprint after emptying each Core Image cache and after malloc's pressure relief |
| `--perf-out file.json` | everything as JSON as well |

Each phase reports its wall time, **the longest main-thread stall** during it (a background thread
pings the main queue every 3 ms; the longest wait for an answer is how long the main thread was
blocked) and the number of stalls over 100 ms, the **footprint** (what Activity Monitor shows:
`phys_footprint`) at its end and its peak, sampled every 3 ms.

**Grid scroll** moves the Grid's scroll view by a fixed step at each 60 Hz tick, then lays out and
draws the window. *Work* is the main-thread time of that frame; *frame* is the time from one tick
to the next as it really happened (when the main thread is busy, the next tick comes late). A
frame longer than 25 ms (1.5 ticks) is a **dropped frame**.

Hot spots were found with `sample <pid>` during the phase; memory with `footprint`, `vmmap`,
`heap` and `leaks --traceTree`. In the Photos round `sample` couldn't attach to the harness
process (it hung), so `--perf-sample` does the same from inside: a background thread stops the
main thread every millisecond, walks its frame pointers and lets it go; `atos -o Photon -l <load
address>` names the addresses it writes.

## Results

### Photos: 5,000 JPEGs

| | Before | After |
|---|---|---|
| Open the folder (main thread) | 503 ms | 140 ms |
| Open it again | 520 ms | 149 ms |
| Every thumbnail made (first open) | 73.7 s | 1.1 s |
| Every thumbnail made (open again) | 74.8 s | 1.8 s |
| Grid scroll, 2,400 pt/s: dropped frames | 90 of 600 | 0 of 600 |
| — frame p95 / main-thread work p95 | 86 / 85 ms | 18 / 15 ms |
| Grid scroll, 14,400 pt/s: dropped frames | 90 of 200 | 0 of 200 |
| — frame p95 / stalls over 100 ms | 119 ms / 19 | 18 ms / 0 |
| Filter: rating ≥ 3 stars (main thread) | 6,032 ms | 120 ms |
| Filter: Flagged | 134 ms | 90 ms |
| Filter: text "IMG_01" | 347 ms | 113 ms |
| Filter: red label | 519 ms | 102 ms |
| Filter: off | 352 ms | 67 ms |
| Sort by Capture Time | 4,437 ms | 100 ms |
| Develop, next photo until its frame is on screen: p50 / max | 1,995 / 10,690 ms | 169 / 300 ms |
| Footprint, peak over the whole run | 904 MB | 882 MB |
| Scrolling through all 5,000 in the Grid: footprint a second after it stops | 2.9 GB (never comes back) | 0.78 GB |

### Photos: 200 RAW files (ARW, no JPEG partners)

| | Before | After |
|---|---|---|
| Every thumbnail made | 40.0 s | 17.1 s |
| Footprint, peak while they're made | 3.0 GB | 3.45 GB |
| Filters (main thread) | 19–83 ms | 11–62 ms |
| Develop, next RAW until its frame is on screen (p50) | 365 ms | 365 ms (see below) |

### Photos: the 100 MP 16-bit TIFF

| | Before | After |
|---|---|---|
| Exposure drag, fitted: change → frame on screen, p50 / p95 | 39 / 41 ms | 39 / 41 ms |
| Exposure drag at 100%: p50 / p95 | 38 / 46 ms | 38 / 46 ms |
| Export at full size (JPEG 90, 48 MB) | 837 ms, peak 2.06 GB | 851 ms, peak 2.06 GB |

These were within budget; nothing changed here.

### Compose: the 100 MP photo (Edit in Compose: ProPhoto RGB, 16 bits)

| | Before | After |
|---|---|---|
| Edit in Compose: main thread blocked by the command | 979–2,216 ms | 16 ms |
| — longest main-thread stall until the canvas shows it | 1.7–3.0 s | 0.46 s |
| — canvas first shows it | 2.4–3.6 s | 2.9 s |
| Zoom 25% → 200%: render p50 / slowest (the first 100% view) | 72 ms / 1.0–1.5 s | 70 ms / 1.0–1.1 s |
| Pan at 100%: main-thread work per step, p95 | 4 ms | 4 ms |
| Save (`.photon`) | 52–59 ms | 55–67 ms |
| PSD export (1.09 GB file) | 4.1–4.5 s, +4.18 GB, peak 4.75–4.91 GB | 3.3–3.8 s, +2.40 GB, peak 2.96 GB |
| Close, reopen: until the canvas shows it | 1.3–1.45 s (stall 0.7 s) | 0.9 s (stall 0.1–0.4 s) |
| Footprint once every document is closed | 0.85–3.0 GB | 2.2 GB (see below) |

### Compose: 6000 × 4000, 16 bits, 20 layers

| | Before | After |
|---|---|---|
| Building it (every step, main thread) | 7.9 s | 5.6 s |
| — Stamp Visible, each | 3.05 s | 2.19 s |
| — Convert to Smart Object | 603 ms | 17 ms |
| Canvas first shows all 20 layers | 1.47 s | 1.46 s |
| Zoom: render p50 / slowest | 33 ms / 1.0 s | 34 ms / 1.0 s |
| Pan at 100%: main-thread work p95; up to date after | 2.4 ms; 1.3 s | 5.2 ms; 0.76 s |
| Save (`.photon`) | 1.87 s | 1.96 s |
| PSD export (747 MB, 20 layers) | 19.8 s, +4.48 GB, peak 5.65 GB | 16.3 s, +1.28 GB, peak 3.76 GB |
| Close, reopen: until the canvas shows it | 2.68 s (stall 1.95 s) | 1.23 s (stall 0.12 s) |
| Footprint once every document is closed | 3.9 GB | 1.37 GB |

### Compose, second round: Stamp Visible, Save, memory after a PSD export

Measured on 21 December 2026 against `master` at 68e133b ("before"), same machine and data,
release builds, before and after runs interleaved (three or four of each; other agents were
building, load average 5–7). Ranges are over the runs.

| | Before | After |
|---|---|---|
| 20 layers: building it (every step, main thread) | 5.7–11.6 s | 2.0–2.5 s |
| — Stamp Visible, the slowest of the three | 2.06–3.92 s | 0.87–1.21 s (the first: 0.23–0.40 s) |
| — footprint once built | 774–939 MB | 914–942 MB |
| 20 layers: Save (`.photon`), main thread | 0.83–2.35 s | 7–14 ms |
| — its preview in the package, written in the background | (inside the save) | 0.45–0.54 s after ⌘S |
| 20 layers: PSD export | 19.0–21.8 s, +1.12–1.50 GB, peak 3.8 GB | 13.1–16.8 s, −0.20…+0.28 GB, peak 3.6–4.3 GB |
| 20 layers: footprint once every document is closed | 1.38–1.43 GB | 0.50–0.68 GB |
| 100 MP: PSD export (1.09 GB file) | 3.6–4.3 s, +2.40–2.42 GB, peak 2.97 GB | 3.5–4.7 s, −0.04…+0.62 GB, peak 2.62–2.80 GB |
| 100 MP: footprint after the export, document still open | 2.96–2.97 GB | 1.0–1.16 GB |
| 100 MP: footprint once every document is closed | 1.76–2.21 GB | 0.24–0.39 GB |

Before, the 100 MP figure after closing came down by itself only sometimes: to 0.21 GB after 25 s
in one run, not at all in 25 s in another (see 13 below).

## What was fixed

Each fix keeps what the app does and how images look; only when and where the work happens
changed.

1. **Thumbnails** (`LibraryModel.loadThumbnails`, `PhotonCore/BackgroundBatch.swift`). They were
   made one at a time, and each one hopped to the main thread on its own, where it walked all
   5,000 photos to find its own and made the Grid and filmstrip redraw: 5,000 redraws of 5,000
   cells. Now they're made a few at a time (half the cores; RAW files without a JPEG partner three
   at a time, after the rest, as each decodes whole) and handed over in batches, one redraw per
   batch. A new folder stops the old folder's work. 73.7 s → 1.1 s; RAW 40 s → 17 s. Tests:
   `BackgroundBatchTests`.
2. **Edited badges** (`LibraryModel.isEdited`). Each Grid and filmstrip cell read its photo's
   sidecar (or its XMP) on the main thread the first time it was drawn, and stored the result in
   the model *while the views were drawing*, which made every other cell draw again. Whether each
   photo has edits is now read off the main thread when the folder opens (and again for a sidecar
   another program changed). This was most of the Grid's dropped frames (90 → 0).
3. **Filmstrip stack positions** (`Filmstrip.swift`). Every thumbnail worked out the whole
   folder's stack positions: 5,000 × 5,000 per update. Now once per update. With 1 and 2 this
   took Develop's photo switch from 2 s (up to 10 s) to 0.17–0.24 s.
4. **Capture dates** (`PhotoInfo.exifDate`, `LibraryModel.prefetchCaptureDates`). Sorting by
   Capture Time read 5,000 files on the main thread and made a new `DateFormatter` for each date;
   the dates are now read off the main thread when the folder opens, with one formatter. 4.4 s →
   0.1 s.
5. **The shown photos** (`LibraryModel.visibleItems`). The Grid, filmstrip, filter bar, Folders
   panel and the selection logic each filtered and sorted all photos on every update; now it's
   worked out once per change (a memo keyed by revision counters, which still lets each view
   observe what it depends on). With 2 and 4 this took filter changes from 0.13–6 s to
   0.07–0.12 s.
6. **Folder scan** (`PhotoScanner.scan`). Each photo's virtual copies were found by going over
   every file name in the folder (5,000 × 5,000), and the sort made URL names in every
   comparison. One pass, names worked out once: 503 → 140 ms. The filmstrip and the folder list
   also stopped standardizing every photo's path on each update (`FolderDocuments.arrange`,
   `LibraryModel.folders`). Tests: `ScanSpeedTests` (same items in the same order as before).
7. **Thumbnails that were drawn** (`LibraryModel.noteThumbnailShown`, `RecentKeys`). A thumbnail
   keeps its decoded pixels once drawn (270 KB at 320 px, against about 40 KB before), so
   scrolling through 5,000 photos left 2.9 GB behind for good. Once more than 1,000 photos were
   shown and scrolling has stopped for a second, the ones shown longest ago are made again from
   their files (the same pixels, not decoded until drawn again). 2.9 GB → 0.78 GB.
8. **Edit in Compose** (`DocumentSession.makeDocument`). The package's preview (the whole photo
   developed and shrunk to 1600 px) was made on the main thread before the document showed; it's
   now made in the background and written into the package when ready (unless a save wrote one
   first). Main thread 1–2.2 s → 16 ms. The History panel's snapshot thumbnail was also rendered on
   the main thread, inside every step that changed the document; now off it (Convert to Smart
   Object on the 20-layer document: 603 → 17 ms).
9. **PSD export** (`PSDFile.write(to:)`, `PSDChannelBuilder`). The file was built as one `Data`,
   each section copied into the one around it, then written; and each channel's buffer grew by
   doubling, leaving a trail of freed copies. Now the parts go straight into the file (atomically,
   as before) and each channel's buffer is reserved once. +4.2–4.5 GB → +1.3–2.4 GB. Tests:
   `PSDStreamTests` (the file is byte for byte what `PSDExport.data` builds, 8 and 16 bits, and
   reads back).
10. **Closing a document** (`DocumentSession.discard`). Menus SwiftUI built while a document was
    active (Layer ▸ Rasterize's items, for one) keep the closed `DocumentModel` alive until they're
    built again, and with it its renderer's caches: gigabytes for a 100 MP document. Its renders
    are now dropped when it closes. 20-layer document: 3.9 GB → 1.37 GB once closed.
11. **Writing a 16-bit layer** (`PhotonCore/PNGWriter.swift`, `DocumentPackage.writePNG`). Stamp
    Visible, merges, pastes and strokes store their bitmap as a 16-bit PNG; ImageIO filtered every
    row adaptively and deflated the whole image on one thread: 1.5–3.5 s for 24 MP. The new
    writer splits the rows into bands, filters them with Up and deflates the bands at once at zlib
    level 2, each band ending on a byte boundary so they join into one zlib stream (as pigz does).
    6000 × 4000 × 16 bits: 1.5–3.5 s → 0.1–0.4 s, files the same size or smaller. It stays PNG,
    so old documents, PSD export and anything reading the assets are untouched: the file decodes
    to exactly the numbers ImageIO's does (straight alpha computed with vImage, as ImageIO does),
    with the same ICC profile (ImageIO rewrites Adobe RGB's; this one keeps the colour space's
    own, which reads back as Adobe RGB by name). Other layouts (grey masks, BGRA, floats) still go
    to ImageIO. Also, `DocumentPixels.cgImage` now renders into its own memory instead of
    returning `createCGImage`'s image, which rendered again into a new 200 MB copy each time its
    bytes were read and, for opaque images, went through half floats (up to 32/65535 off; now
    within 1). Tests: `PNGWriterTests` (8/16 bits, four profiles, three alpha layouts, both byte
    orders, tiny and tall images, against ImageIO's own PNG of the same bitmap).
12. **Save** (`PhotonCore/PackagePreviews.swift`, `DocumentSession.save`/`saveAs`). The package's
    `preview.jpg` was rendered inside ⌘S on the main thread (0.8–2.4 s for the 20-layer document).
    Now the save writes `document.json`, deletes the old preview at once and renders the new one
    in the background; a newer save's preview wins over an older one still rendering, and Quit
    waits for the ones in flight (`applicationShouldTerminate`). So the preview on disk is always
    the saved state's or missing (the filmstrip keeps showing the old thumbnail until the new one
    lands), never an older state's, even when Photon quits right after ⌘S. Edit in Compose's
    first preview goes through the same queue and never overwrites a save's. Tests:
    `PackagePreviewsTests`.
13. **Memory after a PSD export** (`PhotonCore/MappedBytes.swift`, `PSDExport`, `PSDFormat`).
    Found with `--perf-idle` and `--perf-relief-steps`: after closing, 1.9 GB of the 2.1 GB was
    dirty "Malloc Large" memory that malloc itself counted as free (it held 0.3 GB), and neither
    emptying Core Image's caches nor `malloc_zone_pressure_relief` gave any of it back; macOS's
    allocator keeps freed large blocks on a reclaim list and returns them when it chooses (25 s
    in one run, never in another). They were the export's channel buffers, the composite and the
    rendered rows. These now live in their own anonymous mappings, unmapped the moment they're
    freed. 100 MP: 2.2 GB → 0.24–0.39 GB once closed; the export itself no longer grows the
    footprint (+2.4 GB → about 0). The PNG writer's buffers use the same mappings. Tests:
    `MappedBytesTests`, `PSDStreamTests`.

The harness flags themselves (and the `FrameClock`, `StallWatch` and `Probe` they use) are only
active with a `--perf-` flag.

## Photos round: a recycling Grid, and RAWs decoded off the main thread

Same machine, data and harness; release builds of the branch before this round (`2f59a14`, with
the new phases) and after it, run alternately. Two other agents were building throughout (load
average 6–30), so single numbers move by 20–30%: each row gives both runs.

### Photos: 5,000 JPEGs

| | Before | After |
|---|---|---|
| Click a photo in the Grid, until the window has drawn it: p50 / p95 | 75, 73 / 81, 81 ms | 20, 21 / 26, 23 ms |
| Develop, next photo until its frame is on screen: p50 | 249, 235 ms | 167, 178 ms |
| — main-thread stalls over 100 ms in 20 steps | 27, 18 | 7, 4 |
| Filter changes (five), update and draw | 61–114 ms | 42–100 ms |
| Sort by Capture Time, update and draw | 74, 77 ms | 95, 102 ms |
| Thumbnail size slider, each step: p50 / p95 | 47, 65 / 99, 108 ms | 83, 84 / 161, 168 ms |
| Grid scroll at 2,400 and 14,400 pt/s: dropped frames | 0 of 600, 0 of 200 | 0 of 600, 0 of 200 |
| Scrolling through all 5,000 (7,200 pt/s): footprint peak | 2.85 GB | 0.86 GB |
| — then a 43,000 pt/s fling back: peak, dropped frames | 2.87 GB, 1 of 614 | 0.97 GB, 0 of 614 |
| — a few seconds after it stops | 0.73–0.76 GB | 0.73 GB |

### Photos: 200 RAW files (ARW), stepping through them in Develop

| | Before | After |
|---|---|---|
| Next photo until its frame is on screen: p50 / p95 | 585, 488 / 742, 747 ms | 353, 425 / 477, 612 ms |
| — with 0.8 s on each photo (the next one is decoded meanwhile) | (no decoding ahead) | 315 / 351 ms |
| Longest main-thread stall | 479, 530 ms | 148, 275 ms |
| Main-thread stalls over 100 ms in 20 steps | 52, 47 | 38, 47 |
| Footprint peak while stepping / a few seconds after | 3.2–3.7 GB / 0.25 GB | 3.4–4.1 GB / 0.25 GB |
| An Exposure change made while the photo loads | (blocked) | applied to that photo, shown once it's decoded (PASS) |

While a RAW decodes, its embedded camera preview shows at once, with "Loading…" under it.

### What was fixed

14. **The Grid and the filmstrip are an `NSCollectionView`** (`Lightroom/LibraryCollection.swift`,
    the geometry in `PhotonCore/LibraryGridGeometry.swift`). Only the cells on screen exist, and
    they're reused as it scrolls. Each cell is the same SwiftUI view as before in its own hosting
    view, reading its photo's thumbnail, marks, selection and stack from the model itself, so a
    thumbnail, a click or a rating redraws the few cells showing, and the list of 5,000 is only
    gone over when it changes. Clicks, ⌘/⇧-clicks, double-click, the badges, hover, tooltips and
    the drag source are the cells' own SwiftUI, as before; the right-click menu is built when it
    opens (Lightroom's photo menu, `LRMenuNS`); the drop (User Order) and its insertion bar are the
    collection view's, worked out with `LibraryDropSpot` on the cells in view; scroll-to-current
    moves as little as it can in the Grid and centres in the filmstrip, as before.
15. **Clicking a photo cost 3 folder listings of the 5,000 files** (`settings(for:)`'s clean-up of
    unused fill images listed the folder twice to find virtual copies, even with no fill folder;
    the Metadata panel's Sidecar Files listed it on every update). The clean-up now starts only
    when the photo has a fill folder, and Sidecar Files reuse the folder's listing for two
    seconds. With the folders list worked out once per change (the filmstrip asked on every
    update) and the Navigator drawing its little picture off the main thread (for a RAW that was
    another decode on the main thread), a click went from 69 to 20 ms.
16. **Drawn thumbnails are let go while scrolling.** The 2.9 GB peak wasn't the cells (the new
    Grid keeps only those on screen): it was the 5,000 thumbnails' decoded pixels, which were only
    trimmed once scrolling had stopped for a second, because trimming redrew the whole Grid. Now
    it redraws only the cells on screen, so the thumbnails shown longest ago are made again from
    their files a few times a second while scrolling: 2.85 GB → 0.86 GB.
17. **RAWs decode off the main thread** (`LibraryModel.loadSource`, `SourceImage.warm`). Core
    Image decoded the RAW inside the first frame's draw, on the main thread (0.12–0.4 s).
    Now the background task that opens the photo also draws a 64-px picture of it through a Core
    Image context of the photo's own, which decodes the RAW at proxy size into that context's
    caches; the photo's frames are then drawn in that context and find it decoded. Its own,
    because Core Image fills one context's caches one picture at a time and a draw in it waits for
    a fill going on (measured: a cached 0 ms draw took 278 ms while another RAW decoded in the same
    context, 0 ms in another): decoding the next RAW in the shared context would have held up the
    current one's frames. Meanwhile the RAW's embedded camera preview (`embeddedPreview`, 12–35 ms)
    shows, at the photo's size, with "Loading…", as Lightroom shows its embedded preview first.
    Edits made while it loads are kept and drawn once it's ready (`--perf-edit-during-load`).
18. **The next RAW is decoded ahead** (`prefetchNeighbours`): in Develop or Loupe, once the current
    photo is ready, the next one the way you're stepping is opened and decoded in its own context
    in the background; stepping onto it takes it (or waits for it if it's nearly done). One at a
    time, as each decode needs about 1 GB while it runs. Photos and contexts let go are freed off
    the main thread.

### Still slow after the Photos round

- **The thumbnail size slider: about 85 ms a step (p95 165 ms), against 50–65 before.** Each step
  draws every cell on screen again in its own hosting view, and a smaller size brings new cells
  (a new hosting view each, the first time). Sort changes are 20 ms slower for the same reason
  (every cell on screen is new).
- **Develop's panels cost the main thread about 100 ms per photo switch**, JPEG or RAW: SwiftUI
  laying out the right-hand panels again (the profile is all `sizeThatFits` in stacks), once when
  the photo changes and once when it has loaded (and once more for a RAW's embedded preview).
  That's what's left in the RAW numbers' stalls; making the panels cheaper to update is its own
  job.
- **Filter changes: 40–100 ms**, most of it SwiftUI updating the panels and filter bar that read the
  metadata, plus 5–15 ms working out which photos match (`PhotoKind.of` parses each file's
  extension each time).
- **Stepping through RAWs quickly needs more memory**: the current photo, the next one being
  decoded ahead, and the histogram's and Navigator's own decodes can overlap, about 0.4–0.9 GB
  more at the peak (3.4–4.1 GB against 3.2–3.7 GB). It all goes back a few seconds after.

## Photos round 2: Develop panels, Grid cells, marks on 500 photos, modules

Same machine, data and harness; release builds of `0a4c804` (master before this round, with this
round's harness) and of the branch after it, run alternately. Other agents were building
throughout (load average 7–31), so single numbers move by 20–30%: each row gives both runs where
there were two. The marks and module numbers are from a fresh copy of the 5,000 photos for each
build (the marks write sidecars).

### Photos: 5,000 JPEGs

| | Before | After |
|---|---|---|
| Develop, next photo: the switch until the window has drawn it (main thread), p50 | 105, 101 ms | 26, 27 ms |
| — with 0.3 s on each photo: the switch / until it has loaded / after its first frame | 95, 97 / 75, 75 / 32, 34 ms | 27, 37 / 20, 29 / 34, 72 ms |
| — the main thread busy for the whole step, p50 (an idle step: 19–20 / 29–45 ms) | 202, 207 ms | 88, 141 ms |
| — next photo until its frame is on screen, p50 | 192, 182 ms | 52, 56 ms |
| — main-thread stalls over 100 ms in 20 steps; the longest | 17, 15; 188 ms | 0, 0; 56–63 ms |
| Sort by Capture Time, until drawn (the Photos round started at 74, 77) | 94, 86 ms | 72, 53 ms |
| Thumbnail size slider, each step: p50 / p95 (started at 47, 65 / 99, 108) | 108, 86 / 184, 176 ms | 51, 45 / 75, 77 ms |
| Filter changes (five), until drawn | 49–142 ms | 37–81 ms |
| Click a photo in the Grid, until drawn, p50 | 24, 24 ms | 20, 18 ms |
| Grid scroll at 2,400 and 14,400 pt/s: dropped frames | 0, 0 | 0, 0 |
| Rating, flag or label key on 500 selected photos: until drawn / longest stall | 270–339 / 270–339 ms | 24–27 / 23–25 ms |
| — the sidecars on disk once saved match the window | 10 of 10 | 10 of 10 |
| Library Grid → Develop, until drawn | 318–326 ms | 142–182 ms |
| Develop → Library Grid, until drawn | 156–172 ms | 75–100 ms |
| Open the folder again: the call; the longest stall after it | 222; 350 ms | 200; 246 ms |

### Photos: 200 RAW files (ARW), 0.3 s on each in Develop

| | Before | After |
|---|---|---|
| The switch until drawn (main thread), p50 | 144 ms | 48 ms |
| Main thread busy until the photo has loaded, p50 | 160 ms | 42 ms |
| The whole step, p50 | 365 ms | 170 ms |
| Next photo until its frame is on screen, p50 | 322 ms | 127 ms |
| Main-thread stalls over 100 ms in 20 steps; the longest | 46; 184 ms | 0; 61 ms |
| An Exposure change made while the photo loads (`--perf-edit-during-load`) | PASS | PASS |

### What was fixed

19. **Develop's panels drew themselves again for every photo** (`LibraryModel.edit`,
    `Panels.swift`, `Docks.swift`). Every view showing a setting read it through `currentID` and
    the dictionary of every photo's settings, so every slider row, every panel round them and
    the dock itself were drawn and laid out again on each switch, then again when the photo had
    loaded: the dock was disabled while it loaded (every control in it changed), and the lines
    for the photo's size and camera settings went away and came back (everything under them
    moved twice). Now the views read the current photo's settings through one stored copy, which
    changes only when they're different (stepping onto an unedited photo changes nothing in the
    panels); each slider row compares what it shows before drawing again; the panels stay enabled
    while the next photo loads (edits then apply to it, as the keys' already did); those two lines
    keep their room while it loads; the History, Snapshots, Lens profile check box, Navigator
    picture and zoom readout are their own views; the window's title and Photos toolbar are their
    own content (the title went over all 5,000 photos on every switch); the right-click menus of
    presets, history steps, snapshots, layers and point colours are built when they open (SwiftUI
    built them on every update, and they read the selection, so every preset row was drawn again
    on each switch). Switch until drawn: 101–105 → 26–27 ms; stalls over 100 ms: 15–17 → 0.
20. **The Navigator decoded the photo again on the main thread** (`SourceImage.prepareProxy`). The
    photo kept one downsized copy, so the Navigator's (360 px) and the preview's (2,560 px)
    threw each other away, and each was decoded again in the next frame that asked. It keeps both
    now, and the Navigator's is made with the photo, off the main thread.
21. **Grid and filmstrip cells** (`LibraryCollection.swift`). A cell's SwiftUI view had an id per
    photo, so a cell reused for another photo (after a sort, or scrolling) was made again from
    nothing; and each step of the thumbnail slider drew every cell on screen again before the
    collection view had laid them out, then the new ones again (1,417 cells drawn for 10 steps).
    Now a cell keeps its view and is given the new values, isn't touched when it shows the same
    photo at the same place and size, and is drawn at a new size after the layout, once (719
    for the 10 steps). Sorting also stopped looking 5,000 photos up by URL afterwards (it sorts
    positions), reads the marks only when sorting by them, and the folders and stacks are worked
    out again only when the photos change, not when their order does.
22. **Marks on many photos** (`LibraryCatalog.saveInBackground`). A rating, flag or label key on
    500 photos wrote their 500 sidecars on the main thread, changing the catalog 500 times (each
    change compared whole), then the folder watcher rescanned the folder and read every sidecar's
    date on the main thread. From 50 photos on, the change shows at once and is saved in the
    background, in order, then kept as saved (`store`'s rules, the RAWs' `.xmp` too; a failure is
    shown and undoes it in the window). Every other sidecar write, opening another folder and
    quitting wait for those saves first. 270–339 → 24–27 ms.
23. **The folder watcher** (`refreshVirtualCopies`, `LibraryCatalog.refresh`). After every save in
    the folder (Develop's too, 0.6 s after each edit) it scanned the folder for virtual copies and
    read every sidecar's date on the main thread, about 0.15 s with 5,000 photos. Both now run off
    the main thread and leave alone what changed in Photon meanwhile. Metadata ▸ Sidecar Files
    keeps the folder's listing until something in it changes.
24. **Switching Library and Develop** (`DockView.firstBuild`, `DockLinger`). Building every Develop
    panel held the main thread for about 0.22 s, and taking them down again (in the same frame as
    building the Library's panels and Grid) another 0.07 s. The panels that fill the dock are
    built at once and the ones below it one a frame after; the docks of the module left stay,
    hidden, for 50 ms, so they're taken down after the new ones are drawn.

Changes you can see, all while something loads or opens: the Develop panels are no longer greyed
out for the 0.1–0.4 s a photo takes to load (they can be used then); the size line under the
file name and the camera line under the histogram stay (blank) instead of closing up; on
switching to Develop the panels below the dock's height appear over the next few frames.

### Still slow after this round

- **Library → Develop: 0.14–0.18 s.** Building the panels that fill the dock (Histogram, Tools,
  Basic: a few hundred SwiftUI views, a few dozen AppKit sliders and markers), the photo area and
  the left dock. Lazy stacks would build fewer, but they'd also break Tab between the value
  fields of panels below the fold and panel dragging; keeping the docks alive in Library would
  cost every Grid click. Not done.
- **The Develop panels are one SwiftUI graph.** With nothing in them changing, a switch costs
  about 25 ms; but anything that changes in a dock (the file name, the histogram arriving) marks
  the whole dock's layout dirty, so each such change costs in proportion to the number of panels
  open. Hosting each panel in its own view would end that; the panel dragging works across them
  through SwiftUI preferences, so it'd have to move to AppKit too.
- **After a photo's first frame: about 30 ms** on the main thread, for the histogram and the
  Navigator (each drawn again when its picture arrives) and the filmstrip cells showing the
  current and selected photo.
- **Opening the 5,000-photo folder: about 0.2 s in the call** (scanning it, reading the sidecars
  that exist, the first selection) and one long frame after it, laying out the new photos.
## Closed documents round: what kept a closed document's memory

Same machine, data and harness; release builds of `a137b04` ("before") and the branch after this
round, runs interleaved, two of each, other agents building (load average 7–13). The 20-layer
document is built, zoomed, saved, exported to PSD, closed, reopened and closed again
(`--perf-layers20 6000x4000 --perf-zoom --perf-save <dir> --perf-close --perf-idle 3000`).
Retainers were found on the debug harness at 3000 × 2000 while it idled after closing: `heap`
for what's alive, `leaks --traceTree` for who holds it, `lldb` attached to read what an unnamed
block is, `vmmap`/`footprint` for freed-but-kept memory.

| | Before | After |
|---|---|---|
| Footprint before the document (the folder open) | 341–343 MB | 341 MB |
| — the document built | 928–940 MB | 941 MB |
| — zoomed around | 1257–1262 MB | 1245–1260 MB |
| — half a second after the first close | 919–1060 MB | 841–842 MB |
| — every document closed (3 s later) | 513–676 MB | 389–457 MB |
| — what the closed document still holds (that, less the first line) | 170–335 MB | 48–116 MB |
| Peak over the whole run | 3.64–3.79 GB | 3.56–3.57 GB |
| Reopen: until the canvas shows it | 984–985 ms | 985–1013 ms |

What held it:

25. **Nested smart objects' renderers** (`DocumentRenderer.invalidate`). Closing a document empties
    its renderer's caches, but each `.photon` smart object inside it has a renderer of its own
    (with its own developed photos and rasters) that stayed, and with it everything it had cached.
    `invalidate()` now empties and drops them too.
26. **Rasters freed into malloc's keeping** (`DocumentRenderCache.materialize`). The render cache
    keeps the layers it has drawn as half-float rasters in `Data`; emptying it freed them, but
    blocks that big go back to malloc's large-block cache rather than to the system, and stay in
    the footprint ("Malloc Large (empty)" in `vmmap`, 380 MB at 3000 × 2000), as the PSD export's
    did (13). They now live in their own mappings (`MappedBytes`), unmapped when the cache lets
    them go. This is most of the drop.
27. **Still holding the closed `DocumentModel`, harmlessly now:** SwiftUI's own caches — the Edit
    and Layer menus' items built while it was active (`PSMenuItem`, `ArtboardExportMenuItems`,
    `RasterizeMenuItems` keep their `doc`) and a `Text` filter closure kept in a `GeometryReader`'s
    size cache — hold the object until they're built again. With its renderer emptied it's the
    document's description and its undo list, a few hundred KB.

Looked at and left: Core Graphics keeps a converted copy of each big stored bitmap it draws into a
16-bit working raster in an image cache of its own (`rip_image_data`; three of them were 285 MB of
the 3000 × 2000 run), which outlived the images. Loading the bitmaps with vImage instead removed
those copies (the closed document then held 50 MB) but made ImageIO keep decoded copies while the
document is open: 0.6–1.2 GB more for the 20-layer document, peak +0.5 GB. Not worth it; what's
left of that cache goes back as the cache is used again or under memory pressure.

## Still slow, and why

The first three items are as written before the Photos round, which fixed or changed them (above).


- **Grid and filmstrip with thousands of photos: 70–170 ms per change.** A filter change,
  selecting a photo or stepping in Develop still costs 0.1–0.17 s with 5,000 photos. The Grid's
  `ForEach` gives each cell an explicit `.id`, so SwiftUI builds every cell's view value (all
  5,000) on each update, and `ScrollViewReader.scrollTo` searches all ids linearly; the
  filmstrip's cells also build their context menus eagerly. The fix is a recycling grid
  (`NSCollectionView`) for the Grid and filmstrip, which belongs with the Grid's drag-and-drop
  code (another track tonight), so it was left.
- **Scrolling the whole Grid peaks at about 3 GB** before the drawn thumbnails are let go: the
  Grid keeps the cells it made (and their layers' pixels) until it updates. Same cause and fix as
  above. A very fast fling (43,000 pt/s) still drops about 80% of frames for the same reason.
- **Develop on a RAW file: about 0.37 s per photo**, most of it Core Image decoding the RAW for the
  first frame on the main thread (inside the Metal view's draw). Warming the RAW filter in the
  background would need a change to how `SourceImage` hands RAW output to the pipeline; not done.
- **RAW thumbnails decode the whole RAW** (`kCGImageSourceCreateThumbnailFromImageAlways`), about
  0.2 s and a few hundred MB each. The embedded camera preview would be twenty times faster but
  looks like the camera's rendering, not Photon's; Lightroom shows it first and replaces it, which
  would be the way to do it.
- **Stamp Visible / Merge on 16-bit documents: 0.2–1.2 s each at 24 MP** (was 2.2 s). What's left
  is rendering the document, most of it decoding the earlier stamps' 16-bit PNGs (ImageIO inflates
  on one thread, 0.3–0.5 s each); the second and third stamps of the 20-layer document read one
  and two of them. Keeping a decoded copy of recently written bitmaps would save it, at 190 MB
  each.
- **Quit right after saving a big document waits for its preview** (0.5 s for the 20-layer one).
  That's the price of never leaving a stale preview; the save itself is instant.
- **PSD export of 16-bit documents still holds every layer's encoded channels and the composite in
  memory** before writing (1.3–2.4 GB at these sizes). Encoding each layer straight into the file
  would bring it down to one band at a time.
- **A closed 20-layer document leaves 50–120 MB** (it was 0.5–0.65 GB; see the
  [closed documents round](#closed-documents-round-what-kept-a-closed-documents-memory)): what's
  left of Core Graphics' image cache, and the closed `DocumentModel` object that SwiftUI's menus
  keep until they're built again (27). The 100 MP photo wasn't measured again.
- **Exposure drag on the 100 MP photo: about 40 ms per change**, fitted or at 100%; fine, but it's
  the GPU re-developing at proxy size each time, with no caching of unchanged stages.

## Thumbnails with the edits, Auto Sync

Same machine and harness, 21 December 2026; release builds of f134cca ("before": thumbnails show the
file) and of the branch, run alternately, two of each, other agents building (load average 11–40).
The folder is the 5,000 JPEGs with every twelfth photo edited (417: tone, colour, Clarity, a fifth
cropped, some turned).

| 5,000 JPEGs, 417 edited | Before | After |
|---|---|---|
| Every file's thumbnail made: first open / open again | 1.8, 2.4 / 2.9, 2.5 s | 2.3, 1.7 / 2.8, 2.7 s |
| Open the folder again: the call | 216, 210 ms | 216, 188 ms |
| Grid scroll at 2,400 and 14,400 pt/s: dropped frames | 3, 3 of 600; 0, 0 of 200 | 3, 3 of 600; 0, 0 of 200 |
| — main-thread work p95, slow / fast | 5.8, 5.6 / 5.4, 6.0 ms | 5.7, 5.4 / 6.3, 5.6 ms |
| Filter on / off, until drawn | 61, 76 / 54, 57 ms | 72, 68 / 48, 50 ms |
| Click a photo in the Grid, until drawn, p50 | 19, 19 ms | 20, 19 ms |
| Thumbnail size slider, each step p50 / p95 | 47, 52 / 82, 89 ms | 54, 47 / 88, 82 ms |
| Develop, the switch until drawn, p50 | 33, 45 ms | 35, 35 ms |
| Footprint at the end / peak | 1.10, 1.07 / 1.10, 1.07 GB | 1.08, 1.06 / 1.10, 1.07 GB |

What's new (`--perf-phases edited`): 400 edited photos in a row in the same folder, and 200 edited RAWs.

| | 400 edited JPEGs in a row | 200 edited RAWs (33 MP ARW) |
|---|---|---|
| First time: until the edited photos on screen show their edits | with the folder | 4.6, 5.6 s (9 photos, while 200 thumbnails are made) |
| Opened again: the same | at once, from the disk | at once, from the disk |
| Scrolling through them at 2,400 pt/s the first time: dropped frames; longest stall | 4 of 600; 71 ms | 0 of 427; 20 ms |
| — after it stops, until every photo on screen shows its edits | nothing left to do | 2.7, 3.2 s |
| An edit in Develop until the filmstrip shows it: p50 / p95 | 56, 98 / 90, 106 ms | 107, 115 / 115, 126 ms |
| Undo until it shows: p50 | 70, 92 ms | 99, 129 ms |

28. **Developed thumbnails** (`PhotonCore/DevelopedThumbnail.swift`, `Library/LibraryModel+Thumbnails.swift`).
    A photo without edits keeps the file's own thumbnail and its fast path. An edited one's is drawn by
    the same pipeline as Develop and the export. Nothing is queued: when there's room for one more, the
    first cell on screen that needs one is next (then a screenful ahead), so what's scrolled away is
    never started, and one already going stops before its next slow part. They're kept as JPEGs in
    `~/Library/Caches/Photon/Thumbnails` (named by the file, its date and size, and a hash of the
    settings; at most 400 MB, the ones used longest ago go first) and come with the edited badges when
    the folder opens.
29. **The proxy.** How far a thumbnail is from Develop's own preview scaled down (mean ΔE, CIE 1976, over 8
    photos of rooms; `PHOTON_TEST_THUMBS=<folder> swift test --filter proxySizes`), and the time for one:

    | Developed at | JPEG: tone / strong edits / extreme | RAW: the same | JPEG, RAW |
    |---|---|---|---|
    | 320 px | 1.23 / 1.64 / 2.21 | 1.70 / 2.02 / 2.61 | 62–75, 250–410 ms |
    | 640 px | 0.84 / 1.03 / 1.44 | 1.03 / 1.23 / 1.71 | 60–89, 260–350 ms |
    | **960 px** | 0.49 / 0.63 / 1.00 | 0.63 / 0.76 / 1.19 | 63–106, 250–405 ms |
    | 1280 px | 0.33 / 0.47 / 0.82 | 0.73 / 0.87 / 1.30 | 101–184, 260–380 ms |

    Opening the file takes nearly all the time, so 960 px costs no more than 320 and is half as far off. A
    tight crop, and masks found by Apple Vision, use up to Develop's own 2,560 px.
30. **RAW thumbnails and the window's drawing.** Core Image hands out decoded RAWs through a few queues the
    whole app shares, and the main thread, drawing the photo, can wait there for a thumbnail's RAW. At
    background priority, with other programs compiling, that wait was 7 to 72 s. So the photo being edited
    gets its thumbnail from Develop's preview of it (its RAW is decoded there already), other RAWs decode
    one at a time at a priority that isn't starved, and none starts while a photo loads or a slider moves.
    With ten processes spinning: the longest stall 6,973 → 2 ms, an edit until its thumbnail shows it
    1,422 → 96 ms. An edited RAW's own picture isn't made any more either (it would be decoded twice): the
    camera's embedded preview stands in for it until the developed one is there.

**Auto Sync** (`--perf-phases autosync`: 200 photos selected, an Exposure drag of 30 ticks, three times):

| | |
|---|---|
| Each tick of the drag, until drawn: p50 / p95 | 30, 27 / 34, 31 ms (only the photo being edited changes) |
| Letting go: the change made on the other 199 and drawn, p50 / the longest | 20, 18 / 25, 19 ms |
| Longest main-thread stall while the 200 are saved (in the background) | 13, 10 ms |
| ⌘Z on all 200, until drawn | 40, 34 ms |
| Turning it on: the call; the longest stall after it | 14, 12; 210 ms |

31. **Saving many photos' edits** (`LibraryModel.saveSoon`). From 50 photos on they're written in the
    background, in turn with the marks' (22), and noted as Photon's own so the folder watcher doesn't take
    them for another program's. Opening another folder and quitting wait for them.

## Collections and smart collections (5,000 JPEGs)

Measured with `--lr-col-perf` (Library/CollectionsHarness.swift) on the 5,000-photo folder above
(240 × 160 this time; the rules read EXIF and sidecars, not pixels), a **debug** build, with other
agents building. Seven smart collections: Lightroom's five defaults plus "camera contains sony;
rating ≥ 4; any(lens isn't empty; focal length > 10)" and "aspect ratio is portrait".

| | Wall | Longest main-thread stall |
|---|---|---|
| Read every photo the library knows (EXIF, marks, edit settings), first time | 440–460 ms (background) | 36–41 ms |
| Count all seven smart collections over them | under 5 ms more (background) | — |
| Count again after a change of marks | 38–44 ms (background) | 32–37 ms |
| Show a smart collection (evaluate, then make its photos the Grid's): 0–5,000 photos | 210–580 ms | 26–119 ms |
| For comparison: back to All Photographs (the 5,000-photo folder opened again) | 138 ms | 199 ms |

Evaluating rules never runs on the main thread: reading photos, counting and finding a smart
collection's photos are `Task.detached`; the main thread only takes the result. What a stall is
left when a collection is shown is the cost of any change of source (the photos loaded into the
Grid, the old ones let go), the same as opening a folder, and below it. In the Core tests, 5,000
photos against three rules with a nested group take about 60 ms in a debug build
(`evaluatingFiveThousandPhotosIsQuick`). The facts are cached by modification time, so the
background refresh every 10 s (while the Collections panel shows) only reads what changed.

## Smooth drags and strokes

A mouse or pen reports up to 120 positions a second. A drag looks smooth when the app is done with
each before the next comes (8.3 ms) and the canvas is redrawn many times a second. `PerfBrush` sends
real mouse events to the canvas view of a 6000 × 4000 document for two seconds a phase and counts
both. Events that come while the app is busy are joined into one, as the system does, so a slow tool
shows as fewer events a second. The harness window is hidden, so it holds off App Nap: without that
the timings are of a napping app.

Debug build, per move (p50) and moves handled a second, of 120:

| | Before | After |
|---|---|---|
| Brush, fitted | 12 ms, 69 | 0.7 ms, 120 |
| Brush, 1,000 px tip | 12 ms, 73 | 1.7 ms, 120 |
| Brush at 100% | 36 ms, 32 | 1.0 ms, 120 |
| — until the canvas settles after letting go | 528 ms | 78 ms |
| Eraser | 9.7 ms, 63; 5 repaints a second | 0.3 ms, 120; 55–62 repaints a second |
| Painting on a mask | 13 ms, 41 | 0.3 ms, 120 |
| Move a photo layer | 28 ms, 29 | 1.7 ms, 120 |
| Free Transform drag | 2.2 ms, 99 | 1.8 ms, 120 |
| Opacity slider | 13 ms, 57 | 1.2 ms, 120 |
| Adjustment slider (Properties) | 19 ms, 40 | 1.3 ms, 120 |
| Hand | 0.9 ms, 104 | 0.7 ms, 120 |

What was fixed:

- **Every move told the whole window that the document had changed.** Layers, Character, Paragraph,
  Properties, the options bar and the menus were rebuilt and laid out for each. Now a drag on the
  canvas, or of a slider that shows its own value (`PanelsWait`), changes the document quietly
  (`DocumentModel.live`): the canvas and what's drawn over it (`followLive`) keep up with every move,
  and the panels catch up when the pointer pauses for 90 ms or lets go.
- **A stroke was drawn again from its first point for every move.** It's now built up in tiles
  (`StrokeTiles`, `StrokeCoverage`): a move draws only the new piece. The curve through the points no
  longer changes behind the pointer (`StrokeCurve`).
- **Pressing the button drew every earlier stroke of the layer again.** A paint layer's drawn picture
  is kept, and one more stroke is added to it (`DocumentRenderer.paintPicture`).
- **Smudge started with a clean finger at every move,** so the live picture wasn't the final one. The
  finger's paint is kept through the stroke (`PixelBrush.Finger`).
- **Reading and writing a layer's pixels** (blur, sharpen, smudge, clone on letting go) went through
  generic vector code on one core; it's plain loops on all of them now.
- **After a crop, a turn or a canvas resize the old picture sat in the wrong place** until the new
  one was drawn. It's moved with the canvas now (`DocCanvasNSView.canvasMoved`), and
  again when the step is undone or redone (`DocumentModel.changeCanvas`).

Letting go, 24 megapixels, release build: until the canvas settles, before (one run) and after (two):

| | Before | After |
|---|---|---|
| Brush | 161 ms | 37–49 ms |
| Eraser | 207 ms | 35–38 ms |
| Brush with only Red selected | 343 ms | 28–36 ms |
| Brush on an alpha channel | 340 ms | 139–142 ms |

- **The Align menu measured the layer after every change,** to know whether its items are on: that draws a
  pixel layer at full size. It goes by what the layers hold now (`DocumentRenderer.mayHaveBounds`).
- **Grey PNGs (masks, channels, selections) were written by ImageIO** on one core. `PNGWriter` does them too.
- **A stroke on an alpha channel** only reads and writes the rows it covers (`DocumentChannels.touchedRows`).

Tools on a layer mask and on an alpha channel, 24 megapixels, release build. How long the app is held when the
button comes up:

| | Before | After |
|---|---|---|
| Burn on a layer mask | 332 ms | 5 ms |
| Blur on a layer mask | 402 ms | 7 ms |
| Smudge on a layer mask | 484 ms | 6 ms |
| Dodge on an alpha channel | 163 ms | 1 ms |
| Blur on an alpha channel | 238 ms | 4–5 ms |
| Smudge on an alpha channel | 286 ms | 5–10 ms |

- **The stroke goes in at full size off the main thread** (`GreysWork`), while the canvas keeps showing it as it was
  drawn. The next click, key, change, Undo or save waits for it, so a second stroke straight after the first can
  still wait up to the time under Before.
- The History Brush on a layer mask, two runs: 120 moves a second, no missed frames, 6–8 ms when the button goes down and
  1 ms when it comes up.
- While dragging, 113–120 moves a second are handled. Blur and Smudge on an alpha channel take 8–11 ms for up to a
  fifth of them, a little over a 120 Hz frame.

Brushes with settings, 24 megapixels, release build, two runs with nothing missed in either (per move, half of them and
95 in 100; until the finished stroke shows after letting go):

| | Half | 95 in 100 | Letting go |
|---|---|---|---|
| Round, 120 px | 0.8 ms | 1.2 ms | 60–62 ms |
| Round, 600 px | 1.0–1.1 ms | 1.8–2.0 ms | 36–41 ms |
| Sampled tip, jitter in size, angle and flow, scattered, two per step, 120 px | 0.9 ms | 1.4–1.8 ms | 68–70 ms |
| The same, 600 px | 1.5 ms | 2.4 ms | 101–103 ms |
| Chalk (a texture), 120 px | 0.9 ms | 1.3–1.4 ms | 47–53 ms |
| Watercolor (wet edges), 120 px | 0.8–1.0 ms | 1.3–1.6 ms | 53–60 ms |
| Background Eraser, 300 px, on a photo | 1.2–1.3 ms | 2.3–2.5 ms | 2 ms, then off the main thread |

- **A round brush without settings is painted by the code it always was,** so it costs what it did.
- **Dabs of a sampled tip** are scaled, turned and added up in a plain loop over the pixels each one covers; what a
  whole stroke shares (texture, the second brush, wet edges) is put on the tiles that changed.
- The Background Eraser reads the layer once as the button goes down (21–25 ms) and works on that picture.

### Photos

`--perf-photos-smooth` does the same in Develop, on a 900 × 1600 photo. Debug build:

| | Before | After |
|---|---|---|
| Exposure | 29 ms, 25 | 6.5 ms, 91 |
| Texture | 27 ms, 26 | 4.7 ms, 117 |
| Brush on a mask | 11 ms, 48 | 3.4 ms, 120 |
| Exposure at 100% | 6.3 ms, 59 | 2.5 ms, 116 |

A release build, on a Mac busy with other work (load 37–64), handles 115–120 a second for all of these, also on
a 4000 × 7000 photo; at 100% on that one, panning and Exposure run at 60–67. In Compose the brush, Blur, Smudge
and Clone Stamp handle 119–120 a second. Smudge takes about 0.2 s to start and to finish; in a debug build that's
over 20 s, as it's a plain loop over pixels.

Panels that stay open beside a slider that moves must not draw again for it: Lens Blur's first version read the
photo's settings in every part and cost 0.8 ms a step in every other slider's drag (5.1 against 4.3 ms). Its parts now
get what they show and compare it (`.equatable()`, as `SliderRow` does): 4.3 against 4.2 ms.

- **Every step rebuilt all of Develop's panels,** as they all read the photo's settings. During a drag
  the settings change quietly (`LibraryModel.editQuietly`): the photo, what's drawn over it, the
  histogram and the slider being dragged follow every step (`followLive`), the other panels when the
  pointer pauses for 90 ms or lets go. Undo, saving and Auto Sync work as before
  (`PhotosAuditHarness+Drags.swift`).
- **Each frame was drawn twice,** by the direct draw in `MetalPreview.updateNSView` and again by
  MTKView's own turn, so a drag got half the screen's frames at best. The second is skipped.
- **The first move of a slider after an update stopped the app** while its kernels were compiled: about
  0.4 s each, 3.1 s for Dehaze. `PipelineWarmUp` draws a tiny picture with each section in the
  background as the app starts (8 s after an update, 0.2 s after that).

The system keeps compiled kernels per bundle identifier, so a second run of the same app doesn't show
those pauses. To see them, put the binary in an app with a new identifier.
