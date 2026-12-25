import Foundation

// Every command of Compose whose key can be changed in Edit ▸ Keyboard Shortcuts…, in the menus'
// order: the ones with a key in Photoshop's defaults (their titles and keys come from
// `PSShortcutTable`), the ones without, and the tools. What each does is in the app
// (Photoshop/Shortcuts/PSShortcutActions.swift and PSMenuActions.swift). What isn't here has a key
// that stays: gestures, ⌥ and ⇧⌥ keys, digits, Tab, Space, arrows (`PSShortcutTable`).

public struct PSCommand: Sendable, Identifiable, Equatable {
    /// The dialog's Shortcuts For.
    public enum Area: String, Sendable, CaseIterable {
        case menus, tools
        public var label: String { self == .menus ? "Application Menus" : "Tools" }
    }

    public let id: String
    public let area: Area
    /// The menus it sits in, outermost first: ["Layer", "Layer Mask"].
    public let path: [String]
    public let title: String
    public let defaults: [PSKeyCombo]
    /// The tool's raw value, for a tool.
    public var tool: String?
    /// Tools of one tool-bar group may share a letter (⇧ cycles them).
    public var group: Int?

    /// "Edit ▸ Cut", "Brush Tool".
    public var place: String {
        let t = title.hasSuffix("…") ? String(title.dropLast()) : title
        return area == .menus ? (path + [t]).joined(separator: " ▸ ") : t
    }
}

public enum PSCommandTable {
    public static let all: [PSCommand] = menus + tools

    public static func command(_ id: String) -> PSCommand? { byID[id] }
    /// The command that shows a panel: some have one with a key in place of "window.…".
    public static func command(panel id: String) -> String {
        ["window." + id, "panels." + id].first { byID[$0] != nil } ?? (id == "colorPicker" ? "panels.color" : "window." + id)
    }
    public static func isEditable(_ id: String) -> Bool { byID[id] != nil }
    public static func commands(_ area: PSCommand.Area) -> [PSCommand] { area == .menus ? menus : tools }

    private static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    // MARK: Menus

    private enum Item {
        /// One `PSShortcutTable` has (with the menu's own title, when that differs).
        case keyed(String, String? = nil)
        /// One Photoshop gives no key.
        case plain(String, String)
        case menu(String, [Item])
    }

    private static func k(_ id: String, _ title: String? = nil) -> Item { .keyed(id, title) }
    private static func p(_ id: String, _ title: String) -> Item { .plain(id, title) }

    private static func flat(_ items: [Item], in path: [String]) -> [PSCommand] {
        items.flatMap { i -> [PSCommand] in
            switch i {
            case .keyed(let id, let title):
                let e = PSShortcutTable.entry(id)
                return [PSCommand(id: id, area: .menus, path: path, title: title ?? e?.title ?? id, defaults: e?.combos ?? [])]
            case .plain(let id, let title): return [PSCommand(id: id, area: .menus, path: path, title: title, defaults: [])]
            case .menu(let name, let inner): return flat(inner, in: path + [name])
            }
        }
    }

    static let menus: [PSCommand] = [("File", file), ("Edit", edit), ("Image", image), ("Layer", layer), ("Type", type), ("Select", select),
                                     ("Filter", filter), ("View", view), ("Window", window)].flatMap { flat($0.1, in: [$0.0]) }

