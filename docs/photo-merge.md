# Photo Merge (HDR, Panorama, HDR Panorama)

Photos mode copies Lightroom Classic's **Photo ▸ Photo Merge**:

| Menu item | Keys | What it does |
| --- | --- | --- |
| HDR… | ⌃H | HDR Merge Preview: Auto Align, Auto Settings, Deghost Amount (None / Low / Medium / High), Show Deghost Overlay, Create Stack |
| Panorama… | ⌃M | Panorama Merge Preview: Auto Select Projection, Spherical / Cylindrical / Perspective, Boundary Warp (0–100), Fill Edges, Auto Crop, Auto Settings, Create Stack |
| HDR Panorama… | | The Panorama dialog; the photos are grouped into brackets, each bracket is merged to HDR, then stitched |
| (no dialog) | ⇧⌃H, ⇧⌃M | Merge straight away with the last settings ("headless") |

Defaults are Lightroom's: Auto Align and Auto Settings on, Deghost None, Create Stack off; Auto Select
Projection and Auto Crop on, Boundary Warp 0, Fill Edges off. The last settings are kept between merges.
The photos are merged as they're turned in the library, and RAWs are all decoded with one white balance (the
reference photo's, a panorama's middle one), so brackets shot on Auto White Balance don't mix colours.
The merge runs in the background; the result is saved beside the first photo as `<first>-HDR.dng`,
`<first>-Pano.dng` or `<first>-HDR-Pano.dng` (`-2`, `-3`… if taken), joins the open photos and becomes
current (a regular collection being shown takes it in; if its folder isn't open any more it's just saved there). Auto Settings writes Auto Tone into its sidecar; Auto Crop is a crop in its sidecar, so it can be
undone, as in Lightroom.

**Edges.** Lightroom never shows the empty strips that aligned or stitched photos leave:

- *HDR with Auto Align*: the merge is cropped to the largest rectangle every photo covers. Julieanne
  Kost (Adobe) on Lightroom Classic's HDR merge: "Lightroom will automatically align the images and crop
  any uneven edges" ([jkost.com, 2024](https://jkost.com/blog/2024/09/creating-high-dynamic-range-images-hdr-in-lightroom-classic.html)).
  Adobe doesn't say whether that crop is in the pixels or a removable crop; Photon crops the pixels
  (the DNG is a few pixels smaller than the photos, the report says `croppedFrom`), as the HDR dialog has
  no Auto Crop to turn off. HDR Panorama's brackets are cropped the same way before stitching.
- *Panorama / HDR Panorama with Auto Crop and Fill Edges off*: the uncovered edges stay empty, stored as
  the DNG's transparency mask and shown **white**, as Lightroom shows them ("unwanted white areas along the
  edges", Adobe's [Boundary Warp tutorial](https://www.adobe.com/learn/lightroom-classic/web/panorama-boundary-warp);
  Lightroom's panorama DNGs carry an embedded mask). They stay white whatever the Exposure, and Auto
  Settings leaves them out. With Auto Crop on they are there too, outside the (removable) crop. Adobe's help pages refused automated reading (HTTP 403); the names, keys and
defaults above are from Adobe's help as indexed by search and from Lightroom Classic itself, and the
default of Auto Crop was not confirmed.

From the command line and MCP: `photon-cli photo-merge hdr|pano|hdr-pano <photos…>` (`photon_photo_merge`)
with every option, and `photo-merge-test-set` (`photon_photo_merge_test_set`) to make test sets.

Compose has Photoshop's own: **File ▸ Automate ▸ Photomerge…**, **Edit ▸ Auto-Align Layers…** and **Auto-Blend
Layers…**. They use this matching, camera model and seam search, and leave a document of masked layers instead of
a DNG (`AutoAlign*.swift`, `AutoBlend*.swift`, `LoadStack.swift`, `PhotomergeLayers.swift` in `Sources/PhotonCore`; see the guide).

## The merged file

A DNG 1.4 file:

