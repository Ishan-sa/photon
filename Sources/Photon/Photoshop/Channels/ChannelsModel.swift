import AppKit
import Observation
import PhotonCore

// Window ▸ Channels as document commands (the panel, the keys, the menus and the harness call
// these; ChannelsPanel.swift draws it, ChannelsOverlay.swift shows alpha channels on the canvas,
// ChannelDialogs.swift has the dialogs).
//
// Photoshop's rules, as they apply here:
// - The colour channels (Gray in a Grayscale document) are the picture's; the alpha channels are the
//   document's saved selections. What's selected and what shows is `DocumentModel.channels`.
// - With an alpha channel selected, the painting tools, Fill, Delete, the filters and Image ▸
//   Adjustments change that channel, inside the selection. Tools that can't say so.
// - With some colour channels selected, they change only those of the active layer.
// - Selecting a layer, a mask or Quick Mask goes back to the picture.

/// A row of the panel.
enum ChannelRow: Hashable {
    case composite, color(ColorChannels), layerMask(UUID), quickMask, alpha(UUID)

    var state: ChannelsState.Row? {
        switch self {
        case .composite: .composite
        case .color(let c): .color(c)
        case .alpha(let id): .alpha(id)
        case .layerMask, .quickMask: nil
        }
    }
}

extension DocumentModel {
    // MARK: What's selected

    /// The panel's rows, as Photoshop orders them: the picture's channels, the temporary ones, the alphas.
    var channelRows: [ChannelRow] {
        var r: [ChannelRow] = document.canvas.isMultichannel ? [] : [.composite]              // no picture of its own
        if !document.canvas.isIndexed { r += ColorChannels.each(in: document.canvas.colorSpace).map { .color($0) } }
        if let l = activeLayer, l.mask != nil { r.append(.layerMask(l.id)) }
        if quickMask { r.append(.quickMask) }
        return r + document.savedSelections.map { .alpha($0.id) }
    }

    func channelName(_ r: ChannelRow) -> String {
        switch r {
        case .composite: document.canvas.modeName
        case .color(let c): c.label(in: document.canvas.colorSpace)
        case .layerMask(let id): "\(document.layer(id)?.name ?? "Layer") Mask"
        case .quickMask: "Quick Mask"
        case .alpha(let id): document.alpha(id)?.name ?? ""
        }
    }

    var maskIsTarget: Bool { targetsMask && activeLayer?.mask != nil }

    func channelSelected(_ r: ChannelRow) -> Bool {
        switch r {
        case .quickMask: return quickMask
        case .layerMask: return maskIsTarget && !quickMask
        default: return !quickMask && !maskIsTarget && r.state.map(channels.isSelected) == true
        }
    }

    func channelShown(_ r: ChannelRow) -> Bool {
        switch r {
        case .quickMask: return true
        case .layerMask: return maskToolState.showOverlay || maskToolState.viewMaskOnly
        default: return !maskToolState.viewMaskOnly && r.state.map(channels.isShown) == true
        }
    }

    /// The colour channels an edit to the active layer goes to; nil = all of them.
    var partialColors: ColorChannels? {
        guard !document.canvas.isGray, !quickMask, !targetsFilterMask, !maskIsTarget else { return nil }
        return channels.partialColors
    }

    /// Edits go to alpha channels.
    var targetsAlpha: Bool { channels.targetsAlpha && !quickMask }

    /// Colour and alpha channels selected together: what's shown is fine, an edit isn't (Photoshop
    /// changes them all; here they're two different things).
    var mixesChannels: Bool { !quickMask && !channels.colors.isEmpty && !channels.alphas.isEmpty }
    static let mixedChannels = "Colour and alpha channels are selected together. Photon changes one kind at a time: select only the one to change in the Channels panel."

    /// Nothing narrower than the picture is selected, so commands for the whole picture can run.
    var editsWholePicture: Bool { quickMask || (channels.alphas.isEmpty && partialColors == nil) }

