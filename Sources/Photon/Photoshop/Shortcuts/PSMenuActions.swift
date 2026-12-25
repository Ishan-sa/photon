import AppKit
import PhotonCore
import SwiftUI

// What the menu commands without a key in Photoshop's defaults do (PSCommandTable's plain ones):
// the user can give each of them one, so the menus and the key handler run the same action here,
// as PSShortcutActions does for the ones with a key.

@MainActor enum PSMenuActions {
    private typealias Action = PSShortcutActions.Action
    private static var session: DocumentSession { .shared }
    private static var doc: DocumentModel? { session.active }
    private static var view: PSViewOptions { .shared }

    static func action(_ id: String) -> PSShortcutActions.Action? {
        let hasDoc: () -> Bool = { doc != nil }
        let hasSelection: () -> Bool = { doc?.selection != nil }
        func d(_ body: @escaping (DocumentModel) -> Void) -> (PSKeyCombo?) -> Void { { _ in if let x = doc { body(x) } } }
        func on(_ body: @escaping (DocumentModel) -> Void) -> Action { Action(enabled: hasDoc, run: d(body)) }
        func special(_ k: SpecialMode.Kind) -> Action {
            Action(enabled: { doc.map { SpecialModes.available(k, for: $0.canvas) } ?? false }, run: d { SpecialModeDialogs.present(k, $0) })
        }

        let dot = id.firstIndex(of: ".") ?? id.endIndex
        let family = String(id[..<dot]), name = String(id[dot...].dropFirst())
        switch family {
        case "style": if let a = style(name) { return a }
        case "adjustmentLayer": if let k = Adjustment.Kind(rawValue: name) { return Action(enabled: { doc?.has(k) == true }, run: d { $0.newAdjustmentLayer(k) }) }
        case "layerMask" where name == "fromTransparency": break                    // LayerMenuCommands
        case "layerMask", "vectorMask": return mask(family, name)
        case "smartObject": return smartObject(name)
        case "videoLayer": return Action(enabled: { doc != nil && doc?.document.animation == nil }) { _ in doc?.chooseVideoLayer() }
        case "rasterize": if let k = LayerRasterize.Kind(rawValue: name) { return Action(enabled: { doc?.canRasterize(k) == true }, run: d { $0.rasterize(k) }) }
        case "align", "distribute": return align(family, name)
        case "type": return type(name)
        case "blurGallery": return blurGallery(name)
        case "snapTo": return snapTo(name)
        case "window": return window(name)
        case "arrange":
            if let k = DocPanes.Arrangement(rawValue: name) { return Action(enabled: { session.views.count >= k.needs }) { _ in session.arrange(k) } }
        case "filter":
            if let k = SmartFilterKind(rawValue: name) {
                return Action(enabled: { doc?.canRunFilter(k) == true && SmartFilterDialog.current == nil }) { _ in SmartFilterDialog.open(k, in: doc) }
            }
        default: break
        }

        if let a = LayerMenuCommands.action(id, doc) { return a }
        switch id {
        // File
        case "file.placeEmbedded": return on { session.placeEmbedded(into: $0) }
        case "file.openAsSmartObject": return Action { _ in session.presentOpenAsSmartObject() }
        case "file.placeLinked": return on { session.placeLinked(into: $0) }
        case "file.quickExport": return on { session.quickExportPNG($0) }
        case "file.renderVideo": return Action(enabled: { doc?.document.video != nil || doc?.document.animation != nil }, run: d { RenderVideoDialog.present($0) })
        case "file.artboardsToFiles": return Action(enabled: { doc?.document.hasArtboards == true }, run: d { ArtboardsToFilesDialog.present($0) })
        // Exports/
        case "file.artboardsToPDF": return Action(enabled: { doc?.document.hasArtboards == true && !PSDialog.isOpen }, run: d { ArtboardsToPDFDialog.present($0) })
        case "file.layersToFiles": return Action(enabled: { doc != nil && !PSDialog.isOpen }, run: d { LayersToFilesDialog.present($0) })
        case "file.pathsToIllustrator": return Action(enabled: { doc != nil && !PSDialog.isOpen }, run: d { PathsToIllustratorDialog.present($0) })
        case "file.lookupTables": return Action(enabled: { doc?.canvas.isRGB == true && !PSDialog.isOpen }, run: d { LookupTablesDialog.present($0) })
        case "file.zoomify": return Action(enabled: { doc != nil && !PSDialog.isOpen }, run: d { ZoomifyDialog.present($0) })
        case "file.imageAssets": return on { ImageAssetsWatcher.shared.toggle($0) }
        case "file.package": return Action(enabled: { doc != nil && !PSDialog.isOpen }, run: d { PackageDialog.present($0) })
        case "file.videoFrames": return Action(enabled: { !PSDialog.isOpen }) { _ in VideoFramesDialog.choose() }
        case "file.compsToFiles": return Action(enabled: { doc?.document.comps.isEmpty == false }, run: d { LayerCompsExportView.present($0, pdf: false) })
        case "file.compsToPDF": return Action(enabled: { doc?.document.comps.isEmpty == false }, run: d { LayerCompsExportView.present($0, pdf: true) })
        case "file.importDataSets": return Action(enabled: { doc.map { !$0.document.variables.isEmpty && !$0.canvas.isFlat && !PSDialog.isOpen } ?? false }, run: d { ImportDataSetsDialog.present($0) })
        case "file.dataSetsToFiles": return Action(enabled: { doc.map { !$0.document.dataSets.isEmpty && !$0.document.variables.isEmpty && !$0.canvas.isFlat && !PSDialog.isOpen } ?? false }, run: d { DataSetsAsFilesDialog.present($0) })
        case "file.batch": return Action { _ in ActionsBatchDialog.present(action: nil) }
        case "file.createDroplet": return Action { _ in ActionsBatchDialog.present(action: nil, droplet: true) }
        case "filter.neuralFilters": return Action(enabled: { NeuralWorkspace.canOpen(doc) }) { _ in NeuralWorkspace.open(in: doc) }
        case "filter.plugIns": return Action { _ in PlugInsDialog.present() }
        case "file.contactSheet": return Action { _ in ContactSheetDialog.present() }
        case "file.mergeToHDRPro": return Action { _ in HDRProDialog.present() }
        case "file.cropAndStraighten": return on { CropStraighten.run($0) }
        case "file.pdfPresentation": return Action { _ in PDFPresentationDialog.present() }
        case "file.conditionalMode": return on { ConditionalModeDialog.present($0) }
        case "file.fitImage": return on { FitImageDialog.present($0) }
        case "file.lensCorrectionBatch": return Action { _ in LensCorrectionBatchDialog.present() }
        case "file.imageProcessor": return Action { _ in ImageProcessorDialog.present() }
        case "file.deleteEmptyLayers", "file.flattenEffects", "file.flattenMasks":
            guard let s = LayerScript(rawValue: String(id.dropFirst(5))) else { return nil }
            return Action(enabled: { doc?.canRun(s) == true }, run: d { $0.run(s) })
        case "file.statistics": return Action { _ in StatisticsDialog.present() }
        case "file.photomerge": return Action(enabled: { !PSDialog.isOpen }) { _ in PhotomergeDialog.present() }
        case "file.loadFilesIntoStack": return Action(enabled: { !PSDialog.isOpen }) { _ in LoadStackDialog.present() }
        // Edit (Edit/)
        case "edit.pasteWithoutFormatting":
            return Action(enabled: { PSClipboard.hasText && (TypeEditor.shared.editing != nil || NSApp.keyWindow?.firstResponder is NSTextView) }) { _ in
                if TypeEditor.shared.editing != nil { TypeEditor.shared.pasteText(formatted: false) }
                else { NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil) }
            }
        case "edit.pasteOutside": return Action(enabled: { hasSelection() && PSClipboard.hasImage }, run: d { PSClipboard.pasteOutside($0) })
        case "edit.clearArea": return Action(enabled: { hasSelection() && (doc?.activeLayer != nil || doc?.targetsAlpha == true) }, run: d { $0.clearSelectedArea() })
        case "edit.checkSpelling": return Action(enabled: { TextSearchModel.canRun(doc) }, run: d { SpellingDialog.present($0) })
        case "edit.findReplace": return Action(enabled: { TextSearchModel.canRun(doc) }, run: d { FindReplaceDialog.present($0) })
        case "purge.undo", "purge.clipboard", "purge.histories", "purge.all":
            guard let k = Purge(rawValue: name) else { return nil }
            return Action(enabled: { k.canRun && !PSDialog.isOpen }) { _ in PurgeDialog.present(k) }
        case "selection.stroke": return Action(enabled: hasSelection) { _ in SelectionUI.shared.sheet = .stroke }
        case "selection.contentAwareFill":
            return Action(enabled: { hasSelection() && doc?.editsWholePicture == true && !ContentAwareFillWorkspace.isOpen }) { _ in ContentAwareFillWorkspace.open(doc) }
        case "edit.generativeFill": return Action(enabled: { doc?.canGenerativeFill == true && !PSDialog.isOpen }) { _ in GenerativeFillDialog.present(doc) }
        case "edit.generateImage":
            return Action(enabled: { !PSDialog.isOpen && doc.map { $0.editsWholePicture && GenerativeDocument.refusal($0.canvas) == nil } != false }) { _ in GenerateImageDialog.present(doc) }
        case "edit.skyReplacement": return Action(enabled: { doc?.editsWholePicture == true && SkyReplacementDialog.canOpen(doc) }) { _ in SkyReplacementDialog.present(doc) }
        case "edit.puppetWarp": return Action(enabled: { doc?.editsWholePicture == true && PuppetWarpWorkspace.canOpen(doc) }) { _ in PuppetWarpWorkspace.begin(doc) }
        case "edit.perspectiveWarp": return Action(enabled: { doc?.editsWholePicture == true && PerspectiveWarpWorkspace.canOpen(doc) }) { _ in PerspectiveWarpWorkspace.begin(doc) }
        case "edit.autoAlign": return Action(enabled: { AutoAlignModel.canRun(doc) }, run: d { AutoAlignDialog.present($0) })
        case "edit.autoBlend": return Action(enabled: { AutoBlendModel.canRun(doc) }, run: d { AutoBlendDialog.present($0) })
        case "edit.defineBrush": return on { DefineBrushDialog.run($0) }
        case "edit.definePattern": return on { DefinePatternDialog.run($0) }
        case "edit.defineShape": return Action(enabled: { doc?.canDefineCustomShape == true }) { _ in DefineCustomShapeDialog.run(doc) }
        case "transform.scale": return on { $0.beginFreeTransform(mode: .scale) }
        case "transform.rotate": return on { $0.beginFreeTransform(mode: .rotate) }
        case "transform.skew": return on { $0.beginFreeTransform(mode: .skew) }
        case "transform.distort": return on { $0.beginFreeTransform(mode: .distort) }
        case "transform.perspective": return on { $0.beginFreeTransform(mode: .perspective) }
        case "transform.warp": return Action(enabled: { doc?.canWarp == true }, run: d { $0.beginWarp() })
        case "transform.rotate180": return on { $0.rotateSelected180() }
        case "transform.rotateCW": return on { $0.rotateSelected90(clockwise: true) }
        case "transform.rotateCCW": return on { $0.rotateSelected90(clockwise: false) }
        case "transform.flipH": return on { $0.flipSelected(horizontal: true) }
        case "transform.flipV": return on { $0.flipSelected(horizontal: false) }
        case "edit.assignProfile": return on { ProfileDialogs.presentAssign($0) }
        case "edit.convertProfile": return on { ProfileDialogs.presentConvert($0) }
        // Image
        case "image.grayscale": return on { ColorModeCommand.run($0, gray: true) }
        case "image.rgbColor": return on { ColorModeCommand.run($0, gray: false) }
        case "image.cmykColor": return on { ColorModeCommand.run($0, to: .workingCMYK) }
        case "image.labColor": return on { ColorModeCommand.run($0, to: .lab) }
        case "image.bitmap": return special(.bitmap)
        case "image.duotone": return special(.duotone)
        case "image.indexed": return special(.indexed)
        case "image.multichannel": return special(.multichannel)
        case "image.colorTable": return Action(enabled: { doc?.canvas.isIndexed == true }, run: d { SpecialModeDialogs.presentTable($0) })
        case "image.bits8": return on { BitDepthCommand.run($0, to: 8) }
        case "image.bits16": return on { BitDepthCommand.run($0, to: 16) }
        case "image.bits32": return Action(enabled: { doc.map { BitDepthCommand.available(32, $0.canvas) } ?? false }, run: d { BitDepthCommand.run($0, to: 32) })
        case "image.hdrToning":
            return Action(enabled: { doc.map { $0.canvas.special == nil && !$0.canvas.hasPlanes && !AdjustPanel.isOpen } ?? false }, run: d { HDRToningDialog.adjustment($0) })
        case "view.floatPreview": return Action(enabled: { doc?.canvas.isFloat == true && !AdjustPanel.isOpen }, run: d { FloatPreviewDialog.present($0) })
        case "image.brightnessContrast", "image.exposure", "image.vibrance", "image.photoFilter", "image.channelMixer", "image.posterize", "image.threshold", "image.gradientMap", "image.selectiveColor":
            guard let k = Adjustment.Kind(rawValue: String(id.dropFirst(6))) else { return nil }
            return Action(enabled: { doc?.canAdjust(k) == true }, run: d { $0.addClippedAdjustment(k.defaultAdjustment, kind: k) })
        case "image.colorLookup":
            return Action(enabled: { doc?.canAdjust(.colorLookup) == true }, run: d { $0.addClippedAdjustment(.colorLookup(ColorLookup()), kind: .colorLookup) })
        case "image.shadowsHighlights":
            return Action(enabled: { doc?.canRunFilter(.shadowsHighlights) == true && SmartFilterDialog.current == nil }) { _ in
                SmartFilterDialog.open(.shadowsHighlights, in: doc, values: ShadowsHighlightsUI.shared.defaults)
            }
        case "image.variables": return Action(enabled: { VariablesDialog.canOpen(doc, .define) }, run: d { VariablesDialog.present($0, .define) })
        case "image.dataSets": return Action(enabled: { VariablesDialog.canOpen(doc, .dataSets) }, run: d { VariablesDialog.present($0, .dataSets) })
        case "image.applyDataSet": return Action(enabled: { ApplyDataSetDialog.canOpen(doc) }, run: d { ApplyDataSetDialog.present($0) })
        case "image.trap": return Action(enabled: { TrapDialog.canOpen(doc) }, run: d { TrapDialog.present($0) })
        case "image.measurementScaleDefault": return Action(enabled: { doc != nil }, run: d { $0.setMeasurementScale(.standard) })
        case "image.measurementScaleCustom": return Action(enabled: { MeasurementScaleDialog.canOpen(doc) }, run: d { MeasurementScaleDialog.present($0) })
        case "image.measurementDataPoints": return Action(enabled: { !PSDialog.isOpen }) { _ in DataPointsDialog.present() }
        case "image.rulerTool": return Action(enabled: { doc != nil }) { _ in DocumentSession.shared.tool = .ruler }
        case "image.countTool": return Action(enabled: { doc != nil }) { _ in DocumentSession.shared.tool = .count }
        case "image.placeScaleMarker": return Action(enabled: { doc.map { !$0.canvas.isFlat && !PSDialog.isOpen } ?? false }, run: d { ScaleMarkerDialog.present($0) })
        case "image.matchColor": return Action(enabled: { PixelAdjustCommands.canRun(doc) && doc?.canvas.isRGB == true }) { _ in PixelAdjustCommands.present(.match, doc) }
        case "image.replaceColor": return Action(enabled: { PixelAdjustCommands.canRun(doc) && doc?.canvas.isGray == false }) { _ in PixelAdjustCommands.present(.replace, doc) }
        case "image.equalize": return Action(enabled: { PixelAdjustCommands.canRun(doc) }) { _ in PixelAdjustCommands.present(.equalize, doc) }
        case "image.rotate180": return on { $0.rotateCanvas(quarterTurns: 2) }
        case "image.rotate90CW": return on { $0.rotateCanvas(quarterTurns: 1) }
        case "image.rotate90CCW": return on { $0.rotateCanvas(quarterTurns: -1) }
        case "image.rotateArbitrary": return on { _ in session.sheet = .rotateArbitrary }
        case "image.flipH": return on { $0.flipCanvas(horizontal: true) }
        case "image.flipV": return on { $0.flipCanvas(horizontal: false) }
        case "image.crop": return Action(enabled: hasSelection, run: d { $0.cropToSelection() })
        case "image.trim": return on { TrimDialog.present($0) }
        case "image.revealAll": return on { $0.revealAll() }
        case "image.duplicate": return on { DuplicateDocumentDialog.present($0) }
        case "image.applyImage": return Action(enabled: { ApplyImageDialog.canRun(doc) }) { _ in ApplyImageDialog.present(doc) }
        case "image.calculations": return Action(enabled: { CalculationsDialog.canRun(doc) }) { _ in CalculationsDialog.present(doc) }
        // Layer
        case "layer.fromBackground": return Action(enabled: { doc?.document.layers.first?.isBackground == true }, run: d { $0.convertBackground() })
        case "layer.groupFromLayers": return on { $0.groupSelected() }
        case "layer.frameFromLayers": return Action(enabled: { doc?.canFrameLayers == true }, run: d { $0.askFrameFromLayers() })
        case "layer.convertToFrame": return Action(enabled: { doc?.canConvertToFrame == true }, run: d { $0.convertToFrame() })
        case "layer.artboard": return on { NewArtboardDialog.present($0, mode: .new) }
        case "layer.artboardFromGroup": return Action(enabled: { doc?.canMakeArtboardFromGroup == true }, run: d { NewArtboardDialog.present($0, mode: .fromGroup) })
        case "layer.artboardFromLayers": return Action(enabled: { doc?.canMakeArtboardFromLayers == true }, run: d { NewArtboardDialog.present($0, mode: .fromLayers) })
        case "layer.duplicate": return on { $0.duplicateSelected() }
        case "layer.delete": return on { $0.deleteSelected() }
        case "fillLayer.solid": return on { $0.newFillLayer(.solid(session.foreground)) }
        case "fillLayer.gradient": return on { $0.newFillLayer(.gradient(GradientFill())) }
        case "fillLayer.pattern": return on { PatternFillDialog.newLayer(in: $0) }
        case "layer.link": return Action(enabled: { doc?.canLinkLayers == true }, run: d { $0.toggleLinkLayers() })
        case "layer.selectLinked": return Action(enabled: { doc?.canSelectLinkedLayers == true }, run: d { $0.selectLinkedLayers() })
        case "layer.flatten": return on { $0.flatten() }
        // Window ▸ Channels' panel menu
        case "channel.new": return on { ChannelOptionsView.present($0, .new) }
        case "channel.newSpot": return on { SpotChannelView.present($0) }
        case "channel.mergeSpot": return Action(enabled: { doc?.selectedSpots.isEmpty == false }, run: d { $0.mergeSpots() })
        case "channel.duplicate": return Action(enabled: { doc?.selectedChannels.count == 1 }, run: d { x in if let r = x.selectedChannels.first { DuplicateChannelView.present(x, r) } })
        case "channel.delete": return Action(enabled: { doc?.canDeleteChannel == true }, run: d { $0.deleteSelectedChannels() })
        case "channel.options": return Action(enabled: { doc?.targetsAlpha == true && doc?.channels.alpha != nil }, run: d { x in if let i = x.channels.alpha { ChannelOptionsView.present(x, .edit(i)) } })
        case "channel.split": return Action(enabled: { SplitMergeChannels.canSplit(doc) }, run: d { SplitMergeChannels.split($0) })
        case "channel.merge": return Action(enabled: { SplitMergeChannels.canMerge(doc) }, run: d { SplitMergeChannels.present($0) })
        // Select
        case "selection.colorRange": return on { _ in session.sheet = .colorRange }
        case "select.focusArea": return on { _ in session.sheet = .focusArea }
        case "select.subject": return on { $0.selectSubject() }
        case "select.sky": return on { $0.selectSky() }
        case "select.border", "select.smooth", "select.expand", "select.contract":
            return Action(enabled: hasSelection) { _ in session.sheet = .modifySelection(name) }
        case "select.transformSelection": return Action(enabled: hasSelection, run: d { $0.beginTransformSelection() })
        case "select.quickMask", "tool.quickMask": return on { $0.toggleQuickMask() }
        case "selection.save": return Action(enabled: hasSelection) { _ in SelectionUI.shared.sheet = .save }
        case "selection.load": return Action(enabled: { doc?.document.savedSelections.isEmpty == false }) { _ in SelectionUI.shared.sheet = .load }
        // Filter
        case "filter.convert": return Action(enabled: { doc?.canConvertForSmartFilters == true }, run: d { $0.convertForSmartFilters() })
        // Window ▸ Arrange
        case "arrange.float": return Action(enabled: { session.activeView.map { v in session.windows.group(of: v.id).map { session.windows[$0].windows.count > 1 } ?? true } ?? false }) { _ in if let v = session.activeView { session.float(v) } }
        case "arrange.floatAll": return Action(enabled: hasDoc) { _ in session.floatAll() }
        case "arrange.cascade": return Action(enabled: { !session.windows.floating.isEmpty }) { _ in DocFloats.shared.place(cascade: true) }
        case "arrange.newWindow": return on { _ in session.newWindow() }
        case "arrange.matchZoom": return Action(enabled: { session.views.count > 1 }) { _ in session.match(.zoom) }
        case "arrange.matchLocation": return Action(enabled: { session.views.count > 1 }) { _ in session.match(.location) }
        case "arrange.matchRotation": return Action(enabled: { session.views.count > 1 }) { _ in session.match(.rotation) }
        case "arrange.matchAll": return Action(enabled: { session.views.count > 1 }) { _ in session.match(.all) }
        // View
        case "screenMode.standard": return Action { _ in PSScreenMode.set(.standard) }
        case "screenMode.menuBar": return Action { _ in PSScreenMode.set(.fullWithMenuBar) }
        case "screenMode.full": return Action { _ in PSScreenMode.set(.full) }
        case "view.smartGuides": return Action { _ in view.smartGuides.toggle(); if view.smartGuides { view.extras = true } }
        case "view.artboardNames": return Action { _ in ArtboardViewOptions.shared.showNames.toggle() }
        case "view.slices": return Action { _ in SliceUI.shared.show.toggle() }
        case "view.notes": return Action { _ in NotesUI.shared.showNotes.toggle() }
        case "view.count": return Action { _ in NotesUI.shared.showCounts.toggle() }
        case "view.maskOverlay": return Action(enabled: { doc?.activeLayer?.mask != nil }, run: d { $0.maskToolState.showOverlay.toggle() })
        case "view.clearGuides": return Action(enabled: { doc?.document.guides.isEmpty == false }, run: d { $0.change(label: "Clear Guides") { $0.guides.removeAll() } })
        case "view.newGuide": return on { PSNewGuideDialog.present($0) }
        case "view.guideLayout": return on { GuideLayoutDialog.present($0) }
        case "view.guidesFromShape": return Action(enabled: { doc?.canGuideShape == true }, run: d { $0.newGuidesFromShape() })
        case "view.fitLayers": return Action(enabled: { doc?.selectedLayerIDs.isEmpty == false }, run: d { $0.fitLayers() })
        case "view.fitArtboard": return Action(enabled: { doc?.activeArtboardID != nil }, run: d { $0.fitArtboard() })
        case "view.200": return on { $0.setZoom(2) }
        case "view.printSize": return on { $0.printSize() }
        case "view.actualSize": return on { $0.actualSize() }
        case "view.flip": return on { $0.flipView() }
        case "view.pattern": return Action(enabled: { doc.map { PatternPreview.canShow($0.document) } == true }, run: d { $0.togglePatternPreview() })
        case "view.layerEdges": return Action { _ in view.layerEdges.toggle(); if view.layerEdges { view.extras = true } }
        case "view.selectionEdges": return Action { _ in view.selectionEdges.toggle(); if view.selectionEdges { view.extras = true } }
        case "view.pixelGrid": return Action { _ in view.pixelGrid.toggle(); if view.pixelGrid { view.extras = true } }
        case "show.all": return Action { _ in ShowExtras.set(true) }
        case "show.none": return Action { _ in ShowExtras.set(false) }
        case "show.options": return on { _ in PSDialog.present { close in ShowExtrasView(close: close) } }
        case "proof.custom": return on { _ in PSDialog.present { close in CustomProofView(close: close) } }
        case let p where ProofSetupMenuItems.setup(p) != nil:
            // choosing a setup shows it, as in Photoshop
            return Action { _ in view.proofSetup = ProofSetupMenuItems.setup(p)!; view.proofColors = true }
        case "view.lockSlices": return Action { _ in SliceUI.shared.locked.toggle() }
        case "view.clearSlices": return Action(enabled: { doc?.document.slices.isEmpty == false }, run: d { $0.clearSlices() })
        // The single keys in the dialog's Tools list
        case "tool.defaultColors": return on { _ in session.resetColors() }
        case "tool.swapColors": return on { _ in session.swapColors() }
        case "paint.smaller": return on { _ in session.brushSize = max(1, (session.brushSize / 1.2).rounded()) }
        case "paint.larger": return on { _ in session.brushSize = min(5000, (session.brushSize * 1.2).rounded()) }
        case "paint.softer": return on { _ in session.brushHardness = max(0, session.brushHardness - 25) }
        case "paint.harder": return on { _ in session.brushHardness = min(100, session.brushHardness + 25) }
        default: return nil
        }
    }

    // MARK: Submenus

    private static func style(_ name: String) -> Action? {
        let can: () -> Bool = { doc?.canStyleActiveLayer == true }
        if let k = LayerStyleKind(rawValue: name) { return Action(enabled: can) { _ in doc?.openLayerStyle(k) } }
        switch name {
        case "blending": return Action(enabled: can) { _ in doc?.openLayerStyle(blending: true) }
        case "copy":
            return Action(enabled: { doc?.activeLayer.map { !$0.styles.isEmpty || $0.blendIf != nil || $0.advancedBlending != nil } ?? false }) { _ in doc?.copyLayerStyle() }
        case "paste": return Action(enabled: { doc?.canPasteLayerStyle == true }) { _ in doc?.pasteLayerStyle() }
        case "clear": return Action(enabled: { doc?.canClearLayerStyle == true }) { _ in doc?.clearLayerStyle() }
        case "globalLight": return Action(enabled: { doc != nil }) { _ in if let doc { GlobalLightPanel.present(doc) } }
        case "createLayers": return Action(enabled: { doc?.canCreateStyleLayers == true }) { _ in doc?.createLayersFromStyles() }
        case "toggleAll": return Action(enabled: { doc?.hasAnyEffects == true }) { _ in doc?.setAllEffects(visible: doc?.anyEffectShowing != true) }
        default: return nil
        }
    }

    private static func mask(_ family: String, _ name: String) -> Action? {
        let vector = family == "vectorMask"
        let has: () -> Bool = { vector ? doc?.activeLayer?.vectorMask != nil : doc?.activeLayer?.mask != nil }
        let free: () -> Bool = { doc?.activeLayer != nil && (vector || !has()) }
        let selected: () -> Bool = { free() && doc?.selection != nil }
        switch name {
        case "revealAll": return Action(enabled: free) { _ in if vector { doc?.addVectorMask(revealAll: true) } else { doc?.addMask(revealAll: true) } }
        case "hideAll": return Action(enabled: free) { _ in if vector { doc?.addVectorMask(revealAll: false) } else { doc?.addMask(revealAll: false) } }
        case "revealSelection": return Action(enabled: selected) { _ in doc?.maskFromSelection(hide: false) }
        case "hideSelection": return Action(enabled: selected) { _ in doc?.maskFromSelection(hide: true) }
        case "currentPath": return Action(enabled: { free() && doc?.hasCurrentPath == true }) { _ in doc?.vectorMaskFromCurrentPath() }
        case "delete": return Action(enabled: has) { _ in if vector { doc?.deleteVectorMask() } else { doc?.deleteMask() } }
        case "apply": return Action(enabled: { doc?.canApplyMask == true }) { _ in doc?.applyMask() }
        case "enable":
            return Action(enabled: has) { _ in
                if vector { doc?.toggleVectorMaskEnabled() } else if let d = doc, let id = d.activeLayerID { d.toggleMaskEnabled(id) }
            }
        case "link": return Action(enabled: has) { _ in if let d = doc, let id = d.activeLayerID { d.toggleMaskLinked(id) } }
        case "invert": return Action(enabled: has) { _ in doc?.invertMask() }
        case "rasterize": return Action(enabled: has) { _ in doc?.rasterizeVectorMask() }
        default: return nil
        }
    }

    private static func smartObject(_ name: String) -> Action? {
        let isOne: () -> Bool = { doc?.smartObject != nil }
        let linked: () -> Bool = { doc?.smartObject?.image.linkedPath != nil }
        if name.hasPrefix("stack.") {
            let mode = StackMode(rawValue: String(name.dropFirst(6)))
            return Action(enabled: { doc?.canSetStackMode == true }) { _ in doc?.setStackMode(mode) }
        }
        switch name {
        case "convert": return Action(enabled: { doc?.canConvertToSmartObject == true }) { _ in doc?.convertToSmartObject() }
        case "embed": return Action(enabled: linked) { _ in doc?.embedLinked() }
        case "toLinked": return Action(enabled: { isOne() && !linked() }) { _ in doc?.convertToLinked() }
        case "update": return Action(enabled: isOne) { _ in doc?.updateModifiedContent() }
        case "edit": return Action(enabled: isOne) { _ in doc?.editContents() }
        case "relink": return Action(enabled: isOne) { _ in doc?.relinkToFile() }
        case "reveal": return Action(enabled: isOne) { _ in doc?.revealSmartObject() }
        default: return nil
        }
    }

    private static func align(_ family: String, _ name: String) -> Action? {
        let can: () -> Bool = { family == "align" ? doc?.canAlign == true : doc?.canDistribute == true }
        switch name {
        case "horizontally": return Action(enabled: can) { _ in doc?.distributeSpacing(horizontal: true) }
        case "vertically": return Action(enabled: can) { _ in doc?.distributeSpacing(horizontal: false) }
        case "top": return Action(enabled: can) { _ in if family == "align" { doc?.align(.top) } else { doc?.distribute(.top) } }
        case "verticalCenter": return Action(enabled: can) { _ in if family == "align" { doc?.align(.verticalCenter) } else { doc?.distribute(.verticalCenter) } }
        case "bottom": return Action(enabled: can) { _ in if family == "align" { doc?.align(.bottom) } else { doc?.distribute(.bottom) } }
        case "left": return Action(enabled: can) { _ in if family == "align" { doc?.align(.left) } else { doc?.distribute(.left) } }
        case "horizontalCenter": return Action(enabled: can) { _ in if family == "align" { doc?.align(.horizontalCenter) } else { doc?.distribute(.horizontalCenter) } }
        case "right": return Action(enabled: can) { _ in if family == "align" { doc?.align(.right) } else { doc?.distribute(.right) } }
        default: return nil
        }
    }

    private static func type(_ name: String) -> Action? {
        let editor = TypeEditor.shared
        let isText: () -> Bool = { if editor.content != nil { return true }; if case .text = doc?.activeLayer?.content { return true }; return false }
        if name.hasPrefix("aa."), let aa = TextAntiAlias(rawValue: String(name.dropFirst(3))) {
            return Action(enabled: isText) { _ in editor.applyParagraph("Anti-Alias") { $0.antiAlias = aa } }
        }
        if name.hasPrefix("openType."), let f = TypeFeature(rawValue: String(name.dropFirst(9))) {
            return Action(enabled: { isText() && editor.currentStyles(doc: doc).contains { TypeFontInfo.of($0.font).has(f) } }) { _ in
                editor.toggleFeature(f, styles: editor.currentStyles(doc: doc))
            }
        }
        switch name {
        case "characterPanel": return Action { _ in TypeMenuActions.showPanel(PanelID.character) }
        case "paragraphPanel": return Action { _ in TypeMenuActions.showPanel(PanelID.paragraph) }
        case "glyphsPanel": return Action { _ in TypeMenuActions.showPanel(PanelID.glyphs) }
        case "characterStylesPanel": return Action { _ in TypeMenuActions.showPanel(PanelID.characterStyles) }
        case "paragraphStylesPanel": return Action { _ in TypeMenuActions.showPanel(PanelID.paragraphStyles) }
        case "loadDefaultStyles": return Action(enabled: { doc != nil }) { _ in editor.loadDefaultStyles() }
        case "saveDefaultStyles": return Action(enabled: { doc != nil }) { _ in editor.saveDefaultStyles() }
        case "horizontal": return Action(enabled: isText) { _ in editor.applyParagraph("Orientation") { $0.orientation = .horizontal } }
        case "vertical": return Action(enabled: isText) { _ in editor.applyParagraph("Orientation") { $0.orientation = .vertical } }
        case "toggleParagraph": return Action(enabled: { isText() && !(editor.content ?? editor.currentParagraph(doc: doc)).isOnPath }) { _ in doc?.toggleParagraphText() }
        case "workPath": return Action(enabled: isText) { _ in doc?.createWorkPathFromType() }
        case "convertToShape": return Action(enabled: isText) { _ in doc?.convertTypeToShape() }
        case "rasterize": return Action(enabled: isText) { _ in doc?.rasterizeTypeLayer() }
        case "matchFont": return Action(enabled: { doc != nil && !PSDialog.isOpen }) { _ in if let doc { MatchFontDialog.present(doc) } }
        case "updateAll": return Action(enabled: { doc?.hasForeignType == true }) { _ in doc?.updateAllTextLayers() }
        case "missingFonts": return Action(enabled: { doc?.document.allLayers.contains { if case .text = $0.content { true } else { false } } == true && !PSDialog.isOpen }) { _ in
            if let doc { MissingFontsDialog.present(doc) }
        }
        case "loremIpsum": return Action(enabled: { editor.editing != nil }) { _ in editor.type(LoremIpsum.paragraph) }
        case "warp": return Action(enabled: { WarpTextPanel.canOpen(doc) }) { _ in if let doc { WarpTextPanel.present(doc) } }
        default: return nil
        }
    }

    private static func blurGallery(_ name: String) -> Action? {
        func open(_ k: BlurGallerySession.Kind) -> Action { Action(enabled: { BlurGalleryWorkspace.canOpen(doc) }) { _ in BlurGalleryWorkspace.begin(k, doc) } }
        switch name {
        case "field": return open(.field)
        case "iris": return open(.iris)
        case "tilt": return open(.tilt)
        case "path": return open(.path)
        case "spin": return open(.spin)
        default: return nil
        }
    }

    private static func snapTo(_ name: String) -> Action? {
        switch name {
        case "guides": return Action { _ in view.snapToGuides.toggle() }
        case "grid": return Action { _ in view.snapToGrid.toggle() }
        case "layers": return Action { _ in view.snapToLayers.toggle() }
        case "slices": return Action { _ in view.snapToSlices.toggle() }
        case "bounds": return Action { _ in view.snapToBounds.toggle() }
        case "all": return Action { _ in view.snapToAll(true) }
        case "none": return Action { _ in view.snapToAll(false) }
        default: return nil
        }
    }

    private static func window(_ name: String) -> Action? {
        let ws = WorkspaceController.shared
        switch name {
        case "toolBar": return Action { _ in ws.update(animated: false) { $0.toolBarVisible.toggle() } }
        case "optionsBar": return Action { _ in ws.update(animated: false) { $0.optionsBarVisible.toggle() } }
        case "timeline": return Action { _ in TimelineUI.toggle() }
        case "measurementLog": return Action { _ in MeasurementLogUI.toggle() }
        default: return PanelID.photoshop.contains(name) ? Action { _ in ws.toggle(name) } : nil
        }
    }
}