    private static let file: [Item] = [
        k("file.new"), k("file.open"), k("file.openAs"), p("file.openAsSmartObject", "Open as Smart Object…"), k("file.close"), k("file.closeAll"), k("file.closeOthers"),
        k("file.save"), k("file.saveAs"), k("file.saveCopyPSD"), k("file.revert"),
        p("file.placeEmbedded", "Place Embedded…"), p("file.placeLinked", "Place Linked…"),
        .menu("Export", [
            p("file.quickExport", "Quick Export as PNG"), k("file.exportAs"), k("file.saveForWeb"), p("file.artboardsToFiles", "Artboards to Files…"), p("file.artboardsToPDF", "Artboards to PDF…"),
            p("file.compsToFiles", "Layer Comps to Files…"), p("file.compsToPDF", "Layer Comps to PDF…"),
            p("file.dataSetsToFiles", "Data Sets as Files…"), p("file.layersToFiles", "Layers to Files…"), p("file.pathsToIllustrator", "Paths to Illustrator…"),
            p("file.lookupTables", "Color Lookup Tables…"), p("file.zoomify", "Zoomify…"), p("file.renderVideo", "Render Video…"),
        ]),
        .menu("Generate", [p("file.imageAssets", "Image Assets")]),
        p("file.package", "Package…"),
        .menu("Automate", [
            p("file.batch", "Batch…"), p("file.pdfPresentation", "PDF Presentation…"), p("file.createDroplet", "Create Droplet…"), p("file.cropAndStraighten", "Crop and Straighten Photos"), p("file.contactSheet", "Contact Sheet II…"),
            p("file.conditionalMode", "Conditional Mode Change…"), p("file.fitImage", "Fit Image…"), p("file.lensCorrectionBatch", "Lens Correction…"),
            p("file.mergeToHDRPro", "Merge to HDR Pro…"), p("file.photomerge", "Photomerge…"),
        ]),
        .menu("Scripts", [
            p("file.imageProcessor", "Image Processor…"),
            p("file.deleteEmptyLayers", "Delete All Empty Layers"), p("file.flattenEffects", "Flatten All Layer Effects"), p("file.flattenMasks", "Flatten All Masks"),
            p("file.loadFilesIntoStack", "Load Files into Stack…"), p("file.statistics", "Statistics…"),
        ]),
        .menu("Import", [p("file.importDataSets", "Variable Data Sets…"), p("file.videoFrames", "Video Frames to Layers…")]),
        k("file.info"), k("file.print"), k("file.printOne"),
    ]

    private static let edit: [Item] = [
        k("edit.undo"), k("edit.redo"), k("edit.toggleLastState"), k("edit.fade"), k("edit.cut"), k("edit.copy"), k("edit.copyMerged"), k("edit.paste"),
        .menu("Paste Special", [p("edit.pasteWithoutFormatting", "Paste without Formatting"), k("edit.pasteInPlace"), k("edit.pasteInto"), p("edit.pasteOutside", "Paste Outside")]),
        p("edit.clearArea", "Clear"), k("edit.search"), p("edit.checkSpelling", "Check Spelling…"), p("edit.findReplace", "Find and Replace Text…"),
        k("edit.fill"), p("selection.stroke", "Stroke…"), p("selection.contentAwareFill", "Content-Aware Fill…"),
        p("edit.generativeFill", "Generative Fill…"), p("edit.generateImage", "Generate Image…"), k("edit.contentAwareScale"),
        p("edit.skyReplacement", "Sky Replacement…"), p("edit.puppetWarp", "Puppet Warp"), p("edit.perspectiveWarp", "Perspective Warp"), p("edit.defineBrush", "Define Brush Preset…"), p("edit.definePattern", "Define Pattern…"),
        p("edit.defineShape", "Define Custom Shape…"), k("edit.freeTransform"),
        .menu("Transform", [
            k("edit.transformAgain", "Again"), p("transform.scale", "Scale"), p("transform.rotate", "Rotate"), p("transform.skew", "Skew"), p("transform.distort", "Distort"),
            p("transform.perspective", "Perspective"), p("transform.warp", "Warp"), p("transform.rotate180", "Rotate 180°"), p("transform.rotateCW", "Rotate 90° Clockwise"),
            p("transform.rotateCCW", "Rotate 90° Counter Clockwise"), p("transform.flipH", "Flip Horizontal"), p("transform.flipV", "Flip Vertical"),
        ]),
        p("edit.autoAlign", "Auto-Align Layers…"), p("edit.autoBlend", "Auto-Blend Layers…"),
        .menu("Purge", [p("purge.undo", "Undo"), p("purge.clipboard", "Clipboard"), p("purge.histories", "Histories"), p("purge.all", "All")]),
        .menu("Presets", [p("edit.presetManager", "Preset Manager…"), p("edit.exchangePresets", "Export/Import Presets…")]),
        k("edit.colorSettings"), p("edit.assignProfile", "Assign Profile…"), p("edit.convertProfile", "Convert to Profile…"), k("edit.keyboardShortcuts"), k("edit.menus"), p("edit.toolbar", "Toolbar…"), k("edit.preferences"),
    ]