- **IFD0**: an 8-bit RGB preview (up to 1024 px, made with the result's Auto Settings), the camera's
  Make/Model, `ColorMatrix1` = XYZ (D65) → linear Rec. 2020, `AsShotNeutral` 1,1,1, `BaselineExposure`,
  Artist, Copyright and GPS, an EXIF IFD copied from the reference photo and an XMP packet (`photon:MergeKind`,
  `photon:AsShotTemperature`, `photon:AsShotTint`, `photon:SourceEVRange`, `photon:BlackOffset`).
- **SubIFD**: the picture, `PhotometricInterpretation` LinearRaw, 3 samples of **16-bit floating point**
  (half), 256 × 256 tiles, Deflate with the floating-point predictor (TIFF predictor 3), `WhiteLevel` 1.
  Values are scene-referred linear light, white-balanced, normalised so the brightest is 1.0;
  `BaselineExposure` brings it back to the reference exposure.
- **A second SubIFD** when part of a panorama is empty: DNG 1.4's transparency mask (`NewSubFileType` 4,
  `PhotometricInterpretation` 32895), 8-bit, 256 × 256 Deflate tiles, 0 = empty.

Why this format: it is what Lightroom writes for merges (a linear floating-point DNG), it holds the whole
range (half floats keep 10 bits of precision over 30 stops), and other raw converters can open it.
Core Image's RAW decoder clips floating-point DNG data at the white level (measured: a ramp over 2⁶ came
back flat above 1.0 at −4 EV) and didn't take the Deflate-compressed test files as RAW at all, so Photon decodes these files
itself (`LinearDNG.read`, straight to proxy size for previews) and develops them in `HDRSource`:

- white balance relative to the reference photo's as-shot Kelvin/tint (the Temp/Tint sliders work as on
  a RAW),
- Exposure as a linear gain, with the slider running **±10 EV** (Lightroom's range for merged DNGs),
- the camera decoder's black offset (below), which isn't in the merged pixels,
- Highlights below 0 also bring in the range above white (an extended Reinhard curve on luminance whose
  white point reaches 8 stops above white at −100),
- then Core Image's RAW look (its "boost" tone curve, measured from the decoder on a linear DNG ramp,
  `BaseCurve`), so a merge looks like its middle exposure did. JPEG sources are taken back through the
  inverse of that curve before merging.

## HDR

1. Each photo as linear light: RAWs through Core Image's decoder with boost 0 (linear), no shadow bias, no
   gamut mapping, and lens correction on where it has a profile; JPEG/TIFF clamped and taken through the inverse base curve.
2. Reference: the middle exposure. Gains from EXIF (shutter × ISO ÷ f-number²), checked against the
   pixels (median ratio of pixels well exposed in both neighbouring exposures); the pixels win when EXIF
   is missing and for JPEGs. A RAW is linear and its EXIF stands, unless they disagree by more than ⅓ EV
   and shadows, mid-tones and highlights all give the same step within 0.1 EV (the light itself changed). Closer
   than that, the pixels only choose how to read the shutter times, whose names are rounded: 1/15 stands
   for 1/16 s and 1/6 for 1/6.35 s, so two real stops are written as 1.91 or 2.06.
3. Auto Align: Vision's homographic registration and Harris/BRIEF/RANSAC homographies on
   exposure-matched grey pictures (1024 px); whichever leaves the smaller difference. The result is
   cropped to the largest rectangle whose every pixel centre lies inside every aligned photo (the
   covered area is convex, so a rectangle is in it when its corners are: cells of a coarse grid, the
   largest rectangle of them, then each side pushed out pixel by pixel).
4. Blend: per pixel, a hat weight on each photo's own level (nothing near its noise floor or
   where the first of its channels burns out) × its exposure; the darkest photo always counts a little in highlights and the brightest in shadows.