    /// A click on a row (⇧ adds it to the selection or takes it out).
    func clickChannel(_ r: ChannelRow, extend: Bool = false) {
        if transformState.isActive { commitTransform() }
        switch r {
        case .quickMask: return
        case .layerMask(let id): leaveQuickMask(); target(.mask, of: id)
        default:
            guard let s = r.state else { return }
            leaveQuickMask()
            targetPicture()
            if extend { channels.extend(s) } else { channels.select(s) }
        }
    }

    private func leaveQuickMask() { if quickMask { toggleQuickMask() } }

    /// Edits go to what the Channels panel has selected, not to a mask.
    private func targetPicture() {
        if targetsFilterMask { targetsFilterMask = false }
        if targetsMask { targetsMask = false }
        if targetsVectorMask { targetsVectorMask = false }
        if maskToolState.viewMaskOnly { maskToolState.viewMaskOnly = false }
    }

    /// A click in the eye column.
    func toggleChannelEye(_ r: ChannelRow) {
        switch r {
        case .quickMask: NSSound.beep()
        case .layerMask: if maskToolState.viewMaskOnly { maskToolState.viewMaskOnly = false } else { toggleMaskOverlay() }
        default:
            // the mask was alone: the picture comes back with it
            if maskToolState.viewMaskOnly { maskToolState.viewMaskOnly = false; maskToolState.showOverlay = true; return }
            if let s = r.state { channels.toggleEye(s) }
        }
    }

    /// The colour channels the canvas draws (an alpha channel on its own covers the picture).
    var shownColorChannels: ColorChannels {
        guard !channels.isDefault, !quickMask else { return .all }
        let v = channels.view(in: document)
        return v.grey == nil ? v.colors : .all
    }

    /// The spot channels the canvas prints over the picture, and the edit under way on one of them.
    var shownSpots: [NamedSelection] { document.spots.isEmpty || maskToolState.viewMaskOnly ? [] : channels.view(in: document).spots }
    var liveSpots: ChannelPreview? {
        guard !channels.spots.isEmpty else { return nil }
        let p = ChannelPreview.shared
        return p.docID == id && p.live != nil && !channels.spots.isDisjoint(with: p.ids) ? p : nil
    }

    /// The Eyedropper on an alpha channel shown alone: its grey.
    func channelGrey(at p: CGPoint) -> RGB? {
        guard !channels.isDefault, let s = channels.view(in: document).grey else { return nil }
        var v = DocumentSelection.value(s.mask, at: p, canvas: document.size, rasters: selectionRasters)
        if s.shown.indicates != .masked { v = 1 - v }
        v = (v * 255).rounded() / 255
        return RGB(v, v, v)
    }

    // MARK: Keys (⌘2 the composite, ⌘3… the channels, with ⌥ as a selection)

    /// The channel ⌘`digit` selects.
    func channel(key digit: Int) -> ChannelRow? {
        let rows = channelRows.filter { $0.state != nil }
        return digit >= 2 && digit <= 9 && digit - 2 < rows.count ? rows[digit - 2] : nil
    }

    func channelKey(_ r: ChannelRow) -> String? {
        if r == .composite { return psKeys("mask.targetComposite") }
        guard let i = channelRows.filter({ $0.state != nil }).firstIndex(of: r), i <= 7 else { return nil }
        return "⌘\(i + 2)"
    }

    // MARK: Selections and channels

    func channelFailed(_ e: Error) { DocumentSession.shared.alert = e.localizedDescription }

    /// Load channel as selection.
    func loadChannel(_ r: ChannelRow, op: SelectionOp = .replace) {
        let c: ApplyImage.Channel
        switch r {
        case .quickMask: return
        case .layerMask(let id): loadAsSelection(id, part: .mask, op: op); return
        case .composite: c = .rgb
        case .color(let x): c = Self.source(x)
        case .alpha(let id): c = .saved(id)
        }
        do { setSelection(try DocumentChannels.selection(c, in: document, renderer: renderer), op: op, label: "Load Selection", faint: true) } catch { channelFailed(error) }
    }

