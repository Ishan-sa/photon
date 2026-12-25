import AppKit
import PhotonCore
import SwiftUI

// 32 Bits/Channel in the app: Image ▸ Mode, Image ▸ Adjustments ▸ HDR Toning…, View ▸ 32-bit Preview Options…,
// and the status bar's 32-bit Exposure. The work is PhotonCore's Float32/.

/// How a document's light is shown on the canvas, beyond the document itself.
struct FloatLook: Equatable {
    /// The status bar's 32-bit Exposure, stops: the window's, not kept in the document.
    var exposure = 0.0
    /// HDR Toning's dialog is open with Preview on.
    var toning: HDRToning?
    /// 32-bit Preview Options' dialog is open with Preview on.
    var preview: FloatPreview?
}

/// The look of each open document's light. Kept apart from DocumentModel: nothing here is part of the document or its history.
@MainActor @Observable final class FloatLooks {
    static let shared = FloatLooks()
    private var looks: [UUID: FloatLook] = [:]
    subscript(_ doc: DocumentModel) -> FloatLook {
        get { looks[doc.id] ?? FloatLook() }
        set { looks[doc.id] = newValue == FloatLook() ? nil : newValue }
    }
    /// What HDR Toning knows of the picture its dialog is open on.
    @ObservationIgnored nonisolated(unsafe) static var measure: HDRToning.Measure?
}

extension FloatLook {
    /// The composite as the screen shows it.
    func shown(_ light: CIImage, _ c: DocCanvas, measure: HDRToning.Measure?, size: CGFloat) -> CIImage {
        if let toning, let measure { return toning.apply(to: light, measure, size: size).cropped(to: light.extent) }
        guard c.isFloat else { return light }
        return (preview ?? c.floatPreview ?? FloatPreview()).shown(light, more: exposure).cropped(to: light.extent)
    }
}

/// Image ▸ Mode ▸ 8, 16 or 32 Bits/Channel, with Photoshop's questions.
@MainActor enum BitDepthCommand {
    static func available(_ bits: Int, _ c: DocCanvas) -> Bool {
        bits == 32 ? c.special == nil && !c.colorSpace.hasPlanes : bits == 8 || c.special == nil
    }

    static func run(_ doc: DocumentModel, to bits: Int) {
        let c = doc.document.canvas
        guard bits != c.bitDepth, available(bits, c) else { return }
        guard bits == 32 || c.isFloat else { return doc.setBitDepth(bits) }
        let layered = doc.document.layers.count > 1 || !(doc.document.layers.first?.styles.isEmpty ?? true)
        if bits == 32 {
            let lost = DocumentMode.adjustmentsNotInFloat(doc.document).count
            guard layered else { return doc.setBitDepth(32) }
            let text = lost > 0 ? "Changing modes will discard \(lost) adjustment layer\(lost == 1 ? "" : "s") and can affect the appearance of layers. Merge layers before mode change?"
                                : "Changing modes can affect the appearance of layers. Merge layers before mode change?"
            return ColorModeCommand.ask(text, yes: "Merge", no: "Don't Merge") { a in
                if let a { doc.setBitDepth(32, merge: a) }
            }
        }
        guard layered else { return HDRToningDialog.present(doc, to: bits) }
        ColorModeCommand.ask("Changing modes can affect the appearance of layers. Merge layers before mode change?",
                             note: "Merged, HDR Toning decides how what is brighter than white is kept. Otherwise each layer ends at white.", yes: "Merge", no: "Don't Merge") { a in
            guard let a else { return }
            if a { HDRToningDialog.present(doc, to: bits) } else { doc.setBitDepth(bits) }
        }
    }
}

extension DocumentModel {
    /// Image ▸ Mode ▸ `bits` Bits/Channel as one History step, the layers merged first or not.
    func setBitDepth(_ bits: Int, merge: Bool) {
        guard merge else { return setBitDepth(bits) }
        var d = document
        do {
            _ = try DocumentLayerOps.flatten(in: &d, renderer: renderer)
            try DocumentMode.setBitDepth(&d, to: bits, package: package)
        } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        take(d, "\(bits) Bits/Channel")
    }