5. Deghost (at 1024 px, `HDRDeghost`): the reference is the moment the merge shows. Every other photo is
   held against what the reference says it should read there, and left out of the blend only where it's
   more than 0.7 / 0.45 / 0.3 EV off (Low / Medium / High). “What it should read” is a range: at least so
   bright where the reference is burnt out (looked at in full size, as thin highlights average to grey), more
   room in the shadows, the darkest to brightest reference pixel within 2 px (so edges and texture a fraction
   of a pixel off aren't movement), and less what the two exposures differ by at that brightness everywhere
   (a camera's tone curve). Regions run out through everything half as far off that touches them, gaps are
   closed, and the mask's soft edge lies outside the object, where the photos agree. Where the reference is
   burnt out or black, a photo is also held against the next one towards it.

Photos two steps or more from the reference (±4 EV) are aligned through the one between when that fits
better, and exposures are measured on pixels the *darker* photo says aren't near clipping in the brighter:
picking by the brighter one's own level left only pixels that came out too dark, and measured a +4 EV photo
that's mostly burnt out as +2.7 EV.

What a real RAW decoder does at both ends (measured on eight real Sony brackets of 3 × 33 MP, two stops apart):

- **White.** A burnt out sky read a flat 1.01 red and 0.93 green (green *falling* as the light grew), with
  rebuilt pixels up to 1.15 along edges. The clipping level used to be the picture's own 99.95th percentile:
  1.11 for that photo, so its burnt out sky still counted, and 0.62 for the middle one, which wasn't clipped
  at all, so its good sky didn't. The sky came out up to 1.5 EV too dark in hard-edged patches. Now the level
  is the decoder's white, whatever is in the picture; a RAW's pixel counts fully up to 0.6 of it and not at
  all from 0.9. Where the next darker photo shows a channel reading low from further down (channels that clip
  at different levels, a shoulder), that channel's level is lowered to there (`HDRMerge.burnOut`).
- **Black.** Core Image takes a fixed amount off the blacks of every photo (`shadowBias`; 0.001 × bias ×
  2^baseline exposure × (1 − value), 0.0037 on these), whatever its exposure. In the scene's light that's four
  times as much for a −2 EV photo, so its shadows measured as up to +2.4 EV and overrode the EXIF's +2.0. The merge
  leaves it out and notes it in the file, and `HDRSource` takes it off when the file is developed, so the
  merge has its reference's blacks. Files merged before have it in their pixels, and render as they did.

## Panorama

1. Harris corners + 256-bit BRIEF descriptors (1000 px pictures), mutual nearest neighbours with Lowe's
   ratio test, RANSAC homographies for every pair (4-point exact solve).
2. Focal length from EXIF's 35 mm equivalent, else the length that makes the pairwise homographies most
   like rotations. Rotations chained along a maximum spanning tree, then a Levenberg–Marquardt bundle
   adjustment of all rotations and the focal length (Huber loss, symmetric transfer error).
3. Straightening: up is the direction most perpendicular to every camera's x axis.
4. Auto Select Projection: Perspective while the view stays within about 110° × 75° and nothing is more
   than 75° off-centre; Cylindrical for wider single-row panoramas; Spherical for multi-row or very wide
   ones. Output scale = the photos' own resolution at the centre (capped at 160 MP).
5. Exposure compensation: one gain per photo (Brown & Lowe's least squares on overlap means).
6. Seams on a 1600 px canvas: each pixel starts with the photo it lies deepest inside; between neighbours
   the seam is re-routed by dynamic programming along the least-difference path through the overlap.
7. Three-band blending: fine detail switches sharply at the seam, middle frequencies over ~0.4 % of the
   width, broad light over ~3 % (blurs normalised by coverage, so nothing outside a photo leaks in). Each
   photo counts only where it is, at full resolution; the picture's alpha is that coverage, pixel by pixel
   (the seam labels are worked out at 1600 px, too coarse for the edges).
8. Boundary Warp: the rectangle's edges are pulled onto the panorama's edges and the displacement is
   spread over the inside as a harmonic field (64-column grid). Fill Edges: Content-Aware Fill
   (`ContentAwareSynth`, PatchMatch) at up to 800 px, laid into the full-size picture (and into every pixel
   no photo reached). Auto Crop: the largest rectangle of picture, one 1600 px-canvas pixel in from each side.

HDR Panorama groups the photos into brackets as Auto-Stack does (below), without looking at the pictures.

## Many brackets

**Photo ▸ Stacking ▸ Auto-Stack by Capture Time…** has Lightroom's slider (0 seconds to 1 hour: photos less
than that apart are one stack) and its count, plus Photon's own *Exposure brackets*. Time alone joins two
brackets shot back to back and splits one with long exposures, so a bracket is found from what the camera
wrote (`ExposureBrackets`): one body, lens and orientation; no exposure (or exposure compensation) twice;
even steps in an order cameras use; no pause out of line with its others, not counting the exposures
themselves, and none over 30 s; flash frames apart. Every way to cut a run of photos into brackets has a
cost and the cheapest wins; the number of frames most brackets have breaks ties. Photos that fit by those
rules must also show the same view (`FramingCheck`: 96 px pictures compared block by block where neither is
black or burnt out, within a handheld shift), so rooms metered differently, one shot each, stay apart.
Stacks that hold a merge or an Enhance result are left as they are; the rest are replaced, or kept with
*Keep the stacks there now*. One Undo takes it all back.

**HDR… (⌃H) with several stacks selected** merges each with the last settings, no dialog, as Lightroom does
([Adobe community](https://community.adobe.com/t5/lightroom-classic-discussions/braketed-processing/m-p/12096532);
Adobe's help page doesn't mention it). One after another in the background, with a row that shows progress
and cancels; each result goes on top of its stack. A stack that has a merge already is skipped, and listed
with those that failed and why; *Merge Again* makes a second one on purpose. A merge takes the place of its stack's photo in the selection; with Auto Sync
on it's selected alone, and while a slider is being dragged it waits until that's let go, so no change meant for other
photos lands on it. A lock per bracket keeps the
app and `photon-cli` from both merging one.

| 40 brackets of 5 × 24 MP (M3 Pro, 18 GB, release, other builds running) | Time | Peak memory |
| --- | --- | --- |
| Auto-Stack by exposure bracket, 200 JPEGs | 6 s (0.2 s without looking at the pictures) | 20 MB |
| HDR on 1 / 9 / 40 stacks of JPEGs | 2 / 17 / 62 s | 2.3 / 3.5 / 3.7 GB |
| The same 40 with Deghost Medium | 109 s | 4.6 GB |
| HDR on 1 / 5 stacks of Sony A7 III RAWs | 10 / 48 s | 3.4 / 3.6 GB |
| 1 stack of RAWs with Deghost Medium | 12 s | 3.4 GB |

The JPEGs are drawn scenes. The RAWs are copies of one real file with the exposure rewritten: right for time
and memory, not for looks.

## Measured (Apple silicon, 18 GB, release build, other builds running)

Test sets are made with `photo-merge-test-set`; the real brackets have their own table at the end.

| What | Result |
| --- | --- |
| HDR, 3 × 27 MP JPEG brackets (−2/0/+2 EV), Auto Align, Deghost Medium | 2.8 s |
| Panorama, 6 × 24 MP frames → 14007 × 8063 (113 MP) | 8.5 s (render 3.6 s, DNG write 2.8 s) |
| Gains recovered | within 0.01 EV of the EXIF / truth |
| Alignment of a ±1.2 % shift and ±0.7° turn | corners within 1 px (test bound); residual 0.07–0.10 EV on detail (8-bit JPEG + noise) |
| Deghost, before and after 2026-12-21 | next table |
| Panorama focal length, no EXIF | 50.9 vs 50.8 mm, 44.7 vs 44.8 mm (truth) |
| Bundle adjustment | 0.67–0.76 px RMS transfer error at 1000 px |
| Overlap difference after gains | 2.5–2.7 % of the mean (JPEG frames with ±0.15 EV auto-exposure drift) |

Deghost Medium against the truth, on brackets made from seven photos (two interiors, two skylines, three with cars) with a red, a dark, a slow
(overlapping itself) and, in five exposures, a blue ball moving through. Mean error in EV; “nothing moving” is what noise, 8-bit
rounding and resampling leave anyway. `PHOTON_DEGHOST_BENCH=<folder of photos> swift test --filter DeghostTests/bench` measures it.

| | Before | After | Nothing moving |
| --- | --- | --- | --- |
| Where the object was in the other photos (worst 1 %) | 0.095 (0.89) | 0.046 (0.44) | 0.043 (0.42) |
| Its rim there | 0.078 | 0.046 | 0.044 |
| The object where the reference saw it | 0.261 | 0.042 | 0.042 |
| Everywhere else | 0.034 | 0.033 | 0.033 |

A still bracket comes out the same as without deghosting at Low and Medium; at High 0.1 % of it is taken from fewer photos. The balls are
drawn discs: people, leaves and water weren't tested.

Eight real brackets (Sony, 3 × 33 MP RAW, two stops apart, tripod: six outdoors under an overcast sky, two rooms with
a window), each merge against the photo best exposed at each spot, smooth areas only (17–69 % of the picture):

| Largest local error, EV | Before | After |
| --- | --- | --- |
| Outdoors, smooth sky and walls | 1.50–1.56 (two measured) | 0.03–0.04 (one 0.14, 3 blocks beside an edge) |
| Median, outdoors | 0.12–0.22 | 0.003–0.007 |
| Rooms, median / 99.9 % | not measured | 0.023 / 0.128 and 0.004 / 0.027 |
| Exposure steps | up to +2.40 | +2.00 and −2.00 on all |

In the first room the photos themselves differ by up to 0.1 EV. Nothing moved in these brackets, so Deghost
found nothing and None, Low and Medium gave the same file.
