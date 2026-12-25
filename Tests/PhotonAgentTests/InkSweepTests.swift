import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Every document command, over a picture printed in black ink alone (CMYK) or in one a and b (Lab).
/// None may change the inks quietly: the document must come out with no cyan, magenta or yellow (or
/// with a and b as they were), or the command must refuse with a sentence. A command that is new and
/// not in `InkSweep.cases` fails `everyCommandIsHere`, so it is thought about before it ships.
enum InkSweep {
    enum Want: Sendable {
        /// Only black ink anywhere, on every layer.
        case keeps
        /// The command doesn't work in this mode and says so, in a sentence with these words.
        case refuses(String)
        /// It puts other inks in, as it should: why.
        case adds(String)
        /// Other inks only in this part of the canvas; every other pixel's inks are what they were.
        case within(CGRect, String)
    }
    struct Case: Sendable {
        let tool: String, args: [String: JSON]
        var cmyk: Want = .keeps, lab: Want = .keeps
        /// Commands run first.
        var after: [(String, [String: JSON])] = []
        /// The document the command changes isn't the one to look at.
        var look = "$doc"
        var name: String { "\(tool) \(args.filter { $0.key != "doc" }.map { "\($0.key)=\($0.value.serialized())" }.sorted().joined(separator: " "))" }
    }

    static let width = 240, height = 160

    static func c(_ tool: String, _ args: [String: JSON], _ want: Want = .keeps, lab: Want? = nil, after: [(String, [String: JSON])] = [], look: String = "$doc") -> Case {
        var a = args
        if a["doc"] == nil, Tools.all.first(where: { $0.name == "photon_doc_\(tool)" })?.required.contains("doc") == true { a["doc"] = "$doc" }
        return Case(tool: tool, args: a, cmyk: want, lab: lab ?? want, after: after.map { t, b in
            var b = b
            if b["doc"] == nil { b["doc"] = "$doc" }
            return (t, b)
        }, look: look)
    }

    /// Doc commands that make no pixels in a document: why each can't change inks.
    static let exempt: [String: String] = [
        "blend_modes": "lists names",
        "glyphs": "lists a font's glyphs",
        "shapes": "lists shapes",
        "lens_profiles": "lists profiles",
        "patterns": "lists patterns, or keeps one for later",
        "merge_hdr": "makes a new RGB document from photos",
        "code": "writes sRGB text and leaves the document alone",
        "mask_objects": "adds empty groups with masks, only where it finds an object: DocLayerCodeToolsTests",
        "hdr_presets": "lists HDR Toning's presets, or keeps one for later",
        "color_table": "Indexed Color documents only, which are RGB",
        "generate_image": "refuses: DocGenerativeToolsTests.printDocumentsAreRefused",
        "pdf_presentation": "reads documents and writes a PDF of them: DocScriptToolsTests.printDocumentsKeepTheirInks",
        "lens_correction": "reads files and writes others: DocScriptToolsTests.printDocumentsKeepTheirInks",
        "color_settings": "Photon's own setting; only RGB documents mix by it: ColorBlendingTests.printNumbersMixAsTheyDid",
        "load_stack": "makes a new document from files, always RGB or Grayscale",
        "video_frames": "makes a new document from a clip, always RGB",
        "photomerge": "makes a new document from files, always RGB or Grayscale",
        "variations": "only Generative Layers have them: DocGenerativeToolsTests.variationsAreSeparatedWithTheDocument",
    ]

    static let plainInLab: Set<BlendMode> = [.normal, .dissolve, .darkerColor, .lighterColor, .pinLight, .luminosity, .color, .hue, .saturation]
    /// What Photoshop does to each channel by itself moves a and b too.
    static let each = Want.adds("each of L, a and b is worked on by itself, as in Photoshop")
    static var cases: [Case] {
        placing + layers + adjusting + painting + repairing + changing + leaving
    }

    // MARK: files into the document

    static var placing: [Case] {
        let paint: [(String, [String: JSON])] = [("add_layer", ["image": "$tif", "name": "Placed"])]
        // a TIFF or JPEG of a Lab document is RGB, and Lab and RGB documents convert what is placed in them
        let turned = Want.adds("the file is RGB")
        return [
            c("new", ["doc": "$out/new.photon", "from": "$tif"], lab: turned, look: "$out/new.photon"),
            c("new", ["doc": "$out/new.photon", "from": "$jpg"], lab: turned, look: "$out/new.photon"),
            c("import_psd", ["psd": "$psd", "out": "$out/psd.photon"], look: "$out/psd.photon"),
            c("add_layer", ["image": "$tif"], lab: turned), c("add_layer", ["image": "$jpg"], lab: turned), c("add_layer", ["image": "$psd"]),
            c("place_linked", ["file": "$tif"], lab: turned), c("place_linked", ["file": "$jpg"], lab: turned), c("place_linked", ["file": "$psd"]),
            c("place_linked", ["file": "$other"]),
            c("relink", ["layer": "Placed", "file": "$jpg"], lab: turned, after: paint),
            c("relink", ["layer": "Placed", "file": "$psd"], after: paint),
            c("embed", ["layer": "Linked"], lab: turned, after: [("place_linked", ["file": "$tif", "name": "Linked"])]),
            c("linked", ["layer": "Placed", "to": "$out/linked.tif"], lab: turned, after: paint),
            c("linked", ["update": true], lab: turned, after: [("place_linked", ["file": "$tif", "name": "Linked"])]),
            c("rasterize", ["layer": "Placed", "kind": "smart-object"], lab: turned, after: paint),
            c("transform", ["layer": "Placed", "action": "rotate-cw"], lab: turned, after: paint),
            c("transform", ["layer": "Placed", "action": "distort", "values": "20,20,200,10,220,150,10,140"], lab: turned, after: paint),
            c("set", ["layer": "Placed", "set": ["transform.scaleX=0.4", "transform.scaleY=0.4", "transform.rotation=12"]], lab: turned, after: paint),
            c("warp", ["layer": "Placed", "style": "arc"], lab: turned, after: paint),
            c("filter", ["layer": "Placed", "action": "add", "kind": "gaussian-blur"], lab: turned, after: paint),
            c("frame", ["action": "add", "rect": "20,20,120,100", "file": "$tif"], lab: turned),
            c("frame", ["action": "add", "rect": "20,20,120,100", "file": "$jpg", "embed": false], lab: turned),
            c("frame", ["action": "place", "layer": "Frame", "file": "$tif"], lab: turned, after: [("frame", ["action": "add", "rect": "20,20,120,100", "name": "Frame"])]),
            c("frame", ["action": "from-layers", "layer": ["Art"], "rect": "20,20,120,100"]),
            c("copy", [:]), c("copy", ["layer": "Art"]), c("copy", ["layer": "Word", "selection": "rect:20,20,100,90"]),
            c("copy", ["layer": "Art", "to": "$other", "selection": "ellipse:20,20,100,90"], look: "$other"),
            c("copy", ["to": "$other", "into": "rect:10,10,90,90"], look: "$other"),
            c("contact_sheet", ["doc": "$out/sheet.photon", "photos": ["$tif", "$jpg", "$other"], "width": 600, "height": 400, "units": "px", "columns": 3, "rows": 1],
              .adds("a contact sheet is an RGB or Grayscale document"), look: "$out/sheet.photon"),
            c("vanishing_point", ["action": "paste", "image": "$tif", "plane": 1], lab: turned, after: [plane]),
            c("add_layer", ["pattern": "$tif", "scale": 50], lab: turned),
        ]
    }

