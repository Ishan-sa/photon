<p align="center"><img src="Resources/icon/photon.svg" width="128" alt="Photon"></p>

<h1 align="center">Photon</h1>

<p align="center"><b>Lightroom and Photoshop's everyday jobs, in one native Mac app.</b><br>
Develop RAWs, retouch in layers and export, with the shortcuts you already know.</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-111?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6.3-F05138?logo=swift&logoColor=white" alt="Swift 6.3">
  <img src="https://img.shields.io/badge/dependencies-none-2ea44f" alt="No dependencies">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/shortcuts.md">Shortcuts</a> ·
  <a href="docs/cli-and-mcp.md">CLI and MCP</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <img src="docs/images/photos-develop.jpg" width="900" alt="Photos mode, Develop: a before/after split of a lake at dusk with the Basic panel on the right">
</p>

## Two modes, one app

Switch between them at the top of the window. ⌘E takes the photo you're on from Photos to Compose.

### Photos works like Lightroom Classic

- **Develop:** Basic, Tone Curve, HSL, Point Color, Color Grading, Detail, Lens Corrections, Upright, Crop and Effects, with presets, snapshots and history.
- **Masks:** Subject, Sky, Background, People and Object, plus brush, gradients and ranges, added, subtracted or intersected.
- **Library:** ratings, flags, labels, keywords, stacks, collections and smart collections, Publish Services to a folder, Compare and Survey.
- **Whole shoots:** Auto Sync, Quick Develop, HDR and panorama merge, and export presets that run together.
- **Map:** photos on Apple's map by their GPS, saved locations that can be private, and GPX tracklogs.
- **Slideshow:** play a set full screen, or save it as a video with its music, a PDF or JPEGs.
- **Print:** contact sheets, picture packages and custom pages, to a printer or JPEGs.
- **Book:** a photo book, laid out for you or page by page, as a PDF for any printer.
- **Web:** a gallery as a folder, to put on a website or send to a client.

### Compose works like Photoshop

- **Layers:** image, pixel, text, shape, fill and 16 kinds of adjustment layer, with masks, groups, layer styles and 27 blend modes.
- **59 filters** that stay editable as smart filters, including Liquify, Puppet Warp, Perspective Warp, Lens Correction and Blur Gallery, plus the Camera Raw Filter and Vanishing Point.
- **Retouching:** Remove, Healing Brush, Clone Stamp, Content-Aware Fill, Sky Replacement and Generative Fill.
- **Files:** opens and saves layered PSD and PSB files; artboards, slices, frames, guides and layer comps are there too.

<p align="center">
  <img src="docs/images/compose.jpg" width="440" alt="Compose mode: a poster with an image, Curves and Hue/Saturation layers, a masked fill layer and a text group">
  <img src="docs/images/photos-library.jpg" width="440" alt="Photos mode, Library: a grid of eight landscapes with ratings, flags and labels">
</p>
<p align="center">
  <img src="docs/images/photos-slideshow.jpg" width="660" alt="Photos mode, Slideshow: a slide with its caption, templates on the left and the slide's settings on the right">
</p>

<p align="center"><sub>Screenshots come from the app's test harness, on generated scenes.</sub></p>

## Your photos stay yours

- **Originals are never changed.** Edits are saved in a small `<photo>.photon.json` file beside each photo.
- **AI runs on your Mac by default.** Apple's Vision framework is built in, and [better models](docs/guide.md#optional-on-device-models) are optional downloads.
- **Cloud engines are opt-in.** fal.ai, Replicate, Leonardo.Ai, OpenAI, Google Gemini or your own server work with your own API keys, kept in the macOS Keychain.

## Install

You need a Mac with Apple silicon, macOS 15 or later, and Xcode 26.4 or later (Swift 6.3). There's no ready-made download yet, so build it:

```bash
git clone https://github.com/Ishan-sa/photon.git
cd photon
scripts/build-app.sh
```

That puts **Photon.app** in Applications. Open it, then press ⌘O for photos or a folder, or ⇧⌘I to import from a card. [The guide](docs/guide.md) takes it from there.

To run a debug build without installing, use `swift build` and then `.build/debug/Photon`.

## Drive it from a script or an AI agent

