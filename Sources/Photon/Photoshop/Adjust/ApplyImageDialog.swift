import AppKit
import PhotonCore
import SwiftUI

/// Image ▸ Apply Image…, laid out as Photoshop's: Source, Layer and Channel (with Invert), the
/// Target, Blending with its Opacity (Scale and Offset for Add and Subtract), Preserve
/// Transparency, and Mask… with a picture of its own. It works on the layer's pixels, or on its
/// mask when the mask is what's targeted.
struct ApplyImageMenuItem: View {
    let doc: DocumentModel?
    var body: some View {
        Button("Apply Image…") { ApplyImageDialog.present(doc) }.disabled(!ApplyImageDialog.canRun(doc))
    }
}

/// One Source or Mask block: a document, a layer (nil = Merged) and a channel.
struct ApplyImagePick: Hashable {
    var doc: UUID
    var picture = ApplyImage.Picture()
}

@MainActor @Observable final class ApplyImageModel {
    let doc: DocumentModel
    let layerID: UUID
    let target: ApplyImage.Target
    let rasterize: Bool
    var source: ApplyImagePick { didSet { if source != oldValue { read() } } }
    var mask: ApplyImagePick { didSet { if mask != oldValue, useMask { read() } } }
    var useMask = false { didSet { if useMask != oldValue { read() } } }
    /// Blending, Opacity, Scale, Offset and Preserve Transparency.
    var settings: ApplyImage { didSet { if settings != oldValue { refresh() } } }
    var preview = true { didSet { refresh() } }
    /// Why nothing can be shown (a mask that's gone).
    private(set) var problem: String?
    /// Previews shown so far (the harness waits on it).
    private(set) var shown = 0

    @ObservationIgnored private let start: PhotonDocument
    @ObservationIgnored private var inputs: ApplyImage.Inputs?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading = 0

    /// Blending and its numbers are kept between uses.
    static var last = ApplyImage()

    init(doc: DocumentModel, layer: UUID, target: ApplyImage.Target, rasterize: Bool) {
        self.doc = doc; layerID = layer; self.target = target; self.rasterize = rasterize
        start = doc.document
        source = ApplyImagePick(doc: doc.id); mask = ApplyImagePick(doc: doc.id)
        settings = Self.last
    }

    var targetLabel: String {
        "\(doc.title) (\(start.layer(layerID)?.name ?? ""), \(target == .mask ? "Layer Mask" : start.canvas.modeLabel))"
    }
    /// The open documents with this one's pixel dimensions: the only ones that can be blended.
    var documents: [DocumentModel] { DocumentSession.shared.documents.filter { $0.id == doc.id || ApplyImage.fits($0.document, start) } }
    /// A document to read: this one as it was before the preview, which mustn't feed itself.
    func document(_ id: UUID) -> PhotonDocument? { id == doc.id ? start : DocumentSession.shared.documents.first { $0.id == id }?.document }
    private func origin(_ id: UUID) -> ApplyImage.Origin? {
        guard let d = document(id), let m = id == doc.id ? doc : DocumentSession.shared.documents.first(where: { $0.id == id }) else { return nil }
        return .init(d, m.renderer)
    }

    /// The whole command as chosen.
    var command: ApplyImage {
        var a = settings
        a.source = source.picture
        a.mask = useMask ? mask.picture : nil
        return a
    }

    /// The pictures at the preview's size; Opacity, Blending, Scale and Offset then only blend them again.
    func read() {
        reading += 1
        let n = reading, a = command, id = layerID, t = target, sel = doc.selection
        guard let from = origin(source.doc), let maskFrom = origin(mask.doc) else { return }
        let o = ApplyImage.Origin(start, doc.renderer)
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try a.inputs(for: id, target: t, in: o, source: from, mask: maskFrom, selection: sel, maxEdge: 1600) } }.value
            guard n == reading else { return }
            switch r {
            case .success(let i): inputs = i; problem = nil
            case .failure(let e): inputs = nil; problem = e.localizedDescription
            }
            refresh()
        }
    }

    func refresh() {
        generation += 1
        let gen = generation, a = command, d = start, r = doc.renderer, id = layerID, on = preview, i = inputs
        Task {
            try? await Task.sleep(for: .milliseconds(25))
            guard gen == generation else { return }
            guard on, let i else { show(nil); return }
            let l = await Task.detached(priority: .userInitiated) { try? a.applied(i, to: id, in: d, renderer: r) }.value
            guard gen == generation else { return }
            show(l)
            shown += 1
        }
    }

    private func show(_ l: DocLayer?) {
        let d = start, id = layerID
        doc.live { x in x = d; if let l { x.update(id) { $0 = l } } }
    }

    func reset() {
        source = ApplyImagePick(doc: doc.id); mask = ApplyImagePick(doc: doc.id); useMask = false
        settings = ApplyImage()
    }

    func finish(_ ok: Bool) {
        generation += 1; reading += 1
        show(nil)
        doc.endGesture()                                      // back as it was: no History step
        guard ok, let from = origin(source.doc), let maskFrom = origin(mask.doc) else { return }
        Self.last = settings
        let a = command, t = target, sel = doc.selection, renderer = doc.renderer, ras = rasterize
        PixelAdjustCommands.run("Apply Image", doc) { d, id in
            try a.apply(to: id, target: t, in: &d, renderer: renderer, source: from, mask: maskFrom, selection: sel, rasterize: ras)
        }
    }
}

