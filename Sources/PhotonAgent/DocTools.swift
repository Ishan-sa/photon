import Foundation
import PhotonCore

/// The `photon_doc_*` MCP tools and their `photon-cli doc …` commands, for Photoshop-mode documents.
enum DocTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let doc = prop("string", "Path to a Photon document (a .photon package).")
    static let layer = prop("string", "A layer: its id, exact name, or #n in Layers-panel order (#1 = top row; a group's children follow it). doc info lists them.")
    static let layers = prop(["array", "string"], "Layers by id, exact name or #n (top = #1).", ["items": ["type": "string"]])

    static let addLayerSummary = """
    Adds a layer to a document, on top (or above a layer, below a layer as Photoshop's ⌘-click on New Layer does, or at the top of a group). One of: image (a photo or image file, embedded as a smart object fitted inside the canvas, with its Photon edits), adjustment (a kind from list_layer_kinds, with params), fill (a solid colour #rrggbb), gradient (a Gradient fill layer: colours, with style, angle, scale % and reverse), pattern (a Pattern fill layer: a pattern name from doc patterns or an image file, with scale % and angle), paint (an empty pixel layer), group, text (point text with font, size in pt, color and at = its top-left corner, centred by default; or paragraph text in box x,y,w,h with align) or shape (rect|ellipse|triangle|polygon|line:x,y,w,h in canvas px, a live shape: fill #rrggbb or none (default black), stroke #rrggbb,width[,inside|center|outside], radius for rounded rectangles and triangles, sides for polygons, weight for lines; a line runs from x,y to x+w,y+h).
    """
    static let setSummary = """
    Changes a document layer with key=value pairs: text.content, text.<character setting> for the whole text: \(DocTypeTools.characterHelp) (doc type style does part of it), text.orientation (horizontal, vertical), text.antiAlias (none, sharp, crisp, strong, smooth), the Paragraph panel settings text.align (left, center, right, justify, justifyCenter, justifyRight, justifyAll) / text.indentLeft / text.indentRight / text.indentFirst / text.spaceBefore / text.spaceAfter (pt) / text.hyphenate for every paragraph, or text.paragraph.<n>.<key> for one paragraph (n from 1; each return starts a paragraph, as in Photoshop; doc info lists them) (text layers), shape.fill / shape.stroke / shape.radius (shape layers), name, visible (or hidden), opacity and fill (0–1 or 50%; in Color Burn, Linear Burn, Color Dodge, Linear Dodge, Vivid Light, Linear Light, Hard Mix and Difference Fill works inside the blend formula, as in Photoshop), Blending Options ▸ Advanced Blending: channels (letters of rgb, e.g. channels=rg leaves blue out), knockout (none, shallow, deep), blend-interior, blend-clipped, transparency-shapes, mask-hides-effects and vector-mask-hides-effects (on/off; also as blending.<option>), blend (\(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")); passThrough for groups), clipped (clipping mask to the layer below), transform.x / transform.y (centre, canvas px), transform.scaleX / scaleY (1 = 100%, negative flips), transform.rotation (degrees clockwise), locks.position / transparency / pixels / all, colorLabel, isBackground, mask.enabled / linked / feather (px) / density / invert, vectorMask.enabled / invert / feather / density, passThrough and collapsed (groups), color (fill layers, #rrggbb), \(DocTypeTools.gradientHelp), pattern=<name> / pattern.scale / pattern.angle (fill layers), params.<field> (adjustment layers, as in list_layer_kinds) and develop.<setting> for image layers: the photo's own Camera Raw settings with the same keys as set_settings (develop.exposure, develop.light.contrast, develop.saturation.blue, develop.crop.w…).
    """
    static let maskSummary = """
    A layer's mask. A new mask: reveal (white), hide (black), selection:<shape> (reveal inside a canvas-px shape, like Add Mask with a selection: \(PathSpec.help), or any other selection doc selection takes, e.g. selection:saved:Sky; prefix - to subtract, & to intersect), or specs combined in order: \(MaskSpec.help). Spec coordinates are fractions (0–1) of the layer's own content before its transform (linked, the default: the mask moves with the layer), or of the canvas when unlinked. Subject and background run Select Subject's engine (subject_engine, default Photon's setting: Cloud or Device, with the same fallback to the device and Apple Vision as the app, and a subjectNote saying why); a cloud or model result is frozen into the document with its recipe (the app's Recompute runs it again), while Apple Vision's and the other AI masks (sky, people, object) stay recipes Vision works out when the document renders. subject_engine with no new spec runs the mask's subject items again with that engine. Then, or on the existing mask: enable / disable (Photoshop's shift-click), link / unlink (the mask stays where it is on the canvas and from then on moves with the layer, or stays put), invert, density=0.5, feather=4 (px), apply (bakes it into a pixel layer, as Apply Layer Mask) or delete.
    """

    /// Listed in MCP's tools/list (and photon-cli doc <command>).
    static let all: [Tool] = [
        Tool(name: "photon_doc_new", command: "doc new",
             summary: "Makes a Compose document (a .photon package): blank with width × height px (or a preset: \(DocumentPreset.all.map(\.name).joined(separator: ", "))) and a background (white, black, transparent or #rrggbb, which becomes a locked Background layer), or from a photo, whose current Photon edits come along and whose document sits beside it.",
             properties: [
                "doc": prop("string", "Where to save the new document (.photon is added if missing). Optional with “from”: then it goes beside the photo."),
                "width": prop("integer", "Canvas width, px."), "height": prop("integer", "Canvas height, px."),
                "background": prop("string", "white (default), black, transparent or #rrggbb."),
                "ppi": prop("number", "Resolution (default 300)."), "preset": prop("string", "A document preset by name."),
                "color_space": prop("string", "sRGB (default), displayP3, adobeRGB or proPhotoRGB. With “from”: the document's profile (Lightroom's External Editing Color Space; default the photo's own, Display P3 for a raw). grayGamma22 and grayGamma18 make a Grayscale document; lab a Lab one; cmyk (the working space) or an installed CMYK profile's name a CMYK one."),
                "mode": prop("string", "New Document's Color Mode: rgb (default), grayscale (Gray Gamma 2.2 unless color_space says otherwise), cmyk (the working CMYK space unless color_space names a profile) or lab.", ["enum": ["rgb", "grayscale", "cmyk", "lab"]]),
                "bits": prop("integer", "Bits per channel, 8 (default), 16 or 32 (Photoshop's Image ▸ Mode; with “from”, Lightroom's External Editing Bit Depth, and OpenEXR, Radiance, PFM and floating-point TIFF files open at 32 by themselves).", ["enum": [8, 16, 32]]),
                "from": prop("string", "A photo to open as a document (its edits apply; the photo becomes the Background). A CMYK TIFF or JPEG without edits makes a CMYK document with its inks as they are."),
                "smart_object": prop("boolean", "With “from”: File ▸ Open as Smart Object…: the picture is the document's one layer, a smart object whose edits stay changeable. Takes a PSD or PSB too."),
                "replace": prop("boolean", "Start over if the document exists (the old one goes to the Trash)."),
                "artboards": prop("boolean", "Photoshop's Artboards checkbox: the document is one artboard, Artboard 1, holding an empty Layer 1; the background becomes the artboard's colour."),
             ], required: [], positionals: ["doc"], aliases: [:], run: DocOperations.new),
        Tool(name: "photon_doc_info", command: "doc info",
             summary: "A document's canvas and its layer tree as JSON, top first: id, #index, name, kind, visibility, opacity, fill, blend, clipping, locks, mask summary, transform and bounds (canvas px), Blend If and Advanced Blending (blending: channels, knockout, the checkboxes) when they differ from Photoshop's defaults, plus each kind's own details. With `layer`, one layer in full (an image layer's develop settings, mask and path data).",
             properties: ["doc": doc, "layer": layer, "filter": prop("string", "Only the layers the Layers panel's filter would pick, as a flat list, top first: \(LayerFilter.help).")],
             required: ["doc"], positionals: ["doc", "layer"], aliases: [:], run: DocOperations.info),
        Tool(name: "photon_doc_add_layer", command: "doc add-layer",
             summary: addLayerSummary,
             properties: [
                "doc": doc,
                "image": prop("string", "A photo or image file to place (embedded)."),
                "adjustment": prop("string", "Adjustment kind, e.g. curves, hueSaturation, develop, blackWhite (list_layer_kinds has them all)."),
                "params": prop(["object", "string"], "With adjustment: its values, merged over the defaults (see list_layer_kinds)."),
                "fill": prop("string", "A solid colour fill layer: #rrggbb (with shape: the shape's fill, or none)."),
                "paint": prop("boolean", "An empty pixel layer (Photoshop's New Layer)."),
                "pattern": prop("string", "A Pattern fill layer: a pattern's name (checker, stripes, dots, noise, paper, or one from doc patterns) or an image file to tile."),
                "gradient": prop(["string", "boolean"], "A Gradient fill layer: #rrggbb,#rrggbb[,…] evenly spread, or placed like #rrggbb@25%; true = black to white."),
                "style": prop("string", "Gradient: linear (default), radial, angle, reflected or diamond."), "reverse": prop("boolean", "Gradient: the colours the other way round."),
                "scale": prop("number", "Pattern, gradient: scale, % (default 100)."), "angle": prop("number", "Pattern, gradient: angle, degrees counter-clockwise (a gradient's default 90 runs bottom to top)."),
                "group": prop("boolean", "An empty group."),
                "text": prop("string", "A text layer with these characters."),
                "font": prop("string", "Text: PostScript or full font name (default HelveticaNeue)."),
                "size": prop("number", "Text: size in points (px = pt × ppi / 72; default 36)."),
                "color": prop("string", "Text: colour #rrggbb (default black)."),
                "at": prop("string", "Point text: x,y of its top-left corner, canvas px (default: centred)."),
                "box": prop("string", "Paragraph text: x,y,w,h, canvas px."),
                "align": prop("string", "Text: left, center, right, justify (last line left), justifyCenter, justifyRight or justifyAll; or one per paragraph, comma-separated (left,center,right — a return in the text starts a paragraph)."),
                "shape": prop("string", "A shape layer: rect|ellipse|triangle|polygon|line:x,y,w,h (canvas px); doc custom-shape adds custom shapes. With shape, fill is the shape's fill (#rrggbb or none)."),
                "stroke": prop("string", "Shape: #rrggbb,width[,inside|center|outside] or none."),
                "radius": prop("number", "Shape: corner radius (rect, polygon), px."),
                "sides": prop("integer", "Shape: polygon sides (default 5)."),
                "weight": prop("number", "Shape: line thickness, px (default 2)."),
                "name": prop("string", "Layer name (default: Photoshop's, e.g. Curves, Color Fill 1, Group 1, Layer 1)."),
                "above": layer, "below": prop("string", "Put it just below this layer (Photoshop's ⌘-click on New Layer; below a group = outside it; never below the Background)."),
                "in_group": prop("string", "Put it at the top of this group (id, name or #n)."),
                "opacity": prop("number", "0–1."), "blend": prop("string", "Blend mode."), "clipped": prop("boolean", "Clip it to the layer below."),
             ], required: ["doc"], positionals: ["doc"], aliases: ["json": "params"], run: DocOperations.addLayer),
        Tool(name: "photon_doc_set", command: "doc set",
             summary: setSummary,
             properties: ["doc": doc, "layer": layer,
                          "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}.", ["items": ["type": "string"]])],
             required: ["doc", "layer", "set"], positionals: ["doc", "layer", "set"], aliases: [:], run: DocOperations.set),
        Tool(name: "photon_doc_mask", command: "doc mask",
             summary: maskSummary,
             properties: [
                "doc": doc, "layer": layer,
                "spec": prop(["array", "string", "object"], "Words, in any order: reveal, hide, selection:<shape>, mask specs, enable, disable, link, unlink, invert, density=…, feather=…, apply, delete; or a full mask object.", ["items": ["type": "string"]]),
                "invert": prop("boolean", "Invert the mask."), "feather": prop("number", "Feather, px."),
                "density": prop("number", "0–1."), "enabled": prop("boolean", "Turn the mask on or off (Photoshop's shift-click)."),
                "linked": prop("boolean", "Link to the layer (moves with it) or unlink (fixed to the canvas); an existing mask keeps its place."),
                "units": prop("string", "selection:<shape> coordinates: px (default) or fraction of the canvas.", ["enum": ["px", "fraction"]]),
                "subject_engine": SubjectTools.docEngineProp,
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "spec"], aliases: [:], run: DocOperations.mask),
        Tool(name: "photon_doc_vector_mask", command: "doc vector-mask",
             summary: "Sets a layer's vector mask from a path in canvas px (or fractions of the canvas with units fraction): \(PathSpec.help) (svg: takes SVG path data, M L H V C S Q Z, absolute and relative; path: a saved path or work), reveal or hide (Layer ▸ Vector Mask ▸ Reveal All / Hide All), or none to remove it. It's stored linked, in the layer's own space, so it moves with the layer. With no path, changes invert / feather / density / enabled / linked.",
             properties: [
                "doc": doc, "layer": layer, "spec": prop("string", "rect:…, ellipse:…, polygon:…, svg:<d>, path:<name>, reveal, hide or none."),
                "units": prop("string", "px (default) or fraction.", ["enum": ["px", "fraction"]]),
                "invert": prop("boolean", "Reveal outside the shape."), "feather": prop("number", "Feather, px."),
                "density": prop("number", "0–1."), "enabled": prop("boolean", "Turn it on or off."),
                "linked": prop("boolean", "Link to the layer (moves with it) or unlink (fixed to the canvas); it keeps its place."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "spec"], aliases: [:], run: DocOperations.vectorMask),
        Tool(name: "photon_doc_clip", command: "doc clip",
             summary: "Clipping mask (⌥⌘G): on clips the layer to the layer below, so it shows only inside that layer's pixels (an adjustment or fill layer's mask counts as its pixels). Not for the Background or the bottom layer of a group. off releases it and the clipped layers above it (on a clipping base: its whole set). Default: toggle.",
             properties: [
                "doc": doc, "layer": layer,
                "state": prop(["string", "boolean"], "on, off or toggle (default)."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "state"], aliases: [:], run: DocOperations.clipCommand),
        Tool(name: "photon_doc_path", command: "doc path",
             summary: "The Paths panel. list: saved paths and the Work Path, with bounds and SVG path data. add <name> <path>: saves a path in canvas px (or fractions with units fraction): \(PathSpec.help), SVG path data, or points like 10,10 90,10 50,80; name work for the Work Path; replace to overwrite. delete <name>; rename <name> with to; duplicate <name>. fill / stroke <name>: Fill Path with color, or Stroke Path with a brush (color, size, hardness, opacity), on the pixel layer `layer` or a new one. Use saved paths with doc vector-mask path:<name> and doc mask selection:path:<name>.",
             properties: [
                "doc": doc, "action": prop("string", "list (default), add, delete, rename, duplicate, fill or stroke.", ["enum": ["list", "add", "delete", "rename", "duplicate", "fill", "stroke"]]),
                "name": prop("string", "The path's name (work = the Work Path)."),
                "data": prop(["array", "string"], "add: the path (several words are joined, so SVG data needn't be quoted).", ["items": ["type": "string"]]),
                "units": prop("string", "px (default) or fraction.", ["enum": ["px", "fraction"]]),
                "replace": prop("boolean", "add: overwrite a path with that name."),
                "to": prop("string", "rename: the new name (naming the Work Path saves it)."),
                "layer": prop("string", "fill, stroke: the active layer (default the top one); a pixel layer is painted, above any other a new one is made."),
                "color": prop("string", "fill, stroke: #rrggbb (default black)."), "opacity": prop("number", "fill, stroke: 0–1 or % (default 1)."),
                "size": prop("number", "stroke: brush diameter, px (default 60)."), "hardness": prop("number", "stroke: 0–100 (default 50)."),
                "brush": BrushTools.brushProp, "brush_settings": BrushTools.settingsProp, "seed": BrushTools.strokeProps["seed"]!,
             ], required: ["doc"], positionals: ["doc", "action", "name", "data"], aliases: [:], run: DocOperations.path),
        Tool(name: "photon_doc_arrange", command: "doc arrange",
             summary: "Arranges layers, with the Layers panel's rules. action move: one layer above or below another, to the top or bottom of its group, or into a group (into root = the top level). forward / backward / front / back: ⌘] ⌘[ ⇧⌘] ⇧⌘[ within each layer's group. reverse: the named layers of a group change places. delete-hidden: every hidden layer (name none). unite, subtract-front, intersect, exclude: Combine Shapes, two or more shape layers of one group as one, looking like the topmost. group: puts the layers in a new group where the topmost was (⌘G). ungroup: frees a group's layers (⇧⌘G). delete (a document keeps one layer at least). duplicate: a copy just above (⌘J), or with above / below / top / bottom / into the copies land there (Photoshop's ⌥-drag in the Layers panel).",
             properties: [
                "doc": doc, "action": prop("string", "move, forward, backward, front, back, reverse, group, ungroup, delete, delete-hidden, duplicate, unite, subtract-front, intersect or exclude.", ["enum": ["move", "forward", "backward", "front", "back", "reverse", "group", "ungroup", "delete", "delete-hidden", "duplicate", "unite", "subtract-front", "intersect", "exclude"]]),
                "layers": layers, "above": prop("string", "move / duplicate: just above this layer."), "below": prop("string", "move / duplicate: just below this layer."),
                "top": prop("boolean", "move / duplicate: to the top of its group (or of `into`)."), "bottom": prop("boolean", "move / duplicate: to the bottom."),
                "into": prop("string", "move / duplicate: into this group (or root for the top level)."),
                "name": prop("string", "group / duplicate: the new layer's name."),
             ], required: ["doc", "action"], positionals: ["doc", "action", "layers"], aliases: ["layer": "layers"], run: DocOperations.arrange),
        Tool(name: "photon_doc_canvas", command: "doc canvas",
             summary: "Whole-document changes from the Image menu. action canvas_size: new width/height in px, layers stay put relative to `anchor` (default center). image_size: scales the canvas and every layer to width and/or height (one keeps the aspect ratio) or a percent; ppi alone changes only the print size (and point sizes of text). rotate: direction cw, ccw, 180, flip-h or flip-v.",
             properties: [
                "doc": doc, "action": prop("string", "canvas_size, image_size or rotate.", ["enum": ["canvas_size", "image_size", "rotate"]]),
                "width": prop("integer", "px."), "height": prop("integer", "px."), "percent": prop("number", "image_size: scale, percent."),
                "ppi": prop("number", "image_size: the resolution, 1–10000."),
                "color": prop("string", "canvas_size and rotate by degrees: Canvas extension color, what the Background takes where the canvas grows past it, #rrggbb (default white). Other layers are see-through there."),
                "anchor": prop("string", "canvas_size: \(CanvasAnchor.allCases.map(\.rawValue).joined(separator: ", ")).", ["enum": .array(CanvasAnchor.allCases.map { .string($0.rawValue) })]),
                "direction": prop(["string", "number"], "rotate: cw, ccw, 180, flip-h, flip-v, or degrees clockwise (−360…360): the canvas grows to hold the picture."),
             ], required: ["doc", "action"], positionals: ["doc", "action"], aliases: [:], run: DocOperations.canvas),
        Tool(name: "photon_doc_paint", command: "doc paint",
             summary: "Paints on a pixel layer (doc add-layer --paint) or an alpha channel (layer channel:<name> or mask:<layer>, in greys), like Photoshop's Brush, Pencil, Eraser, Gradient and Paint Bucket. stroke x1,y1,x2,y2,… (canvas px) with color, size (brush diameter, px, default 20), hardness (0–100, default 100), opacity, flow, pencil (hard aliased edge), brush (a preset from the Brushes panel) or brush_settings (any of Brush Settings: tip shape, dynamics, scattering, texture, dual brush, wet edges…) and mode (the brush's blend mode against the layer's pixels, or behind). erase (or erase: true) takes paint away, with eraser_mode brush (default), pencil or block (a hard square, size its side, default 16; no opacity, flow or pressure). pressure: pen pressure per point (0–1, or start,end for a ramp) and pressure_controls: size (default), opacity and/or flow. gradient x1,y1,x2,y2: color → background (style linear, radial, angle, reflected, diamond; reverse). fill <area> fills with color: all, selection:<path> or a path (\(PathSpec.help), canvas px), or mask specs as fractions of the layer (\(MaskSpec.help)); prefix - to leave an area out; preserve_transparency fills only where the layer has pixels. A layer with Lock Transparent Pixels (doc set <layer> locks.transparency=true) is honoured as in Photoshop: everything paints only where the layer already has pixels, keeping its alpha, and erasing paints the background colour instead (the result reports transparencyLocked). Layers with locked pixels or Lock All refuse.",
             properties: [
                "doc": doc, "layer": layer,
                "action": prop("string", "stroke, erase, gradient or fill.", ["enum": ["stroke", "erase", "gradient", "fill"]]),
                "channels": DocChannelTools.channelsProp,
                "data": prop(["array", "string"], "stroke/erase: x,y pairs; gradient: x1,y1,x2,y2; fill: the area words.", ["items": ["type": "string"]]),
                "color": prop("string", "#rrggbb (default black); a gradient's start."),
                "background": prop("string", "#rrggbb (default white): a gradient's end, and what erasing paints on a layer whose transparent pixels are locked."),
                "size": prop("number", "Brush diameter, px (the Block eraser: its side)."),
                "hardness": prop("number", "0–100 (or 0–1)."), "opacity": prop("number", "0–1 (or %)."), "flow": prop("number", "stroke: 0–1 (or %), default 1."),
                "spacing": prop("number", "stroke: dab spacing, fraction of the diameter (or %)."),
                "pencil": prop("boolean", "stroke: the Pencil's hard, aliased edge."),
                "erase": prop("boolean", "stroke: erase instead of painting."),
                "eraser_mode": prop("string", "Erasing with the Eraser's Mode: brush, pencil or block.", ["enum": ["brush", "pencil", "block"]]),
                "pressure": prop("string", "stroke: pen pressure 0–1, one per point, or start,end for a ramp along the stroke."),
                "pressure_controls": prop("string", "What pressure controls: any of size, opacity, flow (comma-separated; default size)."),
                "mode": prop("string", "stroke: the brush's blend mode against the layer's own pixels (any of doc blend-modes, e.g. multiply, linearDodge, dissolve; or behind: only where the layer is transparent, unavailable when its transparency is locked). gradient and fill take the same modes, and fill also clear. Default normal."),
                "style": prop("string", "gradient: linear (default), radial, angle, reflected or diamond."),
                "reverse": prop("boolean", "gradient: swap its colours."),
                "preset": prop("string", "gradient: a preset's name (photon_doc_library lists them), e.g. Copper or Foreground to Transparent. Default Foreground to Background."),
                "transparency": prop("boolean", "gradient: use the preset's own transparency (default true)."),
                "preserve_transparency": prop("boolean", "fill: only where the layer has pixels, keeping its alpha (Edit ▸ Fill's checkbox; always on for a layer with Lock Transparent Pixels)."),
                "units": prop("string", "fill paths: px (default) or fraction of the canvas.", ["enum": ["px", "fraction"]]),
             ].merging(BrushTools.strokeProps) { x, _ in x }, required: ["doc", "layer", "action"], positionals: ["doc", "layer", "action", "data"], aliases: [:], run: DocOperations.paint),
        Tool(name: "photon_doc_transform", command: "doc transform",
             summary: "Free Transform's Skew, Distort and Perspective, and Edit ▸ Transform's rotations and flips, on an image, pixel, text or shape layer (move, scale and rotate are doc set transform.*). distort x1,y1,x2,y2,x3,y3,x4,y4: the layer's corners (top-left, top-right, bottom-right, bottom-left) in canvas px. skew h[,v]: degrees (positive h slides the top edge right, positive v the right edge down). perspective side,px: that side (top, bottom, left, right) narrows by px at each end, the opposite side stays; or 8 corner numbers. rotate-180, rotate-cw, rotate-ccw, flip-h, flip-v: Edit ▸ Transform's Rotate 180° / 90° Clockwise / 90° Counter Clockwise / Flip Horizontal / Flip Vertical, about the layer's centre (no values). none: back to a plain rectangle. Corners must make a convex shape. doc info lists a distorted layer's corners.",
             properties: [
                "doc": doc, "layer": layer,
                "action": prop("string", "distort, skew, perspective, rotate-180, rotate-cw, rotate-ccw, flip-h, flip-v or none.",
                                ["enum": ["distort", "skew", "perspective", "rotate-180", "rotate-cw", "rotate-ccw", "flip-h", "flip-v", "none"]]),
                "values": prop(["array", "string"], "The numbers (commas or separate words).", ["items": ["type": "string"]]),
             ], required: ["doc", "layer", "action"], positionals: ["doc", "layer", "action", "values"], aliases: [:], run: DocOperations.transform),
        Tool(name: "photon_doc_render", command: "doc render",
             summary: "Renders the composited document so you can see it (transparency shows as such in PNG, white in JPEG). Look at it after changes.",
             properties: [
                "doc": doc, "size": prop("integer", "Long edge, px (default 1024; never above the canvas)."),
                "format": prop("string", "jpeg (default, or from out's extension) or png."), "quality": prop("integer", "JPEG quality 1–100 (default 85)."),
                "out": prop("string", "Also save the image to this path."),
                "tile": prop(["string", "integer"], "View ▸ Pattern Preview: the document repeated, 3 or 3x2, with layers that go over an edge coming back in on the other side."),
                "proof": prop("string", "View ▸ Proof Setup: cmyk (the working CMYK), cyan, magenta, yellow, black or cmy (its plates), protanopia or deuteranopia (color blindness), mac (gamma 1.8), srgb, p3, adobe, or the path of an ICC output profile."),
                "intent": prop("string", "The proof's rendering intent: relative (default) or perceptual."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: DocOperations.render),
        Tool(name: "photon_doc_export", command: "doc export",
             summary: "Exports the flattened document like File ▸ Export As: at full size unless a size is given, in sRGB (or displayP3); JPEG and HEIC on white, PNG and TIFF keep transparency. Default: <document>.jpg beside the document. A file already there is kept and the new one numbered, unless existing is replace. Returns the path written.",
             properties: [
                "doc": doc, "out": prop("string", "Output file (its extension picks the format unless `format` is given)."),
                "format": prop("string", "jpeg (default), png, tiff, heic, avif or pdf; from a 32 Bits/Channel document also exr (OpenEXR), hdr (Radiance) and pfm (Portable Bit Map)."), "quality": prop("integer", "1–100 (default 90)."),
                "layers": prop(["array", "string"], "Layer ▸ Quick Export and Export As…: these layers (names, ids or #n; a group as one picture), each as a file of its own, named after it and cut to what shows of it, with its mask, styles and filters. `out` is then a folder (default <document>-layers beside the document), or a file for one layer.", ["items": ["type": "string"]]),
                "size": prop("integer", "Long edge, px (default: full size)."),
             ].merging(ExportArguments.common) { x, _ in x }, required: ["doc"], positionals: ["doc"], aliases: ["long-edge": "size"], run: DocOperations.export),
    ]

    /// Command-line spellings of arrange and canvas actions (not listed in MCP: photon_doc_arrange
    /// and photon_doc_canvas cover them).
    static let commandOnly: [Tool] = [
        Tool(name: "doc_move_layer", command: "doc move-layer",
             summary: "Moves a layer: --above <layer>, --below <layer>, --top, --bottom, or --into <group> (root = top level), optionally with --top/--bottom.",
             properties: ["doc": doc, "layer": layer, "above": layer, "below": layer,
                          "top": prop("boolean", "To the top."), "bottom": prop("boolean", "To the bottom."), "into": prop("string", "A group, or root.")],
             required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: { try DocOperations.arrange(action("move", $0)) }),
        Tool(name: "doc_group", command: "doc group",
             summary: "Puts layers into a new group where the topmost of them was (⌘G).",
             properties: ["doc": doc, "layers": layers, "name": prop("string", "Group name.")],
             required: ["doc", "layers"], positionals: ["doc", "layers"], aliases: [:], run: { try DocOperations.arrange(action("group", $0)) }),
        Tool(name: "doc_ungroup", command: "doc ungroup",
             summary: "Frees a group's layers and removes the group (⇧⌘G).",
             properties: ["doc": doc, "layers": layers],
             required: ["doc", "layers"], positionals: ["doc", "layers"], aliases: [:], run: { try DocOperations.arrange(action("ungroup", $0)) }),
        Tool(name: "doc_delete_layer", command: "doc delete-layer",
             summary: "Deletes layers (a group with everything in it).",
             properties: ["doc": doc, "layers": layers],
             required: ["doc", "layers"], positionals: ["doc", "layers"], aliases: [:], run: { try DocOperations.arrange(action("delete", $0)) }),
        Tool(name: "doc_duplicate_layer", command: "doc duplicate-layer",
             summary: "Duplicates a layer just above itself (⌘J), or with --above <layer>, --below <layer>, --top, --bottom or --into <group> (root = top level) puts the copy there (Photoshop's ⌥-drag).",
             properties: ["doc": doc, "layer": layer, "name": prop("string", "The copy's name (default “<name> copy”)."),
                          "above": layer, "below": layer, "top": prop("boolean", "To the top."), "bottom": prop("boolean", "To the bottom."),
                          "into": prop("string", "A group, or root.")],
             required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: { try DocOperations.arrange(action("duplicate", $0)) }),
        Tool(name: "doc_canvas_size", command: "doc canvas-size",
             summary: "Canvas Size: new --width/--height in px; layers stay put relative to --anchor (default center).",
             properties: ["doc": doc, "width": prop("integer", "px."), "height": prop("integer", "px."),
                          "anchor": prop("string", CanvasAnchor.allCases.map(\.rawValue).joined(separator: ", ")),
                          "color": prop("string", "Canvas extension color: what the Background takes in the new area, #rrggbb (default white). Other layers are see-through there.")],
             required: ["doc"], positionals: ["doc"], aliases: [:], run: { try DocOperations.canvas(action("canvas_size", $0)) }),
        Tool(name: "doc_image_size", command: "doc image-size",
             summary: "Image Size: scales the canvas and every layer to --width and/or --height (one keeps the aspect ratio) or --percent.",
             properties: ["doc": doc, "width": prop("integer", "px."), "height": prop("integer", "px."), "percent": prop("number", "Scale, percent."), "ppi": prop("number", "Resolution.")],
             required: ["doc"], positionals: ["doc"], aliases: [:], run: { try DocOperations.canvas(action("image_size", $0)) }),
        Tool(name: "doc_rotate", command: "doc rotate",
             summary: "Image Rotation: cw, ccw, 180, flip-h, flip-v, or degrees clockwise (Arbitrary: the canvas grows to hold the picture).",
             properties: ["doc": doc, "direction": prop(["string", "number"], "cw, ccw, 180, flip-h, flip-v or degrees, such as -2.5."),
                          "color": prop("string", "By degrees: what the Background takes in the corners, #rrggbb (default white).")],
             required: ["doc", "direction"], positionals: ["doc", "direction"], aliases: [:], run: { try DocOperations.canvas(action("rotate", $0)) }),
    ]

    /// The arguments with `action` added (and a single `layer` as `layers`).
    static func action(_ name: String, _ a: Arguments) throws -> Arguments {
        var o = a.raw.all
        o["action"] = .string(name)
        if let l = o.removeValue(forKey: "layer") { o["layers"] = .array([l]) }
        return try Arguments(.object(o))
    }
}
