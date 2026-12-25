import Foundation
import PhotonCore

/// One operation, as an MCP tool and as a photon-cli subcommand.
public struct Tool: Sendable {
    public let name: String            // MCP name
    public let command: String         // photon-cli subcommand
    public let summary: String
    /// JSON Schema properties (all optional unless listed in `required`).
    public let properties: [String: JSON]
    public let required: [String]
    /// Command-line positionals, in order (the last may take the rest when its type is array).
    public let positionals: [String]
    /// Command-line spellings that differ from the property name (`rect` → `rects`).
    public let aliases: [String: String]
    let run: @Sendable (Arguments) async throws -> ToolOutput

    public var inputSchema: JSON {
        .object(["type": "object", "properties": .object(properties),
                 "required": .array(required.map { .string($0) }), "additionalProperties": false])
    }

    public func call(_ args: JSON) async throws -> ToolOutput {
        let a = try Arguments(args)
        for k in a.raw.keys where properties[k] == nil {
            throw AgentError.badArgument("\(name) has no “\(k)” argument (it takes \(properties.keys.sorted().joined(separator: ", "))).")
        }
        for k in required where !a.has(k) { throw AgentError.badArgument("\(name) needs “\(k)”.") }
        if VideoTools.photosOnly.contains(command), let p = args["photo"]?.string, PhotoScanner.isVideo(VirtualCopy.master(of: Operations.path(p))) {
            throw AgentError.badArgument("\(command) is for photos, and \((p as NSString).lastPathComponent) is a video.")
        }
        try DocFloatTools.check(command, a)
        let out = try await turn(a) { try await run(a) }
        return out.noting(ignored: a.unread)
    }
}

private func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
    var o = extra
    o["type"] = type
    o["description"] = .string(description)
    return .object(o)
}

private let photo = prop("string", "Path to a photo (JPEG, HEIC, PNG, TIFF or camera RAW), or a virtual copy's id (photo.ARW.copy-1). For a RAW+JPEG pair either file works; edits go to the RAW, as in the app.")
private let layerRef = prop(["string", "number"], "Layer index (0 = bottom), id, or unique name.")
private let maskProp = prop(["array", "string", "object"], "Mask as specs combined in order: \(MaskSpec.help). Coordinates are fractions of the photo before crop. Or a full mask object as in get_settings.", ["items": ["type": "string"]])
private let paramsProp = prop(["object", "string"], "Values for the adjustment, merged over its current ones (see list_layer_kinds for each kind's fields), e.g. {\"brightness\": 20} for brightnessContrast or {\"exposure\": 0.5} for develop.")

private let proofProp = prop("string", "Soft proof: srgb, p3, adobe or an ICC output profile's path. Adds softProof.outOfGamutPercent (and with render_preview shows the proofed image).")
private let intentProp = prop("string", "Soft proof rendering intent: relative (default) or perceptual.", ["enum": ["relative", "perceptual"]])

private let getSettingsSummary = "The photo's edit settings (the <photo>.photon.json sidecar) as JSON: light (Basic: tone, presence, white balance, profile, treatment), hsl (HSL / Color, 8 values per property, bands red, orange, yellow, green, aqua, blue, purple, magenta), detail (sharpening, noise reduction), toneCurve, pointColor, colorGrading, calibration, lens (Lens Corrections), effects (post-crop vignette, grain), lensBlur and hdr (once they're used), transform, guides, crop, quarterTurns and layers. Basic's whiteBalance, profile and treatment only appear once they're set."

