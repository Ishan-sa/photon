import Foundation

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
        return try await run(a)
    }
}

private func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
    var o = extra
    o["type"] = type
    o["description"] = .string(description)
    return .object(o)
}

private let photo = prop("string", "Path to a photo (JPEG, HEIC, PNG, TIFF or camera RAW). For a RAW+JPEG pair either file works; edits go to the RAW, as in the app.")
private let layerRef = prop(["string", "number"], "Layer index (0 = bottom), id, or unique name.")
private let maskProp = prop(["array", "string", "object"], "Mask as specs combined in order: \(MaskSpec.help). Coordinates are fractions of the photo before crop. Or a full mask object as in get_settings.", ["items": ["type": "string"]])
private let paramsProp = prop(["object", "string"], "Values for the adjustment, merged over its current ones (see list_layer_kinds for each kind's fields), e.g. {\"brightness\": 20} for brightnessContrast or {\"exposure\": 0.5} for develop.")

public enum Tools {
    public static let all: [Tool] = [
        Tool(name: "list_photos", command: "list",
             summary: "Photos in a folder as Photon shows them (RAW+JPEG pairs as one), with whether each has edits.",
             properties: ["folder": prop("string", "Folder path.")], required: ["folder"], positionals: ["folder"], aliases: [:],
             run: Operations.list),
        Tool(name: "photo_info", command: "info",
             summary: "Size (file, after 90° turns, and export size after crop), camera details, whether a RAW lens profile is available, layers and the full current settings of one photo.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.info),
        Tool(name: "get_settings", command: "get-settings",
             summary: "The photo's edit settings (the <photo>.photon.json sidecar) as JSON: light (Basic, including presence: texture, clarity, dehaze), hsl (HSL / Color mixer: hue, saturation and luminance, 8 values each, one per band red, orange, yellow, green, aqua, blue, purple, magenta), detail (sharpening and noise reduction), lens (Lens Corrections), effects (post-crop vignette and grain), transform, guides, crop, quarterTurns and layers.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.getSettings),
        Tool(name: "set_settings", command: "set-settings",
             summary: "Changes edit settings. `patch` is merged into the current settings (objects merge, arrays such as layers are replaced); `set` assigns single values by key or dotted path. Keys: light exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, texture, clarity, dehaze, vibrance, saturation; HSL / Color as hsl.<hue|saturation|luminance>.<band> or just saturation.blue, bands red, orange, yellow, green, aqua, blue, purple, magenta; detail sharpenAmount (or sharpen), sharpenRadius, sharpenDetail, sharpenMasking, noiseLuminance (or noise), noiseColor (or colorNoise); lens profile (or lensProfile; true/false, RAW only, photo_info says if supported), removeChromaticAberration (or defringe; true/false), distortion, vignetting, vignettingMidpoint; effects vignetteAmount (or vignette), vignetteMidpoint, vignetteRoundness, vignetteFeather, vignetteHighlights, grainAmount (or grain), grainSize, grainRoughness; transform vertical, horizontal, rotate, aspect, scale, offsetX, offsetY; crop x, y, w, h, ratio; quarterTurns; any dotted path (layers.0.opacity). Ranges: exposure ±5 EV, other light values and HSL ±100, sharpenAmount 0–150, sharpenRadius 0.5–3, other detail values 0–100, distortion, vignetting, vignetteAmount and vignetteRoundness ±100, the other lens and effects values 0–100, rotate ±10°, vertical/horizontal ±100, crop values 0–1.",
             properties: [
                "photo": photo,
                "patch": prop(["object", "string"], "Partial settings, e.g. {\"light\": {\"exposure\": 0.3, \"shadows\": 25}, \"hsl\": {\"saturation\": {\"blue\": -30}}, \"detail\": {\"sharpenAmount\": 40}, \"effects\": {\"grainAmount\": 15}, \"crop\": {\"x\": 0.1, \"w\": 0.8}}. HSL bands may be given by name like this or as the full 8-value arrays."),
                "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}.", ["items": ["type": "string"]]),
                "replace": prop("boolean", "Start from no edits instead of the current settings."),
             ], required: ["photo"], positionals: ["photo", "patch"], aliases: [:], run: Operations.setSettings),
        Tool(name: "reset", command: "reset",
             summary: "Removes all edits from a photo (deletes its sidecar).",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.reset),
        Tool(name: "list_layer_kinds", command: "kinds",
             summary: "Adjustment layer kinds with their default params, blend modes and the mask syntax.",
             properties: [:], required: [], positionals: [], aliases: [:], run: Operations.kinds),
        Tool(name: "add_layer", command: "add-layer",
             summary: "Adds an adjustment layer on top (or at `index`), optionally masked: e.g. kind develop with params {\"exposure\": 0.7} and mask [\"subject\"] brightens only the subject; mask [\"linear:0,0,0,0.5\"] grades the sky.",
             properties: [
                "photo": photo, "kind": prop("string", "Layer kind, e.g. develop, brightnessContrast, curves, hueSaturation, blackWhite, gradientMap (list_layer_kinds has all)."),
                "params": paramsProp, "mask": maskProp, "invert_mask": prop("boolean", "Invert the mask."),
                "name": prop("string", "Layer name."), "opacity": prop("number", "0–1."), "blend": prop("string", "Blend mode, e.g. normal, multiply, screen, overlay, softLight, luminosity."),
                "index": prop("integer", "Where to insert (0 = bottom). Default: top."),
             ], required: ["photo", "kind"], positionals: ["photo", "kind"], aliases: [:], run: Operations.addLayer),
        Tool(name: "update_layer", command: "update-layer",
             summary: "Changes a layer: params (merged), mask (replaced), opacity, blend, visibility or name.",
             properties: [
                "photo": photo, "layer": layerRef, "params": paramsProp, "mask": maskProp,
                "invert_mask": prop("boolean", "Invert the mask (with `mask`: the new one)."), "clear_mask": prop("boolean", "Remove the mask."),
                "name": prop("string", "New name."), "opacity": prop("number", "0–1."), "blend": prop("string", "Blend mode."),
                "visible": prop("boolean", "Show or hide the layer."),
             ], required: ["photo", "layer"], positionals: ["photo", "layer"], aliases: [:], run: Operations.updateLayer),
        Tool(name: "remove_layer", command: "remove-layer",
             summary: "Deletes a layer.",
             properties: ["photo": photo, "layer": layerRef], required: ["photo", "layer"], positionals: ["photo", "layer"], aliases: [:],
             run: Operations.removeLayer),
        Tool(name: "auto_white_balance", command: "auto-wb",
             summary: "Sets temperature and tint automatically (grey world), or so the area at `point` becomes neutral grey (the eyedropper).",
             properties: ["photo": photo, "point": prop(["array", "string"], "x,y as fractions (0–1) of the edited view, on something that should be neutral.", ["items": ["type": "number"]])],
             required: ["photo"], positionals: ["photo"], aliases: ["at": "point"], run: Operations.autoWhiteBalance),
        Tool(name: "auto_tone", command: "auto-tone",
             summary: "Sets exposure, contrast, highlights, shadows, whites and blacks automatically (the Basic panel's Auto) and returns them. White balance, presence and colour stay as they are.",
             properties: ["photo": photo], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.autoTone),
        Tool(name: "histogram", command: "histogram",
             summary: "How the photo's tones are spread, to judge exposure and clipping: highlight and shadow clipping (percent of pixels at pure white or black in any channel; crushedShadows = near-black in all channels), luminance percentiles and means in display values 0–255, mean RGB (a colour cast shows as unequal means on neutral scenes) and 16 luminance buckets (percent of pixels, dark to bright).",
             properties: ["photo": photo, "view": prop("string", "edited (default) or original.", ["enum": ["edited", "original"]])],
             required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.histogram),
        Tool(name: "list_presets", command: "presets",
             summary: "Develop presets: the user's own and Photon's built-ins, with the groups each one sets (whiteBalance, exposure, light, hsl, detail, lens, effects, layers) and their values. With a photo, says which presets it already wears.",
             properties: ["photo": prop("string", "Optional photo, to mark the presets applied to it.")],
             required: [], positionals: ["photo"], aliases: [:], run: Operations.listPresets),
        Tool(name: "apply_preset", command: "apply-preset",
             summary: "Applies a preset by name or id: only its groups change; crop, transform and rotation never do.",
             properties: ["photo": photo, "preset": prop("string", "Preset name (any case) or id.")],
             required: ["photo", "preset"], positionals: ["photo", "preset"], aliases: [:], run: Operations.applyPreset),
        Tool(name: "save_preset", command: "save-preset",
             summary: "Saves the photo's current settings as a user preset, carrying only the chosen groups (default light, hsl, detail, lens, effects; whiteBalance, exposure and layers are photo-specific and opt-in).",
             properties: [
                "photo": photo, "name": prop("string", "Preset name (not a built-in's)."),
                "groups": prop(["array", "string"], "Groups to include: whiteBalance, exposure, light, hsl, detail, lens, effects, layers.", ["items": ["type": "string"]]),
                "replace": prop("boolean", "Overwrite a user preset with the same name."),
             ], required: ["photo", "name"], positionals: ["photo", "name"], aliases: ["group": "groups"], run: Operations.savePreset),
        Tool(name: "delete_preset", command: "delete-preset",
             summary: "Deletes a user preset (built-in presets can't be deleted).",
             properties: ["preset": prop("string", "Preset name (any case) or id.")],
             required: ["preset"], positionals: ["preset"], aliases: [:], run: Operations.deletePreset),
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
             summary: "Renders the photo so you can see it. view edited = with all edits (default); original = no edits; guides = the whole photo upright, with lens corrections but before transform, crop and layers, with saved guides drawn. The result includes histogram stats for the edited and original views.",
             properties: [
                "photo": photo, "view": prop("string", "edited, original or guides.", ["enum": ["edited", "original", "guides"]]),
                "long_edge": prop("integer", "Longest side in pixels (default 1024)."), "format": prop("string", "jpeg (default) or png."),
                "quality": prop("integer", "JPEG quality 1–100 (default 85)."), "out": prop("string", "Also save the image to this path."),
             ], required: ["photo"], positionals: ["photo"], aliases: [:], run: Operations.render),
        Tool(name: "export", command: "export",
             summary: "Exports photos with their edits at full quality, like the app's Export. Default folder: Exports inside the photos' folder.",
             properties: [
                "paths": prop(["array", "string"], "Photos and/or folders.", ["items": ["type": "string"]]),
                "folder": prop("string", "A folder to export (same as listing it in paths)."),
                "format": prop("string", "jpeg (default), heic, png or tiff."), "quality": prop("integer", "1–100 (default 90)."),
                "long_edge": prop("integer", "Resize so the longest side is this many pixels."), "max_kb": prop("integer", "Keep each file under this size."),
                "watermark": prop("string", "PNG to place in the corner."), "strip_location": prop("boolean", "Remove GPS data."),
                "suffix": prop("string", "Added to file names."), "out": prop("string", "Destination folder."),
             ], required: [], positionals: ["paths"], aliases: [:], run: Operations.export),
    ]

    public static func named(_ name: String) -> Tool? { all.first { $0.name == name } }
    public static func command(_ name: String) -> Tool? { all.first { $0.command == name } }

    /// Runs a tool by MCP name.
    public static func call(_ name: String, _ args: JSON) async throws -> ToolOutput {
        guard let t = named(name) else { throw AgentError.notFound("No tool “\(name)”.") }
        return try await t.call(args)
    }
}