    // MARK: layers

    static var layers: [Case] {
        let stack: (String, [String: JSON]) = ("smart_object", ["layers": ["Art", "Word"]])
        return [
            c("info", [:]), c("sample_color", ["at": "10,10"]), c("guides", ["action": "add", "vertical": "50"]), c("guides", ["action": "layout", "columns": 3]),
            c("note", ["action": "add", "at": "20,20", "text": "Hello"]), c("count", ["action": "add", "at": "20,20/30,30"]),
            c("measure", ["line": "10,10,200,20", "straighten": ["Art"]]),
            c("add_layer", ["fill": "$black"]), c("add_layer", ["gradient": "$black,$white"]), c("add_layer", ["pattern": "stripes"], .adds("the pattern's own colours are RGB")),
            c("add_layer", ["paint": true]), c("add_layer", ["group": true]),
            c("add_layer", ["text": "Hamburg", "size": 30, "color": "$black"]),
            c("add_layer", ["shape": "ellipse:20,20,100,90", "fill": "$grey", "stroke": "$black,5"]),
            c("custom_shape", ["name": "Heart", "shape": "heart", "box": "20,20,90,90", "fill": "$black"]),
            c("define_shape", ["source": "Box", "name": "Sweep"]),
            c("set", ["layer": "Art", "set": ["opacity=50%", "blend=multiply"]], lab: each),
            c("mask", ["layer": "Art", "spec": "selection:ellipse:20,20,150,100", "feather": 8]),
            c("vector_mask", ["layer": "Art", "spec": "ellipse:20,20,150,100"]),
            c("clip", ["layer": "Art"]),
            c("arrange", ["action": "duplicate", "layers": "Art"]), c("arrange", ["action": "group", "layers": ["Art", "Word"]]),
            c("link_layers", ["layers": ["Art", "Word"]]), c("align", ["layers": ["Word", "Box"], "align": "left"]),
            c("auto_align", ["layers": ["Art", "Art copy"]], .refuses("isn't available in a "), after: [("arrange", ["action": "duplicate", "layers": "Art"])]),
            c("auto_blend", ["layers": ["Art", "Art copy"]], .refuses("isn't available in a "), after: [("arrange", ["action": "duplicate", "layers": "Art"])]),
            c("artboard", ["action": "add", "rect": "0,0,120,100", "layers": ["Art"], "background": "$grey"]),
            c("artboard", ["action": "export", "folder": "$out", "format": "tif"], after: [("artboard", ["action": "add", "rect": "0,0,120,100", "layers": ["Art"], "background": "white"])]),
            c("layer_comp", ["action": "add", "name": "One"]),
            c("variables", ["action": "define", "layer": "Art", "visibility": "show"]),
            c("variables", ["action": "apply", "data_set": "One"], after: [("variables", ["action": "define", "layer": "Word", "text": "word", "visibility": "show"]),
                                                                            ("variables", ["action": "add", "name": "One", "values": ["word": "Other words"]])]),
            c("variables", ["action": "apply", "data_set": "One"], lab: .adds("the file is RGB"), after: [("variables", ["action": "define", "layer": "Art", "pixels": "art", "method": "fill", "clip": true]),
                                                                                                          ("variables", ["action": "add", "name": "One", "values": ["art": "$tif"]])]),
            c("variables", ["action": "export", "out": "$out"], after: [("variables", ["action": "define", "layer": "Word", "text": "word"]), ("variables", ["action": "add", "name": "One", "values": ["word": "Other"]])]),
            c("file_info", ["set": ["title=Ink"], "rating": 3]),
            c("trap", ["width": 2], lab: .refuses("CMYK")),
            c("measurement", ["doc": "$doc", "action": "record", "selection": ["rect:10,10,40,30"]]),
            c("measurement", ["doc": "$doc", "action": "marker", "length": 40], .within(CGRect(x: 0, y: 130, width: 80, height: 100), "the marker")),
            c("layer_comp", ["action": "export", "folder": "$out", "format": "tif"], after: [("layer_comp", ["action": "add", "name": "One"])]),
            c("layer_comp", ["action": "export", "folder": "$out", "format": "psd"], after: [("layer_comp", ["action": "add", "name": "One"])]),
            c("merge", ["action": "down", "layers": "Word"]), c("merge", ["action": "visible"]), c("merge", ["action": "stamp"]), c("merge", ["action": "flatten"]),
            c("smart_object", ["layers": ["Art", "Word"]]),
            c("stack_mode", ["layer": "Word", "mode": "median"], after: [stack]), c("stack_mode", ["layer": "Word", "mode": "maximum"], after: [stack]),
            c("stack_mode", ["layer": "Word", "mode": "variance"], .adds("how much the layers differ in each channel, not a picture in its inks"), after: [stack]),
            c("statistics", ["doc": "$out/stack.photon", "files": ["$doc", "$other"], "mode": "mean"], look: "$out/stack.photon"),
            c("statistics", ["doc": "$out/stack.photon", "files": ["$tif", "$jpg"], "mode": "minimum"], lab: .adds("the files are RGB"), look: "$out/stack.photon"),
            c("script", ["script": "delete-empty-layers"], after: [("add_layer", ["paint": true])]),
            c("script", ["script": "flatten-effects"], after: [("style", ["layer": "Word", "action": "add", "kind": "stroke", "set": ["color=$black", "size=4"]])]),
            c("script", ["script": "flatten-masks"], after: [("mask", ["layer": "Art", "spec": "selection:ellipse:20,20,150,100", "feather": 8])]),
            c("rasterize", ["kind": "all-layers"]), c("rasterize", ["layer": "Word", "kind": "type"]), c("rasterize", ["layer": "Box", "kind": "shape"]),
            c("rasterize", ["layer": "Word", "kind": "layer-style"], after: [("style", ["layer": "Word", "action": "add", "kind": "stroke", "set": ["color=$black", "size=4"]])]),
            c("type", ["layer": "Word", "action": "to-shape"]), c("type", ["layer": "Word", "action": "style", "text": "k", "set": ["color=$grey"]]),
            c("text", ["action": "replace", "find": "k", "to": "n"]), c("text", ["action": "replace-font", "font": "HelveticaNeue", "to": "Georgia"]),
            c("type_styles", ["action": "new", "name": "Head", "from": "Word"]),
            c("path", ["action": "stroke", "name": "P", "layer": "Art", "color": "$black", "size": 9], after: [("path", ["action": "add", "name": "P", "data": "ellipse:30,30,120,80"])]),
            c("path", ["action": "fill", "name": "P", "layer": "Art", "color": "$grey"], after: [("path", ["action": "add", "name": "P", "data": "ellipse:30,30,120,80"])]),
            c("library", ["doc": "$doc", "kind": "gradient", "action": "save", "layer": "G", "name": "$sweep"], after: [("add_layer", ["gradient": "$black,$white", "name": "G"])]),
            c("library", ["doc": "$doc", "kind": "gradient", "action": "apply", "layer": "G", "name": "Black, White"], .adds("a preset's colours are RGB, and its black is Photoshop's rich black"), after: [("add_layer", ["gradient": "$black,$white", "name": "G"])]),
            c("selection", ["action": "save", "name": "Sel", "selection": "wand:20,20"]),
            c("action", ["verb": "run", "name": "Sweep", "inputs": ["$doc"], "actions": "$out/actions.json"],
              after: [("action", ["verb": "save", "name": "Sweep", "steps": "set opacity=60; flatten", "actions": "$out/actions.json", "doc": .null])]),
        ] + LayerStyleKind.allCases.map { k in
            let set: JSON = switch k {
            case .bevel: ["highlight=$white", "shadow=$black", "size=6"]
            case .gradientOverlay: ["gradient=$black,$white"]
            case .patternOverlay: ["pattern=stripes"]
            case .outerGlow, .innerGlow: ["color=$grey", "size=12"]
            case .colorOverlay: ["color=$black"]
            default: ["color=$black", "size=6"]
            }
            return c("style", ["layer": "Word", "action": "add", "kind": .string(k.rawValue), "set": set], k == .patternOverlay ? .adds("the pattern's own colours are RGB") : .keeps,
                     lab: [.patternOverlay, .bevel, .innerShadow, .innerGlow, .satin, .outerGlow, .dropShadow].contains(k) ? each : .keeps)      // Multiply and Screen
        } + [
            c("style", ["layer": "Word", "action": "create-layers"], lab: each, after: [("style", ["layer": "Word", "action": "add", "kind": "drop-shadow", "set": ["color=$black", "size=6"]])]),
        ] + BlendMode.allCases.map { m in
            c("set", ["layer": "Art", "set": .array([.string("blend=\(m.rawValue)")])],
              [.difference, .exclusion, .subtract].contains(m) ? .adds("it takes one ink's lightness from another's, as in Photoshop") : .keeps,
              lab: !m.available(in: .lab) ? .refuses("isn't available in a Lab") : plainInLab.contains(m) ? .keeps : each)
        }
    }