    /// HDR Toning, to `bits` per channel, as one History step.
    func tone(_ t: HDRToning, to bits: Int) {
        var d = document
        do { try DocumentMode.tone(&d, t, to: bits, renderer: renderer) } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        take(d, bits == document.canvas.bitDepth ? "HDR Toning" : "\(bits) Bits/Channel")
    }

    private func take(_ result: PhotonDocument, _ label: String) {
        change(label: label) { $0 = result }
        selectedLayerIDs = document.layers.last.map { [$0.id] } ?? []
    }

    func setFloatPreview(_ p: FloatPreview) {
        guard canvas.isFloat, p != (canvas.floatPreview ?? FloatPreview()) else { return }
        change(label: "32-bit Preview Options") { $0.canvas.floatPreview = p == FloatPreview() ? nil : p }
    }
}

// MARK: - HDR Toning

@MainActor @Observable final class HDRToningModel {
    let doc: DocumentModel
    let bits: Int
    var settings: HDRToning { didSet { if settings != oldValue { refresh() } } }
    var preview = true { didSet { refresh() } }
    var showCurve = false
    private(set) var ready = false
    @ObservationIgnored let opening: HDRToning
    /// Canvas px per px of the picture that was measured.
    nonisolated(unsafe) static var size: CGFloat = 1

    /// Kept between uses, as Photoshop keeps the dialog's.
    static var last = HDRToning()

    init(_ doc: DocumentModel, bits: Int) { self.doc = doc; self.bits = bits; settings = Self.last; opening = Self.last }

    func load() async {
        let d = doc.document, r = doc.renderer, k = min(1, 1024 / max(d.size.width, d.size.height, 1))
        FloatLooks.measure = await Task.detached(priority: .userInitiated) {
            let i = r.render(d, scale: k)
            return HDRToning.Measure(i.composited(over: CIImage(color: .white).cropped(to: i.extent)))
        }.value
        Self.size = 1 / k
        ready = true
        refresh()
    }
    func refresh() {
        guard ready else { return }
        FloatLooks.shared[doc].toning = preview ? settings : nil
    }
}

@MainActor enum HDRToningDialog {
    private(set) static var current: HDRToningModel?

    /// From Image ▸ Adjustments: the document keeps its depth.
    static func adjustment(_ doc: DocumentModel) {
        guard doc.document.layers.count > 1 else { return present(doc, to: doc.document.canvas.bitDepth) }
        ColorModeCommand.ask("HDR Toning will flatten the document. Do you wish to continue?", yes: "Yes", no: nil) { a in
            if a == true { present(doc, to: doc.document.canvas.bitDepth) }
        }
    }

    static func present(_ doc: DocumentModel, to bits: Int) {
        guard current == nil else { return }
        let m = HDRToningModel(doc, bits: bits)
        guard AdjustPanel.present("HDR Toning", cancel: { finish(false) }, { HDRToningView(model: m, finish: { finish($0) }) }) else { return }
        current = m
        Task { await m.load() }
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        FloatLooks.shared[m.doc].toning = nil
        FloatLooks.measure = nil
        guard ok else { return }
        HDRToningModel.last = m.settings
        m.doc.tone(m.settings, to: m.bits)
    }
}

