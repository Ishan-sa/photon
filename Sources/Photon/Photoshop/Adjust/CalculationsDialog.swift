import AppKit
import PhotonCore
import SwiftUI

/// Image ▸ Calculations…, laid out as Photoshop's: Source 1, Source 2, Blending with its Opacity
/// (Scale and Offset for Add and Subtract), Mask… and Result. The canvas shows the grey result.
struct CalculationsMenuItem: View {
    let doc: DocumentModel?
    var body: some View {
        Button("Calculations…") { CalculationsDialog.present(doc) }.disabled(!CalculationsDialog.canRun(doc))
    }
}

/// The result over the canvas while the dialog is open.
@MainActor @Observable final class CalculationsPreview {
    static let shared = CalculationsPreview()
    var doc: UUID?
    var image: CGImage?
}

struct CalculationsOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    var body: some View {
        let p = CalculationsPreview.shared, c = doc.document.canvas
        if p.doc == doc.id, let image = p.image {
            Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                .frame(width: CGFloat(c.width) * mapping.scale, height: CGFloat(c.height) * mapping.scale)
                .rotationEffect(.radians(mapping.rotation))
                .position(mapping.center)
                .allowsHitTesting(false)
        }
    }
}

@MainActor @Observable final class CalculationsModel {
    let doc: DocumentModel
    var source1: ApplyImagePick { didSet { if source1 != oldValue { read() } } }
    var source2: ApplyImagePick { didSet { if source2 != oldValue { read() } } }
    var mask: ApplyImagePick { didSet { if mask != oldValue, useMask { read() } } }
    var useMask = false { didSet { if useMask != oldValue { read() } } }
    /// Blending, Opacity, Scale and Offset.
    var settings: Calculations { didSet { if settings != oldValue { refresh() } } }
    var output: Calculations.Output
    var preview = true { didSet { refresh() } }
    private(set) var problem: String?
    /// Previews shown so far (the harness waits on it).
    private(set) var shown = 0

    @ObservationIgnored private var inputs: ApplyImage.Inputs?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading = 0

    /// Kept between uses.
    static var last = (Calculations(), Calculations.Output.newChannel)

    init(doc: DocumentModel) {
        self.doc = doc
        let p = ApplyImagePick(doc: doc.id)
        source1 = p; source2 = p; mask = p
        (settings, output) = Self.last
    }

    var documents: [DocumentModel] { DocumentSession.shared.documents.filter { ApplyImage.fits($0.document, doc.document) } }
    func document(_ id: UUID) -> PhotonDocument? { DocumentSession.shared.documents.first { $0.id == id }?.document }
    private func origin(_ id: UUID) -> ApplyImage.Origin? {
        DocumentSession.shared.documents.first { $0.id == id }.map { .init($0.document, $0.renderer) }
    }

    /// The whole command as chosen.
    var command: Calculations {
        var c = settings
        c.source1 = source1.picture; c.source2 = source2.picture
        c.mask = useMask ? mask.picture : nil
        return c
    }

    func read() {
        reading += 1
        let n = reading, c = command
        guard let one = origin(source1.doc), let two = origin(source2.doc), let m = origin(mask.doc) else { return }
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try c.inputs(one, two, mask: m, maxEdge: 1600) } }.value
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
        let gen = generation, c = command, on = preview, i = inputs
        Task {
            try? await Task.sleep(for: .milliseconds(15))
            guard gen == generation else { return }
            guard on, let i else { show(nil); return }
            let img = await Task.detached(priority: .userInitiated) { c.values(i).cgImage }.value
            guard gen == generation else { return }
            show(img)
            shown += 1
        }
    }

    private func show(_ i: CGImage?) { CalculationsPreview.shared.doc = i == nil ? nil : doc.id; CalculationsPreview.shared.image = i }

    func reset() {
        let p = ApplyImagePick(doc: doc.id)
        source1 = p; source2 = p; mask = p; useMask = false
        settings = Calculations(); output = .newChannel
    }

    func finish(_ ok: Bool) {
        generation += 1; reading += 1
        guard ok, let one = origin(source1.doc), let two = origin(source2.doc), let m = origin(mask.doc) else { show(nil); return }
        Self.last = (settings, output)
        CalculationsDialog.run(command, one, two, mask: m, output: output, doc: doc) { [weak self] in self?.show(nil) }
    }
}

@MainActor enum CalculationsDialog {
    private(set) static var current: CalculationsModel?

    static func canRun(_ doc: DocumentModel?) -> Bool { doc.map { !$0.transformState.isActive } ?? false }

    static func present(_ doc: DocumentModel?) {
        guard let doc, canRun(doc) else { NSSound.beep(); return }
        let m = CalculationsModel(doc: doc)
        guard AdjustPanel.present("Calculations", cancel: { finish(false) }, { CalculationsView(model: m, finish: { finish($0) }) }) else { return }
        current = m
        m.read()
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        m.finish(ok)
    }

    private enum Made: Sendable { case mask(Mask), document(PhotonDocument, DocumentPackage) }

    /// The command at full size, off the main thread; then its result as one step (or a new document).
    static func run(_ c: Calculations, _ one: ApplyImage.Origin, _ two: ApplyImage.Origin, mask m: ApplyImage.Origin, output: Calculations.Output,
                    doc: DocumentModel, done: @escaping @MainActor () -> Void) {
        let package = doc.package, like = doc.document
        ContentAwareUI.shared.busy = "Calculations…"
        PixelAdjustCommands.lastTask = Task {
            let r: Result<Made, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let i = try c.inputs(one, two, mask: m)
                    guard output == .newDocument else { return .mask(try c.selection(i, into: package)) }
                    let p = try DocumentPackage.newUntitled()
                    return .document(try c.document(i, like: like, into: p), p)
                }
            }.value
            ContentAwareUI.shared.busy = nil
            done()
            switch r {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(.mask(let s)):
                if output == .selection { doc.setSelection(s, label: "Calculations") } else {
                    doc.change(label: "Calculations") { $0.savedSelections.append(NamedSelection(name: Calculations.channelName(in: $0), mask: s)) }
                }
            case .success(.document(let d, let p)):
                DocumentFileState.shared.noteCreatedUntitled(p)
                let new = DocumentModel(document: d, package: p, fileURL: nil)
                new.untitledName = DocumentFileState.shared.nextUntitledName()
                new.markDirty()
                DocumentSession.shared.add(new)
                DocumentFileState.shared.didOpen(new, session: DocumentSession.shared)
            }
        }
    }
}

struct CalculationsView: View {
    @Bindable var model: CalculationsModel
    let finish: (Bool) -> Void
    private let label: CGFloat = 78

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox { pick("Source 1", $model.source1).padding(6) }
                GroupBox { pick("Source 2", $model.source2).padding(6) }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        row("Blending") {
                            Picker("", selection: $model.settings.blending) {
                                ForEach(Array(Calculations.blendings.enumerated()), id: \.offset) { i, g in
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
                        Toggle("Mask…", isOn: $model.useMask).toggleStyle(.checkbox).padding(.leading, label + 8)
                        pick("Image", $model.mask).disabled(!model.useMask)
                    }
                    .padding(6)
                }
                row("Result") {
                    Picker("", selection: $model.output) { ForEach(Calculations.Output.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 190, alignment: .leading)
                }
                .padding(.horizontal, 11)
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
        ApplyImagePicker(title: title, pick: p, documents: model.documents, document: model.document, labelWidth: label, channelLabel: Calculations.label)
    }
}