Photon comes with `photon-cli`, whose commands print JSON, and `photon-mcp`, a [Model Context Protocol](https://modelcontextprotocol.io) server with 218 tools. Both use the same code as the app, and a photo open in Photon updates as they work.

```bash
CLI=/Applications/Photon.app/Contents/MacOS/photon-cli

$CLI auto-tone ~/Pictures/Shoot/DSC0101.ARW
$CLI export ~/Pictures/Shoot --format jpeg --long-edge 2048 --max-kb 1500
$CLI publish run "12 Maple St"
$CLI slideshow pdf ~/Pictures/Shoot --template "Crop To Fill" --out ~/Desktop/shoot.pdf
```

For Claude Code:

```bash
claude mcp add photon -- /Applications/Photon.app/Contents/MacOS/photon-mcp
```

[Every command and tool](docs/cli-and-mcp.md), and how to set up other clients.

## Documentation

| | |
| --- | --- |
| [Guide](docs/guide.md) | Every panel and tool, on-device models, exporting |
| [Keyboard shortcuts](docs/shortcuts.md) | Over 300 entries, by mode and area |
| [CLI and MCP](docs/cli-and-mcp.md) | Every command and tool, mask specs, client setup |
| [App and command line, side by side](docs/cli-parity.md) | Which command does what each button does |
| [Photo Merge](docs/photo-merge.md) · [Export](docs/export.md) · [Performance](docs/performance.md) | Details on each |
| [Contributing](CONTRIBUTING.md) | Building, tests, project layout, the test harness |

## Status and known gaps

Photon is young and hasn't had outside testers yet. What's known to be missing or rough:

- **No signed release yet.** Build it from source; `scripts/release.sh` is ready for a Developer ID but hasn't been run.
- **Coming from Lightroom Classic:** File ▸ Import from Lightroom Catalog… brings collections, publish services, keywords, develop settings, stars, virtual copies, snapshots and stacks over, and names what it can't bring ([guide](docs/guide.md#coming-from-lightroom-classic)).
- **Photos is folder-based, not a catalogue.** Edits and metadata live in sidecars next to the photos. Collections point to photos by path: one moved or renamed in the Finder is marked missing until you locate it (right-click the collection). Of Lightroom's publish services there's the Hard Drive one, none of the online ones. The map has no Terrain style, as Apple's maps have none. Books are saved as PDF or JPEGs, not ordered from Blurb.
- **Compose has all of Photoshop's colour modes** (8, 16 or 32 bits/channel; RGB in sRGB, Display P3, Adobe RGB or ProPhoto RGB, Grayscale in Gray Gamma 2.2 or 1.8, CMYK in any CMYK profile; Duotone, Indexed Color, Multichannel and Bitmap at 8 bits or 1). 32 bits/channel is for RGB and Grayscale, with the fewer adjustments, blend modes and filters Photoshop has there; HDR Toning's four methods are Photon's own maths, so they don't match Photoshop's to the number, and the preview settings in a PSD from Photoshop aren't read. 3D isn't there. A Lab document exports as RGB, except to PSD. Only PSD and PSB files keep spot channels; with one colour channel selected, painting, filling, moving, retouching, filters and the one-channel adjustments change only that one, but Red Eye, the Sponge and the Mixer Brush need all of them.
- **RAW support is Apple's.** RAW files decode with macOS's own RAW engine, so a camera works if macOS supports it. Photon ships no lens profiles: Compose's Lens Correction reads Adobe `.lcp` profiles only where Camera Raw or Lens Profile Creator already installed them.
- **Shortcuts follow Adobe's Mac defaults** and Compose's can be changed in Edit ▸ Keyboard Shortcuts… (Photos' can't, as in Lightroom); the audits for [Photos](docs/shortcuts-audit-lightroom.md) and [Compose](docs/shortcuts-audit.md) list the few rows marked not applicable.
- **Very large folders:** measured up to 5,000 photos and 100 MP files ([docs/performance.md](docs/performance.md), with what's still slow).
- **Cloud engines change often.** Model ids are editable in Settings because providers rename them; a provider that changes its API will need an update.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the build, the tests and how the code is laid out.

## License

MIT, see [LICENSE](LICENSE). The optional models keep their own licences (BiRefNet_lite: MIT, LaMa: Apache 2.0), and cloud services are used under your own accounts and their terms.
