# Photon from an AI agent or the command line

**On this page:** [Register the MCP server](#register-the-mcp-server) · [Photo tools](#tools) · [Compose documents](#compose-documents)

Photon can be driven by an AI agent through `photon-mcp`, a [Model Context Protocol](https://modelcontextprotocol.io) server, or through `photon-cli`, whose commands print JSON. Both run the same operations.

Every edit goes into the photo's `<photo>.photon.json` sidecar, like an edit made in the app, so it stays non-destructive.

No command writes over an original: an `out` that is the photo itself, a camera RAW or a photo with edits of its own is refused. Several commands on one photo or document (two terminals, two agents) take turns, and edits saved in the app while a command runs are kept; if both changed the same setting, the command says so and saves nothing. A sidecar or library file that can't be read whole (damaged, or from a newer Photon) is copied to `….bak` before a new one is saved.

If Photon is open, an agent's edits show up there as they're saved, even on the photo you're looking at:
- Each outside change is one step you can undo with ⌘Z.
- If you change a photo in the app at the same moment, your own change wins.

## Register the MCP server

`photon-mcp` is a stdio server with no arguments. `scripts/build-app.sh` puts it (and `photon-cli`) inside the app; to use a build instead, run `swift build -c release --product photon-mcp` and use `.build/release/photon-mcp` in place of the app path below.

Claude Code:

```bash
claude mcp add photon -- /Applications/Photon.app/Contents/MacOS/photon-mcp
```

Claude Desktop, Cursor and most other clients take a JSON entry (for Claude Desktop, in `~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "photon": { "command": "/Applications/Photon.app/Contents/MacOS/photon-mcp" }
  }
}
```

The server describes each of its tools itself, so the client lists them once it's connected. `photon-cli` needs no setup:

```bash
.build/release/photon-cli list ~/Pictures/Shoot
.build/release/photon-cli export ~/Pictures/Shoot --format jpeg --long-edge 2048 --max-kb 1500
```

## Tools

| MCP tool | `photon-cli` command | What it does |
| --- | --- | --- |
| `list_photos` | `list <folder>` | Photos in a folder (RAW+JPEG pairs as one, virtual copies included), with which have edits |
| `photon_import` | `import <folder or photos> [--to <dest>] [--only names] [--subfolders] [--by-date] [--with-jpeg] [--allow-duplicates] [--dry-run] [--preset P] [--metadata-preset M] [--keywords a,b]` | Lightroom's Import, the last three being Apply During Import. Without `--to`, lists what would be imported (RAW+JPEG pairs as one, the RAW edited). With it, copies them there: the RAW only unless `--with-jpeg`, into `yyyy/yyyy-mm-dd` with `--by-date`, skipping files already there; the source is only read |
| `photon_tether` | `tether cameras\|capture\|receive [--to <dest>] [--session name] [--shot name] [--camera name] [--count n] [--interval s] [--seconds s] [--naming "{folder}-{seq:3}"] [--start n] [--metadata-preset name] [--keywords a,b] [--preset name]` | Lightroom's Tethered Capture over USB. `cameras` lists the ones macOS sees, whether macOS can trigger each, and the settings it reports; `capture` takes pictures; `receive` copies in what the camera's own button takes. Nothing on the camera is deleted, no file is replaced, and what didn't arrive is named. Only for a person at a terminal, since macOS may ask for permission: over MCP it answers with the command to type |
| `photon_watch_folder` | `watch <folder> --to <dest> [--session name] [--seconds s] [--existing] [--naming …] [--metadata-preset name] [--keywords a,b] [--preset name]` | Lightroom's Auto Import for a while: files saved into the folder are moved to the destination once they've finished arriving and open. The way in for a camera macOS can't trigger: its maker's program saves into the folder |
| `photon_metadata_presets` | `metadata-presets [--save name [--title … --caption … --copyright … --creator … --keywords a,b]] [--delete name]` | The metadata presets: texts and keywords under a name. `texts --preset` puts one on photos |
| `photon_folder_sync` | `folder-sync [status]`, `folder-sync on <folder>`, `folder-sync now [--photos <folder>] [--refill] [--resets bring-back\|accept]`, `folder-sync pause\|resume\|stop`, `folder-sync conflicts`, `folder-sync settle <id> [--mac name]`, `folder-sync earlier`, `folder-sync restore <id>`, `folder-sync people on\|off` | Keeps the edits of the same photos in step on several Macs through a folder they all reach (iCloud Drive, Dropbox, a NAS). Photos never go in it. What two Macs changed at once is kept in both versions and listed by `conflicts`; what sync replaced is listed by `earlier` for 90 days. While the app is open, `now` asks it to sync and waits |
| `photon_lightroom_catalog` | `lightroom-catalog list\|inspect\|import [catalog.lrcat] [--write-sidecars] [--moved "old path=new path"] [--only collections,keywords] [--without stacks] [--starting-settings]` | Brings a Lightroom Classic catalog over, reading a private copy. `inspect` is a dry run: what would come, missing folders and drives, and what won't come over, by name with counts. `import` writes collections, smart collections, publish services (a Hard Drive one goes on in Photon, others come as collections) and keywords into Photon's library; edits, stars, titles, virtual copies, snapshots and stacks go into a `.photon.json` beside each photo, only with `--write-sidecars`. Again adds what's new and keeps Photon's own changes |
| `photo_info` | `info <photo>` | Sizes, camera details, a RAW's as-shot white balance, copies, snapshots, layers and the current settings |
| `get_settings` / `set_settings` | `get-settings <photo>` / `set-settings <photo> [json] [--set key=value] [--curve rgb=x,y;…]` | Read or change Develop settings: Basic (with presence, white balance, profile, treatment), Tone Curve, HSL / Color, Point Color, Color Grading, Detail, Calibration, Lens Corrections, Effects, transform, crop, layers |
| `list_layer_kinds` | `kinds` | Every adjustment layer kind with its default values |
| `add_layer` / `update_layer` / `remove_layer` | `add-layer <photo> <kind>`, `update-layer`, `remove-layer` | Adjustment layers with masks, opacity and blend modes |
| `auto_white_balance` | `auto-wb <photo> [--mode auto\|asShot\|daylight…] [--at x,y]` | White balance: Auto, As Shot, a light source (RAW), or neutral at a point. RAWs get Kelvin |
| `auto_tone` | `auto-tone <photo>` | The Basic panel's Auto: exposure, contrast, highlights, shadows, whites, blacks |
| `histogram` | `histogram <photo> [--view original] [--proof srgb\|p3\|adobe\|profile.icc]` | Clipping, luminance percentiles and means, so an agent can judge exposure; with a proof, the share of pixels out of gamut |
| `add_color_swatch` / `remove_color_swatch` | `add-swatch <photo> --at x,y [--hue-shift n]` / `remove-swatch <photo> <n>` | Point Color: pick a colour on the photo and shift the colours near it |
| `detect_people` | `people <photo>` | The people the people mask finds, numbered left to right, with their boxes |
| `list_presets` / `apply_preset` | `presets [photo]` / `apply-preset <photo> <name>` | Built-in and user presets, with the groups each sets |
| `save_preset` / `delete_preset` | `save-preset <photo> <name> [--group light …]` / `delete-preset <name>` | Save a photo's look as a preset; delete user presets (built-ins stay) |
| `straighten` | `straighten <photo> --guide x1,y1,x2,y2 …` | Upright with guides |
| `photon_upright` | `upright <photos…> off\|auto\|level\|vertical\|full\|guided\|update [--keep-crop] [--constrain-crop true\|false]` | Transform's Upright: straightens each photo by its own lines, or says it found none |
| `photon_quick_develop` | `quick-develop <photos…> --change exposure=+0.33 shadows=+20` | Quick Develop: moves each photo from where it is; also `--wb`, `--treatment`, `--ratio`, `--auto-tone` |
| `photon_auto_sync` | `auto-sync <photos…> --set exposure=0.3` | Auto Sync: one change on several photos, everything else on each stays |
| `lens_blur` | `lens-blur <photo> [--amount 50] [--shape circle\|bubble\|blade\|ring\|catEye] [--boost 50] [--focus subject\|x,y\|x,y,w,h] [--focal-range near,far] [--brush focus:SIZE:x,y;…] [--depth-out file.png]` | Lens Blur by the photo's own depth map or the depth model; without settings, says where the depth comes from and what's in focus |
| `install_depth_model` | `install-depth-model [file.mlpackage]` | Installs Lens Blur's depth model for photos without a depth map; without a path, says whether one is installed (`scripts/depth-model/install.sh` downloads and installs it) |
| `hdr` | `hdr <photo> [--on\|--off] [--limit 4] [--sdr-brightness 10 …]` | HDR editing: the limit, the look on SDR screens, and how much of the photo is brighter than SDR white, by how many stops |
| `save_xmp` | `save-xmp <photos…>` | Save Metadata to File: writes rating, label, keywords, texts, location, faces and develop settings into the `.xmp` beside each photo, as Lightroom and Camera Raw keep them; the rest of the file stays, and the photo is never written to. Names what isn't written (masks, healing, Point Color…) |
| `read_xmp` | `read-xmp <photos…>` | Read Metadata from File: the same, taken from the `.xmp` or the photo over what Photon has |
| `rotate` | `rotate <photo> cw\|ccw` | Turn 90° |
| `list_engines` / `remove_object` | `engines` / `remove <photo> --rect x,y,w,h [--engine id]` | Remove things with Content-Aware, LaMa or a cloud engine |
| `remove_distractions` | `distractions dust\|people\|reflections <photos…> [--find-only] [--only 1,3 \| --skip 2] [--sensitivity 0–100] [--engine id] [--include-subject]` | Distraction Removal: finds sensor dust and heals it on a "Dust" layer, or fills in people in the background on a "People" layer. Several photos together check each other's dust. Reflections need an engine that doesn't come with Photon |
| `visualize_spots` | `visualize-spots <photo> [--threshold 0–100] [--out v.png]` | The Remove tool's Visualize Spots view |
| `photon_faces` | `faces find\|list\|name\|confirm\|unname\|remove\|draw\|forget [photos or folders…] [--faces id,id] [--name "Ana Reyes"] [--rect x,y,w,h] [--again]` | Library ▸ People: finds faces on this Mac, lists who's named and stacks of who isn't, and names them. A name is a person keyword on the photo |
| `list_subject_engines` | `subject-engines` | Select Subject's engines (vision, model, fal, replicate, leonardo, custom), which are ready, the Cloud / Device setting and what `auto` uses now |
| `subject_mask` | `subject-mask <photo> [--engine auto\|cloud\|device\|vision\|model\|fal\|…] [--out mask.png]` | Runs Select Subject on the photo and keeps the result for it, so its subject and background masks and exports use it |
| `photon_enhance` | `enhance <photo> [--denoise 50] [--raw-details] [--super-resolution] [--stack] [--out file]` | Photo ▸ Enhance…: a denoised / Raw Details / 2× Super Resolution copy beside the photo (`-Enhanced-NR.dng` …), with its settings, stacked on request. Denoise 50 when nothing is named |
| `photon_edit_in` | `edit-in <photo> [--what copy-with-adjustments\|copy\|original] [--preset name] [--format tiff\|psd\|jpeg] [--color-space proPhotoRGB] [--bits 16\|8] [--compression none\|lzw\|zip] [--resolution 240] [--naming "{name}-Edit"] [--stack true\|false] [--app path] [--open]` | Photo ▸ Edit In: makes the file another program edits, beside the original and stacked on it, and returns its path. A RAW is only ever a copy with its adjustments. No program is started without `--open` |
| `photon_external_editors` | `external-editors [list\|primary\|additional\|save\|delete] [--name n] [--app path] [--preset n] [--clear] [--stack true\|false] [file options as above]` | Settings ▸ External Editing: the programs on ⌘E and ⌥⌘E and the saved presets |
| `photon_install_enhance_models` | `install-enhance-models [folder or .mlpackage] [--kind denoise\|super-resolution]` | Installs Enhance's converted Core ML models; without a path, says what's installed and how to get them |
| `render_preview` | `render <photo> [--view edited\|original\|guides\|hdr] [--long-edge 1024] [--proof p3 --gamut-warning] [--out file]` | An image of the result, so the agent can look at it, optionally soft-proofed |
| `export` | `export <photos or folder> [--hdr-output] [--maximize-compatibility true\|false]` | Full-quality export, same options as above. HDR output: [export.md](export.md#hdr-output). A file already there with the same name is kept and the new one numbered (`--existing rename`, the default; or `replace`, `skip`). Clips go along, trimmed and with their sound: `--video h264\|hevc\|original\|none`, `--video-quality max\|high\|medium\|low` |
| `list_copies` / `create_copy` / `remove_copy` | `copies <photo>` / `create-copy <photo> [--from original]` / `remove-copy <photo.copy-N>` | Virtual copies; every tool takes a copy's id (`photo.jpg.copy-1`) as the photo |
| `list_snapshots` / `create_snapshot` / `apply_snapshot` / `delete_snapshot` | `snapshots`, `create-snapshot <photo> [name]`, `apply-snapshot <photo> <name>`, `delete-snapshot` | Named versions of all settings, kept in the sidecar |
| `reset` | `reset <photo>` | Remove all edits; a sidecar that holds snapshots stays, with default settings |
| `sync_settings` | `sync-settings <from> <to…> [--group light …]` | Copy, Paste and Sync Settings: one photo's develop settings onto others, all or some groups; Upright is worked out for each |
| `crop_photo` | `crop <photo> [4:5] [--rect x,y,w,h] [--swap] [--reset]` | Crop to a shape, a rectangle, or portrait ↔ landscape |
| `auto_straighten` | `auto-straighten <photo> [--line x1,y1,x2,y2]` | Level the photo from its own edges, or from a line |
| `retouch_photo` | `retouch <photo> --stroke '{"points": [[0.4,0.5]], "size": 0.03}' [--tool clone --source x,y]` | Healing Brush and Clone Stamp strokes on a Retouch layer |
| `arrange_layer` | `arrange-layer <photo> <layer> up\|down\|top\|bottom\|duplicate\|duplicate-inverted` | Reorder or copy adjustment layers |
| `update_snapshot` / `update_preset` | `update-snapshot <photo> <snapshot> [name] [--current-settings]` / `update-preset <preset> [name] [--from-photo p] [--export-to file]` | Rename or update a snapshot or preset; export a preset |
| `photon_rate` / `photon_flag` / `photon_label` / `photon_keywords` | `rate`, `flag`, `label`, `keywords <photos…> <value>` | Stars, flags, colour labels and keywords; `list` filters by them (`--text Places` finds a photo with Dubai, inside Places) |
| `photon_video` | `video <clip> [info]`, `video <clip> trim --start 2.5 --end 0:14.5` (or `--reset`), `video <clip> poster --at 3`, `video <clip> capture [--at 3]` | A clip's length, size, codec and sound; its trim and poster frame; Capture Frame. Its settings are `set-settings`, `apply-preset`, `sync-settings` and `auto-tone`, as a photo's: what video doesn't have is refused by name, or listed as `videoNote` when a preset or sync leaves it out |
| `photon_auto_stack` | `auto-stack <folder> [--by time\|bracket] [--seconds 60] [--keep-stacks] [--dry-run]` | Photo ▸ Stacking ▸ Auto-Stack by Capture Time: by the time between photos, or one stack per exposure bracket |
| `photon_merge_stacks` | `merge-stacks <folder or photos…> [--deghost low] [--again]` | Photo Merge ▸ HDR on many stacks, one after another, each result on top of its stack; what's merged already is skipped |
| `photon_location` | `location get\|remove\|reset <photos or folders…>`, `location set <photos…> --at "48.8584, 2.2945" [--altitude 35] [--direction 90]`, `location copy <photos…> --from a.jpg`, `location near <folder> --at "48.8584, 2.2945" [--radius 500]` | Where photos were taken, as in Photos' Map module (⌥⌘3). `at` takes a saved location's name too. Kept in the sidecar (and a RAW's `.xmp`); nothing is looked up online |
| `photon_tag_from_track` | `tag-from-track <file.gpx> <photos or folders…> [--offset 2] [--track-name "Morning"] [--tolerance 5] [--keep] [--dry-run]` | Map ▸ Tracklog ▸ Auto-Tag Selected Photos: each photo goes where the track was when it was taken |
| `photon_saved_locations` | `saved-locations [list\|add\|edit\|remove] [name] [--at "48.8584, 2.2945"] [--radius 300] [--private] [--new-name …]` | The Map module's Saved Locations; exports leave the location out of photos inside a private one |
| `photon_slideshow` | `slideshow pdf\|jpeg\|video <photos or folders…> [--template "Crop To Fill"] [--set '{…}'] [--size 1920x1080] [--out file]`, `slideshow templates\|show\|save\|delete [--name …]` | Photos' Slideshow module (⌥⌘5): the photos with their edits, title screens, captions, stars and watermark, as a PDF or numbered JPEGs |
| `photon_print` | `print pdf\|jpeg <photos or folders…> [--template "4x5 Contact Sheet"] [--paper letter\|a4\|WxH] [--package "5x7,2.5x3.5*4"] [--offset "0,-1"] [--set '{…}'] [--out file]`, `print templates\|show\|save\|delete [--name …]` | Photos' Print module (⌥⌘6): contact sheets, picture packages and custom pages of the photos with their edits, as a PDF or JPEGs. `--offset x,y` fills the cells and says which part of the photos shows, from -1 (left, top) to 1 (right, bottom); `a.jpg=0,-1;b.jpg=1,0` does it photo by photo, and `offsets` in `set` cell by cell. It never sends anything to a printer |
| `photon_book` | `book pdf\|jpeg <photos or folders…> [--size largeLandscape] [--auto mixed] [--title "12 Maple St"] [--set '{"bleed":0}'] [--out file]`, `book pdf --name "Saved Book"`, `book books\|show\|save\|delete [--name …]` | Photos' Book module (⌥⌘4): a photo book of the photos with their edits, as a PDF with its bleed and trim marked, or a JPEG a page. `pages` in `set` lays out every page yourself. It isn't sent to a printer |
| `photon_web` | `web export <photos or folders…> [--template "Track Gallery"] [--set '{"siteTitle":"12 Maple St"}'] [--out folder]`, `web templates\|show\|save\|delete [--name …]` | Photos' Web module (⌥⌘7): the photos with their edits as a gallery in a new folder: `index.html`, with a large JPEG and a thumbnail of each. It needs nothing from the internet and never says where a photo was taken. Photon doesn't upload it |
| `photon_export_presets` | `export-presets [list\|show\|save\|rename\|remove\|import\|export] [name] [--from preset] [--set '{…}'] [--subfolder MLS]` | The Export dialog's presets; `export --preset` uses them, several at once |
| `photon_stack` / `photon_quick_collection` / `photon_quick_collection_all` | `stack <photos…> [--mode group\|unstack\|remove\|split\|top\|up\|down\|collapse\|expand] [--top photo] [--collection name]`, `quick-collection`, `quick-collection-all <folder> list\|save\|clear` | Photo ▸ Stacking, in the photos' folder or in one collection, and the Quick Collection |
| `photon_sort` / `photon_before` / `preset_group` | `sort <folder>`, `before <photo>`, `preset-group` | The folder's order, the Before state, preset folders |
| `photon_trash_photos` | `trash-photos <photos…> [--confirm]` | Move photos to the Trash with everything that's theirs. Without `--confirm`, says what would go |
| `reset_group` | `reset-group <photo> <group>` | Reset one Develop group (tone, presence, whiteBalance, hue, saturation, luminance, bwMix, sharpening, noiseReduction, vignette, grain, region), like Lightroom's ⌥-click on its label |
| `targeted_adjust` | `target-adjust <photo> <kind> --at x,y --amount n` | Lightroom's Targeted Adjustment Tool: the tone curve region (toneCurve) or HSL / B&W Mix bands (hue, saturation, luminance, bwMix) of what's at that point move by `amount` |
| `photon_collection` | `collection list\|create\|add\|remove\|rename\|duplicate\|move\|delete\|set-target\|show\|locate\|remove-missing [name] [photos…] [--set S] [--kind set] [--to N]` | Lightroom's collections and collection sets, the same ones as the app's Collections panel (kept in the library folder's `collections.json`, never in photo folders). `set-target` makes B add to it (`quick` for the Quick Collection). `locate --to <file or folder>` finds photos moved in the Finder |
| `photon_publish` | `publish list\|status\|run\|add-service\|edit-service\|remove-service\|create\|edit\|add\|remove\|rename\|move\|delete\|mark\|locate\|remove-missing [name] [photos…] [--service S] [--out folder] [--preset P] [--kind smart\|set] [--rules "rating >= 4"] [--set S] [--to N] [--again]` | Lightroom's Publish Services (Hard Drive), the same ones as the app's panel. `run` exports only what's new or changed since last time and moves the files of photos taken out to the Trash; `status` says what it would do. `add-service` and `edit-service` take `export`'s settings. See [Publish Services](export.md#publish-services) |
| `photon_texts` | `texts <photos…> [--title T] [--caption C] [--copyright C] [--creator C] [--reset] [--preset name]` | Title, caption, copyright and creator, as in the Metadata panel; without any, says what each photo has. Written into exports |
| `photon_keyword_list` | `keyword-list list\|create\|edit\|move\|delete\|show\|purge\|import\|export [name] [--to New] [--inside Parent] [--synonyms "a, b"] [--export false] [--file keywords.txt]` | Lightroom's Keyword List: nesting, synonyms and export options, how many photos have each; renaming or deleting one changes every photo that has it. Import and Export use Lightroom's text file |
| `photon_keyword_sets` | `keyword-set list\|show\|create\|edit\|delete\|restore\|use\|next\|previous\|apply [name] [photos…] [--keywords "a, b, , d"] [--slot 1–9] [--to New] [--mode toggle\|add\|remove]` | Lightroom's keyword sets, the same ones as the Keywording panel's: Recent Keywords, the Outdoor, Portrait and Wedding Photography sets, and your own, nine keywords each. `apply --slot 3` is the app's ⌥3 |
| `photon_keyword_shortcut` | `keyword-shortcut show\|set\|clear\|toggle [photos…] [--keywords Dubai] [--mode toggle\|add\|remove]` | Metadata ▸ Set Keyword Shortcut…; `toggle` is the app's ⇧K |
| `photon_shortcuts` | `shortcuts [list\|sets\|set\|add\|remove\|default\|use\|save\|delete\|reset\|summarize] [command] [key] [--replace] [--name "My Keys"] [--search layer] [--out keys.html]` | Compose's keyboard shortcuts and sets, as Edit ▸ Keyboard Shortcuts… changes them: `shortcuts set "Layer ▸ Flatten Image" ctrl+cmd+f`. A key that's in use is reported and nothing changes without `--replace` |
| `photon_smart_collection` | `smart-collection list\|create\|edit\|show\|export\|import [name] [--rules "rating >= 4; keywords contains beach"] [--match all\|any\|none] [--folder F] [--file x.lrsmcol]` | Smart collections: rules on one line (or `--rules-json`), groups as `any(…)`; `show` lists the matching photos in every folder the library knows; "keywords contains" also finds photos by the keywords theirs are inside; `export`/`import` use Lightroom's `.lrsmcol` (or Photon's JSON) |
| `photon_photo_merge` | `photo-merge hdr\|pano\|hdr-pano <photos…> [--deghost none\|low\|medium\|high] [--auto-align false] [--auto-settings false] [--create-stack] [--projection auto\|spherical\|cylindrical\|perspective] [--boundary-warp 0–100] [--fill-edges] [--auto-crop false] [--output file.dng] [--preview file.jpg]` | Photo ▸ Photo Merge: an HDR, panorama or HDR panorama as a 16-bit floating-point linear DNG beside the first photo (`<first>-HDR.dng`, `-Pano.dng`, `-HDR-Pano.dng`) that develops like a RAW with Exposure ±10 EV; Auto Settings (Auto Tone) and Auto Crop go in its sidecar, Create Stack stacks the sources under it |
| `photon_photo_merge_test_set` | `photo-merge-test-set bracket\|pano <photo or synthetic> <folder> [--evs -2,0,2] [--frames 6] …` | Makes Photo Merge test sets from one photo (or a drawn scene): brackets with clipping, noise, a handheld shift and a moving ball; panorama frames from a rotating camera |

`photon-cli <command> --help` shows each command's options; it can go at the end of a command already typed, and then only the help is shown.

Coordinates are fractions from 0 to 1, measured from the top-left corner:

- **`remove_object` and the white-balance point** use the edited view, as `render_preview` shows it.
- **Guides for `straighten`** use the `guides` view: the whole photo, upright, before transform and crop.
- **Masks** use the photo before crop.

For example:

```bash
photon-cli set-settings photo.jpg --set exposure=0.3 --set shadows=20
photon-cli set-settings photo.jpg --set saturation.blue=-30 --set sharpen=40 --set noise=20
photon-cli set-settings photo.jpg --set clarity=15 --set distortion=8 --set vignette=-20 --set grain=10
photon-cli apply-preset photo.jpg "Soft Matte"
photon-cli set-settings photo.jpg --curve "rgb=0,0;64,50;192,210;255,255" --set grading.shadows.hue=210 --set grading.shadows.saturation=25
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.3}' --mask sky
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.4}' --mask subject
photon-cli add-layer photo.jpg develop --params '{"exposure": 0.4}' --mask subject --subject-engine cloud
photon-cli add-layer photo.jpg develop --params '{"exposure": -0.5}' --mask linear:0,0,0,0.45
photon-cli remove photo.jpg --rect 0.62,0.70,0.08,0.12
photon-cli render photo.jpg --out preview.jpg
photon-cli import /Volumes/Untitled/DCIM --subfolders                       # what's on the card
photon-cli import /Volumes/Untitled/DCIM --subfolders --to ~/Pictures/Shoots --by-date
photon-cli import /Volumes/Untitled/DCIM/100MSDCF --only DSC09305 --to ~/Pictures/Picks --with-jpeg
photon-cli tether cameras                                                    # what's on the cable, and what it can do
photon-cli tether capture --to ~/Pictures --session Studio --naming "{folder}-{seq:3}"
photon-cli folder-sync on ~/Dropbox && photon-cli folder-sync now             # the same edits on two Macs
photon-cli watch ~/Pictures/Incoming --to ~/Pictures --session Studio --seconds 600
photon-cli lightroom-catalog inspect                                        # what a Lightroom catalog would bring
photon-cli lightroom-catalog import --write-sidecars --moved "/Volumes/Old/Shoots=/Volumes/New/Shoots"
photon-cli photo-merge hdr DSC0101.ARW DSC0102.ARW DSC0103.ARW --deghost low --create-stack
photon-cli auto-stack ~/Pictures/Listing --by bracket                       # a listing: brackets to stacks,
photon-cli merge-stacks ~/Pictures/Listing                                  # each merged to HDR,
photon-cli export ~/Pictures/Listing --preset "MLS and Portals (2048 px)" --preset "Print, Full Size" --name-template "{text}-{seq:2}" --name-text 12-Maple-St
photon-cli photo-merge pano DSC0201.ARW DSC0202.ARW DSC0203.ARW --projection cylindrical --boundary-warp 50
```

Short keys for `--set`:
- **HSL / Color:** `saturation.blue`, `hue.orange` or `luminance.aqua`, or the long form `hsl.saturation.blue`. The bands are red, orange, yellow, green, aqua, blue, purple and magenta.
- **Detail:** `sharpen` (amount, 0–150), `sharpenRadius` (0.5–3), `sharpenDetail`, `sharpenMasking`, `noise` (luminance noise) and `colorNoise`. The last four run 0–100.
- **Presence:** `texture`, `clarity` and `dehaze`, ±100.
- **White balance, profile and treatment:**
  - `kelvin` (2,000–50,000) and `kelvinTint` (±150) set a RAW's absolute white balance. JPEG, HEIC and PNG photos use the relative `temperature` and `tint`.
  - `profile` is one of `color`, `neutral`, `vivid`, `landscape`, `portrait` or a monochrome look, and `profileAmount` runs 0–200.
  - `monochrome` turns Black & White on and off. `mix.<band>` sets the B&W mix, ±100.
- **Tone Curve:** `curve.highlights`, `curve.lights`, `curve.darks` and `curve.shadows` run ±100. The splits (`shadowSplit`, `midSplit`, `highlightSplit`) run 0–100 and stay in that order. `--curve red=0,10;255,245` sets a point curve for `rgb`, `red`, `green` or `blue`, with values 0–255.
- **Color Grading:** each wheel (`shadows`, `midtones`, `highlights` or `global`) has a hue (0–360), saturation (0–100) and luminance (±100), written like `grading.shadows.hue`. `blending` runs 0–100 and `balance` ±100.
- **Calibration:** `shadowsTint`, `redHue`, `redSaturation`, `greenHue`, `greenSaturation`, `blueHue` and `blueSaturation`, each ±100.
- **Point Color:** add swatches with `add-swatch`. Change one with `pointColor.swatches.<n>.hueShift`, `saturationShift` or `luminanceShift` (±100), or `range` (0–100).
- **Lens Corrections:**
  - `lensProfile` and `defringe` (removes chromatic aberration) are true or false. The lens profile only applies to RAW files whose decoder has one; `info` says whether it does. `profileVignetting` (0–200, 100 as the profile has it) is how much of the lens's vignetting it gives back, where the RAW carries the lens's table (Sony's do).
  - `distortion` and `vignetting` run ±100, and `vignettingMidpoint` 0–100.
- **Effects:**
  - The post-crop vignette: `vignette` (amount) and `vignetteRoundness` run ±100. `vignetteMidpoint`, `vignetteFeather` and `vignetteHighlights` run 0–100.
  - Grain: `grain` (amount), `grainSize` and `grainRoughness`, each 0–100.
  - `vignetting` is the lens correction; `vignette` is this creative effect.

Mask specs are written like this:
- `subject`, `sky` or `background` (AI). `subject` and `background` use Select Subject's engine: `--subject-engine` (MCP: `subject_engine`) is `auto` (Photon's setting; a subject already worked out for the photo is reused), `cloud`, `device` or one engine id. A cloud engine that fails falls back to the device, and the result's `subjectNote` says why.
- `people`: everyone. `people:0,2` picks people by their number from `people <photo>`. `people:face+hair` or `people:1:eyes+teeth` picks parts: `body`, `face`, `skin`, `hair`, `eyebrows`, `eyes`, `lips`, `teeth` or `clothes`.
- `object:x,y,w,h`: the main object inside that box (AI)
- `linear:x1,y1,x2,y2`
- `radial:cx,cy,rx,ry[,feather]`
- `luminance:lo,hi[,feather]`
- `color:r,g,b[,range]`

Put `-` in front of a spec to subtract it, `&` to intersect (keep only what's in it too) or `!` for everything but it. Quote them for the shell: `--mask subject --mask '&linear:0,0,0.6,0'`. `&brush` specs one after the other are one brush.

## Compose documents

`photon-cli doc …` and the `photon_doc_*` MCP tools work on `.photon` documents: a canvas with a stack of layers. Each change saves `document.json` and a fresh `preview.jpg`, so a document open in Photon reloads with it. Name a layer by its id, its exact name, or `#n` in Layers-panel order (`#1` is the top row, and a group's layers follow it). `photon-cli doc --help` lists every command.

| MCP tool | `photon-cli doc` command | What it does |
| --- | --- | --- |
| `photon_doc_new` | `doc new <out.photon> --width W --height H [--background white\|black\|transparent\|#hex] [--ppi n] [--mode grayscale\|cmyk\|lab] [--bits 16]`, or `doc new --from <photo>` | A blank document (or a preset), or one made from a photo with its edits. A CMYK TIFF or JPEG makes a CMYK document of its inks |
| `photon_doc_info` | `doc info <doc> [layer] [--filter kind:shape]` | The canvas and layer tree as JSON; with a layer, all of it (develop settings included). A pixel layer's `bounds` are round its pixels; one without any is `empty` |
| `photon_doc_add_layer` | `doc add-layer <doc> --image <file> \| --adjustment <kind> [--json params] \| --fill <#hex> \| --paint \| --group \| --text "…" [--font name --size pt --color #hex --at x,y \| --box x,y,w,h --align left\|center\|right] \| --shape rect\|ellipse\|polygon\|line:x,y,w,h [--fill #hex\|none --stroke #hex,width,align --radius r --sides n --weight px] [--name n] [--above <layer>] [--in-group <group>] [--clipped]` | Add a layer, named and masked as the app makes them ("Curves 1", "Color Fill 1" with a white mask, "Layer 1", "Group 1"). Text sizes are points at the document's ppi; `--at` is the text's top-left corner. Shapes are live shapes in canvas px; a line runs from x,y to x+w,y+h |
| `photon_doc_set` | `doc set <doc> <layer> key=value…` | `name`, `visible`, `opacity`, `fill`, `blend`, `clipped`, `transform.x/y/scaleX/scaleY/rotation`, locks, mask switches, `text.content/size/font/color/tracking/leading/align`, the OpenType features (`text.swash=on`, `text.stylisticSets=1+3`) and `text.axis.<tag>` (text layers), `shape.fill/stroke/radius` (shape layers), `params.<field>` (adjustments) and `develop.<setting>` (image layers, same keys as `set-settings`) |
| `photon_doc_paint` | `doc paint <doc> <layer> stroke x1,y1,x2,y2,… [--color #hex --size px --hardness 0-100 --opacity --erase]`, `doc paint <doc> <layer> fill <area> [--color #hex]`, `doc paint <doc> <layer> gradient x1,y1,x2,y2 [--preset Copper --style radial --reverse --mode multiply]`, `… [--channels red]`, `doc paint <doc> channel:<name> …` | Brush strokes, gradients and fills on a pixel layer, canvas px, in all its colour channels or some, or on an alpha channel. `--brush "Dry Media Brushes/Chalk"` paints with a preset and `--brush_settings "roundness=40, size-jitter=50, wet-edges"` with anything in Brush Settings; `--pressure`, `--tilt_x`, `--rotation` and `--seed` are the pen and the jitter. `doc pixel-brush`, `doc dodge-burn`, `doc path stroke` and `doc retouch … clone` take the same. The area is `all`, `selection:<path>` or a path, or mask specs as fractions of the layer |
| `photon_doc_transform` | `doc transform <doc> <layer> distort x1,y1,…,x4,y4 \| skew h[,v] \| perspective top\|bottom\|left\|right,px \| none` | Free Transform's Distort (the corners, top-left first, canvas px), Skew (degrees) and Perspective (that side narrows by px at each end). `doc info` lists a distorted layer's corners |
| `photon_doc_mask` | `doc mask <doc> <layer> <words…>` | A layer mask. New: `reveal`, `hide`, `selection:<path>` (reveal inside a canvas-px shape; `-selection:` subtracts) or the mask specs below, as fractions of the layer's own content. Then, or on the mask it has: `enable`, `disable`, `link`, `unlink`, `invert`, `density=0.5`, `feather=4` (px), `apply` (bake it into a pixel layer) or `delete` |
| `photon_doc_vector_mask` | `doc vector-mask <doc> <layer> <path> \| reveal \| hide \| none [--linked false] [--feather px]` | A vector mask from a path in canvas px (see paths below) |
| `photon_doc_clip` | `doc clip <doc> <layer> [on\|off]` | Clipping mask (⌥⌘G): `on` clips to the layer below, `off` releases it and the clipped layers above it; toggles without a state |
| `photon_doc_path` | `doc path <doc> list`, `doc path <doc> add <name> <path> [--replace]`, `doc path <doc> delete <name>` | The Paths panel: saved paths in canvas px (`work` is the Work Path), listed with bounds and SVG path data |
| `photon_doc_arrange` | `doc move-layer <doc> <layer> --above <l> \| --below <l> \| --top \| --bottom \| --into <group>`, `doc arrange <doc> forward\|backward\|front\|back <layer>`, `doc group`, `doc ungroup`, `doc delete-layer`, `doc duplicate-layer`, `doc arrange <doc> reverse\|unite\|subtract-front\|intersect\|exclude <layers>`, `doc arrange <doc> delete-hidden` | Reorder (⌘] ⌘[ ⇧⌘] ⇧⌘[ too), group, ungroup, delete and duplicate, with the Layers panel's rules |
| `photon_doc_selection` | `doc selection <doc> save <name> <specs…> [--modify feather=4 …] [--op add]`, `list`, `delete`, `work-path` | Selections, saved in the document: shapes, Magic Wand (`wand:x,y,32`), Quick Selection, `color:#hex`, Focus Area (`focus` or `focus:2.5`), `subject`, `sky`, a layer's pixels, painted with `brush:`… combined with `-` and `&`. Every `selection` argument and `doc mask selection:` take them, or `saved:<name>` |
| `photon_doc_channels` | `doc channels <doc> [list]`, `new [name] [--selection specs]`, `duplicate\|delete\|options\|invert\|auto-tone <channel>`, `rename <channel> <name>`, `move <channel> --to 1`, `adjust <channel> --adjustment levels --params {…}`, `transform <channel> --by 40,0 --scale 50 --rotate 90 --flip horizontal [--selection specs]`, `image red --out red.png`, `split --out folder`, `merge --green g.photon --blue b.photon --out rgb.photon` (or `--magenta --yellow --black`, or `--a --b` for Lab), `new-spot [name] --color "cmyk(0/60/100/0)" --solidity 0 [--selection specs]`, `merge-spot <channel>`, `image spots --out proof.png` | The Channels panel. `new-spot` adds a spot channel, `merge-spot` puts its ink into the picture and flattens it, and `image spots` is the picture with every spot ink printed over it. Alpha channels are the saved selections `doc selection` lists. As a layer, `channel:<name>` or `mask:<layer>` is one for `doc paint`, `doc area fill\|stroke\|bucket\|clear` and `doc filter … add`, which changes its greys for good; `invert`, `adjust`, `auto-tone` and `transform` take `mask:<layer>` as their channel too (`transform` without a selection moves the mask as it is, so nothing is lost off the canvas); `channel:<red, green, blue, gray or a name>` loads one in any `selection`. `--channels red` (or `rg`…) on `doc paint`, `doc area` and `doc filter` changes only those colour channels; for an adjustment layer it's `doc set <layer> channels=red` |
| `photon_doc_area` | `doc area <doc> <layer> copy-to-layer\|cut-to-layer\|clear\|mask-reveal\|mask-hide\|fill\|stroke\|bucket <specs…>` | What a selection does to a layer: ⌘J, ⇧⌘J, Delete, painting its mask, Fill, Stroke, Paint Bucket; `--mode multiply` (or behind, clear…) mixes a fill, stroke or bucket with the layer's pixels |
| `photon_doc_refine_mask` | `doc refine-mask <doc> <layer> radius=10 … [--selection specs] [--output new-layer …] [--decontaminate 50]` | Select and Mask, with all its outputs |
| `photon_doc_hue_range` | `doc hue-range <doc> <layer> pick\|add\|subtract x,y --range reds [--size 5]` | Hue/Saturation's eyedroppers: a colour of the picture (as it is below the layer) moves, widens or narrows a colour range |
| `photon_doc_retouch` / `photon_doc_dodge_burn` | `doc retouch <doc> spot-healing\|healing\|clone\|remove\|red-eye <points>`, `doc dodge-burn <doc> dodge\|burn\|sponge <points>` | The healing tools and Remove, Dodge, Burn and Sponge, on layers of their own; healing, clone and remove also on `--layer channel:<name>` or `mask:<layer>`; `dodge-burn --layer channel:Sky --range highlights` changes an alpha channel's greys. `--channels green` keeps any but Red Eye and Sponge to those colour channels |
| `photon_doc_patch` / `photon_doc_content_aware_move` / `photon_doc_content_aware_scale` / `photon_doc_content_aware_fill` | `doc patch`, `doc content-aware-move <doc> --selection s --by dx,dy`, `doc content-aware-scale <doc> <layer> --width-percent 70`, `doc content-aware-fill` | Patch, Content-Aware Move and Extend, Scale and Fill. `doc patch`, `doc content-aware-move` and `doc content-aware-fill` also take `--layer channel:<name>` or `--layer mask:<layer>`: that channel or mask itself changes, for good, and no layer is added. `--channels` limits Patch, Content-Aware Move and Fill to some colour channels |
| `photon_doc_generative_fill` / `photon_doc_generate_image` / `photon_doc_variations` | `doc generative-fill <doc> <specs…> [--prompt "a lamp" --engine cloud-openai] [--count 3]`, `doc generate-image <doc> "a paper lantern" --engine cloud-openai [--shape square \| --size 1536x1024]`, `doc variations <doc> <layer> [list\|select <n>\|delete <n>\|generate\|similar]` | Generative Fill, Generate Image and a Generative Layer's variations. Without `--engine` it's Content-Aware, on this Mac and without a prompt; a cloud engine is sent the area, the picture around it and the prompt only when the command names it, and charges per variation. Generative Expand: `doc crop <doc> --rect=-300,0,2400,1200 --fill generative-expand [--prompt … --engine …]` |
| `photon_doc_crop` / `photon_doc_merge` / `photon_doc_auto` | `doc crop <doc> --rect x,y,w,h \| --ratio 16:9 \| --size 8.5x11in --resolution 300 \| --preset name \| --corners x1,y1,…,x4,y4 [--angle n \| --straighten x1,y1,x2,y2] [--delete-pixels] [--fill content-aware\|generative-expand]`, `doc merge <doc> down\|visible\|stamp\|flatten`, `doc auto <doc> tone\|contrast\|color` | Crop, Perspective Crop (`--corners`), Trim, Reveal All; the merges; Auto Tone, Contrast and Color |
| `photon_doc_style` / `photon_doc_filter` / `photon_doc_liquify` / `photon_doc_lens_profiles` | `doc style`, `doc filter`, `doc liquify`, `doc lens-profiles` | Layer styles, smart filters (Photoshop's Filter menu: Blur, Distort, Noise, Pixelate, Render, Sharpen, Stylize, Other), Liquify, lens profiles. Box Blur, Motion Blur and Mosaic saved by earlier versions keep the look they had; `set <n> exact=on` gives them today's exact measure |
| `photon_plugins` | `plugins [list\|check\|install\|on\|off\|remove] [plug-in] [--on] [--older]` | Filter ▸ Plug-ins…: Photon's own plug-ins ([the format](guide.md#plug-ins)). `check` reads and compiles a folder without installing it; `install` copies it in, off unless `--on`. Then `doc filter <doc> <layer> add <identifier> key=value…`. `list` also gives the Image Units it finds (`on <identifier>` runs another maker's program, apart from Photon) and the Photoshop plug-ins it can't run |
| `photon_doc_neural` | `doc neural list`, `apply <doc> <layer> <filter> key=value… [--output new-layer\|new-layer-masked\|current-layer\|smart-filter\|new-document] [--reference photo.jpg\|--reference-layer Sky] [--out big.photon] [--selection …]`, `update <doc> <layer> [filter] key=value…` | Filter ▸ Neural Filters…, on this Mac only. `list` says which filters can run and, for the others, the model they need with its source, license and size. `update` runs a layer's neural Smart Filter again after the layer has changed |
| `photon_doc_warp` / `photon_doc_puppet_warp` | `doc warp`, `doc puppet-warp` | Warp, Warp Text, Split Warp, Puppet Warp. On a painted layer the grid is round its pixels |
| `photon_doc_type` | `doc type <doc> <layer> style\|glyph\|to-paragraph\|to-point\|work-path\|to-shape\|on-path\|in-shape\|off-path\|select` | Style part of a text, and the Type menu's conversions. `on-path --path ellipse:200,100,300,300 --start 25% --end 75% [--flip] [--move px]` sets it along a path, `in-shape --path …` inside a closed one; `select --name Letters` is what the Type Mask tools do |
| `photon_doc_type_styles` | `doc type-styles <doc> [list\|new\|edit\|apply\|clear\|redefine\|rename\|duplicate\|delete\|load\|save-defaults\|load-defaults] [name] [key=value…]` | Character and paragraph styles: `doc type-styles ad.photon new Strong fauxBold=on color=#c00000`, then `apply Strong --layer Title --text "50% off"` |
| `photon_doc_glyphs` | `doc glyphs <font> [character] [--category numbers]` | A font's glyphs and a character's alternates, with the font's OpenType features, stylistic sets and variable axes |
| `photon_doc_pixel_brush` / `photon_doc_move_pixels` / `photon_doc_fade` | `doc pixel-brush`, `doc move-pixels`, `doc fade` | Blur, Sharpen, Smudge and Mixer Brush (the first three also on `channel:<name>` or `mask:<layer>`); moving selected pixels; Edit ▸ Fade. `--channels red` keeps Blur, Sharpen, Smudge or a move to those colour channels (`doc move-pixels` then needs no selection) |
| `photon_doc_copy` / `photon_doc_save_as` | `doc copy <doc> [to] [--layer l] [--selection s] [--into s]`, `doc save-as <doc> <out> [--merged]` | Copy and paste pixels between documents, Paste Into; Save As |
| `photon_doc_smart_object` / `photon_doc_place_linked` / `photon_doc_linked` / `photon_doc_relink` / `photon_doc_embed` | `doc smart-object`, `doc place-linked`, `doc linked`, `doc relink`, `doc embed` | Smart objects, nested and linked. A PSD or PSB can be linked, and `doc add-layer --image` embeds one |
| `photon_doc_stack_mode` | `doc stack-mode <doc> <layer> none\|entropy\|kurtosis\|maximum\|mean\|median\|minimum\|range\|skewness\|standard-deviation\|summation\|variance` | Layer ▸ Smart Objects ▸ Stack Mode, on a smart object that holds layers |
| `photon_doc_library` / `photon_doc_patterns` / `photon_doc_shapes` / `photon_doc_define_shape` / `photon_doc_custom_shape` | `doc library style\|gradient\|pattern\|shape`, `doc patterns`, `doc shapes`, `doc define-shape`, `doc custom-shape` | Saved styles, gradients (in groups: `--group Skies` with `save`, `move`, `rename` and `delete`; `doc library gradient import sky.grd`, `… export --file mine.grd`), patterns and shapes |
| `photon_swatches` | `swatches [list\|add\|rename\|move\|delete\|new-group\|import\|export\|append-defaults] [name or file] [--color "#1463ff"] [--group Client] [--to name] [--before swatch]` | The Swatches panel: `swatches import client.ase`, `swatches export client.aco --group Client`. `.aco` (Color Swatch) and `.ase` (Swatch Exchange) files, written in sRGB |
| `photon_brushes` | `brushes [list\|show\|add\|define\|rename\|move\|delete\|new-group\|import\|load\|export\|restore-defaults] [name or file] [--group Client] [--from Chalk] [--settings "size=80, scatter=150, hue=20"] [--image logo.png] [--doc art.photon --selection rect:10,10,200,200]` | The Brushes panel. `.abr` files come in (versions 1, 2 and 6 to 10) and go out (6.2): `brushes import leaves.abr`, `brushes export mine.abr --group Mine`. `define` is Edit ▸ Define Brush Preset…; `show --png stroke.png` draws a stroke |
| `photon_doc_background_eraser` / `photon_doc_magic_eraser` | `doc background-eraser <doc> <layer> x1,y1,x2,y2,… [--size 60 --tolerance 30 --sampling once --limits find-edges --protect "#hex"]`, `doc magic-eraser <doc> <layer> x,y [--tolerance 32 --everywhere --opacity 50 --selection specs]` | Photoshop's other two erasers. A Background becomes “Layer 0”. The pixels stay in the document |
| `photon_doc_link_layers` / `photon_doc_rasterize` / `photon_doc_blend_modes` | `doc link-layers`, `doc rasterize`, `doc blend-modes` | Linked layers, Layer ▸ Rasterize, the blend modes |
| `photon_doc_artboard` / `photon_doc_slice` / `photon_doc_guides` / `photon_doc_save_for_web` | `doc artboard`, `doc slice`, `doc guides`, `doc save-for-web` | Artboards, slices, guides, Save for Web |
| `photon_doc_mode` / `photon_doc_convert_profile` / `photon_doc_assign_profile` / `photon_doc_sample_color` | `doc mode <doc> [--mode grayscale\|rgb\|cmyk\|lab\|bitmap\|duotone\|indexed\|multichannel] [--flatten] [--bits 8\|16\|32]`, `doc convert-profile`, `doc assign-profile`, `doc sample-color <doc> x,y` | Image ▸ Mode: Grayscale, RGB Color, CMYK Color or Lab Color, and the bit depth (`discarded` names the adjustment layers the new mode dropped); profiles, `grayGamma22` and `grayGamma18` among them, and `cmyk`, an installed CMYK profile's name or a `.icc` file; the colour at a point, with `cmyk` and `totalInk` in a CMYK document. Colours are `#rrggbb` everywhere, or `cmyk(0/0/0/100)`: a CMYK document keeps exactly those inks; and `lab(50/20/-30)`, which a Lab document keeps. The other modes take options of their own: `--mode duotone --inks "Black=#000000" --inks "Blue=#0a3cb4@0:0,50:30,100:80"` (the curve is grey:ink in percent), `--mode indexed --palette adaptive --colors 64 --dither diffusion`, `--mode bitmap --method halftone --frequency 53 --angle 45 --output 300`, and `--mode grayscale --size-ratio 4` to leave a bitmap |
| `photon_doc_color_table` | `doc color-table <doc> [--set 0=#112233] [--preset black-body\|grayscale\|mac-os\|spectrum\|windows] [--load table.act] [--save table.act]` | Image ▸ Mode ▸ Color Table: an Indexed Color document's colours, listed or changed |
| `photon_doc_color_settings` | `doc color-settings [--blend-rgb-gamma off\|on\|1.00–2.20] [--blend-text-gamma off\|on\|1.00–2.20]` | Edit ▸ Color Settings ▸ Advanced Controls: how layers mix, in every document (Blend RGB Colors in RGB documents only); shared with the app |
| `photon_doc_frame` | `doc frame add\|place\|set\|fill\|fit\|clear\|from-layers\|convert\|remove\|list <doc> [layer] [--rect x,y,w,h --shape ellipse --file photo.jpg]` | Photoshop's Frame tool: a photo shown through a rectangle, an ellipse or a shape's outline, and swapped for another in its place |
| `photon_doc_vanishing_point` | `doc vanishing-point add <doc> x,y/x,y/x,y/x,y`, `tear-off <doc> x,y --plane 1 --edge right`, `stamp <doc> <path> --source x,y`, `brush <doc> <path> --color #rrggbb`, `copy <doc> --area x,y/x,y --to x,y`, `fill <doc> --area … --from x,y`, `paste <doc> --image tv.png --plane 1`, `measure <doc> x,y/x,y`, `list\|angle\|delete\|clear` | Vanishing Point: planes on walls and floors, and work that follows their perspective. `paste --plane` covers a plane with a picture (a TV, a frame); `--heal on` takes the light around it |
| `photon_doc_note` / `photon_doc_count` | `doc note add\|set\|delete\|clear\|list <doc> [n] [--at x,y --text … --author … --color #rrggbb]`, `doc count add\|move\|delete\|clear\|add-group\|set-group\|delete-group\|list <doc> [x,y/x,y…] [--group …]` | Photoshop's Note and Count tools: remarks pinned to a spot, and numbered markers in groups. They're kept in the document and never export |
| `photon_doc_layer_comp` | `doc comp add\|apply\|update\|set\|list\|export… <doc> [comp] [--parts visibility,position,appearance] [--folder out --format jpg\|png\|tif\|psd\|pdf]` | Window ▸ Layer Comps: saved versions of the layers, and a file or PDF page per comp |
| `photon_doc_variables` | `doc variables define <doc> --layer <layer> [--text price] [--pixels photo --method fill\|fit\|as-is\|conform --align center --clip] [--visibility sold]`, `doc variables import <doc> <listings.csv> [--first-column] [--replace]`, `doc variables apply <doc> --data-set <name>`, `doc variables export <doc> --out <folder> [--naming "Document Name" --naming _ --naming "Data Set Name"]`, `add\|set <doc> [--name …] --values price="$5"`, `delete`, `list` | Image ▸ Variables and data sets: one document made into many, each with its own text, pictures and hidden layers |
| `photon_doc_trap` | `doc trap <doc> <width> [--units pixels\|points\|mm]` | Image ▸ Trap, for a press: where two colours meet, the lighter one goes on under the darker. CMYK documents only; flattens the layers |
| `photon_doc_measurement` | `doc measurement record <doc> --selection s\|--line x,y,x,y\|--count <group or active>`, `scale <doc> [--pixel-length 100 --logical-length 5 --units m\|--preset name]`, `marker <doc> --length 10 [--text-position top] [--color white] [--replace]`, `log [--sort area] [--descending]`, `delete --rows 1,2\|all`, `export --out log.txt [--rows …]`, `data-points [--source ruler] [--points length…]`, `presets [--preset name …]` | Image ▸ Analysis: lengths, areas, perimeters, counts and grey values in the document's own units, kept in the Measurement Log |
| `photon_doc_timeline` | `doc timeline create\|from-layers\|new\|select\|set\|tween\|move\|copy\|reverse\|match\|options\|delete\|list <doc> [frames] [--delay 0.1] [--count 5] [--loops 0]`, `export <doc> --out move.gif` | Window ▸ Timeline's frame animation: other `doc` commands change the selected frame's layers; export writes a GIF, an animated PNG or HEICS |
| `photon_doc_video_timeline` | `doc video-timeline create\|list\|time\|options\|delete\|to-frames\|from-frames <doc>`, `set\|key\|split <doc> <layer>`, `add-video\|add-audio <doc> --file clip.mov [--start 2]`, `render <doc> --out film.mp4 [--format hevc]` | The video timeline: bars, keyframes for transform, opacity and style, fades, video layers and sound. `time` moves the playhead, and another `doc` command's edit there makes a keyframe where the layer has some; `render` is Render Video (H.264 or HEVC) |
| `photon_doc_crop_straighten` | `doc crop-straighten <scan.jpg or scan.photon> [folder] [--selection s] [--layer l] [--find]` | File ▸ Automate ▸ Crop and Straighten Photos: prints scanned together become a straightened document each |
| `photon_doc_merge_hdr` | `doc merge-hdr <doc> <photos…> [--bits 32\|16\|8] [--align false] [--remove-ghosts [--base <photo or number>]] [--white-point <stops>] [--preset "Natural"] [the settings of doc hdr-toning] [--replace]` | File ▸ Automate ▸ Merge to HDR Pro: a bracket as one 32 Bits/Channel document, or toned to 16 or 8 bits |
| `photon_doc_contact_sheet` | `doc contact-sheet <doc> <photos or folders…> [--columns 5] [--rows 6] [--width 8 --height 10 --units in] [--rotate] [--layers]` | File ▸ Automate ▸ Contact Sheet II: thumbnails with file names, a document per page |
| `photon_doc_image_processor` | `doc image-processor <photos or folders…> [--out folder] [--types jpeg,psd,tiff] [--quality 5] [--fit 1024x1024] [--srgb] [--action name] [--copyright "© …"]` | File ▸ Scripts ▸ Image Processor: each file as a JPEG, a PSD and a TIFF, in folders of those names |
| `photon_doc_statistics` | `doc statistics <doc> <photos or folders…> [--mode median] [--align]` | File ▸ Scripts ▸ Statistics: shots of one scene as a smart object with a stack mode |
| `photon_doc_script` | `doc script <doc> delete-empty-layers\|flatten-effects\|flatten-masks` | The rest of File ▸ Scripts |
| `photon_doc_pdf_presentation` | `doc pdf-presentation <pdf> <photos or folders…> [--include filename,exif] [--background black] [--presentation --advance 5 --transition dissolve]` | File ▸ Automate ▸ PDF Presentation: a page per picture |
| `photon_doc_conditional_mode` / `photon_doc_fit_image` | `doc conditional-mode <doc> --source rgb,lab\|all --target cmyk`, `doc fit-image <doc> <width> <height> [--dont-enlarge]` | File ▸ Automate ▸ Conditional Mode Change and Fit Image |
| `photon_doc_lens_correction` | `doc lens-correction <photos or folders…> --out folder [--type psd\|tiff\|jpeg] [--no-vignette] [--edge black]` | File ▸ Automate ▸ Lens Correction: each file corrected with the profile of its own camera and lens |
| `photon_doc_auto_align` | `doc auto-align <doc> [layers…] [--projection auto\|perspective\|cylindrical\|spherical\|collage\|reposition] [--reference layer]` | Edit ▸ Auto-Align Layers: layers that show the same thing moved, turned or bent until it lies on top of itself. `apart` is how far apart shared points still are, in px |
| `photon_doc_auto_blend` | `doc auto-blend <doc> [layers…] [--method panorama\|stack] [--no-tones] [--fill]` | Edit ▸ Auto-Blend Layers: masks that hide the seams, or show the sharpest layer at each place (focus stacking) |
| `photon_doc_load_stack` | `doc load-stack <doc> <photos or folders…> [--align] [--smart-object] [--replace]` | File ▸ Scripts ▸ Load Files into Stack: a new document with a layer per file |
| `photon_doc_photomerge` | `doc photomerge <doc> <photos or folders…> [--layout auto] [--no-blend] [--fill] [--replace]` | File ▸ Automate ▸ Photomerge: a panorama as a document of masked layers |
| `photon_doc_export_psd` / `photon_doc_import_psd` / `photon_doc_action` | `doc export-psd`, `doc import-psd`, `doc action` | Layered Photoshop files, PSD or PSB (type as type; guides, paths, slices, layer comps, notes and counts too); Actions and batches |
| `photon_doc_canvas` | `doc canvas-size <doc> --width --height [--anchor] [--color #rrggbb]`, `doc image-size <doc> --width \| --height \| --percent`, `doc rotate <doc> cw\|ccw\|180\|flip-h\|flip-v\|degrees` | Canvas Size, Image Size and Image Rotation. `--color` is what the Background takes in the new area (white unless given), also for `rotate` by degrees |
| `photon_doc_align` | `doc align <doc> <layers> --align left\|horizontal-centers\|right\|top\|vertical-centers\|bottom [--to canvas]`, or `--distribute <edge>\|horizontally\|vertically` | Layer ▸ Align and Distribute |
| `photon_doc_measure` | `doc measure <doc> x1,y1,x2,y2[,x3,y3] [--straighten <layer>]` | The Ruler tool: length and angle, and Straighten Layer |
| `photon_doc_color_lookup` | `doc color-lookup <doc> <file.cube\|.3dl> [--layer l] [--data-order rgb\|bgr] [--table-order rgb\|bgr] [--dither false]` | A Color Lookup layer from a LUT file (copied into the document), or changes one |
| `photon_doc_shadows_highlights` | `doc shadows-highlights <doc> <layer> [--shadows 35 --shadow-tone 50 --shadow-radius 30] [--highlights …] [--color 20] [--midtone 0] [--black-clip --white-clip]` | Shadows/Highlights as a smart filter; again on the same layer changes it |
| `photon_doc_replace_color` | `doc replace-color <doc> <layer> --color #hex \| --at x,y [--fuzziness 40] [--hue --saturation --lightness] [--rasterize]` | Replace Color on a pixel layer |
| `photon_doc_match_color` | `doc match-color <doc> <layer> [source] [--source-layer l] [--luminance 100 --intensity 100 --fade 0] [--neutralize] [--save-statistics f \| --load-statistics f]` | Match Color with another document, a photo, or a layer of either (`self` for this document) |
| `photon_doc_matting` | `doc matting <doc> <layer> defringe [--width 1] \| decontaminate [--amount 100] \| remove-black \| remove-white` | Layer ▸ Matting: the colours along a cut-out's edge |
| `photon_doc_mask_objects` | `doc mask-objects <doc> <layer>` | Layer ▸ Mask All Objects: an empty group for each object in a picture, masked to it |
| `photon_doc_code` | `doc code <doc> css\|svg <layers…> [--out card.svg] [--existing overwrite]` | Layer ▸ Copy CSS and Copy SVG |
| `photon_doc_equalize` | `doc equalize <doc> <layer> [--selection <path> [--whole]]` | Equalize |
| `photon_doc_hdr_toning` | `doc hdr-toning <doc> [local-adaptation\|equalize-histogram\|exposure-and-gamma\|highlight-compression] [--bits 8\|16\|32] [--preset "Natural"] [--exposure --gamma --radius --strength --smooth-edges --detail --shadow --highlight --vibrance --saturation --curve]` | HDR Toning: light of any range into black to white, the document flattened. With `bits` it takes a 32 Bits/Channel document to 8 or 16 bits |
| `photon_doc_hdr_presets` | `doc hdr-presets [list\|save\|delete] [name] [the settings of doc hdr-toning]` | HDR Toning's presets, which `doc hdr-toning --preset` and `doc merge-hdr --preset` start from |
| `photon_doc_float_preview` | `doc preview-32 <doc> [--method exposure-and-gamma\|highlight-compression] [--exposure <stops>] [--gamma <n>]` | View ▸ 32-bit Preview Options: how a 32 Bits/Channel document is shown; the picture doesn't change |
| `photon_doc_apply_image` | `doc apply-image <doc> <layer> [source layer] [--source other.photon] [--channel rgb\|red\|green\|blue\|transparency\|mask\|<saved selection>] [--invert] [--blending multiply\|…\|add\|subtract] [--opacity 100] [--scale 1 --offset 0] [--preserve-transparency] [--target pixels\|mask] [--mask-layer l --mask-channel c --mask-invert]` | Apply Image: a layer, the merged image or a channel blended into a layer's pixels or its mask (frequency separation, luminosity masks) |
| `photon_doc_calculations` | `doc calculations <doc> [channel1] [channel2] [--layer1 l] [--layer2 l] [--source1 other.photon] [--source2 other.photon] [--invert1] [--invert2] [--blending multiply\|…\|add\|subtract] [--opacity 100] [--scale 1 --offset 0] [--mask-layer l --mask-channel c --mask-invert] [--name n \| --out new.photon]` | Calculations: two channels blended into a new channel, or a new document |
| `photon_skies` | `skies [--import <files or folder>] [--folder name] [--remove <sky>]` | Lists the skies, adds your own (the originals are only read), or moves one of them to the Trash |
| `photon_doc_sky_replace` | `doc sky-replace <doc> <sky \| image file> [--shift-edge --fade-edge] [--brightness --temperature --scale --flip --move dx,dy] [--lighting-mode multiply\|screen --foreground-lighting --edge-lighting --color] [--output new-layers\|duplicate-layer] [--brush add:x,y,…@size] [--mask-out f.png]` | Sky Replacement |
| `photon_doc_render` | `doc render <doc> [--size 1024] [--out file]` | An image of the composite, to look at |
| `photon_doc_export` | `doc export <doc> [--out file] [--format jpeg\|png\|tiff\|heic\|avif\|pdf] [--quality q] [--size n] [--max-kb n] [--color-profile displayP3] [--bit-depth 16] [--existing replace]` | The flattened document, as Export As does. A file already there is kept and the new one numbered |

```bash
photon-cli doc new poster.photon --width 1080 --height 1350 --background "#101418"
photon-cli doc add-layer poster.photon --image photo.jpg
photon-cli doc set poster.photon "#1" transform.scaleX=0.8 transform.scaleY=0.8 develop.exposure=0.3
photon-cli doc add-layer poster.photon --adjustment curves --above "#1"
photon-cli doc mask poster.photon "Curves 1" subject --invert
photon-cli doc path poster.photon add Frame rect:90,90,900,1170,24
photon-cli doc vector-mask poster.photon "#2" path:Frame
photon-cli doc add-layer poster.photon --fill "#ff6a00" --above "#2" --name Tint --clipped
photon-cli doc mask poster.photon Tint selection:ellipse:200,300,680,680 feather=30
photon-cli doc add-layer poster.photon --text "SUMMER" --font HelveticaNeue-Bold --size 24 --color "#ffffff" --at 90,1180
photon-cli doc add-layer poster.photon --shape rect:90,1150,900,4 --fill "#ffffff"
photon-cli doc transform poster.photon "#3" perspective top,60
photon-cli doc render poster.photon --out poster-preview.jpg
```

Paths (for `doc path add`, `doc vector-mask` and `selection:` masks) are in canvas px, or fractions of the canvas with `--units fraction`:

- `rect:x,y,w,h[,radius]`, `ellipse:x,y,w,h`, `polygon:x1,y1,x2,y2,…`, or points like `10,10 90,10 50,80`
- `svg:<d>` or bare SVG path data: `M L H V C S Q Z`, absolute and relative (`doc path list` gives paths back in this form)
- `path:<name>`: a saved path (`path:work` for the Work Path)

Masks stay where they are on the canvas when they are linked or unlinked: a linked mask lives in the layer's own space and moves with it, an unlinked one stays put. A layer clipped to an adjustment or fill layer shows only where that layer's mask reveals.

[docs/cli-parity.md](cli-parity.md) lists every command of the app with its tool, and what is left out and why.

AI masks (subject, sky, people…) are saved as recipes; the app works them out and freezes them when it opens the document.

Presets are the same files the app's Presets panel uses (`~/Library/Application Support/Photon/Presets`, or the folder in `PHOTON_PRESETS_DIR`).

Cloud Remove and Select Subject engines use the keys and settings from **Photon ▸ Settings**. The first time a tool reads a key, macOS asks whether it may use the Keychain item. `photon-cli install-subject-model [model.mlpackage]` installs the BiRefNet model (or your own) for on-device Select Subject.
