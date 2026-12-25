import Foundation
import PhotonCore

/// Harness flags for Photoshop mode (automated screenshots). Each feature adds its own flags in
/// its own `PSHarness` extension; `run` calls them in a fixed order after the library opened.
///
///   files:     --new-doc WxH[:white|black|transparent]  --doc <file.photon>  --edit-in-ps  --place <file>
///   psd:       --open-psd <file.psd>  --ps-export-psd <out.psd>  --ps-export-as-psd
///   layers:    --ps-new-layer  --ps-adjustment <kind>  --ps-fill <hex>  --ps-group  --ps-select-layer <name>  --ps-layer-set k=v
///   transform: --ps-transform x,y,scale,rotation  --ps-free-transform  --ps-canvas-size WxH  --ps-image-size WxH
///   masks:     --ps-mask reveal|hide  --ps-ai subject|sky|background|people  --ps-mask-overlay
///   cameraRaw: --ps-camera-raw (opens the window for the active image layer)
///   type:      --ps-type… (TypeTool.swift)  --ps-type-suite <folder>
///   chrome:    --ps-tool <rawValue>  (plus the existing --mode/--workspace flags)
///   cursors:   --ps-cursor-sheet <out.png>  --ps-cursor-live  (Chrome/PSCursorsHarness.swift)
///   menus:     --ps-context-menu <tool>[:transform|:selection][@x,y]  --ps-context-pick <title>  --ps-context-click
///   history/info/actions: --ps-history-*, --ps-action-*, --ps-act-*, --ps-panels, --ps-sampler, --ps-info (History/HistoryHarness.swift)
@MainActor enum PSHarness {
    static func run(_ a: [String], library: LibraryModel) async {
        let s = DocumentSession.shared
        await files(a, session: s, library: library)
        await actionsStart(a, session: s)              // history/info/actions: recording starts before the edits
        await psdOpen(a, session: s)
        await layers(a, session: s)
        await transform(a, session: s)
        await masks(a, session: s)
        await selections(a, session: s)
        await smartSelections(a, session: s)
        await paths(a, session: s)
        await typeTool(a, session: s)
        await TypeSuiteHarness.run(a, session: s)      // type on a path, type masks, styles, glyphs (Type/TypeSuiteHarness.swift)
        await shapes(a, session: s)
        await painting(a, session: s)
        await styles(a, session: s)
        if a.contains("--ps-sh-more") { ShadowsHighlightsUI.shared.showMore = true }
        await smartFilters(a, session: s)
        await liquify(a, session: s)
        BlurGalleryHarness.run(a, session: s)          // Filter ▸ Blur Gallery (Filters/BlurGalleryHarness.swift)
        await LayerCompsHarness.run(a)                // Window ▸ Layer Comps (LayerComps/)
        await NotesHarness.run(a)                     // the Note and Count tools (Info/)
        await FramesHarness.run(a, files: PSHarness.frameFiles(a))   // the Frame tool (Frames/)
        await FocusAreaHarness.run(a)                 // Select ▸ Focus Area (SmartSelection/)
        await VanishingHarness.run(a)                 // Filter ▸ Vanishing Point (VanishingPoint/)
        await TimelineHarness.run(a)                  // Window ▸ Timeline (Timeline/)
        await WideAngleHarness.run(a)                 // Filter ▸ Adaptive Wide Angle (WideAngle/)
        await PerspectiveWarpHarness.run(a)           // Edit ▸ Perspective Warp (Transform/)
        await ContactSheetHarness.run(a)              // File ▸ Automate ▸ Contact Sheet II (Automate/)
        await AutomateHarness.run(a)                  // Crop and Straighten Photos, Duplicate, Trim (Automate/)
        await ScriptsHarness.run(a)                   // File ▸ Scripts, Stack Mode, the rest of Automate (Scripts/)
        await ImageMenuHarness.run(a)                 // Image ▸ Variables, Trap, Analysis (ImageMenu/)
        await AlignHarness.run(a)                     // Auto-Align, Auto-Blend, Load Files into Stack, Photomerge (Automate/)
        await FilterMenuHarness.run(a)
        await track3(a, session: s)                    // track 3: puppet/split warp, custom shapes, links, rasterize (Track3Harness.swift)
        await patterns(a, session: s)
        await cameraRaw(a, session: s)
        await layoutStress(a, session: s)
        await twoWindows(a)
        await selectAndMask(a, session: s)
        await contentAware(a, session: s)              // content-aware agent
        await psdExport(a, session: s)
        await historyInfoActions(a, session: s)
        await chrome(a, session: s)
        await shortcuts(a, session: s)
        await keys(a, session: s)                      // Edit ▸ Keyboard Shortcuts… (Shortcuts/PSKeysHarness.swift)
        await contextMenus(a, session: s)              // canvas right-click menus (Chrome/CanvasContextMenuHarness.swift)
        await cursors(a, session: s)                   // canvas cursors (Chrome/PSCursorsHarness.swift)
        await pixels(a, session: s)                    // profiles, moving selected pixels, Transform Selection, Fade (Color/PixelsHarness.swift)
        await ChannelsSuite.run(a)                     // Window ▸ Channels (Channels/ChannelsHarness.swift)
        await GrayscaleSuite.run(a)                    // Image ▸ Mode ▸ Grayscale (Color/GrayscaleHarness.swift)
        await ModesSuite.run(a)                        // CMYK Color and the other print modes (Color/ModesHarness.swift)
        await AdjustmentsSuite.run(a)                  // Hue/Saturation's sliders, Use Legacy (Adjust/AdjustmentsSuite.swift)
        await LayerMenuSuite.run(a)                    // the Select and Layer menus' smaller commands (Layers/LayerMenuSuite.swift)
        await ViewMenuSuite.run(a)                     // the View menu (View/ViewMenuSuite.swift)
        await PresetsSuite.run(a)                      // Edit ▸ Presets, Menus… and Toolbar… (Presets/PresetsSuite.swift)
        await EditMenuSuite.run(a)                     // the Edit and Type menus' text commands, Purge, Search (Edit/EditMenuSuite.swift)
        await ArrangeSuite.run(a)                      // Window ▸ Arrange (Arrange/ArrangeSuite.swift)
        await PanelsSuite.run(a)                       // Navigator, Clone Source (Panels/PanelsSuite.swift)
        await FileMenuSuite.run(a)                     // File Info, Revert, Close Others, layers as files (Files/FileMenuSuite.swift)
        await ExportsSuite.run(a)                      // File ▸ Export, Generate, Package, Video Frames to Layers (Exports/ExportsSuite.swift)
        await GenerativeSuite.run(a)                   // Generative Fill, Expand, Generate Image (Generative/GenerativeHarness.swift)
        await SwatchesSuite.run(a)                     // the Color, Swatches and Gradients panels (Swatches/SwatchesHarness.swift)
        await BrushesSuite.run(a)                      // Brush Settings, Brushes, .abr, the erasers (Brushes/BrushesHarness.swift)
        await PlugInsSuite.run(a)                      // Filter ▸ a plug-in, Plug-ins… (PlugIns/PlugInsHarness.swift)
        await NeuralSuite.run(a)                       // Filter ▸ Neural Filters… (Neural/NeuralHarness.swift)
        await undoSuite(a, session: s)                 // every command undone and redone (History/UndoSuiteHarness.swift)
        await newTools(a, session: s)                  // Magnetic Lasso, Single Row/Column, brush tips… (NewToolsHarness.swift)
        await artboardsAndSlices(a, session: s)        // artboards, slices, Save for Web (Artboards/ArtboardsHarness.swift)
        await crop(a, session: s)                      // the Crop tool and its options bar (Crop/CropHarness.swift)
        await adjust(a, session: s)                    // Color Lookup, Replace / Match Color, Equalize, Sky Replacement (Adjust/AdjustHarness.swift)
        if let d = s.active {
            print("ps-doc:", d.title, "\(d.document.canvas.width)x\(d.document.canvas.height)",
                  "layers:", d.document.allLayers.map { "\($0.name)[\($0.kindLabel)]" },
                  "active:", d.activeLayer?.name ?? "-", "tool:", s.tool.rawValue)
        }
    }

    static func value(_ a: [String], _ flag: String) -> String? {
        a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }
    static func values(_ a: [String], _ flag: String) -> [String] {
        a.indices.filter { a[$0] == flag && $0 + 1 < a.count }.map { a[$0 + 1] }
    }
}