struct HDRToningView: View {
    @Bindable var model: HDRToningModel
    let finish: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Method:").frame(width: 78, alignment: .trailing)
                    Picker("", selection: $model.settings.method) { ForEach([HDRToning.Method.localAdaptation, .equalizeHistogram, .exposureAndGamma, .highlightCompression], id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 220)
                }
                switch model.settings.method {
                case .highlightCompression, .equalizeHistogram: Text("This method has no options.").foregroundStyle(.secondary).padding(.leading, 86)
                case .exposureAndGamma:
                    row("Exposure", \.exposure, -20...20, 2); row("Gamma", \.gamma, 0.1...10, 2, reset: 1, curved: true)
                case .localAdaptation: local
                }
            }
            .frame(width: 380, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90).disabled(!model.ready)
                PSCancelButton(cancel: { finish(false) }, reset: { model.settings = model.opening }).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
                if !model.ready { ProgressView().controlSize(.small) }
            }
        }
    }

    @ViewBuilder private var local: some View {
        GroupBox("Edge Glow") {
            VStack(spacing: 6) {
                row("Radius", \.radius, 1...500, 0, reset: 35, unit: "px", curved: true); row("Strength", \.strength, 0.1...4, 2, reset: 0.52)
                Toggle("Smooth Edges", isOn: $model.settings.smoothEdges).toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 86)
            }.padding(4)
        }
        GroupBox("Tone and Detail") {
            VStack(spacing: 6) {
                row("Gamma", \.gamma, 0.1...10, 2, reset: 1, curved: true); row("Exposure", \.exposure, -20...20, 2); row("Detail", \.detail, -30...300, 0, reset: 30, unit: "%")
            }.padding(4)
        }
        GroupBox("Advanced") {
            VStack(spacing: 6) {
                row("Shadow", \.shadow, -100...100, 0, unit: "%"); row("Highlight", \.highlight, -100...100, 0, unit: "%")
                row("Vibrance", \.vibrance, -100...100, 0, reset: 20, unit: "%"); row("Saturation", \.saturation, -100...100, 0, reset: 20, unit: "%")
            }.padding(4)
        }
        DisclosureGroup("Toning Curve", isExpanded: $model.showCurve) {
            CurveEditor(gesture: EditGesture(begin: {}, end: {}), points: $model.settings.curve).frame(width: 220, height: 220).frame(maxWidth: .infinity)
        }
    }

    private func row(_ t: String, _ k: WritableKeyPath<HDRToning, Double>, _ r: ClosedRange<Double>, _ d: Int, reset: Double = 0, unit: String = "", curved: Bool = false) -> some View {
        AdjustRow(title: t, value: Binding(get: { model.settings[keyPath: k] }, set: { model.settings[keyPath: k] = $0 }), range: r, unit: unit, decimals: d, reset: reset, curved: curved)
    }
}

// MARK: - 32-bit Preview Options

@MainActor @Observable final class FloatPreviewModel {
    let doc: DocumentModel
    var settings: FloatPreview { didSet { refresh() } }
    var preview = true { didSet { refresh() } }
    let opening: FloatPreview
    init(_ doc: DocumentModel) { self.doc = doc; opening = doc.canvas.floatPreview ?? FloatPreview(); settings = opening }
    func refresh() { FloatLooks.shared[doc].preview = preview ? settings : nil }
}

@MainActor enum FloatPreviewDialog {
    private(set) static var current: FloatPreviewModel?
    static func present(_ doc: DocumentModel) {
        guard current == nil, doc.canvas.isFloat else { return }
        let m = FloatPreviewModel(doc)
        guard AdjustPanel.present("32-bit Preview Options", cancel: { finish(false) }, { FloatPreviewView(model: m, finish: { finish($0) }) }) else { return }
        current = m
    }
    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        FloatLooks.shared[m.doc].preview = nil
        if ok { m.doc.setFloatPreview(m.settings) }
    }
}

struct FloatPreviewView: View {
    @Bindable var model: FloatPreviewModel
    let finish: (Bool) -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Method:").frame(width: 78, alignment: .trailing)
                    Picker("", selection: $model.settings.method) { ForEach(FloatPreview.Method.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 220)
                }
                Group {
                    AdjustRow(title: "Exposure", value: $model.settings.exposure, range: -20...20, decimals: 2)
                    AdjustRow(title: "Gamma", value: $model.settings.gamma, range: 0.1...10, decimals: 2, reset: 1, curved: true)
                }
                .disabled(model.settings.method == .highlightCompression)
            }
            .frame(width: 380, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false) }, reset: { model.settings = model.opening }).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
    }
}

/// The status bar's 32-bit Exposure: brighter or darker on the screen only. A double-click puts it back.
struct FloatExposureSlider: View {
    let doc: DocumentModel
    var body: some View {
        let look = FloatLooks.shared[doc]
        HStack(spacing: 5) {
            Image(systemName: "sun.min").foregroundStyle(.secondary)
            Slider(value: Binding(get: { look.exposure }, set: { v in FloatLooks.shared[doc].exposure = abs(v) < 0.15 ? 0 : v }), in: -10...10)
                .controlSize(.mini).frame(width: 90).resetsOnDoubleClick { FloatLooks.shared[doc].exposure = 0 }
            Text(verbatim: String(format: "%+.1f", look.exposure)).monospacedDigit().frame(width: 32, alignment: .trailing).foregroundStyle(.secondary)
        }
        .help("32-bit Exposure: how bright this document is shown, in stops. It doesn't change the picture. Double-click to reset.")
    }
}