private let setSettingsSummary = """
Changes edit settings. `patch` is merged into the current settings (objects merge, arrays such as layers are replaced); `set` assigns single values by key or dotted path; `curve` sets tone curve points. Keys:
- Basic: exposure (±5 EV), contrast, highlights, shadows, whites, blacks, temperature, tint (relative), texture, clarity, dehaze, vibrance, saturation (±100); kelvin (2000–50000) and kelvinTint (±150) set a RAW's absolute white balance (light.whiteBalance; null = as shot; JPEGs use temperature/tint; for Auto, As Shot, light-source presets or an eyedropper use auto_white_balance); profile (\(Profiles.all.map(\.id).joined(separator: ", "))) and profileAmount (0–200); monochrome (true/false) and the B&W mix as mix.<band> (±100).
- HSL / Color: hsl.<hue|saturation|luminance>.<band> or saturation.blue (±100).
- Detail: sharpenAmount (or sharpen, 0–150), sharpenRadius (0.5–3), sharpenDetail, sharpenMasking, noiseLuminance (or noise), noiseColor (or colorNoise) (0–100).
- Tone Curve (curve.* = toneCurve.*): highlights, lights, darks, shadows (±100); shadowSplit, midSplit, highlightSplit (0–100, in that order); rgb, red, green, blue point lists via `curve`.
- Point Color: pointColor.swatches.<n>.hueShift, saturationShift, luminanceShift (±100), range (0–100); add swatches with add_color_swatch.
- Color Grading (grading.* = colorGrading.*): shadows, midtones, highlights, global wheels with hue (0–360), saturation (0–100), luminance (±100), e.g. grading.shadows.hue; blending (0–100), balance (±100).
- Calibration: shadowsTint, redHue, redSaturation, greenHue, greenSaturation, blueHue, blueSaturation (±100).
- Lens: lensProfile (true/false, RAW only), profileVignetting (0–200, the profile's vignetting amount: 100 = the profile's own, where the RAW carries the lens's table, as Sony's do), defringe (true/false: Remove Chromatic Aberration), manual defringe purpleAmount and greenAmount (0–20) with the hues they take as purpleHueLow/purpleHueHigh (default 30–70) and greenHueLow/greenHueHigh (40–60) on 0–100 strips, redCyan and blueYellow (±100: resize the red or blue channel, for red, orange or blue edges that widen towards the corners), distortion, vignetting (±100), vignettingMidpoint (0–100).
- Effects: vignette (amount) and vignetteRoundness (±100), vignetteMidpoint, vignetteFeather, vignetteHighlights, grain (amount), grainSize, grainRoughness (0–100).
- Lens Blur (blur.* = lensBlur.*): blur.active, blurAmount and bokehBoost (0–100), bokeh (circle, bubble, blade, ring, catEye), blur.range ({nearEdge, near, far, farEdge}, 0 near to 100 far; null = Subject Focus); lens_blur focuses on a point or area and paints with the Focus and Blur brushes.
- HDR: hdr.enabled (the HDR button), hdrLimit (0–4 stops above SDR white); the look on SDR screens as sdr.brightness, contrast, clarity, highlights, shadows, midtones, whites, saturation (±100).
- Geometry: vertical, horizontal (±100), rotate (degrees clockwise; the slider runs ±10, straightening takes it to ±45), aspect (±50), scale (50–150), offsetX, offsetY (±30); crop x, y, w, h (0–1), ratio; quarterTurns.
- Any dotted path, e.g. layers.0.opacity.
Values out of range are refused before anything is saved.
"""