    // MARK: adjustments and filters

    static var adjusting: [Case] {
        let sat: JSON = ["master": ["hue": 40, "lightness": 0, "saturation": 40]]
        let params: [LayerKindName: JSON] = [
            "brightnessContrast": ["brightness": 30, "contrast": 20], "levels": ["rgb": ["gamma": 1.4, "inBlack": 10, "inWhite": 240, "outBlack": 0, "outWhite": 255]],
            "curves": ["rgb": [["x": 0, "y": 0], ["x": 128, "y": 170], ["x": 255, "y": 255]]], "exposure": ["exposure": 0.6], "vibrance": ["vibrance": 40],
            "hueSaturation": sat, "colorBalance": ["midtones": [30, 0, -20]], "blackWhite": ["tint": false], "photoFilter": ["density": 40],
            "channelMixer": [:], "selectiveColor": ["cmyk": [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, -20], [0, 0, 0, -20]]],
            "invert": [:], "posterize": ["levels": 4], "threshold": ["level": 128], "gradientMap": [:], "develop": ["light": ["exposure": 0.5]],
        ]
        let no = Want.refuses("isn't available in a ")
        let inks: [LayerKindName: Want] = [
            "exposure": no, "vibrance": no, "blackWhite": no, "develop": no,
            "colorBalance": .adds("it moves each ink"), "gradientMap": .adds("the gradient's colours are RGB"), "invert": .adds("the other inks go from none to all"),
            "photoFilter": .adds("the filter's own colour"), "threshold": .adds("its black is all four inks"),
        ]
        var out = params.sorted { $0.key < $1.key }.map { k, p in c("add_layer", ["adjustment": .string(k), "params": p], inks[k] ?? .keeps,
                                                                              lab: ["blackWhite", "channelMixer", "develop", "selectiveColor", "vibrance"].contains(k) ? no : .adds("an adjustment changes colours")) }
        let filters: [SmartFilterKind: Want] = [
            .clouds: .adds("paints with RGB's black and white"), .differenceClouds: .adds("inverts each ink"), .fibers: .adds("paints with RGB's black and white"),
            .emboss: .adds("grey in every channel"), .highPass: .adds("grey in every channel"), .solarize: .adds("inverts each ink"), .extrude: .adds("shades each channel"),
            .addNoise: .adds("noise in every channel"), .oilPaint: .adds("its shine is in every channel"),
        ]
        out += SmartFilterKind.allCases.filter { ![.liquify, .puppetWarp, .perspectiveWarp, .plugIn, .neural].contains($0) }.map { k in
            c("filter", ["layer": "Art", "action": "add", "kind": .string(k.cliName)], filters[k] ?? .keeps, lab: SmartFilterKind.worksOnTheLook.contains(k) || [.tiles, .addNoise, .clouds, .fibers, .pointillize].contains(k) ? .adds("it makes blacks, whites or colours of its own") : .keeps)
        }
        out += [
            c("filter", ["layer": "Art", "action": "add", "kind": "clouds", "set": ["foreground=$white", "background=$black"]]),
            c("filter", ["layer": "Art", "action": "add", "kind": "add-noise", "set": ["mono=on"]], .adds("noise in every channel")),
            c("rasterize", ["layer": "Art"], after: [("filter", ["layer": "Art", "action": "add", "kind": "unsharp-mask"])]),
            c("fade", ["layer": "Art", "opacity": 40, "what": "filter"], after: [("filter", ["layer": "Art", "action": "add", "kind": "gaussian-blur"])]),
            c("liquify", ["layer": "Art", "action": "forward-warp", "at": "60,60,120,90", "set": ["size=60"]]),
            c("puppet_warp", ["layer": "Art", "pins": "20,20; 200,20; 120,80>130,100"]),
            c("puppet_warp", ["layer": "Placed", "pins": "20,20; 200,20; 120,80>130,100"], lab: .adds("the file is RGB"), after: [("add_layer", ["image": "$tif", "name": "Placed"])]),
            c("perspective_warp", ["layer": "Art", "planes": "20,20 120,20 120,100 20,100", "pins": "120,20>135,30"]),
            c("perspective_warp", ["layer": "Placed", "planes": "20,20 120,20 120,100 20,100", "pins": "120,20>135,30"], lab: .adds("the file is RGB"), after: [("add_layer", ["image": "$tif", "name": "Placed"])]),
            c("shadows_highlights", ["layer": "Art"]),
            c("neural", ["doc": "$doc", "action": "apply", "layer": "Art", "filter": .string(NeuralKind.allCases.first { !$0.isWaiting }!.rawValue)], .refuses("work in RGB and Grayscale documents")),
            c("hue_range", ["layer": "Hue", "action": "add", "at": "60,60,200,120", "range": "reds"], lab: .adds("an adjustment changes colours"), after: [("add_layer", ["adjustment": "hueSaturation", "name": "Hue"])]),
            c("color_lookup", ["lut": "$cube"], no),
            c("auto", ["kind": "tone"]), c("auto", ["kind": "contrast"]), c("auto", ["kind": "color"], no),
            c("equalize", ["layer": "Art"]), c("matting", ["layer": "Art", "action": "defringe", "width": 2]), c("matting", ["layer": "Art", "action": "remove-white"]),
            c("replace_color", ["layer": "Art", "at": "120,80", "hue": 40, "lightness": 20, "saturation": 30], lab: .adds("the hue it is asked for")),
            c("match_color", ["layer": "Art", "source": "$rgb"], no),
            c("match_color", ["layer": "Art", "source": "$other"], no),
            c("apply_image", ["layer": "Art", "source_layer": "Box", "blending": "multiply", "opacity": 50], lab: each),
            c("apply_image", ["layer": "Art", "source": "$other", "blending": "normal", "opacity": 50]),
            c("apply_image", ["layer": "Art", "channel": "$channel", "opacity": 50], .adds("one ink's picture goes into all four, as in Photoshop")),
            c("calculations", ["channel1": "gray", "channel2": "gray"]),
        ]
        return out
    }
    typealias LayerKindName = String

    // MARK: painting

    static var painting: [Case] {
        let l: [String: JSON] = ["layer": "Art"]
        func on(_ tool: String, _ a: [String: JSON], _ w: Want = .keeps, lab: Want? = nil, after: [(String, [String: JSON])] = []) -> Case { c(tool, l.merging(a) { $1 }, w, lab: lab, after: after) }
        return [
            on("paint", ["action": "stroke", "data": "20,20,200,120", "color": "$black", "size": 24]),
            on("paint", ["action": "stroke", "data": "20,20,200,120", "color": "$grey", "size": 24, "opacity": 0.4, "mode": "multiply", "hardness": 0], lab: each),
            on("paint", ["action": "erase", "data": "20,20,200,120", "size": 24]),
            on("paint", ["action": "gradient", "data": "10,10,220,150", "color": "$black", "background": "$white"]),
            on("paint", ["action": "gradient", "data": "10,10,220,150", "color": "$black", "background": "$white", "preset": "Foreground to Background", "style": "radial"]),
            on("paint", ["action": "gradient", "data": "10,10,220,150", "color": "$black", "background": "$white", "preset": "Foreground to Transparent", "style": "radial"]),
            on("paint", ["action": "fill", "data": "rect:20,20,90,90", "color": "$black"]),
            on("fade", ["opacity": 40], after: [("paint", ["layer": "Art", "action": "stroke", "data": "20,20,200,120", "color": "$black"])]),
            on("area", ["action": "copy-to-layer", "selection": "rect:20,20,90,90"]), on("area", ["action": "cut-to-layer", "selection": "ellipse:20,20,90,90"]),
            on("area", ["action": "clear", "selection": "rect:20,20,90,90"]), on("area", ["action": "mask-hide", "selection": "rect:20,20,90,90"]),
            on("area", ["action": "fill", "selection": "ellipse:20,20,90,90", "color": "$grey", "opacity": 0.5]),
            on("area", ["action": "fill", "selection": "ellipse:20,20,90,90", "pattern": "stripes"], .within(CGRect(x: 20, y: 20, width: 90, height: 90), "the pattern's own colours are RGB")),
            on("area", ["action": "stroke", "selection": "ellipse:20,20,90,90", "color": "$black", "width": 6]),
            on("area", ["action": "bucket", "at": "20,20", "color": "$black"]),
            on("move_pixels", ["by": "30,20", "rect": "20,20,60,60", "background": "$white"]), on("move_pixels", ["by": "30,20", "selection": "ellipse:20,20,60,60", "duplicate": true]),
            on("background_eraser", ["points": "20,20,200,120", "size": 40]), on("magic_eraser", ["at": "20,20"]),
            on("dodge_burn", ["tool": "dodge", "points": "20,20,200,120"]), on("dodge_burn", ["tool": "burn", "points": "20,20,200,120"]), on("dodge_burn", ["tool": "sponge", "points": "20,20,200,120"], lab: .adds("Saturate moves a and b")),
        ] + PixelBrush.Kind.allCases.map { on("pixel_brush", ["tool": .string($0.rawValue), "points": "20,20,200,120", "color": "$black"]) }
          + [on("pixel_brush", ["tool": "sharpen", "points": "20,20,200,120", "no_protect_detail": true]), on("pixel_brush", ["tool": "smudge", "points": "20,20,200,120", "sample_all": true])]
    }

    // MARK: retouching

    static let plane: (String, [String: JSON]) = ("vanishing_point", ["action": "add", "at": "20,20/220,10/220,150/20,140"])
    static var repairing: [Case] {
        let ca: [String: JSON] = ["layer": "Art", "rect": "100,55,40,40"], sel: JSON = "ellipse:90,50,50,50"
        let strokes: JSON = "100,70,140,80"
        return [
            c("content_aware_fill", ca),
            c("generative_fill", ["selection": sel], .refuses("Generative tools work in RGB Color and Grayscale")),
            c("hdr_toning", [:], .refuses("HDR Toning isn't available in a ")), c("hdr_toning", ["bits": 32], .refuses("HDR Toning isn't available in a ")),
            c("float_preview", ["exposure": 1], .refuses("32-bit Preview Options are for 32 Bits/Channel documents")),
            c("content_aware_fill", ca.merging(["output": "currentLayer"]) { $1 }), c("content_aware_fill", ca.merging(["output": "duplicateLayer", "color": "none"]) { $1 }),
            c("content_aware_fill", ca.merging(["rotation": "medium", "scale": true, "mirror": true, "color": "veryHigh", "sampling": "rectangular"]) { $1 }),
            c("content_aware_fill", ca.merging(["sample": "0,0,90,160"]) { $1 }),
            c("content_aware_move", ["layer": "Art", "selection": sel, "by": "60,10"]), c("content_aware_move", ["layer": "Art", "selection": sel, "by": "60,10", "mode": "extend", "color": 8]),
            c("content_aware_scale", ["layer": "Art", "width": 180]), c("content_aware_scale", ["layer": "Art", "height": 200, "protect": "skin"]),
            c("content_aware_scale", ["layer": "Word", "width_percent": 80]),
            c("patch", ["layer": "Art", "selection": sel, "by": "-60,0"]), c("patch", ["layer": "Art", "selection": sel, "by": "60,0", "mode": "destination"]),
            c("patch", ["layer": "Art", "selection": sel, "by": "-60,0", "content_aware": true, "color": 6]),
            c("retouch", ["layer": "Art", "tool": "spot-healing", "points": strokes, "size": 24]),
            c("retouch", ["layer": "Art", "tool": "healing", "points": strokes, "size": 24, "source": "40,40"]),
            c("retouch", ["layer": "Art", "tool": "clone", "points": strokes, "size": 24, "source": "40,40"]),
            c("retouch", ["layer": "Art", "tool": "clone", "points": strokes, "size": 24, "source": "40,40", "scale": "150,80", "angle": 30, "flip": "horizontal"]),
            c("retouch", ["layer": "Art", "tool": "remove", "points": strokes, "size": 24]),
            c("retouch", ["layer": "Art", "tool": "remove", "selection": sel]),
            c("retouch", ["layer": "Art", "tool": "red-eye", "points": "120,80"], .refuses("No red pupil")),
            c("merge", ["action": "down", "layers": "Retouch"], after: [("retouch", ["layer": "Art", "tool": "healing", "points": strokes, "size": 24, "source": "40,40"])]),
            c("vanishing_point", ["layer": "Art", "action": "stamp", "at": "120,80/150,90", "source": "60,60", "diameter": 40], after: [plane]),
            c("vanishing_point", ["layer": "Art", "action": "stamp", "at": "120,80/150,90", "source": "60,60", "diameter": 40, "heal": "on"], after: [plane]),
            c("vanishing_point", ["layer": "Art", "action": "brush", "at": "120,80/150,90", "color": "black", "diameter": 40], .adds("its black is RGB's, four inks through the profile"), after: [plane]),
            c("vanishing_point", ["layer": "Art", "action": "brush", "at": "120,80/150,90", "color": "$black", "diameter": 40], after: [plane]),
            c("vanishing_point", ["layer": "Art", "action": "copy", "area": "40,40/90,90", "to": "160,90"], after: [plane]),
            c("vanishing_point", ["layer": "Art", "action": "fill", "area": "40,40/90,90", "from": "160,90"], after: [plane]),
            c("refine_mask", ["layer": "Art", "radius": 6, "output": "new-layer", "decontaminate": 60, "selection": "ellipse:40,30,120,90"]),
            c("refine_mask", ["layer": "Art", "radius": 6, "output": "new-layer-with-mask", "selection": "ellipse:40,30,120,90"]),
            c("refine_mask", ["layer": "Art", "radius": 6, "output": "new-document", "out": "$out/cut.photon", "decontaminate": 60, "selection": "ellipse:40,30,120,90"], look: "$out/cut.photon"),
            c("sky_replace", ["layer": "Art", "sky": "$rgb", "brush": "add:20,20,220,20@50"], .refuses("isn't available in a ")),
            c("sky_replace", ["layer": "Art", "sky": "$rgb", "brush": "add:20,20,220,20@50", "output": "duplicate-layer"], .refuses("isn't available in a ")),
        ]
    }

    // MARK: the whole document

    static var changing: [Case] {
        [
            c("canvas", ["action": "canvas_size", "width": 300, "height": 200], lab: .adds("the new canvas is white paper")), c("canvas", ["action": "canvas_size", "width": 300, "height": 200, "color": "$grey"]),
            c("fit_image", ["width": 150, "height": 150]), c("fit_image", ["width": 480, "height": 900]),
            c("canvas", ["action": "image_size", "width": 150]), c("canvas", ["action": "image_size", "width": 400]),
            c("canvas", ["action": "rotate", "direction": "cw"]), c("canvas", ["action": "rotate", "direction": 17], lab: .adds("the new canvas is white paper")), c("canvas", ["action": "rotate", "direction": 17, "color": "$grey"]), c("canvas", ["action": "rotate", "direction": "flip-h"]),
            c("crop", ["rect": "20,20,150,100"]), c("crop", ["rect": "20,20,150,100", "delete_pixels": true]), c("crop", ["rect": "40,30,120,80", "angle": 12, "delete_pixels": true]),
            c("crop", ["corners": "20,20,210,30,200,140,30,130"]), c("crop", ["rect": "-30,-20,300,200", "fill": "content-aware"]),
            c("crop", ["rect": "-30,-20,300,200", "fill": "generative-expand"], .refuses("Generative tools work in RGB Color and Grayscale")),
            c("crop", ["rect": "20,20,150,100", "size": "300x200"]), c("crop", ["straighten": "10,10,230,30"]), c("crop", ["trim": "color"]),
            c("crop_straighten", ["scan": "$scan", "out": "$out"], look: "$out/*"), c("crop_straighten", ["scan": "$scanTif", "out": "$out"], lab: .adds("the file is RGB"), look: "$out/*"),
            c("timeline", ["action": "create"]), c("timeline", ["action": "tween", "count": 2], after: [("timeline", ["action": "create"]), ("timeline", ["action": "new"]), ("set", ["layer": "Art", "set": ["opacity=0.4"]])]),
            c("timeline", ["action": "to-layers"], after: [("timeline", ["action": "create"]), ("timeline", ["action": "new"])]),
            c("video_timeline", ["action": "create"]), c("video_timeline", ["action": "set", "layer": "Art", "fade_in": 2], after: [("video_timeline", ["action": "create"]), ("video_timeline", ["action": "time", "at": 1])]),
            c("video_timeline", ["action": "to-frames"], after: [("video_timeline", ["action": "create", "end": 0.2])]),
            c("transform", ["layer": "Art", "action": "rotate-ccw"]), c("transform", ["layer": "Art", "action": "skew", "values": "12"]),
            c("transform", ["layer": "Art", "action": "distort", "values": "20,20,200,10,220,150,10,140"]), c("warp", ["layer": "Art", "style": "flag"]), c("warp", ["layer": "Word", "style": "arc"]),
            c("conditional_mode", ["source": "rgb", "target": "grayscale"]), c("conditional_mode", ["source": "all", "target": "rgb"], .adds("an RGB document")),
            c("mode", ["bits": 16]), c("mode", ["mode": "rgb"], .adds("an RGB document"), lab: .adds("an RGB document")),
            c("convert_profile", ["profile": "$profile"], .adds("the same document in the same profile, or its look in another")),
            c("assign_profile", ["profile": "$profile"]),
            c("channels", ["action": "split", "out": "$out"], after: [("merge", ["action": "flatten"])]), c("channels", ["action": "duplicate", "channel": "$channel"]), c("channels", ["action": "new-spot", "name": "Varnish", "color": "$grey"]),
            c("save_as", ["out": "$out/copy.photon"], look: "$out/copy.photon"), c("save_as", ["out": "$out/copy.photon", "merged": true], look: "$out/copy.photon"),
        ]
    }

    // MARK: out of the document

    static var leaving: [Case] {
        [
            c("render", ["out": "$out/look.png"]), c("render", ["out": "$out/tiles.png", "tile": 2]), c("render", ["out": "$out/plate.png", "proof": "cyan"]), c("export", ["out": "$out/k.tif"]), c("export", ["out": "$out/k.jpg", "quality": 100]), c("export", ["out": "$out/k.tif", "width": 100]),
            c("export_psd", ["out": "$out/k.psd"]), c("export_psd", ["out": "$out/k.psb"]),
            c("image_processor", ["files": ["$doc"], "out": "$out", "types": ["tiff", "psd"]]), c("image_processor", ["files": ["$doc"], "out": "$out", "types": ["tiff", "psd"], "fit": "100x100", "no_icc": true]),
            c("slice", ["action": "export", "folder": "$out", "all": true], after: [("slice", ["action": "add", "rect": "20,20,90,90"])]),
            c("slice", ["action": "add", "layer": "Art"]),
            c("save_for_web", ["out": "$out/web.jpg", "format": "jpg"]),
            c("artboard", ["action": "export", "folder": "$out", "format": "pdf"], after: [("artboard", ["action": "add", "rect": "0,0,120,100", "layers": ["Art"], "background": "white"])]),
            c("export_files", ["mode": "layers", "out": "$out", "format": "tiff"]), c("export_files", ["mode": "layers", "out": "$out", "format": "psd", "trim": true]),
            c("export_files", ["mode": "paths", "out": "$out/bounds.ai", "path": "bounds"]), c("export_files", ["mode": "lookup", "out": "$out"], .refuses("isn't available in a ")),
            c("export_files", ["mode": "zoomify", "out": "$out"]), c("export_files", ["mode": "package", "out": "$out"]),
            c("export_files", ["mode": "assets", "out": "$out/assets"], after: [("set", ["layer": "Art", "set": ["name=art.png, 50% art.jpg"]])]),
        ]
    }

    // MARK: running one

    /// One picture for both modes: `ink` = black ink, or how dark Lab's lightness is (0…1).
    static func dark(_ x: Int, _ y: Int) -> Double {
        if (62..<98).contains(y) { return 1 }                                             // the band of solid black
        let stripe = (x + y) / 6 % 2 == 0 ? 0.12 : 0
        return min(max(0.1 + 0.5 * Double(x) / Double(width) + stripe + (abs(x - 190) < 14 && abs(y - 130) < 14 ? 0.25 : 0), 0), 1)
    }
    /// Lab's a and b in the picture: a green sRGB can't hold, so a way through RGB shows.
    static let a = 28, b = 188
    static func pixels(_ w: Int, _ h: Int, lab: Bool, bits: Int = 8, _ dark: (Int, Int) -> Double) -> InkBitmap {
        InkBitmap.make(w, h, bits: bits, ink: { i, c in
            let d = dark(i % w, i / w)
            guard lab else { return c == 3 ? Int((d * 255).rounded()) * 257 : 0 }
            return 65535 - (c == 0 ? Int(((0.9 - 0.7 * d) * 255).rounded()) : c == 1 ? a : b) * 257
        }, lab: lab)!
    }

    struct Kit: Sendable { let folder: URL, lab: Bool }
    /// The documents and files the commands work on, made once for each mode.
    static let kits: [Bool: Result<Kit, Error>] = [false: Result { try kit(lab: false) }, true: Result { try kit(lab: true) }]
    static func words(lab: Bool) -> [String: String] {
        lab ? ["$black": "lab(20/-100/60)", "$white": "lab(90/-100/60)", "$grey": "lab(55/-100/60)", "$profile": "Lab", "$channel": "lightness", "$sweep": "Sweep Lab"]
            : ["$black": "cmyk(0/0/0/100)", "$white": "cmyk(0/0/0/0)", "$grey": "cmyk(0/0/0/45)", "$profile": InkProfile.working.name, "$channel": "black", "$sweep": "Sweep CMYK"]
    }

    static func document(_ url: URL, _ w: Int, _ h: Int, lab: Bool, layers: Bool = true, _ dark: (Int, Int) -> Double) throws {
        let p = try DocumentPackage(directory: url)
        let canvas = DocCanvas(width: w, height: h, ppi: 72, colorSpace: lab ? .lab : .workingCMYK, bitDepth: 8)
        func layer(_ name: String, _ d: (Int, Int) -> Double) throws -> DocLayer {
            DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: try p.addAsset(ink: pixels(w, h, lab: lab, d)))), name: name)
        }
        var bg = try layer(DocumentFactory.backgroundName, layers ? { x, _ in 0.05 + 0.2 * Double(x) / Double(w) } : dark)
        DocumentFactory.lockAsBackground(&bg)
        try p.write(PhotonDocument(canvas: canvas, layers: layers ? [bg, try layer("Art", dark)] : [bg]))
    }

    static func kit(lab: Bool) throws -> Kit {
        let f = Sandbox.dir()
        let base = f.appendingPathComponent("base.photon"), scan = f.appendingPathComponent("scan.photon"), other = f.appendingPathComponent("other.photon")
        try document(base, width, height, lab: lab, dark)
        try document(other, width, height, lab: lab) { x, y in min(0.2 + Double(y) / Double(height) * 0.6, 1) }
        // two prints on a scanner's plain lid
        try document(scan, 400, 240, lab: lab, layers: false) { x, y in
            for (cx, cy, t) in [(110.0, 120.0, 0.08), (290.0, 118.0, -0.05)] {
                let u = (Double(x) - cx) * cos(t) + (Double(y) - cy) * sin(t), v = -(Double(x) - cx) * sin(t) + (Double(y) - cy) * cos(t)
                if abs(u) < 70, abs(v) < 85 { return 0.45 + 0.5 * (sin(u / 9) * cos(v / 13) + 1) / 2 }
            }
            return 0.02
        }
        _ = Sandbox.photo(f, "photo.png", w: width, h: height, tint: (0, 30, 90))
        let cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        try cube.write(to: f.appendingPathComponent("same.cube"), atomically: true, encoding: .utf8)
        return Kit(folder: f, lab: lab)
    }

    static func fill(_ v: JSON, _ w: [String: String]) -> JSON {
        switch v {
        case .string(var s):
            for (k, r) in w.sorted(by: { $0.key.count > $1.key.count }) { s = s.replacingOccurrences(of: k, with: r) }
            return .string(s)
        case .array(let a): return .array(a.map { fill($0, w) })
        case .object(let o): return .object(o.mapValues { fill($0, w) })
        default: return v
        }
    }
    static func call(_ tool: String, _ args: [String: JSON], _ w: [String: String]) async throws -> JSON {
        guard let t = Tools.all.first(where: { $0.name == "photon_doc_\(tool)" }) else { throw AgentError.badArgument("no tool \(tool)") }
        return try await t.call(fill(.object(args.filter { $0.value != .null }), w)).json
    }

    /// The most cyan, magenta or yellow in a picture, in levels of 255 (or how far a and b are from the
    /// picture's), and where. `outside`: leave this part out.
    static func stray(_ v: InkBitmap, lab: Bool, outside: CGRect? = nil) -> (Double, String) {
        guard let p = InkBitmap.words(v.cmy) else { return (999, "no pixels") }
        let w = v.cmy.width
        var worst = 0.0, at = ""
        for i in 0..<(p.count / 4) {
            let t = Double(p[i * 4 + 3])
            if t == 0 { continue }
            if let outside, outside.contains(CGPoint(x: Double(i % w) + 0.5, y: Double(i / w) + 0.5)) { continue }
            for c in (lab ? 1 : 0)..<3 {
                let want = lab ? t * Double(c == 1 ? a : b) / 255 : t
                let off = abs(want - Double(p[i * 4 + c])) / 257
                if off > worst { worst = off; at = "\(i % w),\(i / w)" }
            }
        }
        return (worst, at)
    }

    /// What is wrong with a document: its picture, and each layer by itself.
    static func faults(_ url: URL, lab: Bool, outside: CGRect? = nil) throws -> [String] {
        let p = try DocumentPackage(directory: url), doc = try p.read(), r = DocumentRenderer(package: p)
        guard lab ? doc.canvas.isLab : doc.canvas.isCMYK else { return ["\(url.lastPathComponent) is \(doc.canvas.modeLabel)"] }
        var out: [String] = []
        func look(_ pic: InkPicture, _ what: String) {
            guard let b = pic.bitmap(bits: 16) else { out.append("\(what): no picture"); return }
            let (s, at) = stray(b, lab: lab, outside: outside)
            if s > (lab ? 1.05 : 0.5) { out.append("\(what): \(String(format: "%.1f", s)) levels at \(at)") }
        }
        look(r.ink(doc), "picture")
        if out.isEmpty {
            func each(_ ls: [DocLayer]) {
                for l in ls {
                    if case .group(let g) = l.content { each(g.children); continue }
                    if l.name == "Dodge & Burn" { continue }          // Soft Light's grey: seen only through the layer below
                    look(r.ink(doc, layers: [l.id]), "layer \(l.name)")
                }
            }
            each(doc.layers)
        }
        return out
    }

    /// Nil when the command does what it should.
    static func run(_ k: Case, lab: Bool) async -> String? {
        do {
            let kit = try kits[lab]!.get(), dir = Sandbox.dir(), fm = FileManager.default
            defer { try? fm.removeItem(at: dir) }
            let out = dir.appendingPathComponent("out")
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            for n in ["base", "other", "scan"] { try fm.copyItem(at: kit.folder.appendingPathComponent("\(n).photon"), to: dir.appendingPathComponent("\(n).photon")) }
            for n in ["photo.png", "same.cube"] { try fm.copyItem(at: kit.folder.appendingPathComponent(n), to: dir.appendingPathComponent(n)) }
            var w = words(lab: lab)
            w["$doc"] = dir.appendingPathComponent("base.photon").path; w["$other"] = dir.appendingPathComponent("other.photon").path; w["$scan"] = dir.appendingPathComponent("scan.photon").path
            w["$out"] = out.path; w["$rgb"] = dir.appendingPathComponent("photo.png").path; w["$cube"] = dir.appendingPathComponent("same.cube").path
            w["$scanTif"] = dir.appendingPathComponent("scan.tif").path
            for e in ["tif", "jpg", "psd"] { w["$\(e)"] = dir.appendingPathComponent("files.\(e)").path }
            // the files a case names, written from the documents
            let used = (k.after.map { JSON.object($0.1).serialized() } + [JSON.object(k.args).serialized()]).joined()
            if used.contains("$tif") { _ = try await call("export", ["doc": "$doc", "out": "$tif"], w) }
            if used.contains("$jpg") { _ = try await call("export", ["doc": "$doc", "out": "$jpg", "quality": 100], w) }
            if used.contains("$psd") { _ = try await call("export_psd", ["doc": "$doc", "out": "$psd"], w) }
            if used.contains("$scanTif") { _ = try await call("export", ["doc": "$scan", "out": "$scanTif"], w) }
            _ = try await call("add_layer", ["doc": "$doc", "text": "Ink", "size": 60, "color": "$black", "at": "20,20", "name": "Word"], w)
            _ = try await call("add_layer", ["doc": "$doc", "shape": "rect:150,20,60,30", "fill": "$grey", "name": "Box"], w)
            for (t, a) in k.after { _ = try await call(t, a, w) }

            let want = lab ? k.lab : k.cmyk
            do { _ = try await call(k.tool, k.args, w) } catch {
                let said = error.localizedDescription
                if case .refuses(let words) = want { return said.contains(words) ? nil : "refused, but said: \(said)" }
                return "refused: \(said)"
            }
            var area: CGRect?
            switch want {
            case .refuses: return "wasn't refused"
            case .adds: return nil
            case .within(let r, _): area = r
            case .keeps: break
            }
            let look: [URL] = if k.look == "$out/*" {
                try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).filter { $0.pathExtension == "photon" }
            } else { [URL(fileURLWithPath: fill(.string(k.look), w).string!)] }
            if look.isEmpty { return "made nothing" }
            var bad = try look.flatMap { try faults($0, lab: lab, outside: area) }
            // the print files it wrote
            for f in try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).flatMap({ f in
                ["TIFF", "PSD"].contains(f.lastPathComponent) ? try fm.contentsOfDirectory(at: f, includingPropertiesForKeys: nil) : [f]                // Image Processor's
            }) where !lab && ["tif", "psd", "psb"].contains(f.pathExtension) {
                let back = dir.appendingPathComponent("back-\(f.lastPathComponent).photon")
                _ = f.pathExtension == "tif" ? try await call("new", ["doc": .string(back.path), "from": .string(f.path)], w) : try await call("import_psd", ["psd": .string(f.path), "out": .string(back.path)], w)
                bad += try faults(back, lab: false).map { "\(f.lastPathComponent), \($0)" }
            }
            return bad.isEmpty ? nil : bad.joined(separator: "; ")
        } catch { return "couldn't start: \(error.localizedDescription)" }
    }
}

@Suite(.serialized) struct InkSweepTests {
    init() { _ = Sandbox.ready }

    @Test func everyCommandIsHere() {
        let here = Set(InkSweep.cases.map { "photon_doc_\($0.tool)" }).union(InkSweep.exempt.keys.map { "photon_doc_\($0)" })
        let all = Tools.all.map(\.name).filter { $0.hasPrefix("photon_doc_") }
        #expect(all.filter { !here.contains($0) } == [], "Add a case to InkSweep for each: what it does to a CMYK document's inks.")
        #expect(here.subtracting(all) == [], "These commands are gone.")
    }

    func sweep(lab: Bool) async {
        let only = ProcessInfo.processInfo.environment["INK_SWEEP"]
        for k in InkSweep.cases where only.map({ k.name.contains($0) }) ?? true {
            if let bad = await InkSweep.run(k, lab: lab) { Issue.record("\(lab ? "Lab" : "CMYK") \(k.name): \(bad)") }
        }
    }
    @Test func blackInkStaysBlackInk() async { await sweep(lab: false) }
    @Test func labStaysLab() async { await sweep(lab: true) }
}
