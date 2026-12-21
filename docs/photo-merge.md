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
The merge runs in the background; the result is saved beside the first photo as `<first>-HDR.dng`,
`<first>-Pano.dng` or `<first>-HDR-Pano.dng` (`-2`, `-3`… if taken), joins the open photos and becomes
current. Auto Settings writes Auto Tone into its sidecar; Auto Crop is a crop in its sidecar, so it can be
undone, as in Lightroom. Adobe's help pages refused automated reading (HTTP 403); the names, keys and
defaults above are from Adobe's help as indexed by search and from Lightroom Classic itself, and the
default of Auto Crop was not confirmed.

From the command line and MCP: `photon-cli photo-merge hdr|pano|hdr-pano <photos…>` (`photon_photo_merge`)
with every option, and `photo-merge-test-set` (`photon_photo_merge_test_set`) to make test sets.

## The merged file

A DNG 1.4 file:

- **IFD0**: an 8-bit RGB preview (up to 1024 px, made with the result's Auto Settings), the camera's
  Make/Model, `ColorMatrix1` = XYZ (D65) → linear Rec. 2020, `AsShotNeutral` 1,1,1, `BaselineExposure`,
  an EXIF IFD copied from the reference photo and an XMP packet (`photon:MergeKind`,
  `photon:AsShotTemperature`, `photon:AsShotTint`, `photon:SourceEVRange`).
- **SubIFD**: the picture, `PhotometricInterpretation` LinearRaw, 3 samples of **16-bit floating point**
  (half), 256 × 256 tiles, Deflate with the floating-point predictor (TIFF predictor 3), `WhiteLevel` 1.
  Values are scene-referred linear light, white-balanced, normalised so the brightest is 1.0;
  `BaselineExposure` brings it back to the reference exposure.

Why this format: it is what Lightroom writes for merges (a linear floating-point DNG), it holds the whole
range (half floats keep 10 bits of precision over 30 stops), and other raw converters can open it.
Core Image's RAW decoder clips floating-point DNG data at the white level (measured: a ramp over 2⁶ came
back flat above 1.0 at −4 EV) and didn't take the Deflate-compressed test files as RAW at all, so Photon decodes these files
itself (`LinearDNG.read`, straight to proxy size for previews) and develops them in `HDRSource`:

- white balance relative to the reference photo's as-shot Kelvin/tint (the Temp/Tint sliders work as on
  a RAW),
- Exposure as a linear gain, with the slider running **±10 EV** (Lightroom's range for merged DNGs),
- Highlights below 0 also bring in the range above white (an extended Reinhard curve on luminance whose
  white point reaches 8 stops above white at −100),
- then Core Image's RAW look (its "boost" tone curve, measured from the decoder on a linear DNG ramp,
  `BaseCurve`), so a merge looks like its middle exposure did. JPEG sources are taken back through the
  inverse of that curve before merging.

## HDR

1. Each photo as linear light: RAWs through Core Image's decoder with boost 0 (linear) and lens
   correction on where it has a profile; JPEG/TIFF clamped and taken through the inverse base curve.
2. Reference: the middle exposure. Gains from EXIF (shutter × ISO ÷ f-number²), checked against the
   pixels (median ratio of pixels well exposed in both neighbouring exposures); the pixels win when EXIF
   is missing, for JPEGs, or when the two disagree by more than ⅓ EV.
3. Auto Align: Vision's homographic registration and Harris/BRIEF/RANSAC homographies on
   exposure-matched grey pictures (1024 px); whichever leaves the smaller difference.
4. Blend: per pixel, a hat weight on each photo's own level (nothing near its noise floor or clipping)
   × its exposure; the darkest photo always counts a little in highlights and the brightest in shadows.
5. Deghost (at 512 px): where a photo disagrees with the reference, or the nearest well-exposed exposure,
   by more than 0.7 / 0.45 / 0.3 EV (Low / Medium / High) on blurred luminance, or is clipped / black where
   the comparison says it shouldn't be; a 3 × 3 majority vote, closing, growing, small regions dropped;
   each region takes one exposure (the reference if usable, else the nearest exposure towards the light
   it lacks), with feathered masks.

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
   width, broad light over ~3 % (blurs normalised by coverage, so nothing outside a photo leaks in).
8. Boundary Warp: the rectangle's edges are pulled onto the panorama's edges and the displacement is
   spread over the inside as a harmonic field (64-column grid). Fill Edges: Content-Aware Fill
   (`ContentAwareSynth`, PatchMatch) at up to 800 px, laid into the full-size picture. Auto Crop: the largest
   rectangle of picture.

HDR Panorama groups the photos in capture order (then name): a new bracket starts when an exposure
repeats or more than 30 s pass.

## Measured (Apple silicon, 18 GB, release build, other builds running)

Test sets are made with `photo-merge-test-set` (there were no real brackets to test on).

| What | Result |
| --- | --- |
| HDR, 3 × 27 MP JPEG brackets (−2/0/+2 EV), Auto Align, Deghost Medium | 2.8 s |
| Panorama, 6 × 24 MP frames → 14007 × 8063 (113 MP) | 8.5 s (render 3.6 s, DNG write 2.8 s) |
| Gains recovered | within 0.01 EV of the EXIF / truth |
| Alignment of a ±1.2 % shift and ±0.7° turn | corners within 1 px (test bound); residual 0.07–0.10 EV on detail (8-bit JPEG + noise) |
| Deghost | the moving ball gone in the other exposures, the reference's kept; a still bracket marks < 1 % |
| Panorama focal length, no EXIF | 50.9 vs 50.8 mm, 44.7 vs 44.8 mm (truth) |
| Bundle adjustment | 0.67–0.76 px RMS transfer error at 1000 px |
| Overlap difference after gains | 2.5–2.7 % of the mean (JPEG frames with ±0.15 EV auto-exposure drift) |