public enum Tools {
    public static let all: [Tool] = [
        Tool(name: "list_photos", command: "list",
             summary: "Photos in a folder as Photon shows them (RAW+JPEG pairs as one), with whether each has edits and its rating, flag and colour label. The rating, flag, label, kind and text options filter it like Lightroom's Library Filter.",
             properties: ["folder": prop("string", "Folder path.")].merging(RatingTools.listFilters) { a, _ in a },
             required: ["folder"], positionals: ["folder"], aliases: [:], run: RatingTools.list),
        Tool(name: "photo_info", command: "info",
             summary: "Size (file, after 90° turns, and export size after crop), camera details, whether a RAW lens profile is available, layers and the full current settings of one photo.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.info),
        Tool(name: "get_settings", command: "get-settings",
             summary: getSettingsSummary,
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.getSettings),
        Tool(name: "set_settings", command: "set-settings",
             summary: setSettingsSummary,
             properties: [
                "photo": photo,
                "patch": prop(["object", "string"], "Partial settings, e.g. {\"light\": {\"exposure\": 0.3, \"shadows\": 25}, \"hsl\": {\"saturation\": {\"blue\": -30}}, \"detail\": {\"sharpenAmount\": 40}, \"effects\": {\"grainAmount\": 15}, \"crop\": {\"x\": 0.1, \"w\": 0.8}}. HSL bands may be given by name like this or as the full 8-value arrays. transform.vertical is the panel's Vertical with the sign turned round: 40 widens the top."),
                "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}.", ["items": ["type": "string"]]),
                "curve": prop(["array", "object", "string"], "Tone curve points per channel (rgb, red, green, blue), 0–255: \"rgb=0,0;64,50;192,210;255,255\" strings, or {\"rgb\": [[0,0],[64,50],[192,210],[255,255]]}.", ["items": ["type": "string"]]),
                "replace": prop("boolean", "Start from no edits instead of the current settings."),
                "subject_engine": SubjectTools.engineProp,
             ], required: ["photo"], positionals: ["photo", "patch"], aliases: [:], run: Operations.setSettings),
        Tool(name: "reset", command: "reset",
             summary: "Removes all edits from a photo. Its sidecar is deleted, unless it holds snapshots or belongs to a virtual copy: then it stays, with default settings.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.reset),
        Tool(name: "list_layer_kinds", command: "kinds",
             summary: "Adjustment layer kinds with their default params, blend modes and the mask syntax.",
             properties: [:], required: [], positionals: [], aliases: [:], run: Operations.kinds),
        Tool(name: "add_layer", command: "add-layer",
             summary: "Adds an adjustment layer on top (or at `index`), optionally masked: e.g. kind develop with params {\"exposure\": 0.7} and mask [\"subject\"] brightens only the subject; mask [\"linear:0,0,0,0.5\"] grades the sky. Subject and background masks use Select Subject's engine (`subject_engine`, default Photon's setting; see list_subject_engines).",
             properties: [
                "photo": photo, "kind": prop("string", "Layer kind, e.g. develop, brightnessContrast, curves, hueSaturation, blackWhite, gradientMap (list_layer_kinds has all)."),
                "params": paramsProp, "mask": maskProp, "invert_mask": prop("boolean", "Invert the mask."),
                "name": prop("string", "Layer name."), "opacity": prop("number", "0–1."), "blend": prop("string", "Blend mode, e.g. normal, multiply, screen, overlay, softLight, luminosity."),
                "index": prop("integer", "Where to insert (0 = bottom). Default: top."),
                "subject_engine": SubjectTools.engineProp,
             ], required: ["photo", "kind"], positionals: ["photo", "kind"], aliases: [:], run: Operations.addLayer),
        Tool(name: "update_layer", command: "update-layer",
             summary: "Changes a layer: params (merged), mask (replaced), opacity, blend, visibility or name.",
             properties: [
                "photo": photo, "layer": layerRef, "params": paramsProp, "mask": maskProp,
                "invert_mask": prop("boolean", "Invert the mask (with `mask`: the new one)."), "clear_mask": prop("boolean", "Remove the mask."),
                "name": prop("string", "New name."), "opacity": prop("number", "0–1."), "blend": prop("string", "Blend mode."),
                "visible": prop("boolean", "Show or hide the layer."),
                "subject_engine": SubjectTools.engineProp,
             ], required: ["photo", "layer"], positionals: ["photo", "layer"], aliases: [:], run: Operations.updateLayer),
        Tool(name: "remove_layer", command: "remove-layer",
             summary: "Deletes a layer.",
             properties: ["photo": photo, "layer": layerRef], required: ["photo", "layer"], positionals: ["photo", "layer"], aliases: [:],
             run: Operations.removeLayer),
        Tool(name: "auto_white_balance", command: "auto-wb",
             summary: "White balance like the Basic panel: mode auto (default, grey world), asShot, or a light source (\(WhiteBalanceMode.allCases.filter { $0.preset != nil }.map(\.rawValue).joined(separator: ", ")); RAW only), or `point` to make the area there neutral grey (the eyedropper). A RAW gets absolute Kelvin and tint; other photos the relative temperature and tint. Returns the values set.",
             properties: [
                "photo": photo,
                "mode": prop("string", "auto, asShot or a light source (RAW only).", ["enum": .array(WhiteBalanceMode.allCases.filter { $0 != .custom }.map { .string($0.rawValue) })]),
                "point": prop(["array", "string"], "x,y as fractions (0–1) of the edited view, on something that should be neutral.", ["items": ["type": "number"]]),
             ],
             required: ["photo"], positionals: ["photo"], aliases: ["at": "point"], run: Operations.autoWhiteBalance),
        Tool(name: "auto_tone", command: "auto-tone",
             summary: "Sets exposure, contrast, highlights, shadows, whites and blacks automatically (the Basic panel's Auto) and returns them. White balance, presence and colour stay as they are.",
             properties: ["photo": photo, "only": prop(["array", "string"], "Just some of them, e.g. [\"whites\", \"blacks\"] (Lightroom's ⇧-double-click on a slider's name).", ["items": ["type": "string"]])],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.autoTone),
        Tool(name: "histogram", command: "histogram",
             summary: "How the photo's tones are spread, to judge exposure and clipping: highlight and shadow clipping (percent of pixels at pure white or black in any channel; crushedShadows = near-black in all channels), luminance percentiles and means in display values 0–255, mean RGB (a colour cast shows as unequal means on neutral scenes) and 16 luminance buckets (percent of pixels, dark to bright). A photo edited in HDR also gets how much is brighter than SDR white, and by how many stops.",
             properties: ["photo": photo, "view": prop("string", "edited (default) or original.", ["enum": ["edited", "original"]]),
                          "proof": proofProp, "intent": intentProp],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.histogram),
        Tool(name: "list_presets", command: "presets",
             summary: "Develop presets: the user's own and Photon's built-ins, with the groups each one sets (\(PresetGroup.allCases.map(\.rawValue).joined(separator: ", "))) and their values. With a photo, says which presets it already wears.",
             properties: ["photo": prop("string", "Optional photo, to mark the presets applied to it.")],
             required: [], positionals: ["photo"], aliases: [:], run: Operations.listPresets),
        Tool(name: "apply_preset", command: "apply-preset",
             summary: "Applies a preset by name or id: only its groups change; crop, transform and rotation never do.",
             properties: ["photo": photo, "preset": prop("string", "Preset name (any case) or id."), "subject_engine": SubjectTools.engineProp],
             required: ["photo", "preset"], positionals: ["photo", "preset"], aliases: [:], run: Operations.applyPreset),
        Tool(name: "save_preset", command: "save-preset",
             summary: "Saves the photo's current settings as a user preset, carrying only the chosen groups (by default the look: \(PresetGroup.allCases.filter(PresetGroup.defaultSelection.contains).map(\.rawValue).joined(separator: ", ")); photo-specific groups such as whiteBalance, exposure and layers are opt-in).",
             properties: [
                "photo": photo, "name": prop("string", "Preset name (not a built-in's)."),
                "groups": prop(["array", "string"], "Groups to include: \(PresetGroup.allCases.map(\.rawValue).joined(separator: ", ")). Default: \(PresetGroup.allCases.filter(PresetGroup.defaultSelection.contains).map(\.rawValue).joined(separator: ", ")).", ["items": ["type": "string"]]),
                "replace": prop("boolean", "Overwrite a user preset with the same name."),
                "folder": prop("string", "The Presets panel group to file it in (Lightroom's preset folders; made if new). Default: User Presets, or the replaced preset's group."),
             ], required: ["photo", "name"], positionals: ["photo", "name"], aliases: ["group": "groups"], run: Operations.savePreset),
        Tool(name: "delete_preset", command: "delete-preset",
             summary: "Deletes a user preset (built-in presets can't be deleted).",
             properties: ["preset": prop("string", "Preset name (any case) or id.")],
             required: ["preset"], positionals: ["preset"], aliases: [:], run: Operations.deletePreset),
        Tool(name: "add_color_swatch", command: "add-swatch",
             summary: "Adds a Point Color swatch: picks the colour at `point` on the edited view (or takes `color`) and shifts colours near it. Up to 8 swatches; change one later with set_settings pointColor.swatches.<n>.hueShift etc.",
             properties: [
                "photo": photo,
                "point": prop(["array", "string"], "x,y as fractions (0–1) of the edited view, on the colour to change.", ["items": ["type": "number"]]),
                "color": prop(["array", "string"], "Or the colour itself: r,g,b, each 0–1.", ["items": ["type": "number"]]),
                "hue_shift": prop("number", "−100…100."), "saturation_shift": prop("number", "−100…100."),
                "luminance_shift": prop("number", "−100…100."), "range": prop("number", "0…100: how far from the colour the change reaches (default 50)."),
             ], required: ["photo"], positionals: ["photo"], aliases: ["at": "point"], run: Operations.addColorSwatch),
        Tool(name: "remove_color_swatch", command: "remove-swatch",
             summary: "Removes a Point Color swatch by index or id.",
             properties: ["photo": photo, "swatch": prop(["string", "number"], "Swatch index (0 = first) or id.")],
             required: ["photo", "swatch"], positionals: ["photo", "swatch"], aliases: [:], run: Operations.removeColorSwatch),
        Tool(name: "detect_people", command: "people",
             summary: "Finds the people on the photo, left to right, with their boxes and whether a face was found. The index is what a people mask uses, e.g. people:0:face+hair.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.detectPeople),
        Tool(name: "list_copies", command: "copies",
             summary: "The photo and its virtual copies (independent sets of edits for one image, like Lightroom's). A copy is named by its id, e.g. photo.ARW.copy-1, which every other tool accepts as `photo`.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.listCopies),
        Tool(name: "create_copy", command: "create-copy",
             summary: "Makes a virtual copy of the photo, starting from this version's current settings (default) or from no edits. Returns the copy's id to use as `photo`.",
             properties: ["photo": photo, "from": prop("string", "current (default) or original.", ["enum": ["current", "original"]])],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.createCopy),
        Tool(name: "remove_copy", command: "remove-copy",
             summary: "Removes a virtual copy (its sidecar goes to the Trash). The photo itself and its other versions aren't touched.",
             properties: ["photo": prop("string", "The copy's id, e.g. photo.ARW.copy-2.")],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.removeCopy),
        Tool(name: "list_snapshots", command: "snapshots",
             summary: "The photo's snapshots (named versions of all its settings, saved in its sidecar), oldest first, with whether each matches the current settings.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.listSnapshots),
        Tool(name: "create_snapshot", command: "create-snapshot",
             summary: "Saves the photo's current settings as a snapshot (named with the date and time unless `name` is given).",
             properties: ["photo": photo, "name": prop("string", "Snapshot name.")],
             required: ["photo"], positionals: ["photo", "name"], aliases: [:], run: Operations.createSnapshot),
        Tool(name: "apply_snapshot", command: "apply-snapshot",
             summary: "Puts a snapshot's settings on the photo (the snapshot itself stays).",
             properties: ["photo": photo, "snapshot": prop(["string", "number"], "Snapshot index, id or name.")],
             required: ["photo", "snapshot"], positionals: ["photo", "snapshot"], aliases: [:], run: Operations.applySnapshot),
        Tool(name: "delete_snapshot", command: "delete-snapshot",
             summary: "Deletes a snapshot.",
             properties: ["photo": photo, "snapshot": prop(["string", "number"], "Snapshot index, id or name.")],
             required: ["photo", "snapshot"], positionals: ["photo", "snapshot"], aliases: [:], run: Operations.deleteSnapshot),
        Tool(name: "straighten", command: "straighten",
             summary: "Upright with guides: give lines along edges that should end up straight (verticals of buildings, the horizon) and Photon solves rotate, vertical and horizontal perspective. Read guide coordinates off render_preview with view \"guides\" (the whole photo, upright, before transform and crop), where saved guides are drawn in red. Two or more vertical guides correct converging verticals.",
             properties: [
                "photo": photo,
                "guides": prop(["array", "string"], "Guides as [x1, y1, x2, y2], in fractions (0–1) of the guides view unless units is pixels.", ["items": ["type": ["array", "string"]]]),
                "units": prop("string", "fraction (default) or pixels (of the working size from photo_info).", ["enum": ["fraction", "pixels"]]),
                "replace_guides": prop("boolean", "Replace the saved guides instead of adding to them."),
             ], required: ["photo"], positionals: ["photo"], aliases: ["guide": "guides"], run: Operations.straighten),
        Tool(name: "rotate", command: "rotate",
             summary: "Turns the photo 90° (Transform and crop start over; guides turn with it).",
             properties: ["photo": photo, "direction": prop("string", "cw or ccw.", ["enum": ["cw", "ccw", "right", "left"]])],
             required: ["photo", "direction"], positionals: ["photo", "direction"], aliases: [:], run: Operations.rotate),
        Tool(name: "list_engines", command: "engines",
             summary: "Remove engines ready on this Mac: content-aware (built in), lama-local (after `photon-cli install-lama`), and cloud engines turned on in Photon's settings.",
             properties: [:], required: [], positionals: [], aliases: [:], run: Operations.engines),
        Tool(name: "remove_object", command: "remove",
             summary: "Removes what's inside the given areas (Photoshop's Remove / Generative Fill). The fill is saved as a Retouch layer, so it stays editable in the app. Areas are fractions (0–1) of the edited view (what render_preview shows). Cover the object with a little margin.",
             properties: [
                "photo": photo,
                "rects": prop(["array", "string"], "Rectangles [x, y, w, h], fractions of the edited view.", ["items": ["type": ["array", "string"]]]),
                "strokes": prop("array", "Brush strokes: {points: [[x, y], …], size (diameter as a fraction of the view's width), hardness (0–1, default 1)}.", ["items": ["type": "object"]]),
                "engine": prop("string", "Engine id from list_engines. Default content-aware."),
                "prompt": prop("string", "What to put there instead (cloud engines only). Blank = just remove."),
                "layer": prop(["string", "number"], "An existing Retouch layer to add the fill to. Default: a new \"Remove\" layer on top."),
             ], required: ["photo"], positionals: ["photo"], aliases: ["rect": "rects", "stroke": "strokes"], run: Operations.remove),
        Tool(name: "render_preview", command: "render",
             summary: "Renders the photo so you can see it. view edited = with all edits (default; a photo edited in HDR as SDR screens show it); original = no edits; hdr = Visualize HDR (what's brighter than SDR white in colour: up to 1 stop cyan, 2 blue, 3 purple, 4 magenta); guides = the whole photo upright, with lens corrections but before transform, crop and layers, with saved guides drawn. The result includes histogram stats for the edited and original views.",
             properties: [
                "photo": photo, "view": prop("string", "edited, original, guides or hdr.", ["enum": ["edited", "original", "guides", "hdr"]]),
                "long_edge": prop("integer", "Longest side in pixels (default 1024)."), "format": prop("string", "jpeg (default) or png."),
                "quality": prop("integer", "JPEG quality 1–100 (default 85)."), "out": prop("string", "Also save the image to this path."),
                "proof": proofProp, "intent": intentProp,
                "gamut_warning": prop("boolean", "With proof: paint out-of-gamut colours magenta in the image."),
             ], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.render),
        Tool(name: "export", command: "export",
             summary: "Exports photos and video clips with their edits at full quality, like the app's Export (clips: trimmed, with their sound; see video and video_quality). Default folder: Exports inside the photos' folder.",
             properties: [
                "paths": prop(["array", "string"], "Photos and/or folders.", ["items": ["type": "string"]]),
                "folder": prop("string", "A folder to export (same as listing it in paths)."),
                "format": prop("string", "jpeg (default), heic, avif, png or tiff."), "quality": prop("integer", "1–100 (default 90)."),
                "long_edge": prop("integer", "Resize so the longest side is this many pixels."),
                "preset": prop(["array", "string"], "Export presets by name, several at once: each exports with its own settings into its own folder (list them with export-presets). Other settings given here go over theirs.", ["items": ["type": "string"]]),
                "watermark": prop("string", "PNG to place in the corner."), "strip_location": prop("boolean", "Remove GPS data."),
                "suffix": prop("string", "Added to file names."), "out": prop("string", "Destination folder."),
             ].merging(ExportArguments.photos) { x, _ in x }.merging(ExportArguments.common) { x, _ in x }.merging(ExportArguments.watermark) { x, _ in x }, required: [], positionals: ["paths"], aliases: [:], run: Operations.export),
    ] + DocTools.all + DocStyleTools.all
        + DocFilterTools.all   // smart filters
        + DocLensProfileTools.all   // lens correction profiles
        + DocLiquifyTools.all  // liquify
        + DocPixelBrushTools.all   // Blur / Sharpen / Smudge / Mixer Brush
        + RatingTools.all      // ratings, flags, colour labels
        + PhotoMergeTools.all  // Photo Merge: HDR, Panorama, HDR Panorama
        + VideoTools.all       // clips: info, trim, poster frame, Capture Frame
        + StackTools.all       // auto-stack, HDR on many stacks
        + ExportPresetTools.all    // export presets
        + KeywordTools.all         // Lightroom's Keyword List
        + KeywordSetTools.all      // keyword sets, the keyword shortcut
        + LibraryExtrasTools.all   // keywords, Quick Collection, stacks
        + ImportTools.all      // import: list a card's photos, copy them (RAW only by default)
        + TetherTools.all      // tethered capture, a watched folder, metadata presets
        + FolderSyncTools.all  // sync through a folder
        + LightroomCatalogTools.all   // lightroom-catalog: list, inspect, import a .lrcat
        + DocPatternTools.all   // patterns and smart objects
        + DocRefineTools.all    // select and mask: doc refine-mask
        + DocWarpTools.all      // warp
        + DocLinkTools.all      // track 3: link layers
        + DocRasterizeTools.all // track 3: Layer ▸ Rasterize
        + DocShapeTools.all     // track 3: custom shapes
        + DocPuppetWarpTools.all   // track 3: Edit ▸ Puppet Warp
        + DocPerspectiveWarpTools.all   // Edit ▸ Perspective Warp
        + DocPSDTools.all       // PSD export and import
        + DocActionTools.all    // actions
        + DocBlendTools.all     // blend modes
        + ResetGroupTools.all   // Develop group resets (Reset Tone…)
        + TargetedAdjustTools.all   // the Targeted Adjustment Tool
        + SubjectTools.all      // Select Subject engines (cloud / device)
        + BeforeTools.all       // the Before state (Copy After's Settings to Before, swap)
        + PresetGroupTools.all  // preset groups (folders): new, rename, delete, move, show / hide
        + SortTools.all         // View ▸ Sort and User Order (custom order)
        + CollectionTools.all   // collections, smart collections, collection sets
        + PublishTools.all      // Publish Services
        + DocProfileTools.all   // Convert to Profile / Assign Profile
        + DocModeTools.all      // Image ▸ Mode ▸ 8 / 16 / 32 Bits/Channel
        + DocHDRProTools.all    // Merge to HDR Pro, HDR Toning presets
        + DocFloatTools.all     // HDR Toning, 32-bit Preview Options
        + DocSpecialModeTools.all   // Color Table
        + DocPixelsTools.all    // moving selected pixels, Fade
        + DocArtboardTools.all  // artboards and slices
        + DocContactSheetTools.all
        + DocStraightenTools.all + DocStackTools.all + DocScriptTools.all + DocAutomateTools.all
        + DocVariablesTools.all     // Image ▸ Variables
        + DocTrapTools.all          // Image ▸ Trap
        + DocExportFilesTools.all   // File ▸ Export, Generate, Package and Import
        + DocMeasurementTools.all   // Image ▸ Analysis
        + DocAutoAlignTools.all     // Edit ▸ Auto-Align Layers
        + DocAutoBlendTools.all     // Edit ▸ Auto-Blend Layers
        + DocLoadStackTools.all     // File ▸ Scripts ▸ Load Files into Stack
        + DocPhotomergeTools.all    // File ▸ Automate ▸ Photomerge
        + DocLayerCompTools.all
        + LocationTools.all     // Lightroom's Map: locations, tracklogs, saved locations
        + SlideshowTools.all    // Lightroom's Slideshow
        + PrintTools.all        // and Print
        + WebTools.all          // and Web
        + BookTools.all         // and Book
        + DocFrameTools.all    // the Frame tool
        + DocNoteTools.all     // notes and counts
        + DocVanishingPointTools.all  // Filter ▸ Vanishing Point
        + DocSaveForWebTools.all  // Save for Web (Legacy): GIF, JPEG, PNG-8, PNG-24
        + DocContentAwareTools.all  // Edit ▸ Content-Aware Fill
        + DocGenerativeTools.all    // Edit ▸ Generative Fill, Generate Image, a Generative Layer's variations
        + DocLayerCodeTools.all // Copy CSS, Copy SVG, Mask All Objects
        + DocColorTools.all     // Color Lookup, Shadows/Highlights, Replace / Match Color, Equalize, Sky Replacement
        + UprightTools.all      // Transform's Upright: Auto, Level, Vertical, Full
        + PeopleTools.all       // Library ▸ People: faces, names and regions
        + CleanupTools.all      // Remove ▸ Distraction Removal: dust, people, reflections; Visualize Spots
        + SyncTools.all         // Auto Sync
        + LensBlurTools.all    // Develop's Lens Blur, its depth model
        + HDRTools.all         // HDR editing
        + MetadataFileTools.all // Metadata ▸ Save Metadata to File, Read Metadata from File
        + EnhanceTools.all      // Photo ▸ Enhance… (Denoise, Raw Details, Super Resolution)
        + ExternalEditTools.all // Photo ▸ Edit In, Settings ▸ External Editing
        + PlugInTools.all       // Filter ▸ Plug-ins…
        + NeuralTools.all       // Filter ▸ Neural Filters…
        + ShortcutTools.all    // Edit ▸ Keyboard Shortcuts…
        + PresetExchangeTools.all // Edit ▸ Presets, Menus… and Toolbar…
        + SwatchTools.all      // Window ▸ Swatches
        + BrushTools.all       // Window ▸ Brushes, the Background and Magic Erasers
        + ParityTools.all       // what the app had and these didn't (docs/cli-parity.md)

    /// Command-line spellings that MCP doesn't list (photon-cli doc move-layer, doc group…).
    public static let commandOnly: [Tool] = DocTools.commandOnly

    public static func named(_ name: String) -> Tool? { all.first { $0.name == name } }
    public static func command(_ name: String) -> Tool? { (all + commandOnly).first { $0.command == name } }

    /// Runs a tool by MCP name.
    public static func call(_ name: String, _ args: JSON) async throws -> ToolOutput {
        guard let t = named(name) else { throw AgentError.notFound("No tool “\(name)”.") }
        return try await t.call(args)
    }
}