    private static let image: [Item] = [
        .menu("Mode", [p("image.bitmap", "Bitmap…"), p("image.grayscale", "Grayscale"), p("image.duotone", "Duotone…"), p("image.indexed", "Indexed Color…"),
                       p("image.rgbColor", "RGB Color"), p("image.cmykColor", "CMYK Color"), p("image.labColor", "Lab Color"), p("image.multichannel", "Multichannel"),
                       p("image.bits8", "8 Bits/Channel"), p("image.bits16", "16 Bits/Channel"), p("image.bits32", "32 Bits/Channel"), p("image.colorTable", "Color Table…")]),
        .menu("Adjustments", [
            p("image.brightnessContrast", "Brightness/Contrast…"), k("image.levels"), k("image.curves"), p("image.exposure", "Exposure…"),
            p("image.vibrance", "Vibrance…"), k("image.hueSaturation"), k("image.colorBalance"), k("image.blackWhite"), p("image.photoFilter", "Photo Filter…"),
            p("image.channelMixer", "Channel Mixer…"), p("image.colorLookup", "Color Lookup…"),
            k("image.invert"), p("image.posterize", "Posterize…"), p("image.threshold", "Threshold…"), p("image.gradientMap", "Gradient Map…"), p("image.selectiveColor", "Selective Color…"),
            p("image.shadowsHighlights", "Shadows/Highlights…"), p("image.hdrToning", "HDR Toning…"), k("image.desaturate"),
            p("image.matchColor", "Match Color…"), p("image.replaceColor", "Replace Color…"), p("image.equalize", "Equalize"),
        ]),
        k("image.autoTone"), k("image.autoContrast"), k("image.autoColor"), k("image.imageSize"), k("image.canvasSize"),
        .menu("Image Rotation", [
            p("image.rotate180", "180°"), p("image.rotate90CW", "90° Clockwise"), p("image.rotate90CCW", "90° Counter Clockwise"),
            p("image.rotateArbitrary", "Arbitrary…"), p("image.flipH", "Flip Canvas Horizontal"), p("image.flipV", "Flip Canvas Vertical"),
        ]),
        p("image.crop", "Crop"), p("image.trim", "Trim…"), p("image.revealAll", "Reveal All"), p("image.duplicate", "Duplicate…"),
        p("image.applyImage", "Apply Image…"), p("image.calculations", "Calculations…"),
        .menu("Variables", [p("image.variables", "Define…"), p("image.dataSets", "Data Sets…")]), p("image.applyDataSet", "Apply Data Set…"),
        p("image.trap", "Trap…"),
        .menu("Analysis", [
            .menu("Set Measurement Scale", [p("image.measurementScaleDefault", "Default"), p("image.measurementScaleCustom", "Custom…")]),
            .menu("Select Data Points", [p("image.measurementDataPoints", "Custom…")]),
            k("image.recordMeasurements"), p("image.rulerTool", "Ruler Tool"), p("image.countTool", "Count Tool"), p("image.placeScaleMarker", "Place Scale Marker…"),
        ]),
    ]

