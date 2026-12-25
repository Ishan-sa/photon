# Using Photon

The whole app, panel by panel. The [README](../README.md) has the short version, [shortcuts.md](shortcuts.md) every key.

**On this page:** [Opening and importing](#opening-and-importing) · [Develop panels](#develop-panels) · [Tools](#tools) · [AI masks](#ai-masks) · [Keywords](#keywords) · [Map](#map) · [Slideshow](#slideshow) · [Print](#print) · [Book](#book) · [Web](#web) · [Adjustment layers](#adjustment-layers) · [Remove and Generative Fill](#remove-and-generative-fill) · [On-device models](#optional-on-device-models)

## Opening and importing

Open **Photon** from Applications, then open photos with ⌘O: one photo, several, or a whole folder (⇧⌘O). You can also drop photos or folders on the window, or use **Open With ▸ Photon** in Finder.

To bring in photos from a memory card, a drive or any folder, use **File ▸ Import Photos…** (⇧⌘I), like Lightroom's Import:

- **Source:** choose a folder (recent ones are listed; **Include Subfolders** reaches into a card's DCIM folders) or pick individual photos.
- **Pick the photos:** every photo has a check mark. Click to leave one out, ⇧-click for a range, ⌘A or **Check All** / **Uncheck All**. Sort by capture time or file name.
- **Add** uses the photos where they are. **Copy** copies them into a destination folder first, optionally into `yyyy/yyyy-mm-dd` subfolders by capture date, and skips suspected duplicates (same name and size already there). Copying only reads the source: nothing on the card is moved, changed or deleted, and no file in the destination is replaced. Photos edited in Photon already bring their edits, virtual copies and Remove fills along.
- **RAW + JPEG:** a RAW shot with a JPEG is one photo, marked **RAW**. The RAW is what you edit; only it is copied unless you tick **Also copy the JPEG next to each RAW**.
- **Apply During Import** puts a develop preset, a metadata preset and keywords on every photo as it comes in. A photo that's edited already keeps its edits.
- **Import** then shows just the imported photos ("Previous Import"), or adds them to the ones already open.

### Tethered capture

**File ▸ Tethered Capture ▸ Start Tethered Capture…** brings each photo in as you take it, from a camera on a USB cable. In the settings:

- **Session Name** is the folder the photos go in, inside **Location**. **Segment Photos By Shots** gives each shot a folder of its own; **New Shot…** (⇧⌘T) starts the next.
- **Template** names the files, with a start number; they're the same templates as in Export. **Metadata** and **Keywords** go on every photo, and **Develop Settings** applies a preset. Changing them later is for the photos still to come.
- **Disable Auto Advance** leaves the selection where it is. Otherwise each new photo is selected and shown large.

A bar floats over the photo with the camera, the shot, the shutter speed, aperture, ISO and white balance if the camera reports them, the Develop preset, and the shutter button (F12). ⌘T hides and shows it; ⌥-click its close button for only the shutter button.

Nothing on the camera's card is ever deleted or changed, and no file in the folder is replaced. If the cable comes out, the bar names what hasn't arrived and fetches it when the same camera is back. A file that arrives damaged is fetched again, then kept in **Incomplete or Damaged** beside the photos.

**What your camera allows.** Photon asks macOS what a camera can do and shows only that. Some can be triggered from the Mac, some only hand over what their own button takes, and some do nothing until their USB mode is changed. On a Sony, turn on **PC Remote** in the Network menu and set the USB connection mode to PC Remote. Quit Photos, Image Capture and Imaging Edge first: only one program can use the camera. The first time, macOS may ask whether Photon may use it.

### Auto Import from a watched folder

If macOS can't work with your camera, let its own program (Imaging Edge for a Sony) save into a folder and have Photon watch it. **File ▸ Auto Import ▸ Auto Import Settings…** takes the folder, which has to be empty, and the same naming, destination, metadata, keywords and develop preset. Turn on **Enable Auto Import** and each photo is moved to its destination once it has finished arriving, then shown. Subfolders are left alone.

### The same photos on two Macs

**File ▸ Sync Through a Folder…** keeps the edits of the same photos in step on two or more Macs, through a folder they all reach: one in iCloud Drive or Dropbox, or on a drive you share. It's off until you press **Turn On…** and choose the folder; do the same on the other Mac. There's no account and no server.

- **What syncs:** develop settings, masks, Remove fills, snapshots, virtual copies, ratings, flags, labels, keywords and the keyword list, titles and other texts, places, stacks, and collections with their sets and smart collections. **Your photos don't.** Each Mac needs its own copy of the same files; their names and folders can differ, since a photo is recognised by its contents. A photo that isn't on a Mac keeps its edits waiting until it is. API keys and app settings never go in the folder.
- **When:** a few seconds after a change here or in the folder, and every minute or so. **Sync Now** does it at once, **Pause** holds it, **Stop Syncing** turns it off and leaves every file as it is.
- **Changed on both Macs:** different things on one photo (a rating here, the exposure there) are put together. If both changed the same thing before they could know of each other, both are kept: one look shows, the other becomes a snapshot with the Mac's name and time, and the dialog lists them. **Keep This** settles it on every Mac. The clock alone never decides that something is thrown away.
- **Deletes:** a snapshot, virtual copy or collection you delete goes on the other Macs too, unless it was changed there meanwhile. A folder that's missing, emptied or only partly there is never taken for a deletion: Photon waits, or asks. If the edits of many photos disappear from a Mac at once, it asks as well.
- **Earlier versions:** before sync replaces a file of edits, it keeps the old one for 90 days. **Put Back** brings it back.
- **People:** names and face areas stay on this Mac unless you turn on their own switch, because who is in a photo is biometric information. What Photon uses to recognise a face never leaves the Mac.

Two files count as the same photo only when every byte is the same. If another program writes into a photo (a rating into a JPEG, say), it's a different file from then on, and Photon says that the two look alike but aren't the same.

### Coming from Lightroom Classic

**File ▸ Import from Lightroom Catalog…** brings a Lightroom Classic catalog over. It finds the catalogs on your Mac by itself (or **Choose Catalog…**), reads one from a private copy, and shows what it holds before anything is changed. Neither the catalog nor your photos are ever written to.

- **Into Photon's library:** collections, with the stacks made in them, and collection sets, smart collections, the Keyword List with its nesting and synonyms, and the folders smart collections look in.
- **Publish services:** one that publishes to a hard drive goes on in Photon with the same folder, export settings, published folders and sets. A photo Lightroom has published stays published if its file is there; the others are new photos to publish. Photon's export isn't Lightroom's to the last setting (a watermark and file names of your own don't come over), so look at **Edit Settings…** before the first Publish. Services for websites and plug-ins come as plain collections in a set with the service's name; their sign-ins are never read.
- **With the photos:** develop settings with crops, masks and healing spots, stars, flags, labels, keywords, titles, captions, copyright, locations, named faces with their regions, virtual copies, snapshots and the folders' stacks; video clips with their trim and poster frame. Photon keeps these in a small `.photon.json` file next to each photo, so they come over only when you tick **Write a small file beside each photo**. The window says how many files that would be, and in how many folders.
- **Not Found:** folders that moved, or are on a drive that isn't connected. **Locate…** says where one is now (others that moved along with it are found too), or connect the drive and import again later.
- **Won't Come Across** lists what stays in Lightroom, by name with counts: history steps, faces nobody named (People finds them again) and so on. A few of them Photon has too but can't read from a catalog (Point Color, Guided Upright, Color Range masks, the Remove tool's areas): set those again in Photon. Lightroom's process versions 1 and 2 and some settings are worked out again and listed under **May Look a Little Different**.
- **Importing again** adds what's new in Lightroom. A photo you've edited in Photon since keeps Photon's edit, and what you deleted in Photon stays deleted.

Photos you never edited start as Photon's do; **Lightroom's starting settings for photos you never edited** gives them Lightroom's sharpening and colour noise reduction instead.

The Metadata panel shows each photo's **Title**, **Caption**, **Copyright** and **Creator**. Type to change one; empty it to take it away. They're written into exports. **Preset**, above them, puts a metadata preset (your copyright, name and keywords, say) on the selected photos; so does right-click ▸ Metadata Presets. Make and change them with Metadata ▸ Edit Metadata Presets….

Which file you're editing is always shown: a pair's thumbnail says **RAW** (hover for "Editing DSC09305.ARW · DSC09305.JPG is its JPEG partner"), and the panel header reads "RAW + JPEG partner".

The window has four parts:

- **Left:** the tool bar.
- **Above the photo:** the tool's options.
- **Right:** the Layers panel. The bottom row, **Develop**, is the photo itself: Presets, Basic, HSL / Color, Detail, Lens Corrections, Transform, Effects and Crop, under a live histogram. Click a section's title to fold it away. Every layer above it is an adjustment layer with its own blend mode, opacity and mask.
- **Bottom:** the filmstrip. Its thumbnails, and the Grid's, show each photo as edited, crop and turns included.

## Develop panels

- **Histogram:** red, green and blue at the top of the panel, with the camera settings underneath. The corner triangles light up when shadows or highlights clip; click one (or press ⌥J) to see clipped areas on the photo, blue for crushed shadows and red for blown highlights.
- **Presets:** six built-in looks (Clean & Bright, Soft Matte, Punchy, Moody, B&W Classic, B&W High Contrast) and your own. Click to apply; **+** saves the current settings, picking which groups to include. Right-click your own presets to update, rename or delete them. They're stored in `~/Library/Application Support/Photon/Presets`.
- **Basic:**
  - *Treatment* (Color or Black & White, with a B&W Mix that replaces HSL / Color in B&W) and *Profile* (Color, Neutral, Vivid, Landscape, Portrait and monochrome looks, each with an Amount).
  - *White balance:* RAW files show real Kelvin (the camera's as-shot value, 2,000–50,000 K) and Lightroom's tint, with As Shot, Auto, Daylight, Cloudy, Shade, Tungsten, Fluorescent and Flash, and a dropper to click something neutral. JPEGs keep relative sliders.
  - Then exposure, contrast, highlights, shadows, whites, blacks, Texture, Clarity, Dehaze, vibrance and saturation. **Auto** next to Tone sets the tone sliders for the photo, as Lightroom's Auto does.
  - *Texture* brings out or smooths fine detail, *Clarity* adds or softens midtone punch, and *Dehaze* cuts through haze and fog (or adds it). They also work in Light & Color layers.
- **HSL / Color:** change the hue, saturation or luminance of one colour (red, orange, yellow, green, aqua, blue, purple, magenta) without touching the rest. Neighbouring colours blend smoothly, and greys are left alone.
- **Detail:**
  - *Sharpening:* Amount, Radius, Detail (low stops halos, high brings out texture) and Masking (high sharpens edges only, so skin and skies stay smooth).
  - *Noise Reduction:* Luminance smooths grain while keeping edges. Color removes coloured speckles without letting colours bleed across edges.
  - Judge both at 100% (⌘1). The fitted view is a smaller preview where fine detail doesn't show.
- **HDR** (the button beside Auto): keeps highlights brighter than SDR white, for screens that can show them.
  - *HDR Limit* says how many stops above SDR white the photo may go (up to 4). *Visualize HDR* colours what's up there: up to 1 stop cyan, 2 blue, 3 purple, 4 magenta.
  - The histogram splits: SDR on the left, a part for each stop above it on the right. Stops your screen can't show are dimmed. The line below is yellow where the photo goes above white, red at its end where the limit cuts it.
  - *Preview for SDR Display* shows the photo as screens without HDR do, with Brightness, Contrast, Clarity, Highlights, Shadows, Midtones, Whites and Color Saturation for that look alone. On a screen without HDR you always see this look.
  - RAWs, and HEIC, JPEG, AVIF, PNG and TIFF files that carry HDR, bring their highlights along. HDR is off until you turn it on, for these too.
- **Tone Curve:** Lightroom's parametric curve (Highlights, Lights, Darks, Shadows and three split points) plus point curves for RGB, Red, Green and Blue.
- **Point Color:** click *Pick a colour*, then a colour on the photo, and shift its hue, saturation and luminance; *Range* sets how far it reaches. Up to 8 colours.
- **Color Grading:** shadow, midtone, highlight and global wheels (drag for hue and saturation, a slider for luminance), with Blending and Balance.
- **Calibration:** shadows tint and the red, green and blue primaries.
- **Snapshots and History** (bottom of the panel): save named versions of a photo's settings, kept in its sidecar, and click any step in History to go back to it.
- **Lens Corrections:** *Enable Profile Corrections* uses the lens's own data for RAW files (on by default): it straightens the lens's distortion, and *Vignetting* gives back the light the lens loses towards the corners, where the RAW says how much (Sony's do; 100 is the profile's own amount, close to what Lightroom gives back with its own profile). Photos edited before Photon had this keep their look: their Vignetting stands at 0, and a double-click on the slider sets it to 100; *Remove Chromatic Aberration* removes colour fringes along edges by itself. The Manual tab has the controls for doing it by hand: *Defringe* takes purple and green fringes away, each with an *Amount* (0–20) and a range of hues, and its eyedropper sets them from a click on the fringe; *Red / Cyan* and *Blue / Yellow* line the colours up again where fringes widen towards the corners. *Distortion* fixes barrel or pincushion, filling the frame automatically; *Vignetting* and *Midpoint* brighten or darken the lens's own corners.
- **Transform:** *Upright* straightens a photo by the lines in it. **Vertical** makes door frames, windows and wall corners upright, **Level** only turns the photo, **Full** also squares up the wall ahead, and **Auto** balances the three. Furniture, stairs and plants are ignored, and a photo with no strong lines is left alone and says so. With **Guided** (⇧T) you draw two to four lines yourself. Choosing a mode starts the crop and the Transform sliders over (⌥-click keeps them); **Update** finds the lines again after a change to Lens Corrections; **Constrain Crop** keeps empty corners out of the picture. The sliders work on top of it, and go Lightroom's way: Vertical to the left widens the top, for a building that leans back.
- **Lens Blur:** tick **Apply** and what's in front of and behind your subject goes out of focus, as with a fast lens.
  - The photo needs a depth. Portrait photos from a phone carry their own (HEIC and JPEG) and it's used as it is. For any other photo a small on-device model works it out: `scripts/depth-model/install.sh` downloads Apple's Depth Anything V2 Small (50 MB, Apache-2.0) and installs it. Without it the panel says so, and your settings wait.
  - *Blur Amount*, and *Bokeh*: Circle, Bubble, 5-blade, Ring or Cat Eye. *Boost* makes points of light in the background stand out.
  - *Focal Range* shows the photo's depths, near on the left. Drag the bright slice to move what's sharp, its sides to widen it, the slopes to change how quickly the blur grows. **Subject Focus** finds the subject; with **Point/Area Focus** you click what should be sharp, or drag a box around it.
  - *Visualize Depth* shows near things yellow and red, far ones blue, and what's in focus white.
  - *Refine:* paint with **Focus** or **Blur** where the depth got it wrong. Esc puts the brush away. The strokes belong to this photo: they aren't copied to others.
- **Quick Develop** (Library, on the right): arrows that make every selected photo brighter, warmer and so on *from where it is*, so a set keeps its differences; also a preset, crop ratio, treatment, white balance and Auto for all of them. Hold ⌥ for Sharpening and Saturation. One ⌘Z takes a click back from every photo.
- **Auto Sync:** with several photos selected, the switch on the **Sync** button (⌥⇧⌘A) makes every change go to all of them, as one undo step. Only what you change goes: move Exposure and only Exposure changes on the others. An orange banner and orange frames in the filmstrip show it's on; it's off again when Photon next opens.
- **Effects:** *Post-Crop Vignetting* (Amount, Midpoint, Roundness, Feather, Highlights) shapes the final frame, and *Grain* (Amount, Size, Roughness) adds film-like grain that looks the same at 100% as in the export.

## Tools

| Key | Tool |
| --- | --- |
| H | Hand: drag to move around (or hold Space with any tool) |
| Z | Zoom: click to zoom in, ⌥-click to zoom out, drag left or right to zoom smoothly |
| R | Rotate View: drag to turn the canvas, Shift snaps to 15°. Only the view turns, not the photo |
| C | Crop |
| U | Upright guides: drag along two to four edges that should be straight, and the photo follows |
| Q | Remove: paint over something and let go; the chosen engine fills it |
| J | Healing Brush: ⌥-click a source and paint, or just paint and it finds a source |
| S | Clone Stamp: ⌥-click a source, then paint (Aligned keeps the offset) |
| B | Mask brush |
| E | Mask eraser |
| G | Linear gradient mask |
| M | Radial gradient mask (hold ⌥ for an ellipse) |
| I | Eyedropper: on Develop it sets white balance; on a layer it adds a colour range to the mask |

How masks work:
- White reveals a layer and black hides it. **X** swaps the two and **D** resets to black.
- **[ / ]** change the brush size and **O** shows the mask as a red overlay.
- Resize a brush the Photoshop way: hold **⌃⌥** and drag (or **⌥** and right-drag). Left and right change the size, up and down the hardness. On the mask brush, eraser and Remove a plain **⌥**-drag does it too.

Hover over any tool to see its name, key and what it does.

## AI masks

On any layer's mask, **Select ▾** offers *Subject*, *Sky*, *Background*, *People…* (pick people and parts: face, skin, hair, eyebrows, eyes, lips, teeth, clothes) and *Object…* (drag a box around it). On a layer that already has a mask, the same choices can add to it, subtract from it or intersect it. Sky, People and Object run on your Mac with Apple's Vision framework; Subject and Background use the Select Subject engine below.

## Select Subject: Cloud or Device

Like Photoshop's *Select Subject and Remove Background* preference, **Photon ▸ Settings ▸ AI & Remove ▸ Select Subject** chooses where the subject is worked out: **Cloud (Detailed results)** or **Device (Quicker results)**. Compose's options bar has the same choice in the menu beside its Select Subject button, and so does Select and Mask.

| Engine | Where | Needs | Notes |
| --- | --- | --- | --- |
| Apple Vision | Device | nothing | Built in, offline. What Select Subject always used |
| BiRefNet (downloaded) | Device | a one-time download of about 95 MB | BiRefNet_lite as Core ML (`metaclass/birefnet-lite-coreml`, MIT): sharper edges than Vision, still private and offline. *Use a Model File…* takes any Core ML segmentation model with one image input and a one-channel mask output |
| fal.ai BiRefNet v2 | Cloud | your fal key (the one Generative Fill uses) | `fal-ai/birefnet/v2`, asked for the mask only. The BiRefNet variant (General Use, Portrait, Matting…) is a setting |
| Replicate | Cloud | your Replicate API token | `851-labs/background-remover` (InSPyReNet, MIT), pinned to a version |
| Leonardo.Ai remove-bg | Cloud | your Leonardo.Ai API key | remove.bg's background removal, which moved to Leonardo.Ai in December 2026, asked for the alpha matte |
| Your own server | Cloud | a URL (optional bearer token) | `POST {"image": "<base64 PNG>"}`, answers `{"mask": "<base64 PNG>"}` (white = subject) or the PNG itself |

How it chooses and what it sends:
- With nothing chosen, Select Subject uses the cloud when a cloud service is set up, otherwise the device (the BiRefNet model if it's installed, else Apple Vision).
- Only the photo goes out, scaled down to the service's size (2048 px; 1024 for Replicate), to the service you picked, with your key. Keys stay in the macOS Keychain.
- If the cloud fails (offline, a bad key, no credit) Photon falls back to the device and says why: in Compose's status bar, or as a message over the photo in Photos.
- In Photos, the subject is worked out once when you make the mask (with a progress message) and kept for that photo and its framing, so slider drags and exports reuse it and never call the network. Choosing Apple Vision again goes back to Vision's subject.
- In Compose, Select ▸ Subject, the options bar's Select Subject, Select and Mask's Select Subject, the Properties panel's Select ▸ Subject / Background and Recompute all use the chosen engine; the result is frozen into the document as before.

## Video

Clips (.mov, .mp4, .m4v, .avi, .mts and .m2ts) are listed with your photos: in the Grid, filmstrip and Loupe, in collections, with stars, flags, labels, keywords and search. The filter bar's **Kind ▸ Video** and the **Video Files** smart collection show only them. macOS does the decoding, so a clip in a format it doesn't know (some .avi and older .mts files) is still listed, but its thumbnail and the Loupe say that it can't be played.

- **Grid:** the badge is the clip's length, of what's left once it's trimmed. Move the pointer along a thumbnail to run through the clip.
- **Loupe:** Space, or a click on the picture, plays and pauses. The bar underneath has frame steps, the scrub bar with a yellow mark at the poster frame, the time, and the volume.
- **Trimming:** the gear opens the clip's frames; drag the handles at its ends. Playing, the badge and exports keep to the trim. **Reset Trim** brings it all back.
- **The frame button** has **Capture Frame**, which saves the frame on show as a JPEG beside the clip, stacked with it and with the same settings, and **Set Poster Frame**, which makes it the clip's thumbnail.
- **Settings:** Quick Develop works on clips, also while they play. Video takes treatment and profile, white balance, Auto Tone, exposure, contrast, whites, blacks, saturation, vibrance, the tone curve, colour grading and calibration. The rest (highlights and shadows, clarity, HSL, sharpening, crop, masks and so on) is dimmed, or left out with a message when it comes along with a paste, a sync or a preset. As in Lightroom, Develop itself doesn't open video: to use the tone curve or colour grading on a clip, set them on a photo or a captured frame and sync or paste them.
- **Export:** the **Video** section has Include Video Files, the format (H.264, HEVC or the original file) and the quality (Max keeps the clip's size; High is up to 1920 × 1080, Medium 1280 × 720, Low 480 × 270). Exports are trimmed, with the settings, sound, capture date and location. An .mp4 has no place for the camera's name. HDR clips are exported in standard range.

The clip's own file is never changed. Its trim, poster frame and settings are in the `.photon.json` beside it, as a photo's are.

## Keywords

The Library module's Keywording panel puts keywords on the selected photos. Type them with commas between; `Places > Dubai` puts Dubai inside Places in the Keyword List. A photo with Dubai is also found by Places, in the Library Filter's text and in smart collections ("Keywords contains Places"), and "doesn't contain Places" leaves it out.

**Keyword sets** keep nine keywords at hand. The panel shows one set: Recent Keywords (the last ones used), Outdoor, Portrait or Wedding Photography, or one of yours (Edit Set… in the pop-up). Click a keyword, or press ⌥1 to ⌥9, to put it on the selected photos; again takes it off. Hold ⌥ to see the numbers. ⌥0 goes to the next set and ⌥⇧0 to the one before.

**The keyword shortcut** is one keyword on ⇧K. Set it with Metadata ▸ Set Keyword Shortcut… (⌥⇧⌘K), or right-click a keyword and choose Use This as Keyword Shortcut; the Keyword List shows a + beside it.

**The Painter** puts the same thing on many photos in the Grid. Click the spray can in the toolbar, or press ⌥⌘K. Choose what to paint: keywords, a label, a flag, a rating, a metadata preset, a develop preset, a turn or the target collection. Then click photos, or drag across them. Hold ⌥ for an eraser that takes it off again; with Rotation it turns the other way, and develop settings have no eraser. ⌘Z takes a whole drag back, except in a target collection of your own. Press Esc or Done to put the can down.

## People

**People (O in Library)** shows the faces on the photos that are open: *Named People* on top, *Unnamed People* below, with faces that look alike stacked. Nothing is looked for until you choose *Only Find Faces in People View* or *Find Faces in Every Folder I Open*. It happens on this Mac, in the background, and each photo is looked at once.

- Type a name under a face and press Return, or drag the face onto a named person. ⌘-click picks several. A name is a **person keyword** on the photo, so it's in the Keyword List, filters and smart collections like any other, and ⌘Z takes it back.
- A **?** after a name is a suggestion. The tick confirms it. Photon never names anybody by itself.
- The cross takes a face away that isn't one. *Remove Name* in the right-click menu keeps the face and drops the name.
- Double-click a named person for all their faces, and below them the ones that look similar. Double-click a face for its photo in the Loupe with the **face regions** on (also **View ▸ Face Regions**): click a name to change it, or press *Draw Face Region* and drag a box round a face that was missed.

How well the stacks work depends on the **face model**. macOS has no public way to tell people apart, so without one Photon goes by how a face looks overall, hair and light included, and the same person on another day often gets another stack. With SFace, a small model made for this, one person's faces come together across days, hats and haircuts. Run `scripts/face-model/install.sh` once to get it (39 MB, Apache-2.0). It runs on this Mac like the rest, and photos you've already looked through are looked at again the next time People opens. Names stay.

Children who are brothers and sisters look alike to it too, so check their suggestions. A face seen from the side may get a stack of its own.

Regions are read from a photo's own XMP and from a RAW's `.xmp`, where Lightroom and others write them, and written into a RAW's `.xmp` when it has one. Exports carry them along, moved to where the crop leaves each face. **Remove person info** in the export settings leaves out both the regions and the names.

## Publish Services

The Library module's Publish Services panel keeps a folder on disk the same as folders of photos you put together here: add photos, edit them, take some out, and **Publish** exports only what's new or changed and removes what's gone. [How it works](export.md#publish-services).

## Metadata files

**Metadata ▸ Save Metadata to File** (⌘S) writes what Photon keeps about the selected photos where other programs look for it: rating, colour label, keywords, title, caption, creator, copyright, location, faces and the develop settings. **Read Metadata from File** takes the same from the file, over what Photon has. Use it when a photo was rated, tagged or edited in Lightroom, Bridge or Camera Raw after Photon already had it.

- Photon writes the `.xmp` beside the photo, never the photo. A RAW gets `IMG_1.xmp`, as in Lightroom. Any other photo gets `IMG_1.JPG.xmp`; Lightroom keeps a JPEG's metadata inside the JPEG and doesn't read that file.
- Whatever else an `.xmp` holds stays in it.
- Masks, healing, Remove, Point Color, Guided Upright and Photon's own profiles aren't written: a message names the ones a photo has. Reading leaves them on the photo, unless the file has masks of its own.
- The flag, Quick Collection and stacks stay as they are, and a photo with no metadata in it or beside it is left alone.
- One ⌘Z takes a Read back from all the photos.

## Map

**Map** (⌥⌘3) shows where photos were taken. A pin stands for one photo, or for several with their number on it; pins join when you zoom out and come apart when you zoom in. Click a pin to select its photos (⌘-click adds them). Pins with a selected photo are yellow.

- **Placing photos:** drag them from the filmstrip onto the map, or select them and ⌘-click the map. Drag a pin to move its photos. **Lock Markers** (⌘K) keeps photos that have a place where they are.
- **Removing a location:** press Delete. The photo stays in the library, and ⌘Z puts the location back.
- **Location Filter** (`\`) dims photos in the filmstrip: **Visible On Map** keeps those in the area shown, **Tagged** those with a location, **Untagged** those without.
- **Map styles:** Hybrid, Road Map, Satellite, Light and Dark. S goes to the next one. Lightroom's Terrain isn't there: Apple's maps have none.
- **GPS** in the Metadata panel, here and in Library, shows the coordinates. Type or paste others, or clear them; the arrow opens the map there. Right-click a photo ▸ GPS to copy its coordinates to others.

**Saved Locations** are places with a name and a radius. + saves the place of the selected photo, or the middle of the map. Click one to change it: drag its middle or its edge on the map, or use the panel. Drop photos on its name to put them there. Files exported from photos inside a **Private** one have no location in them. ⌘Z takes back making, changing or deleting one.

**Tracklog** reads a GPX file from a GPS receiver, watch or phone. Click **Load Tracklog…** or drop the file on the map, select photos, and click **Auto-Tag Selected Photos**: each goes where the track was when it was taken. If the camera's clock was on another time zone, set **Time Zone Offset** until the photos match. A photo's time is read in the time zone its EXIF names, or in your Mac's when it names none.

Where a location is kept:
- Photon saves it in the photo's sidecar, and in a RAW's `.xmp` when there is one, so Lightroom reads it too. The photo itself is never changed.
- Exports carry the location. **Remove location info** in the Export dialog leaves it out.

What goes over the network:
- The map comes from Apple. While the module is open, Photon loads the tiles for the area shown, so Apple can tell which area you're looking at. Nothing is loaded in the other modules.
- Photos and their coordinates aren't sent anywhere, and Photon never looks up addresses for them.
- **Search Map** (⌘F) sends what you typed to Apple Maps when you press Return, and not before. Coordinates and the names of saved locations are found without asking.

## Slideshow

**Slideshow** (⌥⌘5) plays your photos full screen. Pick a template on the left or set the slides up on the right: border, shadow and margins, a caption, stars and a watermark, the backdrop, title screens, music and timing. **Use** under the slide says which photos are in it: all in the filmstrip, the selected ones or the flagged ones.

- **Play** (Return) fills the screen; **Preview** (⌥Return) plays in the window; ⌘Return plays from any module. Space pauses, ← and → step, Esc ends it.
- **Pan and Zoom** moves slowly over each photo. **Fit to Music** sets the slide length so the show lasts as long as the song.
- **Export PDF…** (⌘J) and Slideshow ▸ **Export JPEG Slideshow…** (⇧⌘J) save the same slides as files.
- **Export Video…** (⌥⌘J) saves the show as it plays, once through: an H.264 movie with its fades, Pan and Zoom, title screens and music. Music shorter than the show starts again, and it fades out at the end. A clip in a slideshow shows its poster frame.
- **+** beside Template Browser saves your settings as a template.

## Print

**Print** (⌥⌘6, or ⌘P from any module) lays photos out on paper. Pick a template on the left, or a **Layout Style** on the right:

- **Single Image / Contact Sheet** is a grid: rows, columns, margins and spacing, one photo per cell or one photo repeated over the page.
- **Picture Package** prints one photo in several sizes. Click a size under **Cells** to add it; **Auto Layout** fits all of them on as few pages as they need.
- **Custom Package** puts different photos on a page. Drag them from the filmstrip onto a cell, or onto the paper for a new one. Cells without a photo of their own take the photos in turn.

In a package, drag a cell to move it, drag its handles to size it, and press Delete to remove it. Right-click for Rotate, Duplicate, and Send to Front or Back.

On a contact sheet, drag the guides on the page to change the margins, the spacing between cells and the cell size; the sliders under **Layout** follow. On a cell's side or just outside it you hold the margin or the spacing, just inside it the cell size, and the line says which. Only guides that show can be dragged.

With **Zoom to Fill**, drag a photo to choose the part its cell shows, and double-click it to centre it again. In a package hold ⌘ as you do either, since a plain drag moves the cell. A contact sheet remembers the place for each photo, a package for each photo in each cell, and with **Rotate to Fit** a photo that is turned keeps showing the same part. Saved templates don't keep the places of the photos you happened to print, except for photos that a Custom Package's cells have of their own.

- **Page** adds a background colour, your name or studio, a watermark, page numbers, crop marks, cut guides and photo info. Photo info too long for its cell ends in “…”.
- **Print Job** sets the resolution, sharpening for glossy or matte paper, and the colour profile. If you choose a profile here, turn off colour management in the printer's dialog.
- **Printer…** (⌘P) opens the print dialog; **Print** (⌥⌘P) prints one copy without it. Set **Print to** to JPEG File to save the pages as pictures.

## Book

**Book** (⌥⌘4) makes a photo book, as a PDF you can send to any printer.

- **Auto Layout** makes the pages from the photos in the filmstrip. Pick how under **Preset**: one a page, two a page, a blank or text page on the left, or a mix. It replaces the pages there are; ⌘Z brings them back.
- Click a page to change it under **Page**: how it's divided, where it is in the book, or whether it's there at all. A text layout has its words under **Text**.
- Drag photos from the filmstrip onto a page. Drag a photo in its cell to choose the part that shows, and use **Zoom** under **Cell** to go closer or show the whole photo. Drag the yellow square to another cell to swap the two photos. Delete takes a photo off the page; the photo itself stays where it is.
- **Multi-Page** (⌘E), **Spread** (⌘R) and **Single Page** (⌘T) show more or less of the book. Double-click a page to go closer.
- The first page is the front cover and the last the back. Turn **Covers** off for inside pages alone.
- The book saves itself as you work. **+** beside **Books** (⌘S) keeps it under a name.
- **Bleed** goes past the edge of the page for the printer to cut off, and the PDF marks where. Ask your printer how much they want; some want the cover as a separate file too.

Photon doesn't order books.

## Web

**Web** (⌥⌘7) makes a gallery page of your photos. The middle shows the page as a browser will: click a photo to see it large.

- Pick a template on the left, or a **Layout Style** on the right: **Classic Gallery** is a ruled grid, **Grid Gallery** shows whole photos in even cells, **Square Gallery** crops them square, and **Track Gallery** fits them in rows.
- **Site Info** is the page's title, description and contact line. **Image Info** adds words under each photo, such as its file name.
- **Output Settings** sets the size and quality of the large pictures, a watermark, and what metadata they carry. Where a photo was taken is never included.
- **Export Gallery…** (⌘J) saves a folder. Open `index.html` in it, put the folder on your website, or zip it and send it. The page needs no internet connection.
- **Preview in Browser…** (⌥⌘P) opens the gallery in your browser first.

Photon doesn't upload galleries.

## Views, versions and proofing

- **Before / After (Y):** side by side or split, left/right or top/bottom, zoom and pan in sync.
- **Reference View:** a fixed reference photo beside the one you're editing. Drag one from the filmstrip onto it.
- **Compare:** the current photo and a candidate; ← → step the candidate, with Swap and Make Select.
- **Survey (N):** all selected photos in a grid.
- **Stacks:** Photo ▸ Stacking, or the right-click menu, puts photos together under one.
  - ⌘G stacks the selected photos with the current one on top, and ⇧⌘G takes the stack apart. S folds or opens it.
  - In an open stack, ⇧S puts the photo on top, ⇧[ and ⇧] move it up or down, and you can drag it to its place.
  - *Remove from Stack* takes the selected photos out. *Split Stack* makes a stack of their own from them; with one photo selected, those below it go along.
  - A collection has its own stacks, apart from the folder's. Smart collections and published folders have none, as in Lightroom.
- **Virtual copies:** Photo ▸ Create Virtual Copy (⌥⌘V) adds a second, independent edit of the same photo to the filmstrip. Each copy has its own sidecar and exports as `name-copy-1`.
- **Soft proofing:** View ▸ Soft Proofing (⌥⌘P) shows how the photo will look in sRGB, Display P3, Adobe RGB or a printer's ICC profile, with Perceptual or Relative intent, paper and ink simulation, and a magenta gamut warning.

## Moving around the photo

| Do this | What it does |
| --- | --- |
| Pinch on the trackpad | Zoom in or out at the pointer |
| Twist two fingers | Rotate the view |
| Scroll / two-finger swipe | Move around when zoomed in |
| ⌥-scroll or ⌘-scroll | Zoom with a mouse wheel |
| Hold Space and drag | Hand tool, whatever tool is active |
| ⌘+ / ⌘− | Zoom in / out in Photoshop's steps |
| ⌘0 / ⌘1 | Fit on screen / 100% |
| F | Switch between Fit and 100% |
| ⇧Esc | Reset the view rotation |
| Esc | Back to Fit |
- Painting while Develop is selected starts a new *Light & Color* layer: a local adjustment, as in Lightroom.

## Type

**Along a path.** Make a path with the Pen, or select a shape layer, and pick a Type tool: over the outline the cursor gets a wavy line, and a click starts text there. Inside a closed path it gets a dotted circle, and the text fills the shape. The text keeps a path of its own, so the first one can go.

With **Path Selection** or **Direct Selection** (A), drag the × where the text starts or the ○ where it ends, or drag the text to slide it along. Pull it across the path to put it on the other side. Text that doesn't fit before the ○ is hidden until there's room, and the ○ shows a +. Editing the path moves the text with it.

**As a selection.** The two **Type Mask** tools, under T, show a red overlay while you type. Press ✓ and the letters become a selection.

**Styles.** Window ▸ Paragraph Styles and Window ▸ Character Styles keep looks by name. With text selected, press + for a style of how it looks; click a style to apply it, double-click it to change it. All text that has the style changes with it. A + after the name means the text differs from its style: *Clear Override* puts it back, *Redefine Style* gives the difference to the style. The panel's menu loads styles from another document and saves the ones new documents start with.

**Glyphs.** Window ▸ Glyphs shows everything in a font. Double-click one to put it in the text; select a character first and choose *Alternates for Selection* to see its other forms. The Character panel's bottom row turns on ligatures, swashes, fractions and the rest, dimmed when the font doesn't have them. A variable font gets a slider for each of its axes.

**Words.** **Edit ▸ Find and Replace Text…** looks through every visible, unlocked text layer and shows each place selected in its layer; Change takes that one, Change All is one step in History. **Edit ▸ Check Spelling…** goes through the same layers with this Mac's own dictionaries; Add puts a word in the Mac's dictionary. While you edit type, Paste keeps the fonts, sizes and colours of type copied in Compose, and **Paste Special ▸ Paste without Formatting** takes only the words. **Type ▸ Paste Lorem Ipsum** puts placeholder text at the caret.

**Fonts.** **Type ▸ Manage Missing Fonts…** lists the fonts a document uses that aren't on this Mac and sets their type in others. **Type ▸ Match Font…** compares a line of type in the picture with every font on this Mac: select the line first, or drag a box round it in the dialog; OK sets the selected type in the font you pick. It needs one level line of Latin type, and can only name fonts you have. **Type ▸ Update All Text Layers** redraws type from a PSD that still shows as Photoshop drew it.

## Other programs

**Photo ▸ Edit In** hands a photo to another program, as in Lightroom Classic. ⌘E is *Edit in Compose*, Photon's own Photoshop side, and ⌥⌘E is the additional editor; the first time it asks which program that is. A dialog asks what to edit:

- **Edit a Copy with Photon Adjustments** makes a flat TIFF, PSD or JPEG with your edits in it, called `<name>-Edit`.
- **Edit a Copy** copies the file as it is. Your edits stay beside the copy in Photon, and the other program doesn't see them.
- **Edit Original** opens the file itself, and what the program saves replaces it.

A camera RAW is never handed over: it only goes as a copy with its adjustments. The copy gets the original's stars, flag, label and keywords, and with *Stack With Original* it goes on top of it in a stack. When the other program saves the file, the photo in Photon is shown again by itself, usually within a few seconds.

**Settings ▸ External Editing** chooses both programs, the file's format, colour space, bit depth, resolution, compression and name, and keeps presets, which are listed in the Edit In menu. You can put another program on ⌘E there too; Edit in Compose then stays in the menu.

PSD files are listed in Photos mode like any other photo, and Photon keeps your edits to them beside the file. PSBs aren't. Edit in Compose opens a PSD with its layers, unless you edited it in Photos mode: then it comes over flat, with those edits.

## Photoshop files

A photo opened in Compose with **File ▸ Open…** keeps its own profile, mode and bit depth, as in Photoshop: an 8-bit sRGB JPEG is an RGB/8 document in sRGB, a grey file a Grayscale one. A RAW, and any photo sent over from Photos with ⌘E, gets the Color Space and Bit Depth in **Settings ▸ External Editing** (ProPhoto RGB and 16 bits to begin with, Lightroom's defaults).

**Edit ▸ Color Settings…** (⇧⌘K) has Photoshop's two switches for how colours mix, for every document at once. **Blend Text Colors Using Gamma**, on at 1.45, keeps dark type on white from looking heavier than white type on dark. **Blend RGB Colors Using Gamma**, off unless you turn it on, mixes light instead of the document's numbers: at 1.00, black at 50% over white is a lighter grey, and soft edges between strong colours lose their dark rim. No document is changed by them, but all of them are shown and exported with them.

Compose opens `.psd` and `.psb` files with their layers: **File ▸ Open…**, or drop one on the window. Dropped on an open document, or chosen with **Place Embedded…** or **Place Linked…**, one becomes a smart object there. Photon makes its own document beside the file and never writes to the original. Type comes in as type: it looks exactly as Photoshop drew it until you change it, and then Photon sets it. Type it can't take over (skewed, or in a warp it doesn't know) and smart objects come in as pixels; masks, adjustment layers, layer styles, groups, guides, paths, slices, layer comps, notes, counts, alpha channels and spot channels stay what they were. CMYK and Lab files keep their layers and their own numbers.

**File ▸ Save a Copy as PSD…** (⌥⌘S) and **Export As ▸ PSD** write one. Under **Format**, choose the *large document* (PSB) for anything past Photoshop's limit for a PSD, 30,000 px a side or 2 GB; a document wider or taller than that is offered as a PSB. Photon says afterwards what had to become pixels. Shapes go as Photoshop shapes with their fill and stroke (a pattern fill, or a gradient on a turned shape, becomes pixels). Type goes as Photoshop type, which can be typed in there. Type on a path or in a shape is pixels to Photoshop, and styles, most OpenType choices and a variable font's sliders don't reach it; opened in Photon again, all of that is there as before, unless Photoshop changed the layer.

A Grayscale file opens as a Grayscale document, and a Grayscale document is written as one: a single channel, its transparency, and a grey profile. A CMYK file opens as a CMYK document (`.psd`, `.psb`, and CMYK TIFFs and JPEGs with **File ▸ Open…**), and is written as one with the same inks and profile. Lab is the same in `.psd` and `.psb`.

## Stacks, scripts and batches

**Stack modes.** Select the layers of several shots, choose **Layer ▸ Smart Objects ▸ Convert to Smart Object**, then a mode in **Stack Mode**. **Median** takes away whatever is in fewer than half of the shots, like people walking by; **Mean** smooths noise; **Maximum** joins light trails; the others measure how much the shots differ. Each channel is worked out on its own, and transparent parts of a layer don't count. The mode can be changed or set back to **None** at any time, and the layers stay in the smart object. A PSD gets the result as pixels.

**File ▸ Scripts ▸ Statistics…** does all of that from files: choose the mode, add files or a folder, and tick **Attempt to Automatically Align Source Images** for shots taken by hand.

**File ▸ Scripts ▸ Image Processor…** saves every photo in a folder, or every open document, as a JPEG, a PSD and a TIFF, any or all of them. Each kind goes in a folder of its own (JPEG, PSD, TIFF) beside the photos or in a folder you choose. It can fit the pictures into a size, run an action on each and write a copyright notice. The originals aren't touched, and a name that's taken gets a number. TIFFs are flattened. With **Maximize Compatibility** off a PSD is smaller, but blank or wrong in programs that don't read layers, Finder and Preview among them.

**File ▸ Scripts** also has **Delete All Empty Layers**, **Flatten All Layer Effects** and **Flatten All Masks**, for the whole document at once. Layers that are fully locked are left alone.

**File ▸ Automate** has more:

- **Batch…** plays an action on a folder, with **Include All Subfolders** if you like, and puts the results in another. **File Naming** joins up to six parts: the document's name, a serial number or letter, the date, or any text. **Stop for Errors** ends at the first file that fails; **Log Errors to File** goes on and writes them down.
- **Create Droplet…** saves the same thing as a small app. Drop photos, documents or folders on it in the Finder, or keep it in the Dock, and Photon opens and does the rest. A droplet has its own copy of the action, so changing the action later doesn't change it. It needs Photon on the Mac it is used on.
- **PDF Presentation…** makes a PDF with a page for each picture. **Include** puts the file name, title, author or camera settings under it. Saved as a **Presentation**, it opens full screen and turns its own pages, with a transition if you like, in a reader that plays them, like Acrobat.
- **Fit Image…** resizes the document to fit in a width and a height.
- **Conditional Mode Change…** changes the mode only if the document is in one of the modes you tick.
- **Lens Correction…** corrects a set of files, each with the profile of the camera and lens it was taken with, and saves them in a folder.

## Frame animation

**Window ▸ Timeline** opens across the bottom of a Compose document. **Create Frame Animation** makes the first frame from the layers as they are. A frame keeps which layers show, where they are, and their opacity, blending and styles; pixels, text and masks are the same in every frame. The document shows the selected frame, and changing a layer changes that frame, so a simple animation is: New Frame (the plus), move something, New Frame, move it again.

- The menu under a frame sets how long it shows. Right-click a frame for its disposal. Drag frames to put them in another order; ⌘-click and ⇧-click select several.
- **Tween…** adds frames between two, with position, opacity and effects going evenly from one to the other. A layer that only one of them shows fades in or out.
- With **Propagate Frame 1** on (the panel menu), a change made in the first frame is made in the others too: move a layer 10 px there and it moves 10 px in all of them.
- **Make Frames From Layers** gives each layer a frame of its own. **Match Layer Across Frames…** puts the selected layers in every frame as they are in this one.
- Playing doesn't change the document. The frame it stops on becomes the selected one, and choosing a frame isn't a History step.

**File ▸ Export ▸ Save for Web (Legacy)…** writes it as an animated GIF, or as an animated PNG with PNG-24 and **Animated** ticked, which keeps soft edges and every colour. All frames of a GIF share one table of up to 256 colours. `photon-cli doc timeline export` also writes HEICS.

A PSD keeps the frames with their delays, disposal, looping, which layers show and where they are. Opacity, blending and styles that change from frame to frame aren't written, and Photon says so when it saves one.

## Video timeline

**Window ▸ Timeline ▸ Create Video Timeline** gives every layer a bar, five seconds long, in which it shows. Drag a bar to move it and its ends to trim it; click or drag in the ruler to move the playhead. The document always shows the moment the playhead is at, and so does everything you export from it other than a movie.

**Keyframes.** Open a layer's row and click the stopwatch of **Transform**, **Opacity** or **Style**. From then on, changing that at another moment makes a keyframe there, and the layer goes evenly from one to the next. The arrows go from keyframe to keyframe, and the diamond adds or removes one. Drag a keyframe to move it, or right-click it for **Hold Interpolation**, which keeps the value until the next.

**Video layers.** **Layer ▸ Video Layers ▸ New Video Layer from File…** (or **Add Media…** in the panel menu) copies a clip into the document as a layer that starts at the playhead. It takes masks, styles, blending and Free Transform like any image layer. **Add Audio…** puts a sound on a track of its own. The speaker sets the volume.

**Fade.** The transition button sets a fade at either end of the selected layer. To go from one layer to another, let their bars overlap and fade in the upper one.

**File ▸ Export ▸ Render Video…** writes an H.264 or HEVC movie of all of it or of the work area, with the sound. Transparent parts become white. A frame animation can be rendered too, once through.

The timeline, its clips and its sound are kept in the Photon document. A PSD keeps the layers as they are at the playhead, and saving one says so. Photoshop's own video timelines aren't read from a PSD.

## Grayscale documents

**Image ▸ Mode ▸ Grayscale** turns a Compose document grey, in one undo step; **File ▸ New…** makes one from the start under **Color Mode**. Photon asks before it discards the colour, and first, when the document has adjustment layers, whether to flatten: the ones that need colour (Hue/Saturation, Color Balance, Vibrance, Black & White, Photo Filter, Channel Mixer, Color Lookup and Selective Color) go, and flattening keeps what they did. To choose how light each colour turns out, use Black & White first, then flatten.

The document's tab then says *Gray/8* or *Gray/16*. Whatever you paint, type, fill, place or paste is grey, the Info panel reads **K** (0% white, 100% black), the Color Picker has a K field, and commands that need colour are dimmed. Exports hold one channel, so the files are smaller. **Image ▸ Mode ▸ RGB Color** goes back: the picture stays grey, and you can add colour again.

## CMYK documents

For something a printer has asked for in CMYK. **Image ▸ Mode ▸ CMYK Color** separates the document into cyan, magenta, yellow and black, in one undo step; **File ▸ New…** makes one from the start under **Color Mode**. From then on the inks are what the document holds. Black type set to C 0, M 0, Y 0, K 100 is printed with black ink alone, after painting, merging, saving, reopening and exporting too.

The mode command uses the working profile, Generic CMYK, which every Mac has. For the profile your printer names, choose **Edit ▸ Convert to Profile…** instead: it lists the CMYK profiles installed on the Mac, and **Load CMYK…** reads one from a file. There you also pick the intent and Black Point Compensation. To say what the numbers already mean without changing them, use **Edit ▸ Assign Profile…**.

- The tab says *CMYK/8* or *CMYK/16*. On screen you see how the inks will look on paper, so bright greens and blues are duller than in RGB. That is the paper, not a fault.
- **Color** (F6) has **CMYK Sliders**, and the Color Picker has C, M, Y and K fields. Type 0, 0, 0, 100 for text: a black picked by eye or as #000000 is a mix of all four inks.
- **Info** reads the inks under the pointer, and **Total Ink**. Ask the printer for their limit; about 300% is common.
- **Channels** has Cyan, Magenta, Yellow and Black, and painting, filters and adjustments work on the ones you select. White in a channel means no ink.
- Levels and Curves have a Black channel, Channel Mixer mixes the four inks, and Selective Color changes them directly. Vibrance, Black & White, Exposure, Color Lookup, Match Color, Sky Replacement, the generative tools and a few filters need RGB and are dimmed; Photon offers to flatten first when layers would be lost.
- **Export As** writes TIFF, JPEG and PDF with the document's own inks and profile. PNG and HEIC have no CMYK, so those come out in RGB.

Before converting, **View ▸ Gamut Warning** with **View ▸ Proof Setup ▸ Working CMYK** marks the colours ink can't print, and **Proof Colors** shows the picture as it would print. In the Color Picker a yellow triangle says the same of one colour; click it for the nearest printable one. Keep the RGB document: colours lost in the conversion don't come back with **RGB Color**.

A photo placed in a CMYK document is separated through the profile as it is drawn. A CMYK file (TIFF, JPEG or PSD) placed, linked, pasted or dropped there keeps its inks, so its black type stays black ink alone. Two things to know:

- A placed file with another CMYK profile than the document's is converted, so that it looks the same; its black then becomes a mix. A file without a profile is taken to be in the document's. Pasted pixels keep their numbers whatever the profile.
- Editing a placed file with Camera Raw or in the Library works in RGB, so from then on it is separated like a photo.

Retouching keeps inks too. Content-Aware Fill, Move and Scale, the Patch, Healing, Clone Stamp and Remove tools, Vanishing Point, and Decontaminate Colors in Select and Mask copy the ink values of the pixels they take. When an engine makes new pixels (the cloud ones, or LaMa), those are separated through the profile, and nothing outside the filled area changes. The same is true of Lightness, a and b in a Lab document.

## Lab documents

**Image ▸ Mode ▸ Lab Color** keeps lightness apart from colour: **Lightness** runs from black to white, **a** from green to magenta, and **b** from blue to yellow. In a and b, middle grey means no colour. The tab says *Lab/8* or *Lab/16*. Work in 16 bits: 8-bit a and b have few steps for a soft sky.

- Sharpen, take out noise or bend a curve on **Lightness** alone (⌘3) and no colour shifts. Blur **a** and **b** to clear colour speckles without losing detail.
- Levels and Curves have Lightness, a and b, and no composite. A steeper curve through the middle of a and b separates colours that lie close together.
- Lab holds colours no RGB profile has, and they come back as they were from a saved document or a PSD. The screen shows the nearest it can.
- Vibrance, Black & White, Channel Mixer, Selective Color, Color Lookup, Match Color, Sky Replacement and the generative tools are dimmed, and so are the blend modes Darken, Lighten, Color Dodge, Color Burn, Difference, Exclusion, Subtract and Divide.
- **Export As** writes sRGB or another RGB profile. For Lab numbers in a file, save a PSD.

Layers blend by their Lab numbers here, so a layered picture can change a little as you switch; flatten first to keep its look.

## Duotone, Indexed Color, Bitmap and Multichannel

These four are in **Image ▸ Mode** too. All of them are 8 bits or less, and each opens and saves as a PSD in its own mode.

**Duotone** prints a Grayscale picture with one to four inks of your choice: a warm black, or black and a brand colour. Pick the **Type** (Monotone to Quadtone), an ink's colour and name, and click its small graph for the curve, which says how much ink goes where the picture has each grey. The layers stay and edits go on in grey. **Duotone…** opens the options again, and **Grayscale** gives the greys back.

**Indexed Color** limits a picture to a table of at most 256 colours, as GIF does. Choose the **Palette**, how many **Colors**, and the **Dither** that mixes them for soft tones. **Color Table…** shows them; click one to change it everywhere it is used, or load and save `.act` files. What you paint takes the nearest colour of the table.

**Bitmap** is pure black and white, for stamps, engraving and screen printing. It starts from a Grayscale document: **50% Threshold**, **Pattern Dither**, **Diffusion Dither**, **Halftone Screen** (lines per inch, angle and dot shape) or a **Custom Pattern**. **Output** sets the resolution of the result. To leave it, choose **Grayscale**; **Size Ratio** averages that many dots a side into one grey.

**Multichannel** turns the colour channels into channels of their own, with nothing over them: Cyan, Magenta, Yellow and Black from CMYK, and Cyan, Magenta and Yellow from RGB. Paint, filter and adjust them one by one, delete or reorder them. Lab's three become plain alpha channels.

Indexed Color, Bitmap and Multichannel documents have one picture and no layers, so Photon asks before flattening, and the Layer menu, the filters and most adjustments are dimmed. Multichannel keeps them for the channel you select, and Bitmap keeps Invert. **Export As** writes Duotone and Multichannel pictures in sRGB, as they look.

## 32 Bits/Channel documents

For pictures that hold more light than a screen can show: renders, merged exposures and skies for 3D work. The numbers are light itself: 1 is white, and a lamp can be 20.

**File ▸ Open…** makes a 32-bit document from an OpenEXR, Radiance (.hdr), Portable Bit Map (.pfm) or floating-point TIFF file, and from a 32-bit PSD. **Image ▸ Mode ▸ 32 Bits/Channel** turns an RGB or Grayscale document into one, and **File ▸ New…** has **32 bit**.

- A screen ends at white, so the slider in the status bar, **32-bit Exposure**, moves what you see up and down in stops. It changes nothing in the picture; double-click it to reset. **View ▸ 32-bit Preview Options…** sets how the document is shown from then on, and is saved with it.
- **Info** reads the light under the pointer.
- Colours can be brighter than white too: **Intensity** in the Color Picker and the Color panel adds stops of light to the colour above it, +1 for twice as bright. In the commands, write the stops after the colour: `#ffcc00+2`.
- Layers blend as light does, so soft edges and see-through layers look different from the same layers at 8 bits. Merge first to keep the look; Photon asks.
- There is less to work with than at 16 bits, as in Photoshop: the adjustments are Levels, Exposure, Hue/Saturation, Channel Mixer and Photo Filter, and the blend modes and filters that make no sense past white are dimmed.
- **Export As** adds **OpenEXR**, **Radiance** and **Portable Bit Map**, and TIFF at 32 bits. OpenEXR keeps transparency; the other two are put on white. JPEG, PNG and the rest are written as the screen shows the document.

To finish at 16 or 8 bits, choose that in **Image ▸ Mode**. Merged, **HDR Toning** opens: **Local Adaptation** keeps detail in both the bright and the dark parts, **Exposure and Gamma** is the plain way, and **Highlight Compression** and **Equalize Histogram** work by themselves. Without merging, every layer ends at white. **Image ▸ Adjustments ▸ HDR Toning…** does the same to any RGB or Grayscale document, for the look.

HDR Toning has presets: pick one, or set the sliders and choose **Save Preset…**. The ones that come with Photon are its own, not Photoshop's.

### Merge to HDR Pro

**File ▸ Automate ▸ Merge to HDR Pro…** makes one document from a bracket. Choose two or more photos of the same scene, or take the ones selected in Photos, and click **OK**. The merge shows with the photos under it; untick one to leave it out.

- **Mode** is **32 Bit** to keep all the light, or **16 Bit** and **8 Bit** to finish it here with HDR Toning's settings beside the preview.
- **Set White Point Preview**, at 32 bits, is how bright the document is shown. All of the light stays in it.
- **Remove ghosts** keeps people and leaves that moved as one photo has them. Click the photo that should count; it gets a green frame.

The photos aren't changed. It starts from the RAW files or photos as shot, without your edits in Photos. Photoshop asks for the exposures when the files don't have them; Photon measures them from the pictures. To get a photo you can go on developing, use **Photo ▸ Photo Merge ▸ HDR…** in Photos instead.

Adobe doesn't publish how its HDR Toning works, so Photon's gives a similar result, not the same numbers. The preview settings in a PSD from Photoshop aren't read either; the picture itself is.

## Documents side by side

**Window ▸ Arrange** shows several documents at once: **Tile All Vertically** and **Horizontally**, **2-up** to **6-up**, or **Tile** for as many as there are. Each part has its own tabs. Drag a tab into another part to move it there, drag the line between two parts to give one more room, and **Consolidate All to Tabs** goes back to a single row of tabs.

**New Window for “…”** opens the same document a second time, with a zoom and place of its own: work close up in one and see the whole picture in the other. What you do shows in both. ⌘W closes the window; the document closes with its last one.

**Float in Window** gives a document a window of its own, for a second screen say; so does dragging its tab out of the window. **Float All in Windows** does it to all of them, **Cascade** and **Tile** put them in order, and dragging a tab back into the main window, or **Consolidate All to Tabs**, brings them home. The tools, panels and options bar stay in the main window and work on whichever is active.

A click in another window makes it the active one. Scrolling or pinching over a window moves that one without making it active.

- **Match Zoom, Match Location, Match Rotation** and **Match All** show the same part of every window as in the active one, for comparing two versions.
- With the Hand tool, **Scroll All Windows** in the options bar (or ⇧ while dragging) moves them together; the Zoom tool has **Zoom All Windows**.

## Navigator and Clone Source

**Window ▸ Navigator** shows the whole picture with a box round the part you see. Drag the box to move, click to go somewhere, ⌘-drag to zoom to an area. Below it are the zoom in percent, a slider and buttons for the next step out and in. The menu changes the box's colour.

**Window ▸ Clone Source** says what the Clone Stamp and the Healing Brush copy.

- **Five sources.** Pick one and ⌥-click where it should copy from. A source can be in another open document: ⌥-click there, come back and paint. Its picture is kept with your strokes, so the other document can go.
- **Offset** is how far from the source the copy goes. The first stroke sets it, or type it.
- **W, H and ∠** make the copy bigger, smaller or turned, and the buttons beside W and H mirror it. With ⌥⇧ held, the arrows move the source, [ and ] scale it, < and > turn it.
- **Show Overlay** shows what you are about to copy, inside the brush (**Clipped**) or over the whole picture, with its own opacity and blending. **Auto-Hide** hides it while you paint. Holding ⌥⇧ shows it in any case.

## Brushes

**Window ▸ Brushes** has the brushes in groups, with a search, the size and the ones you used last. Click one to paint with it; the same list opens from the options bar and with a right-click on the picture. **+** keeps the brush in hand as a new one, with its size, the tool's settings and the colour if you tick them. Double-click renames, dragging reorders.

**Your Photoshop brushes** come along: double-click an `.abr` file, drop it on Photon, or choose **Import Brushes…** in the panel menu. Tips, groups, dynamics, textures and dual brushes are read. If something in the file has no counterpart here, Photon says so. **Export Selected Brushes…** writes an `.abr` with the selected brush or group, or everything when nothing is selected.

**Edit ▸ Define Brush Preset…** makes a brush of the picture: select a logo or a leaf first. Dark parts paint and white ones don't.

**Window ▸ Brush Settings** (F5) changes the brush in hand. The stroke along the bottom shows what it does.

- **Brush Tip Shape:** the tip, its size, angle, roundness, hardness and spacing. Drag the arrow or the dots in the circle.
- **Shape Dynamics**, **Scattering**, **Transfer** and **Color Dynamics** make every dab a little different. **Control** says what drives it: a fade, or a pen's pressure, tilt, wheel or rotation. An angle can also follow the direction of the stroke.
- **Texture** paints through a pattern, and **Dual Brush** through a second tip.
- **Brush Pose** sets the tilt, rotation and pressure for a mouse, which has none.
- **Noise**, **Wet Edges**, **Build-up** (paint keeps coming while the pointer rests), **Smoothing** and **Protect Texture** (one pattern for every brush you pick) are on or off.

The lock beside a section keeps it as it is when you pick another brush. The Brush, Pencil, Eraser, Mixer Brush, Clone Stamp, History Brush, Blur, Sharpen, Smudge, Dodge, Burn and Sponge tools share one brush. The healing tools stay round.

**The Background Eraser** and **the Magic Eraser** are with the Eraser (⇧E). Drag the Background Eraser along an edge with its crosshair on what should go: colours like the one under the crosshair turn transparent, others stay. **Tolerance** says how alike, **Limits** whether only touching pixels count, and **Protect Foreground Color** keeps one colour safe. The Magic Eraser clears everything like the pixel you click. Both turn a Background into an ordinary layer, **Layer 0**, and neither destroys pixels: undo brings them back, also after the document was saved, as long as the step is in History.

## Colours, swatches and gradients

These three panels are in Compose's **Window** menu.

**Color** (F6) changes the foreground or background colour. Click a box to make it the active one, and click it again for the Color Picker. The panel menu picks how: **Hue Cube**, **Brightness Cube**, **Color Wheel**, or sliders for grayscale, RGB, HSB, CMYK, Lab and web colours. ⌥-click any of them to set the other colour. The numbers are the document's own, in its profile, so R 255 in a Display P3 document is P3's red. A Grayscale document has only **K**. In an RGB document the CMYK sliders show what the working CMYK profile would print. **Copy Color as HTML** and **Copy Color's Hex Code** are in the same menu.

**Swatches** keeps named colours in folders, with the ones you used last above them. Click for the foreground colour, ⌘- or ⌥-click for the background. **+** adds the foreground colour to the selected folder (hold ⌥ to skip the name), double-click renames, and dragging reorders. Drag a swatch onto a shape, type or fill layer to colour it; anywhere else on the picture it becomes a Color Fill layer. **Import Swatches…** reads `.aco` and `.ase` files, from Photoshop, Illustrator or a client. **Export Selected Swatches…** writes `.aco`, which has no folders; **Export Swatches for Exchange…** writes `.ase`, which does. With nothing selected they write everything. RGB colours are read and written as sRGB. A CMYK swatch stays CMYK, in and out: clicked in a CMYK document it paints with exactly its inks, so a client's 0/0/0/100 black prints with black ink alone. Lab swatches stay Lab the same way.

**Gradients** has Photon's gradients and your own. Click one to give it to the selected fill and shape layers (type gets a Gradient Overlay), or, with none selected, to make a Gradient Fill layer. A layer that has a gradient keeps its style, angle and scale. **+** saves the selected layer's gradient, or foreground to background. They are the presets the Gradient Editor shows. **Import Gradients…** and **Export Selected Gradients…** read and write Photoshop's `.grd` files, with their groups; a `.grd` dropped on Photon loads too.

A new document's **Background** is painted directly, as in Photoshop: the Brush, Gradient, Paint Bucket, Fill and Stroke change the Background itself, and the Eraser puts the background colour there. The Background can't have a hole, so **Delete** with a selection asks what goes in it: Edit ▸ Fill opens, set to Content-Aware (⌘Delete fills with the background colour without asking). **Cut** and **Layer via Cut** leave the background colour there, and so does a canvas that grows past the Background: a crop past the picture, an arbitrary rotation, Reveal All, and Canvas Size, where **Canvas extension color** picks another one. A photo opened as the Background stays a photo through all of that, still editable; made an ordinary layer after it, it becomes pixels. It isn't painted on: paint goes on a new layer above it.

The **Gradient** tool (G) draws whichever gradient the options bar shows. Click it there to edit it, or the arrow beside it for the presets; with the tool active, a click in the Gradients panel picks one too. *Foreground to Background* and *Foreground to Transparent* follow the current colours. **Reverse** swaps the ends, and **Transparency** off leaves out the gradient's own see-through parts.

## Adjustment layers

| Group | Layers |
| --- | --- |
| Tone | Brightness/Contrast (with **Use Legacy**), Levels, Curves, Exposure |
| Colour | Vibrance, Hue/Saturation (with colour ranges, their sliders on the colour bar, and Colorize), Color Balance, Black & White, Photo Filter, Channel Mixer, Selective Color, Color Lookup (in Compose: `.cube` and `.3dl` files, kept in the document) |
| Special | Invert, Posterize, Threshold, Gradient Map |
| Local develop | Light & Color: the Basic sliders as a layer |
| Fill | Solid Color |

Curves, Brightness/Contrast and Hue/Saturation's ranges use Photoshop's own arithmetic, measured from files it saved, so a PSD opened here looks as it did there. In Hue/Saturation, choose a range, press an eyedropper and click a colour in the picture: the range moves to it; the eyedropper with a **+** (or ⇧) takes the colour in, the one with a **−** (or ⌥) leaves it out. The range’s sliders are between the two colour bars: drag the middle to move the range, an upright bar to widen it, a triangle to soften its edge, and double-click to put them back.

**Filter ▸ Blur ▸ Blur Gallery** has Field Blur, Iris Blur, Tilt-Shift, Path Blur and Spin Blur: click the picture to add a pin, drag the ring round it to set its blur, Return when done. Spin Blur turns what is inside its ellipse, for wheels (⌥-drag the pin when the hub isn't in the middle); Path Blur smears along a curve you click out point by point, and **Edit Blur Shapes** puts a red arrow at each end: drag it to smear a different way from the path there, or further (⇧-drag for both ends). It stays a smart filter, so double-clicking its row brings the pins back.

**The Ruler** (I group) measures: drag for a length and an angle, ⌥-drag from an end for the angle between two lines; the options bar and the Info panel read it out. Draw it along something that should be level, then **Straighten Layer** turns the layer, or **Image ▸ Image Rotation ▸ Arbitrary…**, which opens with that angle, turns the whole canvas.

**Smart Guides** show while you move or resize a layer or draw a shape: lines where edges and centres meet, and the distances when layers are evenly spaced. It snaps to them; **View ▸ Snap To** picks what counts, and ⌃ held during a drag turns snapping off. With the Move tool, hold ⌘ over another layer to see how far away it is. **Layer ▸ Align** and **Distribute** line several layers up or space them evenly. A painted layer counts as big as what's painted on it, here, in Free Transform and Warp, and when Straighten Layer turns it; and Auto-Select clicks through its empty parts.

**View ▸ New Guide Layout…** lays guides for columns, rows and margins over the canvas, the selected artboards or the selected layers. Leave a field empty and it is worked out: a number of columns shares the width, a width alone makes as many as fit. **New Guides From Shape** puts guides round what the selected layers show.

**View ▸ Pattern Preview** repeats the document all round itself, and a layer that goes over an edge comes back in on the other side. Edit ▸ Define Pattern… then takes the tile without a seam. It isn't there for documents with artboards.

**View ▸ Flip Horizontal** mirrors the view, not the document. **Fit Layer(s) on Screen**, **Fit Artboard on Screen**, **200%**, **Print Size** (by Preferences ▸ Screen Resolution) and **Actual Size** (by the display's own measurements) are in the same menu. **View ▸ Show** has layer edges, selection edges and the pixel grid, which appears past 500%.

**View ▸ Proof Setup** also has the CMYK plates one by one, other screens' RGB, and two kinds of color blindness. Choosing one turns Proof Colors on.

Compose's **Image ▸ Adjustments** also has Shadows/Highlights (a smart filter, so it can be changed later), Replace Color, Match Color and Equalize. **Image ▸ Apply Image** blends a layer, the merged image or a single channel into the active layer or its mask, with Photoshop's Add and Subtract (Scale and Offset): frequency separation and luminosity masks. **Image ▸ Calculations** blends two channels into a new one: a channel (saved selection), a new document or the selection.

**One design, many files: Variables.** For a card or a sheet that is the same every time but for the address, the price and the photo:

1. **Image ▸ Variables ▸ Define…** Pick a layer in the pop-up and tick what changes: **Visibility** (any layer or group), **Pixel Replacement** (a pixel layer or a smart object, whose box the new picture goes in: Fit, Fill, As Is or Conform, with where it sits and *Clip to Bounding Box*) or **Text Replacement** (a type layer, which keeps its style). Give each a name, such as `price`. Two layers with the same name change together.
2. Make a spreadsheet with those names in the first row and a listing in each row under it, and save it as CSV or tab-delimited text:

   ```
   listing,address,price,photo,sold
   Maple,"12 Maple Way, Faketown","$899,000",photos/maple.jpg,false
   Oak,9 Oak Row,"$1,250,000",photos/oak.jpg,true
   ```

   A picture is its file, from the text file's own folder unless it's a full path; an empty one leaves the layer's picture. Visibility is `true` or `false`.
3. **File ▸ Import ▸ Variable Data Sets…** reads it. *Use First Column For Data Set Names* names the sets after the first column, which then needn't be a variable.
4. **Image ▸ Variables ▸ Data Sets…** steps through them with a preview, and adds, changes or removes them by hand. **Image ▸ Apply Data Set…** puts one's values in the layers, as one step in History.
5. **File ▸ Export ▸ Data Sets as Files…** writes a PSD for each, named from up to six parts (the document, the set, numbers, the date). The document stays as it is.

Photon's documents keep the variables and data sets; a PSD doesn't. On the command line: `doc variables`.

**Files out of one document.** File ▸ Export and its neighbours write files and leave the document as it is. Each names a file that's taken with a number, rather than write over it.

- **Export ▸ Layers to Files…** makes each layer a file: JPEG, PNG-8, PNG-24, TIFF, PSD, PDF, BMP or Targa, with that type's options. *Trim Layers* makes it as big as what the layer shows. Adjustment layers have no picture and are left out.
- **Export ▸ Artboards to PDF…** makes one PDF with a page for each artboard, or a PDF for each, with the artboards' names above them if you like.
- **Export ▸ Paths to Illustrator…** writes the work path, one saved path or all of them as an `.ai` file. It is a PDF inside, as `.ai` files are, so other drawing programs open it too. Every path gets a thin black line, so that it can be seen.
- **Export ▸ Color Lookup Tables…** turns the visible adjustment layers into a look for a video editor or another photo program: CUBE, 3DL, CSP and an ICC device link. A table only knows colours, so masks, and settings that go by what's around a pixel (Clarity, Highlights), are left out, and the dialog says which.
- **Export ▸ Zoomify…** is for a very large picture on a web site: a page that loads only the part being looked at. Upload the page and its `_img` folder together.

**File ▸ Generate ▸ Image Assets** makes files from layers' names and keeps them up to date while you work. Save the document, turn it on, and name a layer or a group like a file:

| Layer name | What it makes, in `<document>-assets` |
| --- | --- |
| `logo.png` | The layer, as big as what it shows. `png8` and `png24` too, `.jpg`, `.gif` and `.svg` |
| `50% hero@0.5x.jpg8` | Half as big, JPEG quality 8 of 10 |
| `300x200 card.png` | That size in pixels; `2in x ? card.png` works out the other side |
| `icons/sun.png, 200% icons/sun@2x.png` | Two files, in a folder |

A layer called `default 50% small/ + 100% + 200% large/@2x` makes all of them for every named layer. A name it can't read is explained in `errors.txt`. The files are made a second or so after you stop, and only those that changed.

**File ▸ Package…** puts a copy of the document, copies of the files it links to and a report in one folder, to hand to someone else. The document in it finds its links in the `Links` folder next to it.

**File ▸ Import ▸ Video Frames to Layers…** makes a new document from a clip, a layer for each frame and a frame animation of them. Choose a range, or every so many frames: a document takes 1,000 layers at most, and an animation 300 frames.

On the command line: `doc export-files`, `doc artboard export --format pdf` and `doc video-frames`.

**Image ▸ Trap…** is for a CMYK document that goes on a press, where the four plates never line up exactly. Where two colours meet, the lighter one goes on a little way under the darker: every colour under black, yellow under cyan and magenta, and cyan and magenta equally under each other. Give the width in pixels, points or millimetres (at most 10 pixels), and only when the printer asks for it. It flattens the layers, so do it to a copy. On the command line: `doc trap`.

**Measuring: Image ▸ Analysis.** For a floor plan, a site photo or a scan where a pixel stands for something:

- **Set Measurement Scale ▸ Custom…** says how many pixels are how many metres, feet or anything else. With the dialog open the Ruler is on: drag along a wall whose length you know, then type that length. A scale can be kept as a preset, and the document remembers its own; **Default** goes back to pixels.
- **Record Measurements** (⇧⌘M) writes down the selection (a row for all of it, then one for each separate area), the Ruler's line, or the Count tool's markers, whichever tool you're using. **Window ▸ Measurement Log** lists them: length, angle, area, perimeter, circularity, height, width, and the darkest, lightest, mean and median grey. Click a heading to sort. The buttons at its corner select all, select none, export the selected rows as tab-delimited text for a spreadsheet, and delete them.
- **Select Data Points ▸ Custom…** picks which numbers are recorded.
- **Place Scale Marker…** draws a bar of a length you give, with its label, as a group of two layers.

The log is one list for the app and the command line (`doc measurement`), and stays until you delete its rows.

**Finding layers.** The bar over the blend mode filters the Layers panel by kind, name, effect, mode, attribute, colour, smart object state or artboard; the switch at its end turns it off and on. **Select ▸ Find Layers** (⌥⇧⌘F) goes straight to the name, and **Select ▸ Isolate Layers** lists only the selected ones until you choose it again. The picture never changes. **Layer ▸ Delete ▸ Hidden Layers** clears out what's hidden, and **Layer ▸ Arrange ▸ Reverse** turns the selected layers' order over.

**Select ▸ Grow** adds the pixels next to the selection whose colour is within the Magic Wand's Tolerance of the ones selected; **Similar** adds them anywhere in the picture.

**Cleaning a cut-out.** **Layer ▸ Matting ▸ Defringe…** gives the edge the colour from further in, **Color Decontaminate…** does so by an amount, and **Remove Black Matte** and **Remove White Matte** undo an edge that was smoothed against black or white. **Layer ▸ Layer Mask ▸ From Transparency** turns a layer's transparency into a mask you can paint on.

**Layer ▸ Combine Shapes** makes one shape layer of the selected ones (Unite, Subtract Front Shape, and the two for where they overlap); each outline stays, so the Path Selection tool can still move it.

**Layer ▸ Mask All Objects** finds every object in a picture layer and puts an empty group for each above it, masked to the object. Put an adjustment or a fill in a group and it shows on that object only.

**Copy CSS** and **Copy SVG** (Layer menu, or right-click a layer) put the selected layers on the clipboard as code. In an SVG, shapes stay shapes, gradients stay gradients and plain type stays type; anything SVG has no word for goes in as a picture.

**A layer as its own file.** **Layer ▸ Quick Export as PNG** (⇧⌘') and **Export As…** (⌥⇧⌘'), also on a right-click, save the selected layers instead of the whole picture, each cut to what shows of it, with its mask, styles and filters. The File menu's **Export** has the ones for the whole document.

**File ▸ File Info…** (⌥⇧⌘I) holds the title, author, description, keywords, rating, copyright, where the picture was made and how to reach its creator. A document made from a photo starts with the photo's own. It goes along into exports and PSDs. **File ▸ Revert** (F12) goes back to the last saved state, as a step that undo takes back, and **Open as Smart Object…** starts a document whose one layer is the picture as a smart object.

**Layer ▸ New Layer Based Slice** makes a slice round the selected layers that follows them as they move or change, their effects included. **Promote to User Slice**, in the Slice Select tool's options, lets go of the layer.

**Edit ▸ Fill** (⇧F5) and **Edit ▸ Stroke** in Compose have a **Mode**, with the Brush's list: Multiply darkens what's there, Behind fills only where the layer is empty, Clear takes the pixels away. On a layer that can't be painted, such as a photo, the fill goes on a new layer above, and that layer gets the mode. **Contents ▸ History** fills with the source state set in the History panel: a pixel layer gets its own earlier pixels back, a mask or alpha channel its earlier greys, and any other layer the whole picture as it was, on a new layer at the top. With a layer mask selected, Fill (a pattern too) and Stroke go on the mask. The **Gradient** tool and the **Paint Bucket** have a Mode in the options bar as well, and the Brush's works on masks: Multiply builds a mask up in steps. While one of these tools is active, ⇧⌥ letters and ⇧+ / ⇧− change its Mode; with any other tool they change the layer's.

**Window ▸ Channels** in Compose lists the picture's channels: RGB, Red, Green and Blue (only Gray in a Grayscale document; CMYK, Cyan, Magenta, Yellow and Black in a CMYK one; Lab, Lightness, a and b in a Lab one), the active layer's mask or the Quick Mask while there is one, then the alpha channels.
- Click a channel, or press ⌘3, ⌘4 or ⌘5, to see it alone in grey; ⇧-click adds another. ⌘2 or a click on RGB brings the picture back. The eyes only show and hide.
- With Red selected, the Brush, Pencil, Eraser, Gradient, Paint Bucket, Fill, Delete, the filters and Levels, Curves, Brightness/Contrast, Exposure, Invert, Posterize and Threshold change red alone. The **Move** tool, the arrow keys, **Free Transform**, Flip, Rotate 90° and Transform Again move only red too: its selected part, or all of it without a selection. The background colour's grey takes the place it leaves, and ⌥-drag leaves a copy.
- **Retouching one channel** (noise or a stain is often worst in blue): the healing brushes, the Clone Stamp, Remove, Patch, Content-Aware Move, Dodge, Burn, Blur, Sharpen, Smudge, the History Brush and Edit ▸ Fill ▸ Content-Aware keep to the selected channels. Those that work on a layer of their own make one with the other channels unchecked in **Blending Options ▸ Channels**, so you can still change your mind. Red Eye, the Sponge and the Mixer Brush need all the channels: select RGB first.
- Alpha channels are the document's saved selections, so **Select ▸ Save Selection** and **Load Selection** use the same list. White is selected. Paint, fill, filter and adjust one like a grey picture. In a 16 bits/channel document they hold 16 bits, and so do layer masks, feathered selections and the soft edges of brush strokes, so a wide feather, blur or brush stays smooth; a 16-bit PSD keeps them. A change can be undone but isn't kept as a filter or an adjustment you can open again.
- **Dodge** and **Burn** clean up an alpha channel you mean to use as a mask: Range Highlights dodges light greys to white and leaves black alone, Shadows burns dark greys to black and leaves white alone. ⌥ swaps the two.
- **Blur**, **Sharpen** and **Smudge** work on an alpha channel too: soften part of a mask's edge, or push it.
- The **Move** tool, the arrow keys, **Free Transform** (⌘T), Flip, Rotate 90° and Transform Again work on an alpha channel: on the selected part, or on all of it without a selection. The place it leaves takes the background colour's grey; ⌥-drag leaves a copy. Warp is the one mode that doesn't.
- The **Clone Stamp**, **Healing Brush** and **Spot Healing Brush** copy within the alpha channel. **Remove** takes a speck out of it, filled from the channel's own greys (with a cloud engine chosen, Content-Aware does it on your Mac: nothing is uploaded). So do **Edit ▸ Fill ▸ Content-Aware** and the **Patch** and **Content-Aware Move** tools: draw around an area and drag it, and the channel itself changes, with no new layer. The **History Brush**, and ⌥ with the Eraser, paint a channel back as it was in the source state. Red Eye and the Sponge need the picture: select RGB first.
- The **Filter** menu works on an alpha channel, with the **Blur Gallery** (its pins on the canvas, Return when done) and **Displace**. **Lens Correction** works there too, so a mask can follow a correction made to its picture; Lens Flare and Adaptive Wide Angle are for the picture only.
- **A layer mask** takes the same tools. Click its thumbnail in Layers, then Dodge, Burn, Blur, Sharpen, Smudge, the Clone Stamp, the healing brushes, Remove, Patch, Content-Aware Move, Edit ▸ Fill ▸ Content-Aware, the History Brush and the Filter menu change the mask, not the picture. **Liquify** opens on the mask too (and on an alpha channel), to push an edge into place; OK changes it for good. Levels, Curves, Brightness/Contrast, Exposure, Threshold, Posterize and Auto Tone change the mask as well (not on an adjustment or fill layer, where they add another layer): Levels is the quick way to tighten a soft mask. Click the layer's thumbnail to work on the picture again. An adjustment layer starts with its mask selected, so pick the photo's layer before you heal, dodge or remove something from the photo. A mask on a smart object is filtered for good; its Smart Filters belong to the picture.
- **Moving a mask by itself:** click the chain between the two thumbnails to unlink them, then click the mask's thumbnail. The Move tool, the arrow keys, Free Transform (⌘T), Flip, Rotate 90° and Transform Again now act on the mask and leave the layer where it is. An adjustment or fill layer needs no unlinking: its mask is all there is to move. What leaves the canvas comes back when you move the mask back, and a mask that started as Reveal All stays white at its edges. With a selection only the selected part goes. Warp doesn't work on masks.
- **New Spot Channel…** in the panel's menu (or ⌘-click the new-channel button) adds an ink of its own, such as a brand colour, varnish or foil: a name, a colour (its CMYK or Lab numbers are kept) and **Solidity**. It starts with ink where the selection is, or with none. Black is ink: paint, fill, filter, move and load it like an alpha channel. The ink shows over the picture until you turn its eye off, and Solidity says how: 0% multiplies with what's under it, as a printing ink does, 100% covers it. Click the channel twice (once to see it alone, or after RGB to keep the picture in view) and paint; the layers are never touched. Double-click the row for its options.
- **Merge Spot Channel** puts the selected spot channels' ink into the picture's own channels and flattens the layers to a Background. A CMYK ink keeps its numbers there, and pixels without spot ink keep theirs. In a CMYK document the inks mix as inks do, so a half-covered dark area comes out darker than the canvas showed it, and a colour outside the CMYK gamut duller. PSD and PSB files carry spot channels both ways. Every other export leaves them out, so merge first when a JPEG should show them.
- **Split Channels** in the panel's menu turns a flattened picture into one Grayscale document per channel and closes the original (asking first if it has changes). **Merge Channels…** puts three flattened Grayscale documents of the same size back together as red, green and blue. The numbers stay exactly the same, but the new picture is sRGB: if the original had another profile, choose it in **Edit ▸ Assign Profile…**. With four documents open, **Mode ▸ CMYK Color** in the same dialog puts them together as cyan, magenta, yellow and black. **Lab Color** there takes three, as Lightness, a and b.
- The buttons under the list load a channel as a selection, save the selection as a channel, make a new one and delete. ⌘-click a channel to load it, with ⇧ to add, ⌥ to subtract, both to intersect; ⌥⌘3 to ⌥⌘9 load by number. Drag alpha channels to put them in order, double-click a name to change it, and the rest of the row for **Channel Options**: the colour and strength of the overlay you see when an alpha channel's eye is on over the picture.

**Edit ▸ Sky Replacement…** in Compose finds the sky, also between branches and wires and through a room's windows, and puts in one of 13 skies drawn by Photon or your own: the gear in the sky picker adds a folder of photos. New Layers gives an editable group. Clear Blue, Wispy Blue and Soft Overcast, the first three, pass for photographs; the clouds in the others look drawn next to a real house, so use a photo of your own for those. A large pale area that could be sky or a wall is left as it is, and the dialog says so (“1 area left out: paint it with the Sky Brush if it's sky”). In a burnt-out exposure, where a white house and the sky are both pure white, check the edges: part of a wall can still be taken for sky, and the Sky Brush takes it out again.

**Select ▸ Focus Area…** in Compose selects what's sharp. It opens on Auto; **In-Focus Range** higher takes in more blur, and **Image Noise Level** (under Advanced) stops grain counting as detail. Paint on the preview to add a part, or hold ⌥ to take one out (E swaps the two, `[` and `]` size the brush, F changes the view). The result can be a selection, a layer mask, a new layer or a new document, and **Select and Mask…** opens on it for hair and soft edges. Shiny paint, glass and plain walls have little detail to measure, so they need a stroke more often.

**Edit ▸ Perspective Warp** in Compose changes how a building is seen, one face at a time. It starts in **Layout**: drag on the picture to draw a plane, then drag its four corners onto a face, along lines that are straight and square in life. Draw the next plane beside it. When its side comes near the first one's, the side lights up, and letting go joins them. Drag inside a plane to move it, ⇧-drag a side to make it longer or shorter in its own perspective, and press Delete to remove the plane you last clicked. Return, W or the **Warp** button goes on to the second part:
- Drag the pins, or nudge the last one with the arrows (⇧ for 10 px). Lines inside a plane that run with its sides stay straight, joined planes stay joined, and the picture around them follows without tearing.
- ⇧-click a side to straighten it, upright or level, whichever is nearer. It turns yellow and stays straight while you drag; ⇧-click again to free it.
- The options bar has **Auto-straighten vertical lines**, **Auto-level horizontal lines** and **Auto-warp to both**, then **Remove Warp**, Cancel and Commit.

L goes back to Layout, H hides the grid, ⌘Z takes back one change, Return commits and Esc cancels. On a smart object it's a smart filter: double-click its row and the planes and pins are there again. On a pixel layer the pixels change. The Background has to be made a layer first, as for Puppet Warp, and 32-bit documents don't have it. Corners the warp leaves empty are transparent: crop them, or fill them with Content-Aware Fill.

**Filter ▸ Adaptive Wide Angle…** (⌥⇧⌘A) in Compose is for interiors taken with a very wide lens. *Lens Correction* and *Transform* keep every line straight and stretch what stands near the edges; this keeps the shapes, and only the lines you ask for are made straight. It starts with the photo's own focal length and crop factor, on **Auto** when a lens profile matches, **Fisheye** for a fisheye lens and **Full Spherical** for a 360° panorama; **Perspective** is every other lens. Drag the **Constraint** tool (C) along a door frame, a skirting board or the edge of a ceiling: the line follows the lens's own curve, and becomes straight. Hold ⇧ to make it level or upright as well, or right-click it. Drag its ends to move it, its middle to bend it when the lens isn't quite described by the settings, and its round handles to turn it to an angle. The **Polygon Constraint** (Y) keeps something flat: click its corners, and the first one again. ⌥-click or Delete takes a constraint away. Yellow is level, pink upright, green at an angle, blue only straight, and red can't be used. The corners come out empty: raise **Scale**, crop, or fill them with Content-Aware Fill. OK puts it on the layer as a smart filter; double-click its row to change it.

**Filter ▸ Vanishing Point…** (⌥⌘V) in Compose works on walls, floors and screens in their own perspective. Click the four corners of something rectangular: the grid is blue when they fit, yellow or red when they don't. ⌘-drag the middle of an edge to pull out the wall next to it; it comes out square, and **Angle** turns it. The lens is read from the photo when the camera wrote it down; otherwise pull the new wall's corners into place. Then:
- **Stamp** (S): ⌥-click where to copy from and paint. The copy shrinks and slants with the wall. **Heal** takes the light around it.
- **Marquee** (M): select, then ⌥-drag for a copy, also round a corner; ⌘-drag fills the selection from somewhere else.
- **⌘V** puts a copied picture in: drag it onto the plane, and size it with **Transform** (T).
- **Brush** (B), and **Measure** (R), which gives lengths once you type one you know.

X held zooms in for placing a corner. OK writes into the active pixel layer; with an empty layer active the result goes there and the photo stays as it was. The planes are saved with the document.

**Filter ▸ Neural Filters…** in Compose lists Photoshop's neural filters with a switch each, runs them on your Mac and sends nothing anywhere. Fit shows the whole layer; **100%** shows its own pixels, which is where to judge the filters that work on fine detail (drag to look around).

| Filter | How Photon does it |
| --- | --- |
| Skin Smoothing | On the skin of the faces macOS finds. Eyes, brows, lips and hair stay as they are |
| Harmonization, Color Transfer | From the tones and colors of a reference: another layer, or a picture. There is no network in them, and Harmonization adds no shadows |
| Super Zoom | Enhance's Super Resolution model. Drag the frame to choose the part that fills the layer; with New Document as the output the whole layer is enlarged |
| Depth Blur | Lens Blur's depth model. It keeps the subject sharp, or the distance you set |
| JPEG Artifacts Removal | Enhance's Denoise model |
| Photo Restoration | Brings back faded tones, fills thin scratches and specks, evens out color noise. Noise Reduction uses Enhance's Denoise model. It doesn't rebuild faces, and torn or missing parts are for the Remove tool |
| Smart Portrait, Makeup Transfer, Landscape Mixer, Style Transfer, Colorize | Not yet. Each is listed with the model it would need, where that comes from, its license and its size |

**Output** puts the result on the current layer, a new layer (only what changed), a new layer with a mask, a Smart Filter or a new document. A selection limits it. The Smart Filter keeps its settings and its result in the document, so it looks the same on a Mac without the models. When the layer's own pixels change afterwards, or a filter before it does, the result no longer fits: it stops showing, and a yellow sign beside it in Layers says so. Double-click it and choose OK to run it again.

Mask sources:
- brush strokes
- linear and radial gradients
- **Select Subject** (Apple Vision, the BiRefNet model or a cloud service: see *Select Subject: Cloud or Device*)
- luminance range
- colour range

Each mask can be inverted and has a density setting. The **±** beside each part of a mask sets whether it adds, subtracts or intersects, or inverts that part.

**Intersect Mask With** (right-click a mask or its pin, or **Select ▾**) keeps a mask only where a second one is too, as in Lightroom: the subject, but only on the left side of a gradient. It offers Select Subject, Sky, Background, People and Object, Brush, Linear and Radial Gradient, Color Range and Luminance Range. With the brush, all your strokes together are what the mask is kept within, until you pick a mask tool again.

## Plug-ins

Filter ▸ Plug-ins… lists the plug-ins you have. Install Plug-in… takes a plug-in's folder (or drop it on the list), and a newer version of one you have takes its place. A new one is off: tick it and it appears at the bottom of the Filter menu, with a dialog made from its settings and a live preview. It works as a Smart Filter, through a selection or a filter mask, and on masks and alpha channels, in RGB and Grayscale documents. The trash removes it.

A document keeps the plug-in's name, version, settings and its last result. When the plug-in isn't there, is off or can't run, the document opens and shows that result, with a yellow sign beside the filter in Layers and a line that says which plug-in it needs. When another version is installed, the filter stays as it was until you click Update in its dialog, since a new version can look different.

A plug-in is a folder with two files, and Photon does the running, so it can't read your files or use the network:

```json
{
  "format": 1,
  "identifier": "com.example.duotone",
  "name": "Duotone",
  "version": "1.2",
  "kind": "filter",
  "file": "duotone.metal",
  "reach": 0,
  "author": "A name",
  "license": "MIT",
  "description": "One line for the dialog.",
  "parameters": [
    { "key": "amount", "label": "Amount", "min": 0, "max": 100, "default": 80, "unit": "%" },
    { "key": "pair", "label": "Colors", "choices": ["Blue and Cream", "Green and Pink"], "default": 0 },
    { "key": "swap", "label": "Swap Colors", "toggle": true, "default": 0 }
  ]
}
```

With `"kind": "lut"` the file is a `.cube` table, and the dialog has an Amount. With `"kind": "filter"` it is one function in a small part of Metal's language, run for every pixel:

```metal
float4 filter() {
    float4 c = pixel(0, 0);
    float l = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    float3 t = mix(float3(0.05, 0.12, 0.4), float3(1.0, 0.94, 0.8), l);
    return float4(mix(c.rgb, t, amount / 100), c.a);
}
```

- `pixel(x, y)` is the color `x` px to the right and `y` px down, at 100%, as red, green, blue (0 to 1) and opacity. It reaches as far as `reach` says, up to 256 px.
- `position` and `size` are the pixel's place and the layer's size in px. `noise(x, y)` is a number from 0 to 1 that is the same for the same place.
- Settings go by their keys: a number is a `float`, a choice an `int` counted from 0, a tick box a `bool`.
- Types are `float`, `int`, `uint`, `bool` and their vectors and `float2x2` to `float4x4`; the usual maths functions are there. You can write functions of your own above `filter()`.
- A loop is `for (int i = 0; i < 9; i++)` with fixed numbers. There are no pointers, arrays, includes or macros. A filter may read 1024 pixels for each one it makes, and one that is too much work is refused before it runs.

Photon refuses a folder whose files are links or lie outside it, says what is wrong and on which line, and turns a plug-in off when its files change after you turned it on. `photon-cli plugins check <folder>` tries one without installing it.

### Image Units and Photoshop plug-ins

The same window lists the Image Units in the Image Units folder of `~/Library/Graphics` and `/Library/Graphics`. They are Core Image's own plug-ins, and each is a program somebody else made. Photon reads only their names until you turn one on, and says so before it does. From then on it runs in a separate process that can't write files, read your folders, use the network or start other programs. If it crashes or takes longer than 30 seconds, Photon says so and the layer keeps its last result. Its number settings become the dialog; its colors stay as its maker set them. A unit's filters can't be used when they need a second picture or make one from nothing, and macOS no longer makes filters of a unit that holds only kernels.

macOS lets a copy of Photon signed for distribution load only programs signed by the same maker or by Apple, so other makers' units can't be turned on there. Photon says so when you try.

Photoshop plug-ins (`.8bf`, `.plugin`) can't run in Photon: they talk to Photoshop through Adobe's own interface. The window names the ones on this Mac and says why. If the maker also has a standalone app, use it through [Photo ▸ Edit In](#other-programs).

## Remove and Generative Fill

The Remove tool (Q) works with any of these engines, picked in its options bar:

| Engine | Needs | Prompts | Notes |
| --- | --- | --- | --- |
| Content-Aware | nothing | no | Built in, no AI, offline. Best on texture: sky, grass, walls, floors |
| LaMa (on this Mac) | a one-time download of about 220 MB | no | Open-source AI removal (Apache 2.0) on your own Mac: free, private, offline |
| OpenAI / Google Gemini / fal.ai FLUX Fill | your own API key | yes | Type what to add ("a plant") or leave the prompt blank to remove |
| Custom server | a URL | yes | Your own model, e.g. a self-hosted inpainting server |

Set the engines up in **Photon ▸ Settings ▸ AI & Remove**. Keys stay in the macOS Keychain.

### Generative Fill, Expand and Generate Image (Compose)

- **Edit ▸ Generative Fill…** fills the selection. Say what to make, or leave the prompt empty to remove what's there or fill to match. You get a **Generative Layer** above your picture, masked by the selection; the layers under it don't change.
- **Generative Expand:** with the Crop tool, set **Fill** to *Generative Expand*, drag the crop past the picture and press Return. The new area goes on a Generative Layer too.
- **Edit ▸ Generate Image…** makes a picture from words, on a new layer, or in a new document when none is open.
- **Variations:** each Generate makes up to four (three to begin with). They all stay in the document. In **Properties**, click one to show it, generate more, change the prompt, make more like the one that shows (**Generate Similar**) or delete one. Generating again uses what's under the layer where it is now, also after you moved, scaled or turned it.
- **Painting** on a Generative Layer offers a new layer above it. Layer ▸ Rasterize ▸ Layer keeps the variation that shows and drops the others.

**What is sent, and when:** nothing until you click Generate, and then only if a cloud engine is chosen. The dialog names the service. It gets the selected area, the picture around it and your prompt; Generate Image sends only your words. The service charges you for each variation. Content-Aware and LaMa work on your Mac and take no prompt.

Engines answer at about one megapixel, so a very large area looks softer than the photo around it. It works in RGB and Grayscale documents. In a `.psd` a Generative Layer is an ordinary layer with a mask: it holds the variation that shows, and the others and the prompts stay in the `.photon` document.

### Distraction Removal

While Remove is the tool, **Distraction Removal** is under the tool strip in Develop:

- **Dust:** *Find Dust* looks for sensor dust: small, soft, round shadows on plain areas. Each one gets a circle on the photo. Click a circle to leave that spot in (it goes grey and dashed) or take it back out, then press *Remove*. A higher **Sensitivity** finds fainter spots, and now and then something that isn't dust. The spots are ordinary healing strokes on a layer called *Dust*: undo them, edit them, hide the layer, or copy them to other photos, where each finds its own patch to heal from.
- **Dust on several photos:** select them first. Dust sits at the same place on the sensor in every frame, so the photos check each other: a faint speck counts when another photo has it in the same place, and a mark that other photos clearly don't have is left alone. Exposures of one view count as one photo, since they show the same things.
- **People:** *Find People* outlines everybody. People in the background are switched on, whoever the photo is of is left out. Click someone, or use the checkboxes, to change that, then press *Remove*. The engine from the options bar fills the gaps, on a layer called *People*. Those fills belong to the one photo and don't sync.
- **Reflections** only shows when an engine for them is installed. Taking a reflection out of a window well needs a model trained for it, and none comes with Photon.

**Visualize Spots** (A, or the checkbox in the options bar) shows the photo as white outlines on black, where dust stands out as small dots and rings. The slider beside it sets how faint a spot still shows.

How engines handle your photo:
- Only the area around the selection goes to an engine. It is scaled to the engine's size, filled, and blended back into the full-resolution photo.
- Fills are saved as images in a hidden `.<photo>.photon` folder next to the photo, so they're undoable and they export.

A custom server receives `POST` JSON in this form:

```json
{ "image": "<base64 PNG>", "mask": "<base64 PNG, white = fill>", "prompt": "optional" }
```

It should reply with the image itself, or with JSON like `{ "image": "<base64>" }`. For Generate Image there's no picture to send: it gets `{ "prompt": "…", "width": 1360, "height": 768 }`. For several variations it's asked several times.

## Search and Purge

**Edit ▸ Search…** (⌘F) finds a command, tool or layer by any part of its name; Return runs or picks the first, ↑ and ↓ choose another. **Edit ▸ Purge** frees what Undo, the clipboard and History hold: it can't be undone, and snapshots stay. **Paste Special ▸ Paste Outside** is Paste Into the other way round: the paste shows only outside the selection.

## Aligning and blending layers

In Compose, select two or more layers with pictures of the same thing (pixel layers or smart objects).

**Edit ▸ Auto-Align Layers…** moves them so that what they have in common lies on top of itself, to a fraction of a pixel. They should overlap by about 40%. *Projection* says what may happen to them:

- **Auto** uses Perspective, or Cylindrical when the layers show a very wide view.
- **Perspective** stretches and skews. One layer is the reference and stays as it is.
- **Cylindrical** and **Spherical** bend every layer as if on the inside of a cylinder or a sphere, for wide panoramas and for those of several rows.
- **Collage** moves, turns and resizes. **Reposition** only moves, by whole pixels, so nothing is resampled.

The reference is the layer whose position is locked, or else the one with most in common with the others. The canvas grows to hold them all, and a Background becomes a layer. No pixel is changed: what Auto-Align does is a Free Transform or a Warp you can carry on with. A layer with nothing in common with the rest stays where it was, and Photon names it. Photoshop's Lens Correction boxes (Vignette Removal and Geometric Distortion) aren't there: Lens Corrections in Photos does both, before the photos come in.

**Edit ▸ Auto-Blend Layers…** gives each layer a mask that shows it where it is the best of them:

- **Panorama** hides the edges between pictures that overlap.
- **Stack Images** shows the sharpest layer at each place. That is focus stacking.

**Seamless Tones and Colors** evens out the layers' brightness and colour. This changes pixels, and a smart object it changes becomes a pixel layer; layers that already match keep theirs. **Content Aware Fill Transparent Areas** adds a merged layer on top with the canvas's empty edges filled, and leaves the filled part selected. The masks are ordinary ones: paint on them, or delete them.

Both work on RGB and Grayscale documents of 8 or 16 bits.

**File ▸ Scripts ▸ Load Files into Stack…** opens photos, documents or a folder of them as one document with a layer per file, the first on top, each named after its file. Photos come in with their edits. *Attempt to Automatically Align Source Images* runs Auto-Align on them, and *Create Smart Object after Loading Layers* puts them all in one smart object. For a focus stack, load the photos with aligning on, then use Auto-Blend Layers with Stack Images.

**File ▸ Automate ▸ Photomerge…** does it all in one go: choose a layout and the photos, and the panorama opens as a new document with a masked layer per photo. *Blend Images Together* is Auto-Blend's Panorama with Seamless Tones and Colors. A photo that doesn't belong is kept as a hidden layer. **Photo ▸ Photo Merge ▸ Panorama…** in Photos makes one DNG instead.

On the command line: `doc auto-align`, `doc auto-blend`, `doc load-stack` and `doc photomerge`.

## Other keys

| Key | What it does |
| --- | --- |
| ← / → | Previous or next photo |
| Hold `\` | See the photo before your edits |
| ⌘[ / ⌘] | Rotate 90° left / right |
| ⌘' | Grid |
| ⌘J | Duplicate layer |
| ⌘I | Invert the layer's mask |
| ⌘Z / ⇧⌘Z | Undo / redo: the last change to the photo, the library, or the settings of the Book, Slideshow, Print or Web module you're in |
| ⌘C / ⌘V | Copy and paste settings (Develop and layers) |
| ⌥⌘S | Sync this photo's settings to the selected photos |
| ⌥⇧⌘A | Auto Sync on or off |
| ⇧⌘E | Export |
| ⌘E / ⌥⌘E | Edit in Compose / in another program |

You can double-click any slider's name to reset it. The mouse works as in Lightroom Classic too: right-click menus on photos, panels, presets, history and curve points, ⌥ for "Reset Tone" and friends, ↑ / ↓ over a slider, scrubbing the numbers, the Targeted Adjustment Tool; `docs/photos-mode-interaction-audit.md` has the list.

**Edits never touch your originals.** Everything is saved in a small `<photo>.photon.json` file next to the photo, like Lightroom's .xmp files. Masks are stored as strokes and shapes, so the files stay small.

**Export** options:
- format: JPEG, HEIC, PNG or TIFF
- quality
- resize: long edge, short edge, width, height, both, megapixels or percentage, with Don't Enlarge and resolution
- an optional file-size limit
- an optional watermark from any image you pick
- sRGB, Display P3, Adobe RGB (1998) or ProPhoto RGB, the profile embedded; PNG and TIFF in 8 or 16 bits
- file names from a template (sequence, date, custom text, dimensions…)
- output sharpening for screen, matte or glossy paper
- which metadata goes along, and removing location and people

Save them as presets, and tick several to export all of them at once, each into its own folder. Photon comes with presets for property listings (MLS, website, brochure, print) and social media; `docs/export.md` says where their sizes come from. Exports go to an `Exports` folder inside the photo folder, or to any folder you choose.

**Brackets:** Photo ▸ Stacking ▸ Auto-Stack by Capture Time… stacks a folder by the time between photos, or one stack per exposure bracket. With several stacks selected, Photo ▸ Photo Merge ▸ HDR… (⌃H) merges each of them with the last settings, in the background.

**RAW:** camera RAW files open directly. A RAW and JPEG with the same name show as one photo, and you edit the RAW. The starting look matches the camera's own JPEG.

## Tool presets

A tool preset is a tool with its options as they were: a crop at 4 : 5, a dodge at 6 % for the shadows, a brush with its tip and colour. **Window ▸ Tool Presets** lists them, and so does a click on the tool at the left of the options bar.

- **Click one** to take that tool with those options.
- **+** keeps the tool in hand as a new preset. **Include Color** adds the colours, for the tools that paint with them.
- **Current Tool Only** hides the other tools' presets.
- Double-click renames, the bin deletes. Photon's own stay.
- **Reset Tool** and **Reset All Tools**, in the panel's menu and with a right-click on the tool in the options bar, put the options back to Photon's.

## Presets and the tool bar

**Edit ▸ Presets ▸ Preset Manager…** shows one library at a time: brushes, swatches, gradients, styles, patterns, custom shapes, crop presets, HDR Toning presets, actions and tool presets. Select several with ⌘ or ⇧ to delete them, move them up or down, or save them with **Save Set…**; drag to reorder. **Load…** adds a file's presets after yours. Photon's own are listed apart: they can be saved to a file, not changed.

**Edit ▸ Presets ▸ Export/Import Presets…** takes any of them to another Mac. Tick what you want and export one `.photonpresets` file, or a folder with a file for each kind (`.abr`, `.grd` and `.ase`, which Photoshop reads, and Photon's format for the rest). Brushes and tool presets take their tips along, and styles, brushes, tool presets and actions the patterns they use. Importing only adds: a preset you have already is skipped, and one that has the name of another of yours goes beside it as “Name 2”. [The file format](presets-format.md) is documented.

**Edit ▸ Toolbar…** (also behind the tool bar's **…**) arranges the tools. Drag them between groups, to a gap for a group of their own, or to **Extra Tools** to put them away: those are behind the **…** and keep their letters unless you tick **Disable Shortcuts for Hidden Toolbar Extras**. The boxes under the lists show or hide the **…**, the colours, Quick Mask and the screen modes at the bottom of the bar. Keep arrangements as sets, or in files with **Save Preset…** and **Load Preset…**; **Restore Defaults** brings Photon's bar back.

## Keyboard shortcuts

**Changing Compose's keys:** Edit ▸ Keyboard Shortcuts… (⌥⇧⌘K) lists every menu command and tool by menu. Click a shortcut, type the new one and press Accept. When the key is in use, the dialog says which command loses it. Menu shortcuts have ⌘ in them or are function keys; a tool has one letter, which its group can share (⇧ goes through them), and holding the letter still borrows the tool. Keys that macOS keeps, such as ⌘Tab, are refused. Save your keys as a set to switch between several; Photon Defaults is always there, and Summarize… writes a list to read or print. Sets are files in `Shortcuts` in Photon's support folder. The menus, tooltips and right-click menus show the new keys as soon as you press OK. Windows with keys of their own (Crop, Select and Mask, Liquify, Camera Raw, text editing) keep them, and so does Photos.

**Hiding menu commands:** Edit ▸ Menus… (⌥⇧⌘M) is the other side of the same dialog. Click the eye beside a command, or a whole submenu, to hide it, and give the ones you use most a colour, which shows as a square in front of the name. Save it as a set to switch between several. A menu that hides something ends with **Show All Menu Items**: pick it and open the menu again to see everything, once. Hidden commands keep their shortcuts, and Edit ▸ Search still finds them.

Photos uses Lightroom Classic's Mac keys and Compose uses Photoshop's. [docs/shortcuts.md](shortcuts.md) lists every one, by mode and area. Two audits say, row by row, what each key does in Photon and where a feature is missing: [docs/shortcuts-audit-lightroom.md](shortcuts-audit-lightroom.md) for Photos and [docs/shortcuts-audit.md](shortcuts-audit.md) for Compose (generated from the shortcut table; `PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable` refreshes it). The mouse and cursor behaviour has its own audits: [docs/photos-mode-interaction-audit.md](photos-mode-interaction-audit.md) and [docs/compose-cursor-audit.md](compose-cursor-audit.md).

## Optional on-device models

Nothing is downloaded unless you ask. Without either model, Select Subject uses Apple Vision and Remove uses Content-Aware fill.

| Model | Used by | Size | Install |
| --- | --- | --- | --- |
| BiRefNet_lite, Core ML (`metaclass/birefnet-lite-coreml`, MIT, pinned to one revision) | Select Subject on the device | about 95 MB | **Settings ▸ AI & Remove ▸ Download**, or `photon-cli install-subject-model` |
| LaMa, Core ML (`mlboydaisuke/LaMa-CoreML`, Apache 2.0) | Remove on the device | about 220 MB | **Settings ▸ AI & Remove**, or `photon-cli install-lama` |

Both download from Hugging Face and are compiled and checked before they're installed in `~/Library/Application Support/Photon/Models`. To use a model you already have, pass its file: `photon-cli install-subject-model MyModel.mlpackage` takes any Core ML segmentation model with one image input and a one-channel mask output, and `photon-cli install-lama LaMa.mlpackage` takes a LaMa conversion.

**Photo ▸ Enhance… (⌃⌥I)** uses two more, which come as PyTorch weights from their authors and are converted to Core ML on your Mac. `scripts/enhance-models/install.sh` downloads them from the authors' GitHub releases (checked against SHA-256), converts them in a temporary Python environment (torch 2.7, coremltools 9; needs `uv` or Python 3.10–3.12) and runs `photon-cli install-enhance-models`. Raw Details needs no model.

| Model | Used by | Download | Install |
| --- | --- | --- | --- |
| SCUNet, `scunet_color_real_psnr` (Kai Zhang et al., [cszn/SCUNet](https://github.com/cszn/SCUNet), Apache 2.0), trained for real camera noise | Enhance ▸ Denoise | 72 MB (Core ML about 36 MB) | `scripts/enhance-models/install.sh`, or `photon-cli install-enhance-models <folder of .mlpackage>` |
| SwinIR-S ×2, `002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2` (Jingyun Liang et al., [JingyunLiang/SwinIR](https://github.com/JingyunLiang/SwinIR), Apache 2.0) | Enhance ▸ Super Resolution | 17 MB (Core ML about 2 MB) | the same |

Enhance writes a new photo beside the original, as Lightroom does: `<name>-Enhanced-NR.dng` (Denoise, which includes Raw Details), `-Enhanced-RD.dng`, `-Enhanced-SR.dng` or `-Enhanced-NR-SR.dng`. RAWs (Bayer and X-Trans, as macOS decodes them) are worked on as scene-referred linear data and saved as a linear DNG (16-bit float) that opens as a RAW again, with the original's develop settings (Denoise sets manual Noise Reduction to 0), rating, label and keywords; Create Stack stacks it with the original, the new photo on top. A JPEG, TIFF, HEIC or PNG takes only Super Resolution and becomes a 16-bit `-Enhanced-SR.tif`. Denoise of a 24-megapixel RAW takes about 20 seconds on an M3 Pro (Neural Engine and GPU together); Super Resolution about a minute.