@MainActor enum ApplyImageDialog {
    private(set) static var current: ApplyImageModel?

    /// On a layer's mask when it's targeted, else on a layer that has, or can be turned into, pixels.
    static func canRun(_ doc: DocumentModel?) -> Bool {
        guard let doc, doc.selectedLayerIDs.count == 1, let l = doc.activeLayer, !doc.transformState.isActive else { return false }
        return doc.targetsMask && l.mask != nil ? !l.locks.all : PixelAdjustCommands.canRun(doc)
    }

    static func present(_ doc: DocumentModel?) {
        guard let doc, canRun(doc), let l = doc.activeLayer else { NSSound.beep(); return }
        let target: ApplyImage.Target = doc.targetsMask && l.mask != nil ? .mask : .pixels
        var rasterize = false
        if target == .pixels {
            let r = PixelAdjustCommands.ready(doc)
            guard r.0 else { return }
            rasterize = r.rasterize
        }
        let m = ApplyImageModel(doc: doc, layer: l.id, target: target, rasterize: rasterize)
        doc.beginGesture(label: "Apply Image")
        let shown = AdjustPanel.present("Apply Image", cancel: { finish(false) }) { ApplyImageView(model: m, finish: { finish($0) }) }
        guard shown else { doc.endGesture(); return }
        current = m
        m.read()
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        m.finish(ok)
    }
}

struct ApplyImageView: View {
    @Bindable var model: ApplyImageModel
    let finish: (Bool) -> Void
    private let label: CGFloat = 78

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox { pick("Source", $model.source).padding(6) }
                row("Target") { Text(model.targetLabel).lineLimit(1).truncationMode(.middle) }.padding(.horizontal, 11)
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        row("Blending") {
                            Picker("", selection: $model.settings.blending) {
                                ForEach(Array(ApplyImage.Blending.groups.enumerated()), id: \.offset) { i, g in
                                    if i > 0 { Divider() }
                                    ForEach(g, id: \.self) { Text($0.label).tag($0) }
                                }
                            }
                            .labelsHidden().frame(width: 190, alignment: .leading)
                        }
                        AdjustRow(title: "Opacity", value: $model.settings.opacity, range: 0...100, unit: "%", reset: 100, labelWidth: label)
                        Group {
                            AdjustRow(title: "Scale", value: $model.settings.scale, range: 1...2, decimals: 3, reset: 1, labelWidth: label)
                            AdjustRow(title: "Offset", value: $model.settings.offset, range: -255...255, labelWidth: label)
                        }
                        .disabled(!model.settings.blending.hasScale)
                        Toggle("Preserve Transparency", isOn: $model.settings.preserveTransparency).toggleStyle(.checkbox)
                            .disabled(model.target == .mask).padding(.leading, label + 8)
                        Toggle("Mask…", isOn: $model.useMask).toggleStyle(.checkbox).padding(.leading, label + 8)
                        pick("Image", $model.mask).disabled(!model.useMask)
                    }
                    .padding(6)
                }
                Text(model.problem ?? " ").font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
            .frame(width: 400)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90).disabled(model.problem != nil)
                PSCancelButton(cancel: { finish(false) }, reset: { model.reset() }).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View { ApplyImagePicker.row(title, label, content) }

    private func pick(_ title: String, _ p: Binding<ApplyImagePick>) -> some View {
        ApplyImagePicker(title: title, pick: p, documents: model.documents, document: model.document, labelWidth: label, channelLabel: ApplyImage.label)
    }
}

/// Source (or Image), Layer, Channel and Invert: a block of the Apply Image and Calculations dialogs.
struct ApplyImagePicker: View {
    let title: String
    @Binding var pick: ApplyImagePick
    let documents: [DocumentModel]
    let document: (UUID) -> PhotonDocument?
    let labelWidth: CGFloat
    let channelLabel: (ApplyImage.Channel, PhotonDocument) -> String

    static func row(_ title: String, _ label: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) { Text(title + ":").frame(width: label, alignment: .trailing); content(); Spacer(minLength: 0) }
    }

    var body: some View {
        let d = document(pick.doc)
        VStack(alignment: .leading, spacing: 8) {
            Self.row(title, labelWidth) {
                Picker("", selection: Binding(get: { pick.doc }, set: { pick = ApplyImagePick(doc: $0) })) {
                    ForEach(documents) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().frame(width: 230, alignment: .leading)
            }
            Self.row("Layer", labelWidth) {
                Picker("", selection: Binding(get: { pick.picture.layer }, set: { l in
                    var v = pick
                    v.picture.layer = l
                    // a channel the new layer doesn't have
                    if let d, !ApplyImage.channels(of: l, in: d).contains(v.picture.channel) { v.picture.channel = .rgb }
                    pick = v
                })) {
                    Text("Merged").tag(UUID?.none)
                    if let d { ForEach(ApplyImage.layers(in: d)) { Text($0.name).tag(UUID?.some($0.id)) } }
                }
                .labelsHidden().frame(width: 230, alignment: .leading)
            }
            Self.row("Channel", labelWidth) {
                Picker("", selection: $pick.picture.channel) {
                    if let d { ForEach(ApplyImage.channels(of: pick.picture.layer, in: d), id: \.self) { Text(channelLabel($0, d)).tag($0) } }
                }
                .labelsHidden().frame(width: 150, alignment: .leading)
                Toggle("Invert", isOn: $pick.picture.invert).toggleStyle(.checkbox)
            }
        }
    }
}