    private static let layer: [Item] = [
        .menu("New", [
            k("layer.newDialog", "Layer…"), k("layer.new", "Layer without the Dialog"), p("layer.fromBackground", "Layer from Background…"),
            p("layer.groupFromLayers", "Group from Layers…"), p("layer.frameFromLayers", "Frame from Layers…"), p("layer.convertToFrame", "Convert to Frame"),
            p("layer.artboard", "Artboard…"), p("layer.artboardFromGroup", "Artboard from Group…"), p("layer.artboardFromLayers", "Artboard from Layers…"),
            k("layer.viaCopy"), k("layer.viaCut"),
        ]),
        p("layer.copyCSS", "Copy CSS"), p("layer.copySVG", "Copy SVG"),
        p("layer.duplicate", "Duplicate Layer…"), .menu("Delete", [p("layer.delete", "Layer"), p("layer.deleteHidden", "Hidden Layers")]),
        p("layer.rename", "Rename Layer…"), k("layer.quickExport"), k("layer.exportAs"),
        .menu("Layer Style", [p("style.blending", "Blending Options…")] + LayerStyleKind.allCases.map { p("style.\($0.rawValue)", $0.label + "…") } + [
            p("style.copy", "Copy Layer Style"), p("style.paste", "Paste Layer Style"), p("style.clear", "Clear Layer Style"),
            p("style.globalLight", "Global Light…"), p("style.createLayers", "Create Layers"), p("style.toggleAll", "Hide All Effects"),
        ]),
        .menu("Smart Filter", [
            p("smartFilter.enable", "Disable Smart Filters"), p("smartFilter.mask", "Delete Filter Mask"), p("smartFilter.maskEnable", "Disable Filter Mask"),
            p("smartFilter.clear", "Clear Smart Filters"),
        ]),
        .menu("New Fill Layer", [p("fillLayer.solid", "Solid Color…"), p("fillLayer.gradient", "Gradient…"), p("fillLayer.pattern", "Pattern…")]),
        .menu("New Adjustment Layer", Adjustment.Kind.documentGroups.flatMap { $0 }.map { p("adjustmentLayer.\($0.rawValue)", $0.label + "…") }),
        p("layer.contentOptions", "Layer Content Options…"),
        .menu("Layer Mask", [
            p("layerMask.revealAll", "Reveal All"), p("layerMask.hideAll", "Hide All"), p("layerMask.revealSelection", "Reveal Selection"),
            p("layerMask.hideSelection", "Hide Selection"), p("layerMask.fromTransparency", "From Transparency"), p("layerMask.delete", "Delete"), p("layerMask.apply", "Apply"), p("layerMask.enable", "Disable"),
            p("layerMask.link", "Unlink"), p("layerMask.invert", "Invert"), k("mask.target"), k("mask.targetComposite"),
        ]),
        .menu("Vector Mask", [
            p("vectorMask.revealAll", "Reveal All"), p("vectorMask.hideAll", "Hide All"), p("vectorMask.currentPath", "Current Path"),
            p("vectorMask.delete", "Delete"), p("vectorMask.enable", "Disable"), p("vectorMask.rasterize", "Rasterize"),
        ]),
        p("layer.maskObjects", "Mask All Objects"),
        .menu("Smart Objects", [
            p("smartObject.convert", "Convert to Smart Object"), p("smartObject.embed", "Embed Linked"), p("smartObject.toLinked", "Convert to Linked…"),
            p("smartObject.update", "Update Modified Content"), p("smartObject.edit", "Edit Contents"), p("smartObject.relink", "Relink to File…"),
            p("smartObject.reveal", "Reveal in Finder"),
            .menu("Stack Mode", [p("smartObject.stack.none", "None")] + StackMode.allCases.map { p("smartObject.stack.\($0.rawValue)", $0.label) }),
        ]),
        .menu("Video Layers", [p("videoLayer.fromFile", "New Video Layer from File…")]),
        .menu("Rasterize", LayerRasterize.Kind.allCases.map { p("rasterize.\($0.rawValue)", $0.label) }),
        p("layer.newSlice", "New Layer Based Slice"),
        k("layer.clip"), k("layer.group"), k("layer.ungroup"), k("layer.hide"),
        .menu("Arrange", [k("layer.front"), k("layer.forward"), k("layer.backward"), k("layer.back"), p("layer.reverse", "Reverse")]),
        .menu("Combine Shapes", [
            p("shapes.unite", "Unite Shapes"), p("shapes.subtract", "Subtract Front Shape"), p("shapes.intersect", "Unite Shapes at Overlap"),
            p("shapes.exclude", "Subtract Shapes at Overlap"),
        ]),
        .menu("Align", [
            p("align.top", "Top Edges"), p("align.verticalCenter", "Vertical Centers"), p("align.bottom", "Bottom Edges"), p("align.left", "Left Edges"),
            p("align.horizontalCenter", "Horizontal Centers"), p("align.right", "Right Edges"),
        ]),
        .menu("Distribute", [
            p("distribute.top", "Top Edges"), p("distribute.verticalCenter", "Vertical Centers"), p("distribute.bottom", "Bottom Edges"),
            p("distribute.left", "Left Edges"), p("distribute.horizontalCenter", "Horizontal Centers"), p("distribute.right", "Right Edges"),
            p("distribute.horizontally", "Horizontally"), p("distribute.vertically", "Vertically"),
        ]),
        k("layer.lock"), p("layer.link", "Link Layers"), p("layer.selectLinked", "Select Linked Layers"), k("layer.merge"), k("layer.mergeVisible"),
        k("layer.stampVisible"), p("layer.flatten", "Flatten Image"),
        .menu("Matting", [
            p("matting.decontaminate", "Color Decontaminate…"), p("matting.defringe", "Defringe…"), p("matting.black", "Remove Black Matte"),
            p("matting.white", "Remove White Matte"),
        ]),
    ]

