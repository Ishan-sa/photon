# Print colour: CMYK, Lab, spot channels and the other modes (2026-12-24)

Compose documents get Photoshop's other modes. Core Image and Core Graphics rasters hold four values a pixel (three
colours and transparency); a CMYK layer needs five. This is how Photon keeps the fifth, and what is worked out where.

## The rule

**Ink values are the data. RGB is only how they look.** What a layer holds as 0/0/0/100 is painted, blended, saved,
reopened, written to PSD and exported as 0/0/0/100. The profile is used in three places only: showing the document,
taking RGB content in (a placed photo, a colour picked as RGB), and converting the document to another mode or profile.

## A CMYK document is two pictures of numbers

The compositor already works on "the document's numbers": encoded, premultiplied values that Multiply multiplies and
Curves bends. A CMYK document is composited twice by that same compositor, once per *plane*:

| Plane | r, g, b | a |
|---|---|---|
| CMY | 1−C, 1−M, 1−Y | transparency |
| K | 1−K three times | the same transparency |

Numbers are 1 − ink, as in a PSD, so no ink is white and Multiply adds ink. Everything that works channel by channel is
right in both planes without knowing about CMYK: brushes, gradients, type, shapes, masks, clipping, groups, layer styles,
Fill and Opacity, transforms, blurs, and the separable blend modes. The non-separable ones come out as the PDF rules ask:
with three equal values Hue, Saturation and Color keep the backdrop's K, Luminosity takes the layer's.

A plane is an ordinary `DocumentRenderer` with its own caches and a `plane`. The hooks an ICC profile already has
(`encode`, `decode`, `numbers`, `fromDrawn`) hand it the plane's numbers. The two finished planes are joined and shown
through the profile. RGB and Grayscale documents never take this path.

**What needs both planes at once** (Channel Mixer, Selective Color, Darker and Lighter Color, a mask that reads the
picture, Gradient Map) asks the other plane for its composite below the same layer (`InkShare`). Each plane records what
is below such a layer before it asks, so neither waits for the other.

## Where inks are kept

- **Colours** (type, shapes, fills, gradient stops, strokes, styles): `RGB` gets an optional ink value beside r, g, b,
  packed in 8 bytes (16 bits an ink). r, g, b stay the look, so code that only draws a swatch is unchanged. It is
  written to JSON only when set. A colour without one goes through the profile, as an RGB colour picked in Photoshop does.
- **Pixels**: a pixel layer's bitmap is two PNGs at the document's depth, `<id>.png` (CMY, transparency) and `<id>.k.png`
  (K, transparency). Garbage collection and copying between documents treat them as one.