    /// One colour channel, to read.
    private static func source(_ c: ColorChannels) -> ApplyImage.Channel { c == .black ? .black : c == .red ? .red : c == .green ? .green : .blue }

    /// The rows the panel's buttons act on.
    var selectedChannels: [ChannelRow] { channelRows.filter(channelSelected) }

    /// The bottom row's first button: the selected channel (with several, all of them together).
    func loadSelectedChannels(op: SelectionOp = .replace) {
        var rows = selectedChannels
        if rows.contains(.composite) { rows.removeAll { if case .color = $0 { true } else { false } } }
        guard rows.count > 1 else { if let r = rows.first { loadChannel(r, op: op) }; return }
        do {
            var m: Mask?
            for r in rows { m = try DocumentSelection.combined(m, try channelMask(r), op: .add, canvas: document.size, package: package) }
            setSelection(m, op: op, label: "Load Selection", faint: true)
        } catch { channelFailed(error) }
    }

    /// Save selection as channel.
    @discardableResult
    func saveSelectionAsChannel(name: String? = nil, options: AlphaOptions = AlphaOptions()) -> UUID? {
        guard let s = selection else { NSSound.beep(); return nil }
        var id: UUID?
        change(label: "Save Selection") { id = DocumentChannels.add(s, name: name, options: options, in: &$0) }
        return id
    }

    // MARK: The alpha channels

    private func selectAlpha(_ id: UUID?) { if let id, document.alpha(id) != nil { clickChannel(.alpha(id)) } }

    @discardableResult
    func newChannel(name: String? = nil, options: AlphaOptions = AlphaOptions()) -> UUID? {
        var id: UUID?
        change(label: "New Channel") { id = DocumentChannels.new(name: name, options: options, in: &$0) }
        selectAlpha(id)
        return id
    }

    /// New Spot Channel: its ink where the selection is.
    @discardableResult
    func newSpotChannel(name: String? = nil, color: RGB, solidity: Double) -> UUID? {
        var id: UUID?
        let sel = selection
        change(label: "New Spot Channel") { id = SpotChannels.add(sel, name: name, color: color, solidity: solidity, in: &$0) }
        if sel != nil { setSelection(nil, label: "Deselect") }
        selectAlpha(id)
        return id
    }

    /// The spot channels that are selected.
    var selectedSpots: Set<UUID> { targetsAlpha ? channels.spots.intersection(channels.alphas) : [] }

    func mergeSpots() {
        let ids = selectedSpots, r = renderer
        guard !ids.isEmpty else { NSSound.beep(); return }
        var d = document
        do { try SpotChannels.merge(ids, in: &d, renderer: r) } catch { channelFailed(error); return }
        let made = d
        change(label: "Merge Spot Channel") { $0 = made }
        if let l = document.layers.first { select([l.id]) }
        clickChannel(.composite)
    }

    /// Duplicate Channel: any row as a new alpha channel.
    @discardableResult
    func duplicateChannel(_ r: ChannelRow, name: String? = nil, invert: Bool = false) -> UUID? {
        var id: UUID?
        if case .alpha(let old) = r {
            change(label: "Duplicate Channel") { id = DocumentChannels.duplicate(old, name: name, invert: invert, in: &$0) }
        } else {
            do {
                var m = try channelMask(r)
                if invert { m = DocumentSelection.inverse(m) }
                let n = name ?? DocumentChannels.copyName(of: channelName(r), in: document)
                change(label: "Duplicate Channel") { id = DocumentChannels.add(m, name: n, in: &$0) }
            } catch { channelFailed(error); return nil }
        }
        selectAlpha(id)
        return id
    }