    private static let type: [Item] = [
        .menu("Panels", [p("type.characterPanel", "Character Panel"), p("type.paragraphPanel", "Paragraph Panel"), p("type.glyphsPanel", "Glyphs Panel"),
                          p("type.characterStylesPanel", "Character Styles Panel"), p("type.paragraphStylesPanel", "Paragraph Styles Panel")]),
        .menu("Anti-Alias", TextAntiAlias.allCases.map { p("type.aa.\($0.rawValue)", $0.rawValue.capitalized) }),
        .menu("Orientation", [p("type.horizontal", "Horizontal"), p("type.vertical", "Vertical")]),
        .menu("OpenType", TypeFeature.menu.map { p("type.openType.\($0.rawValue)", $0.label) }),
        p("type.toggleParagraph", "Convert to Paragraph Text"), p("type.workPath", "Create Work Path"), p("type.convertToShape", "Convert to Shape"),
        p("type.rasterize", "Rasterize Type Layer"), p("type.warp", "Warp Text…"),
        p("type.loadDefaultStyles", "Load Default Type Styles"), p("type.saveDefaultStyles", "Save Default Type Styles"),
        p("type.matchFont", "Match Font…"), p("type.updateAll", "Update All Text Layers"), p("type.missingFonts", "Manage Missing Fonts…"),
        p("type.loremIpsum", "Paste Lorem Ipsum"),
    ]

    private static let select: [Item] = [
        k("select.all"), k("select.deselect"), k("select.reselect"), k("select.inverse"), k("layer.selectAll", "All Layers"),
        p("layer.deselect", "Deselect Layers"), k("layer.find", "Find Layers"), p("layer.isolate", "Isolate Layers"),
        p("selection.colorRange", "Color Range…"), p("select.focusArea", "Focus Area…"), p("select.subject", "Subject"), p("select.sky", "Sky"),
        k("select.selectAndMask"),
        .menu("Modify", [p("select.border", "Border…"), p("select.smooth", "Smooth…"), p("select.expand", "Expand…"), p("select.contract", "Contract…"),
                         k("select.feather")]),
        p("select.grow", "Grow"), p("select.similar", "Similar"), p("select.transformSelection", "Transform Selection"), p("select.quickMask", "Edit in Quick Mask Mode"), p("selection.save", "Save Selection…"),
        p("selection.load", "Load Selection…"),
    ]

    private static let filter: [Item] = [
        k("filter.last"), p("filter.convert", "Convert for Smart Filters"), p("filter.neuralFilters", "Neural Filters…"), k("filter.adaptiveWideAngle"), k("filter.cameraRaw"), k("filter.lensCorrection"), k("filter.liquify"),
        k("filter.vanishingPoint"),
    ] + SmartFilterKind.menus.flatMap { title, kinds -> [Item] in
        [.menu(title, kinds.map { p("filter.\($0.rawValue)", $0.label + ($0.hasDialog ? "…" : "")) })] + (title == "Blur" ? [blurGallery] : [])
    } + [p("filter.plugIns", "Plug-ins…")]

    private static let blurGallery = Item.menu("Blur Gallery", [
        p("blurGallery.field", "Field Blur…"), p("blurGallery.iris", "Iris Blur…"), p("blurGallery.tilt", "Tilt-Shift…"), p("blurGallery.path", "Path Blur…"),
        p("blurGallery.spin", "Spin Blur…"),
    ])

