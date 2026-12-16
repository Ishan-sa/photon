# Photon v2: one app for Lightroom and Photoshop jobs

Date: 2026-12-16. Ishan's ask: rename the app (Photon), make it a general photo editor for every kind of photo, and add what he uses daily in Photoshop: a tool bar on the left, colour adjustments, every common kind of adjustment layer, and masking. Commit in small steps and push to a private GitHub repo (`Ishan-sa/photon`).

He asked not to be questioned, so every choice below is mine unless it says otherwise.

## Shape of the app

- **Develop** works like Lightroom and stays as before: RAW decode, Basic, Transform, Crop. In the Layers panel it appears as the bottom row, playing the role of Photoshop's Background layer.
- **Layers** stack on top of Develop, as in Photoshop. Every layer has:
  - a name
  - a visibility toggle
  - opacity
  - a blend mode (Normal, Multiply, Screen, Overlay, Soft/Hard Light, Colour Dodge/Burn, Darken, Lighten, Difference, Exclusion, Hue, Saturation, Color, Luminosity)
  - an optional mask
- Everything stays non-destructive. The whole document is saved in the photo's `.photon.json` sidecar: develop settings plus the layers. Masks are stored as vectors (strokes, gradients and rules), not pixels, so sidecars stay small and work at any resolution.
- **Render order:** source → 90° turns → develop light → transform warp → layers, bottom to top → crop. Mask coordinates are normalised (0–1, top-left) in the warped image before cropping. The same document therefore renders the same at preview and full size, and changing the crop never moves a mask.

## Adjustment layers (first set)

| Group | Layers |
|---|---|
| Tone | Brightness/Contrast, Levels (RGB + per channel), Curves (RGB + per channel), Exposure |
| Colour | Vibrance, Hue/Saturation (master + 6 colour ranges, Colorize), Color Balance (shadows/midtones/highlights, preserve luminosity), Black & White (6 channel sliders, tint), Photo Filter, Channel Mixer, Selective Color |
| Special | Invert, Posterize, Threshold, Gradient Map |
| Develop as a layer | Light & Color: the Basic sliders and white balance, for masked local edits as in Lightroom |
| Fill | Solid Color |

Each adjustment is a Core Image kernel (Metal) or a built-in filter, applied to the composite below it. The result is then blended with the layer's mode, opacity and mask.

## Masks

- A mask starts from a base (reveal all or hide all). Items are then applied in order, each one adding (painting white) or subtracting (painting black):
  - brush stroke (size, hardness, flow, opacity)
  - linear gradient
  - radial gradient (feather, inside/outside)
  - Select Subject (Apple Vision's foreground mask, recomputed per photo and cached)
  - luminance range
  - colour range
- Invert and density apply to the whole mask.
- Vector items are rasterised with Core Graphics at the render size, capped at 4096 px on the long edge. Painting black/white with an alpha over the previous mask is exactly the Photoshop add/subtract behaviour.
- The mask overlay (red, toggled with O) shows what is masked.

## Tools (left bar, Photoshop keys)

| Key | Tool |
|---|---|
| H | Hand |
| Z | Zoom |
| C | Crop |
| U | Guides/Upright |
| B | Brush (mask) |
| E | Eraser (mask) |
| G | Gradient (mask) |
| M | Radial gradient (mask) |
| J | Spot heal |
| S | Clone |
| I | Eyedropper (white balance / colour range pick) |

- X swaps black/white and D resets them, as in Photoshop.
- An options bar above the canvas shows the active tool's settings.
- The grid moves to ⌘'.

## Later, not in this pass

Pixel and text layers, PSD import/export, smart objects, content-aware fill.

## Exports

Exports are general, with no presets tied to any one kind of work:
- JPEG, HEIC, PNG or TIFF
- quality
- resize by long edge, short edge, width or height (never enlarged)
- an optional file-size cap that lowers quality first (down to 60), then size
- an optional watermark, from any image the user picks, placed in a corner
- sRGB or Display P3
- an option to strip location data
- an optional file-name suffix

The default destination is an `Exports` subfolder. Exports never go into the folder of originals itself.
