# Export: presets, names, sharpening, metadata

File ▸ Export… (⇧⌘E) follows Lightroom Classic's dialog: presets on the left, their settings on the right.

- **Click** a preset to see its settings. **Tick** one or more to export with all of them in one go, each with its own settings into its own folder; the settings on the right are then switched off, as in Lightroom.
- **Add…** keeps the settings shown as a preset. The right-click menu has Rename…, Update with Current Settings, Export…, Import… and Remove. Photon's own presets can't be changed: add your own from them.
- User presets are one `.photonexport` file (JSON) each in `~/Library/Application Support/Photon/Export Presets`; `photon-cli` reads the same ones.
- **Export with Previous** (⌥⇧⌘E) does the last export again, presets ticked and all. The settings and folder saved by earlier versions carry over.

## What never happens

- An export is never written over an original, or over a photo with edits or marks of its own, whatever is chosen for existing files.
- Nothing is exported into the folder the photos are in. A subfolder can't lead out of its folder (`..` is dropped).
- Two presets going to one folder never replace each other's files, even with Overwrite.
- On the command line a file that's there is kept and the new one numbered, unless `--existing replace` or a preset saved with Overwrite says otherwise.

## Photon's presets

| Preset | Size | Why |
| --- | --- | --- |
| MLS and Portals | 2048 px long edge, JPEG 85, at most 5 MB | Boards' limits differ, commonly 1024 to 2048 px on the long edge ([PFRE](https://photographyforrealestate.net/?p=28129) advises asking yours). Zillow suggests 1536 × 1152 ([upload tips](https://zillow.zendesk.com/hc/en-us/articles/204023310-Photo-Uploading-Tips)) and takes up to 5 MB per photo from a feed ([feed program](https://zillowgroup.com/developers/api/mls-broker-data/direct-to-zillow-feed-program)); 2048 × 1365 covers both |
| Website | 1920 px long edge, JPEG 78 | The width of a full HD screen |
| Brochure, A4 at 300 ppi | 3508 px long edge, JPEG 95, matte | 297 mm ÷ 25.4 × 300. Letter (11 in) needs 3300 |
| Print, Full Size | Every pixel, JPEG 95, 300 ppi, glossy, all metadata | For the printer to size |
| Instagram Feed | 1080 px wide, JPEG 90 | Feed photos show at 1080 px wide ([Buffer's guide](https://buffer.com/resources/instagram-image-size/)); Photon doesn't crop to 4:5 |
| Story, Reel | Fits 1080 × 1920, JPEG 90 | 9:16 at 1080 px wide |

All but Print leave out camera data, location and people. Check your own board's limits: they aren't the same everywhere.

A preset keeps every setting of the dialog, the colour space (sRGB, Display P3, Adobe RGB, ProPhoto RGB) and the 8 or 16 bits of TIFF and PNG included. Photon's own are all sRGB, the space sites and most printers expect.

## File names

Rename to a template: text with tokens in braces.

| Token | Gives |
| --- | --- |
| `{name}` · `{number}` | The original name · the digits at its end |
| `{seq}` · `{seq:3}` · `{total}` | 1, 2, 3… from Start number · 001, 002… · how many are exported |
| `{date}` · `{date:yyyy-MM-dd}` | Capture date as YYYYMMDD · in any form (`HHmmss` for the time) |
| `{text}` | Custom text |
| `{copy}` | “Copy 1” for a virtual copy |
| `{width}` `{height}` `{size}` | The exported file's pixels (`2048x1365`) |
| `{rating}` · `{folder}` | 0–5 · the photo's folder |

A token with nothing to say (a photo that's no copy) takes the dash or space before it along. Names that come out the same are numbered. A template with the size in it is named once each file is made, so files already there are numbered rather than asked about.

## Output sharpening

For Screen, Matte Paper or Glossy Paper, at Low, Standard or High, after resizing and before the watermark. It works on brightness only, leaves flat areas and noise alone and limits halos. Paper sharpening's radius is a distance on the sheet (0.06 mm glossy, 0.075 mm matte), so it follows Resolution. Adobe doesn't publish its amounts: these are Photon's own and won't match Lightroom's pixel for pixel.

## HDR Output

Photos edited in HDR (the HDR button in Basic) keep what's brighter than SDR white when *HDR Output* is ticked; the others export as usual. Without it, an HDR photo is exported in its SDR look.

| Format | What's written |
| --- | --- |
| JPEG | The SDR look with a gain map (ISO 21496-1) that makes it HDR: right on every screen |
| HEIC, AVIF | With *Maximize Compatibility*, the same; without it, the HDR picture alone, 10-bit PQ |
| PNG | The HDR picture, 16-bit PQ |
| TIFF | The HDR picture, 32-bit linear floating point |

The HDR picture alone keeps the primaries of the colour space chosen: Rec. 709 for sRGB, Display P3, and Rec. 2020 for Adobe RGB and ProPhoto RGB. macOS reads JPEG XL but can't write it, so Photon doesn't either. Watermarks sit at SDR white in both looks.

## Metadata

| Include | What stays |
| --- | --- |
| Copyright Only | The copyright notice and usage terms |
| Copyright & Contact Info Only | Also the photographer's name and contact |
| All Except Camera Info | Everything but exposure, lens, camera and serial numbers; the capture date stays |
| All Metadata | Everything the photo's file has |

*Remove person info* takes out the people shown and keywords with their names; *Remove location info* takes out GPS and the city, region and country. Photon exports what's in the photo's file: ratings, labels and keywords added in Photon aren't written to exports.