- **Pictures on their way to becoming pixels** (merge, stamp, flatten, a filter's result): the rendered image carries its
  two planes with it, and `addAsset` stores those. Code that builds a picture without them still works: it is separated
  through the profile. The look is then right but black text is remixed, so every pixel command is listed in the tests
  with whether it keeps inks.
- **Placed photos** (smart objects) keep their own RGB files and are separated as they are drawn. **Placed CMYK files** keep
  their inks when their profile is the document's (or they have none); with another profile they are converted through both.
  Edited in Photon they are RGB pictures again. A placed or linked PSD is read as a document, so its layers' inks stay.
- **Pasted pixels** keep their numbers whatever the two profiles, as pixels rather than a smart object.
- **Patterns** are sRGB tiles; one made from a CMYK or Lab picture has its planes in files beside the tile.
- **The profile** is part of `DocColorSpace` (`cmyk:<id>`), its ICC data a file in the package.

## Retouching

The content-aware tools look for matching patches in how the picture looks and copy the planes from where the patches were
found (`CAImage.ink`), so a fill in black type is black type. Colour adaptation and seam blending do the same sums on the
planes. Vanishing Point, Decontaminate Colors and Crop and Straighten run their own arithmetic once more per plane. A cloud
engine or LaMa returns RGB: its pixels are separated through the profile inside the hole, and the planes outside it are the
ones that were there.

`InkSweepTests` runs every document command over a picture in black ink alone and asks for no cyan, magenta or yellow
anywhere (and once more in Lab, for a and b as they were). A command may instead refuse, or be listed with the reason it adds
inks. A command that is in neither list fails the test, so a new one is thought about before it ships.

## Through the profile

ColorSync does the conversions, sampled into tables that both the GPU and the CPU read, so Info, the picker, the canvas
and the files agree:

- ink → look: 33 steps an ink (33⁴), holding encoded extended sRGB.
- colour → ink: a grid over Lab (as an ICC B2A table is), one per intent and black point setting.

Core Graphics' own black point compensation can't be used: with the system's CMYK profile it turns white paper into
C 11 M 8. Photon scales XYZ itself (the published method) between the blacks found by a round trip through the profile.

## The riskiest assumptions, tried first

A stand-alone test on the system's Generic CMYK profile, before anything was built on it:

| Question | Result |
|---|---|
| Does a 33⁴ table agree with ColorSync? 20,000 random inks | mean 0.07, 99% under 0.9, worst 6.5 of 255 (saturated inks outside sRGB). 17⁴: mean 0.24 |
| Same on the GPU, with half-float filtering | mean 0.07, 99% under 0.9 |
| Cost of joining and showing 24 MP | 21 ms, against 6 ms to draw the same picture plainly |
| Building the table | 24 ms, once a profile |
| Do CMYK TIFFs keep their numbers through Image I/O? | yes, byte for byte: 8 and 16 bit, with and without transparency |

**Cost in speed**: a CMYK document composites twice and holds its layer caches twice. At screen size that stays well
inside a frame. A layer that needs both planes composites what is below it once more per plane.

## Lab

Three channels, so one picture: `DocColorSpace.lab`, with L/100, (a+128)/255 and (b+128)/255 as its numbers.

The first idea was an "RGB" ICC profile whose tables say exactly that, so Core Graphics and Core Image would read and
write it like any other. A probe turned it down: ColorSync brought neutrals back 1.2 of 255 off (greys got a tint), and
Core Image clipped what lies outside sRGB (a = 127 came back as 87).

So a Lab document takes CMYK's path with one plane instead of two. `InkProfile.lab` stands where the CMYK profile does, and
its look is a formula in both directions, on the GPU and off it. The plane is stored as `<id>.lab.png`; a colour holds its
Lab numbers where a CMYK one holds its inks.

What isn't like CMYK is that a and b have their zero in the middle:

- **Blend modes**: Lightness goes through the mode. The modes that turn on a middle grey (Overlay and the lights) do the same
  to a and b around neutral. Darkening ones add a and b, each weighed by the other colour's lightness, and lightening ones
  by its darkness, so Multiply with white and Screen with black change nothing. Hue, Saturation, Color and Luminosity take
  their part of the numbers. Photoshop doesn't publish its own formulas; these are Photon's.
- **Adjustments**: Levels, Curves and Posterize go channel by channel, Brightness/Contrast and Threshold on Lightness.
  Those defined on RGB (Hue/Saturation, Color Balance, Photo Filter) work on the look, and the change they make there is
  added to L, a and b. What they leave alone stays exact, also outside sRGB.
- **Filters** that move pixels about work on the numbers. The ones that make colours of their own work on the look.

## Spot channels

A spot channel is an alpha channel whose Color Indicates is Spot Color: a name, an ink colour (with its CMYK or Lab value),
Solidity where an alpha channel has Opacity, and a mask that holds the ink. Everything that works on alpha channels works on
it, and it holds 8 bits as they do. An older Photon opens it as an alpha channel. `PhotonDocument.spots` lists them.
They lie over the finished composite, as inks do on paper: the look is multiplied by the ink's own, or covered by it, as
solidity goes from 0 to 100%. Layers never touch them, and `DocumentRenderer.render` doesn't draw them: the canvas adds them
last, so exports leave them out as Photoshop's do. Merge Spot Channel puts them into the colour channels: in CMYK on the ink
numbers, so 0/60/100/0 arrives as that and pixels without spot ink aren't touched.

## The other four modes

`DocCanvas.special` says which one a document is in; the document under it is an ordinary RGB, Grayscale or, for
Multichannel, Grayscale one, so painting, selecting and saving work as they do there. An older Photon opens it as that.

- **Duotone**: a Grayscale document with its layers, and one to four inks with curves. `canvas.look` shows the finished
  composite through a table of 256 colours: each ink's own colour raised to its amount, multiplied in linear light.
- **Indexed Color**: an RGB document of one layer, and a colour table of up to 256 (255 with transparency).
- **Bitmap**: a Grayscale document of one layer whose numbers are 0 or 255.
- **Multichannel**: a white Paper layer, and the channels as spot channels (alpha channels from Lab).

The last three are flat. `SpecialModes.settle` runs after each edit: whatever the edit made (a stroke, a fill, a pasted
layer) is flattened and brought to the nearest colour the mode has. A document that is already settled isn't touched.
Commands that need layers are dimmed by one function, `SpecialModes.allows`.

Pictures leave through `DocumentRenderer.picture`, which adds the look, in `canvas.lookSpace` (sRGB where there is one).
Going from Duotone to Grayscale drops the inks; going to any other mode flattens and keeps the look.

## Files

PSD and PSB store 1 − ink, as the planes do. TIFF, JPEG and PDF are written from one CMYK picture with the profile
embedded. PNG has no CMYK: exporting to it converts to RGB, as Photoshop's Export As does.