    private static let view: [Item] = [
        .menu("Proof Setup", [
            p("proof.custom", "Custom…"), p("proof.cmyk", "Working CMYK"), p("proof.cyan", "Working Cyan Plate"), p("proof.magenta", "Working Magenta Plate"),
            p("proof.yellow", "Working Yellow Plate"), p("proof.black", "Working Black Plate"), p("proof.cmy", "Working CMY Plates"),
            p("proof.legacyMac", "Legacy Macintosh RGB (Gamma 1.8)"), p("proof.internet", "Internet Standard RGB (sRGB)"), p("proof.monitor", "Monitor RGB"),
            p("proof.protanopia", "Color Blindness - Protanopia-type"), p("proof.deuteranopia", "Color Blindness - Deuteranopia-type"),
            p("proof.photo", "Photo's Proof Profile"),
        ]),
        k("view.proofColors"), k("view.gamutWarning"), p("view.floatPreview", "32-bit Preview Options…"), k("view.zoomIn"), k("view.zoomOut"), k("view.fit"), k("view.actualPixels"),
        p("view.fitLayers", "Fit Layer(s) on Screen"), p("view.fitArtboard", "Fit Artboard on Screen"), p("view.200", "200%"), p("view.printSize", "Print Size"),
        p("view.actualSize", "Actual Size"), p("view.flip", "Flip Horizontal"), p("view.pattern", "Pattern Preview"),

        .menu("Screen Mode", [p("screenMode.standard", "Standard Screen Mode"), p("screenMode.menuBar", "Full Screen Mode With Menu Bar"),
                              p("screenMode.full", "Full Screen Mode")]),
        k("view.extras"),
        .menu("Show", [
            p("view.layerEdges", "Layer Edges"), p("view.selectionEdges", "Selection Edges"), p("view.pixelGrid", "Pixel Grid"),
            p("show.all", "All"), p("show.none", "None"), p("show.options", "Show Extras Options…"),
            k("view.guides"), k("view.grid"), p("view.smartGuides", "Smart Guides"), p("view.artboardNames", "Artboard Names"), p("view.slices", "Slices"),
            p("view.notes", "Notes"), p("view.count", "Count"), p("view.maskOverlay", "Mask Overlay"),
        ]),
        k("view.rulers"), k("view.snap"),
        .menu("Snap To", [
            p("snapTo.guides", "Guides"), p("snapTo.grid", "Grid"), p("snapTo.layers", "Layers"), p("snapTo.slices", "Slices"),
            p("snapTo.bounds", "Document Bounds"), p("snapTo.all", "All"), p("snapTo.none", "None"),
        ]),
        k("view.lockGuides"), p("view.clearGuides", "Clear Guides"), p("view.newGuide", "New Guide…"), p("view.guideLayout", "New Guide Layout…"),
        p("view.guidesFromShape", "New Guides From Shape"), p("view.lockSlices", "Lock Slices"),
        p("view.clearSlices", "Clear Slices"),
    ]

    private static let window: [Item] = [
        .menu("Arrange", DocPanes.Arrangement.allCases.map { p("arrange.\($0.rawValue)", $0.label) } + [
            p("arrange.cascade", "Cascade"), p("arrange.float", "Float in Window"), p("arrange.floatAll", "Float All in Windows"),
            p("arrange.matchZoom", "Match Zoom"), p("arrange.matchLocation", "Match Location"), p("arrange.matchRotation", "Match Rotation"), p("arrange.matchAll", "Match All"),
            p("arrange.newWindow", "New Window"),
        ]),
        p("window.histogram", "Histogram"), p("window.properties", "Properties"), k("panels.layers"), p("window.adjustments", "Adjustments"),
        p("window.channels", "Channels"),
        p("window.paths", "Paths"), p("window.character", "Character"), p("window.paragraph", "Paragraph"),
        p("window.characterStyles", "Character Styles"), p("window.paragraphStyles", "Paragraph Styles"), p("window.glyphs", "Glyphs"),
        p("window.swatches", "Swatches"), p("window.gradients", "Gradients"), p("window.brushes", "Brushes"), p("window.patterns", "Patterns"), p("window.navigator", "Navigator"), p("window.cloneSource", "Clone Source"), p("window.toolPresets", "Tool Presets"),
        p("window.styles", "Styles"), p("window.layerComps", "Layer Comps"), p("window.notes", "Notes"), p("window.history", "History"), k("panels.info"),
        k("panels.actions"), k("panels.brushSettings"), k("panels.color"), p("window.toolBar", "Tool Bar"), p("window.optionsBar", "Options Bar"), p("window.timeline", "Timeline"), p("window.measurementLog", "Measurement Log"),
        .menu("Channels Panel Menu", [
            p("channel.new", "New Channel…"), p("channel.duplicate", "Duplicate Channel…"), p("channel.delete", "Delete Channel"),
            p("channel.newSpot", "New Spot Channel…"), p("channel.mergeSpot", "Merge Spot Channel"), p("channel.options", "Channel Options…"), p("channel.split", "Split Channels"), p("channel.merge", "Merge Channels…"),
        ]),
    ]

    // MARK: Tools