    /// What a row holds, as a selection.
    func channelMask(_ r: ChannelRow) throws -> Mask {
        func values(_ c: ApplyImage.Channel) throws -> Mask { try DocumentChannels.selection(c, in: document, renderer: renderer) }
        switch r {
        case .composite: return try values(.rgb)
        case .color(let c): return try values(Self.source(c))
        case .alpha(let id): return try values(.saved(id))
        case .quickMask: return selection ?? Mask(base: 0)
        case .layerMask(let id):
            guard let i = SmartSelectionEngine.layer(id, part: .mask, doc: document, renderer: renderer) else { throw ChannelError.missing }
            return try DocumentSelection.frozenSelection(i, into: package)
        }
    }

    func deleteChannels(_ ids: Set<UUID>) {
        change(label: ids.count > 1 ? "Delete Channels" : "Delete Channel") { DocumentChannels.delete(ids, in: &$0) }
    }

    var canDeleteChannel: Bool { targetsAlpha || (maskIsTarget && !quickMask) }

    /// Delete Channel on what's selected: the alphas, or the layer's mask. The colour channels stay.
    func deleteSelectedChannels() {
        if maskIsTarget, !quickMask { deleteMask(); return }
        guard targetsAlpha else { NSSound.beep(); return }
        deleteChannels(Set(channels.alphas))
    }

    func renameChannel(_ id: UUID, to name: String) {
        change(label: "Rename Channel") { DocumentChannels.rename(id, to: name, in: &$0) }
    }

    func setChannelOptions(_ id: UUID, name: String, options: AlphaOptions) {
        change(label: "Channel Options") { DocumentChannels.setOptions(id, options, in: &$0); DocumentChannels.rename(id, to: name, in: &$0) }
    }

    func moveChannel(_ id: UUID, to index: Int) {
        change(label: "Move Channel") { DocumentChannels.move(id, to: index, in: &$0) }
    }

    // MARK: Editing the alpha channels

    /// One step on every selected alpha channel. False when it failed (and says why).
    @discardableResult
    func editAlphas(_ label: String, _ body: (UUID, inout PhotonDocument) throws -> Void) -> Bool {
        var d = document
        do {
            if let m = greyMask { try DocumentChannels.onMask(of: m, in: &d, renderer: renderer, body) } else { for id in channels.alphas { try body(id, &d) } }
        } catch { channelFailed(error); return false }
        let result = d
        change(label: label) { $0 = result }
        return true
    }

    func fillAlphas(_ color: RGB, pattern: PatternFill? = nil, opacity: Double = 1, area: Mask? = nil, label: String = "Fill",
                    mode: PhotonCore.BlendMode = .normal) {
        let pkg = package, sel = area ?? selection
        editAlphas(label) { try DocumentChannels.fill($0, with: color, pattern: pattern, opacity: opacity, mode: mode, selection: sel, in: &$1, package: pkg) }
    }