    /// The tool bar's groups, top to bottom: raw value (the app's PSTool), name, Photoshop's letter.
    static let toolGroups: [[(String, String, String?)]] = [
        [("move", "Move", "v"), ("artboard", "Artboard", "v")],
        [("rectMarquee", "Rectangular Marquee", "m"), ("ellipseMarquee", "Elliptical Marquee", "m"), ("singleRowMarquee", "Single Row Marquee", nil),
         ("singleColumnMarquee", "Single Column Marquee", nil)],
        [("lasso", "Lasso", "l"), ("polygonLasso", "Polygonal Lasso", "l"), ("magneticLasso", "Magnetic Lasso", "l")],
        [("objectSelection", "Object Selection", "w"), ("quickSelection", "Quick Selection", "w"), ("magicWand", "Magic Wand", "w")],
        [("crop", "Crop", "c"), ("perspectiveCrop", "Perspective Crop", "c"), ("slice", "Slice", "c"), ("sliceSelect", "Slice Select", "c")],
        [("frame", "Frame", "k")],
        [("eyedropper", "Eyedropper", "i"), ("colorSampler", "Color Sampler", "i"), ("ruler", "Ruler", "i"), ("note", "Note", "i"), ("count", "Count", "i")],
        [("spotHealing", "Spot Healing Brush", "j"), ("healing", "Healing Brush", "j"), ("patch", "Patch", "j"), ("contentAwareMove", "Content-Aware Move", "j"),
         ("redEye", "Red Eye", "j"), ("remove", "Remove", "j")],
        [("brush", "Brush", "b"), ("pencil", "Pencil", "b"), ("mixerBrush", "Mixer Brush", "b")],
        [("cloneStamp", "Clone Stamp", "s")],
        [("historyBrush", "History Brush", "y")],
        [("eraser", "Eraser", "e"), ("backgroundEraser", "Background Eraser", "e"), ("magicEraser", "Magic Eraser", "e")],
        [("gradient", "Gradient", "g"), ("paintBucket", "Paint Bucket", "g")],
        [("blur", "Blur", nil), ("sharpen", "Sharpen", nil), ("smudge", "Smudge", nil)],
        [("dodge", "Dodge", "o"), ("burn", "Burn", "o"), ("sponge", "Sponge", "o")],
        [("pen", "Pen", "p"), ("freeformPen", "Freeform Pen", "p"), ("addAnchor", "Add Anchor Point", nil), ("deleteAnchor", "Delete Anchor Point", nil),
         ("convertPoint", "Convert Point", nil)],
        [("type", "Horizontal Type", "t"), ("verticalType", "Vertical Type", "t"), ("verticalTypeMask", "Vertical Type Mask", "t"),
         ("typeMask", "Horizontal Type Mask", "t")],
        [("pathSelection", "Path Selection", "a"), ("directSelection", "Direct Selection", "a")],
        [("rectangle", "Rectangle", "u"), ("ellipse", "Ellipse", "u"), ("triangle", "Triangle", "u"), ("polygon", "Polygon", "u"), ("line", "Line", "u"),
         ("customShape", "Custom Shape", "u")],
        [("hand", "Hand", "h"), ("rotateView", "Rotate View", "r")],
        [("zoom", "Zoom", "z")],
    ]

    static let tools: [PSCommand] = toolGroups.enumerated().flatMap { g, tools in
        tools.map { raw, name, key in
            PSCommand(id: "tool:" + raw, area: .tools, path: ["Tools"], title: name + " Tool", defaults: key.map { [PSKeyCombo($0)] } ?? [], tool: raw, group: g)
        }
    } + [
        single("tool.defaultColors", "Default Foreground/Background Colors", "d"), single("tool.swapColors", "Swap Foreground/Background Colors", "x"),
        single("tool.quickMask", "Quick Mask", "q"), single("tool.screenMode", "Cycle Screen Modes", "f"),
        single("layer.lockTransparency", "Lock Transparent Pixels", "/"),
        single("paint.smaller", "Decrease Brush Size", "["), single("paint.larger", "Increase Brush Size", "]"),
        single("paint.softer", "Decrease Brush Hardness", "shift+["), single("paint.harder", "Increase Brush Hardness", "shift+]"),
        single("paint.previousPreset", "Previous Brush Preset", ","), single("paint.nextPreset", "Next Brush Preset", "."),
    ]

    /// Photoshop lists these single keys with the tools too.
    private static func single(_ id: String, _ title: String, _ key: String) -> PSCommand {
        PSCommand(id: id, area: .tools, path: ["Colors, Modes and Brushes"], title: title, defaults: [PSKeyCombo(key)])
    }
}