    /// A filter or an adjustment on the selected alpha channels: worked out off the main thread at
    /// full size, then one step, after any that is still going. `quiet`: a stroke, without the note.
    /// `after`: once it is in.
    func runOnAlphas(_ label: String, quiet: Bool = false, after: (() -> Void)? = nil,
                     _ body: @escaping @Sendable (UUID, inout PhotonDocument, DocumentRenderer) throws -> Void) {
        GreysWork.shared.land()
        let mask = greyMask, ids = greyTargets, r = renderer, last = ChannelPreview.shared.lastTask
        guard !ids.isEmpty else { NSSound.beep(); return }
        if !quiet { ContentAwareUI.shared.busy = "\(label)…" }
        ChannelPreview.shared.lastTask = Task {
            await last?.value
            let start = document
            let out: Result<PhotonDocument, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    var d = start
                    if let mask { try DocumentChannels.onMask(of: mask, in: &d, renderer: r) { try body($0, &$1, r) } } else { for id in ids { try body(id, &d, r) } }
                    return d
                }
            }.value
            if !quiet { ContentAwareUI.shared.busy = nil }
            switch out {
            case .failure(let e): channelFailed(e)
            case .success(let made):
                take(made, mask: mask, ids: ids, label: label)
                after?()
            }
            ChannelPreview.shared.clear()
        }
    }

    /// Whether a filter can run now: on the layer, or on the selected alpha channels.
    func canRunFilter(_ k: SmartFilterKind) -> Bool { !targetsAlpha && !k.available(in: canvas.colorSpace) ? false : targetsAlpha ? DocumentChannels.canFilter(k) : canAddSmartFilter || filtersGreys(k) }

    func filterAlphas(_ f: SmartFilter) {
        let sel = selection
        runOnAlphas(f.label) { try DocumentChannels.filter(f, on: $0, selection: sel, in: &$1, renderer: $2) }
        SmartFilterUI.shared.remember(f, from: package)
    }

    func adjustAlphas(_ a: Adjustment, label: String) {
        let sel = selection
        runOnAlphas(label) { try DocumentChannels.adjust(a, on: $0, selection: sel, in: &$1, renderer: $2) }
    }

    // MARK: What can't be done to a channel

    /// Whether Image ▸ Adjustments has this one now (`has`, and the selected channels).
    func canAdjust(_ k: Adjustment.Kind) -> Bool {
        guard has(k) else { return false }
        if targetsAlpha { return DocumentChannels.adjustments.contains(k) }
        if adjustsMask(k) { return true }
        if mixesChannels { return false }
        return activeLayer != nil && (partialColors == nil || DocumentChannels.adjustments.contains(k))
    }

    /// Why `tool` can't be used with the channels selected now, or nil when it can.
    func channelRefusal(_ tool: PSTool) -> String? {
        let all: Set<PSTool> = [.move, .spotHealing, .healing, .remove, .cloneStamp, .patch, .contentAwareMove, .redEye, .dodge, .burn, .sponge,
                                .blur, .sharpen, .smudge, .mixerBrush, .historyBrush]
        guard all.contains(tool) else { return nil }
        if targetsAlpha, [.move, .dodge, .burn, .blur, .sharpen, .smudge, .cloneStamp, .healing, .spotHealing, .remove, .patch, .contentAwareMove, .historyBrush].contains(tool) { return nil }
        // what these make keeps to the selected colour channels (ColorChannelRetouch.swift), and the
        // Move tool moves only those (SelectedPixels)
        if partialColors != nil, !mixesChannels, ![.redEye, .sponge, .mixerBrush].contains(tool) { return nil }
        return channelRefusal("the \(tool.shortName)", moves: tool == .move)
    }

    /// The same for a command ("Free Transform"). Moving a layer moves all its channels.
    func channelRefusal(_ what: String, moves: Bool = false) -> String? {
        if targetsAlpha { return "Could not use \(what) because an alpha channel is selected. Photon paints, moves, fills, filters and adjusts alpha channels; for anything else, select the \(channelName(.composite)) channel first." }
        if mixesChannels { return Self.mixedChannels }
        if let c = partialColors { return "Could not use \(what) because only \(c.label(in: document.canvas.colorSpace)) \(c.count == 1 ? "is" : "are") selected in the Channels panel. Photon \(moves ? "moves" : "changes") all the colour channels together here: select \(channelName(.composite)) first." }
        return nil
    }

    /// Shows the refusal, if there is one. True = stop.
    func channelsBlock(_ what: String, moves: Bool = false) -> Bool {
        guard let why = channelRefusal(what, moves: moves) else { return false }
        DocumentSession.shared.alert = why
        return true
    }
}

/// A filter's dialog on the selected alpha channels: it works on the first one as a picture of its
/// own, shows on the canvas through `ChannelPreview`, and OK runs the filter on all of them.
@MainActor final class ChannelFilter {
    let asked: DocumentModel
    let work: DocumentModel
    private let id: UUID

    init?(_ doc: DocumentModel) {
        guard let id = doc.greyTargets.first, let d = try? doc.greyDocument() else { return nil }
        asked = doc; self.id = id
        work = DocumentModel(document: d, package: doc.package, fileURL: nil)
        if let l = d.layers.first { work.select([l.id]) }
    }

    func show() { ChannelPreview.shared.show(.document(work.document, work.renderer, selection: asked.selection), on: [id], in: asked) }
}
