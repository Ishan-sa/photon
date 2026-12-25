import AppKit
import CoreText
import PhotonCore
import SwiftUI

// Type ▸ Manage Missing Fonts… and Match Font….

@MainActor @Observable final class MissingFontsModel {
    let doc: DocumentModel
    let fonts: [DocumentFonts.Use]
    /// The font each is changed to (none: it stays).
    var into: [String: String] = [:]

    init(_ doc: DocumentModel) {
        TypeEditor.shared.commit()
        self.doc = doc
        fonts = DocumentFonts.missing(in: doc.document)
    }
    func apply() {
        guard !into.isEmpty else { return }
        let into = into
        doc.change(label: "Replace Missing Fonts") { DocumentFonts.replace(into, in: &$0) }
        TypeEditor.shared.touchStyles()
    }
}

@MainActor enum MissingFontsDialog {
    private(set) static weak var model: MissingFontsModel?
    static func present(_ doc: DocumentModel) {
        let m = MissingFontsModel(doc)
        if PSDialog.present({ close in MissingFontsView(model: m, close: close) }) { model = m }
    }
}

struct MissingFontsView: View {
    @Bindable var model: MissingFontsModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manage Missing Fonts").font(.headline)
            if model.fonts.isEmpty { Text("Every font this document uses is on this Mac.").foregroundStyle(.secondary) } else {
                Text("These fonts aren't on this Mac. Type from a Photoshop file shows as it was saved until you edit it.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(model.fonts, id: \.font) { f in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(f.font)
                            Text("\(f.layers.count) \(f.layers.count == 1 ? "layer" : "layers")").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(width: 190, alignment: .leading)
                        let to = model.into[f.font]
                        FontFamilyPopup(family: to.map(TypeFonts.family) ?? "Don't Replace") { fam in
                            model.into[f.font] = TypeFonts.font(family: fam, style: Self.style(of: f.font))
                        }
                        if let to {
                            FontStylePopupPlain(font: to) { model.into[f.font] = $0 }
                            Button { model.into[f.font] = nil } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.borderless).help("Don't replace")
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("OK") { close(); model.apply() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 520)
    }

    /// “Futura-Bold” → Bold.
    static func style(of ps: String) -> String { ps.split(separator: "-").dropFirst().last.map(String.init) ?? "Regular" }
}

private struct FontStylePopupPlain: View {
    let font: String
    let pick: (String) -> Void
    var body: some View {
        Picker("", selection: Binding(get: { font }, set: pick)) {
            ForEach(TypeFonts.members(TypeFonts.family(of: font)), id: \.ps) { Text($0.style).tag($0.ps) }
        }
        .labelsHidden().frame(width: 120)
    }
}

// MARK: - Match Font

@MainActor @Observable final class MatchFontModel {
    let doc: DocumentModel
    let picture: CGImage
    /// Canvas px to the picture's.
    private(set) var box: CGRect
    private(set) var matches: [FontMatch] = []
    private(set) var text = ""
    private(set) var message = ""
    private(set) var isBusy = false
    var picked: String?
    private(set) var task: Task<Void, Never>?

    init?(_ doc: DocumentModel) {
        TypeEditor.shared.commit()
        guard let cg = doc.renderer.cgImage(doc.renderer.picture(doc.document, scale: 1), colorSpace: .sRGB) else { return nil }
        self.doc = doc
        picture = cg
        let all = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        box = doc.selection.flatMap { DocumentSelection.bounds($0, canvas: doc.document.size, rasters: doc.selectionRasters) }?.intersection(all) ?? all
        look(at: box)
    }

    func look(at r: CGRect) {
        let r = r.standardized.integral.intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        guard r.width >= 8, r.height >= 8, let part = picture.cropping(to: r) else { return }
        box = r
        task?.cancel()
        isBusy = true
        nonisolated(unsafe) let cg = part
        task = Task {
            let found = await Task.detached(priority: .userInitiated) { () -> Result<(text: String, matches: [FontMatch]), Error> in
                do { return .success(try await FontMatcher.match(cg)) } catch { return .failure(error) }
            }.value
            guard !Task.isCancelled else { return }
            isBusy = false
            switch found {
            case .success(let m): matches = m.matches; text = m.text; message = ""; picked = matches.first?.font
            case .failure(let e): matches = []; text = ""; picked = nil; message = e.localizedDescription
            }
        }
    }

    /// The selected type takes it, and so does what is typed next.
    func apply() {
        guard let f = picked else { return }
        TypeEditor.shared.applyCharacter("Match Font") { $0.font = f; $0.alternate = nil; $0.axes = nil }
    }
}

@MainActor enum MatchFontDialog {
    private(set) static weak var model: MatchFontModel?
    static func present(_ doc: DocumentModel) {
        guard let m = MatchFontModel(doc) else { NSSound.beep(); return }
        if PSDialog.present({ close in MatchFontView(model: m, close: close) }) { model = m }
    }
}

struct MatchFontView: View {
    @Bindable var model: MatchFontModel
    let close: () -> Void
    @State private var drag: CGRect?

    var body: some View {
        let w = CGFloat(model.picture.width), h = CGFloat(model.picture.height), k = min(440 / w, 420 / h)
        let shown = drag ?? model.box
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Image(decorative: model.picture, scale: 1).resizable().frame(width: w * k, height: h * k)
                    .overlay(alignment: .topLeading) {
                        Rectangle().stroke(.white, lineWidth: 1).shadow(color: .black, radius: 1)
                            .frame(width: shown.width * k, height: shown.height * k).offset(x: shown.minX * k, y: shown.minY * k)
                    }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 3).onChanged { g in
                        drag = CGRect(x: g.startLocation.x / k, y: g.startLocation.y / k, width: g.translation.width / k, height: g.translation.height / k)
                            .standardized.intersection(CGRect(x: 0, y: 0, width: w, height: h))
                    }.onEnded { _ in
                        if let r = drag, !r.isNull { model.look(at: r) }
                        drag = nil
                    })
                Text("Drag a box round one line of type.").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Match Font").font(.headline)
                Text(model.isBusy ? "Looking…" : model.text.isEmpty ? " " : "Reads “\(model.text)”").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !model.message.isEmpty { Text(model.message).foregroundStyle(.secondary).padding(8) }
                        ForEach(model.matches, id: \.font) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.text).font(.custom(m.font, fixedSize: 20)).lineLimit(1)
                                Text(CTFontCopyFullName(CTFontCreateWithName(m.font as CFString, 12, nil)) as String).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                            .background(m.font == model.picked ? Color.accentColor.opacity(0.5) : .clear).contentShape(.rect)
                            .onTapGesture { model.picked = m.font }
                        }
                    }
                }
                .frame(width: 280, height: 340).background(.black.opacity(0.15), in: .rect(cornerRadius: 5))
                HStack {
                    Spacer()
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                    Button("OK") { close(); model.apply() }.keyboardShortcut(.defaultAction).disabled(model.picked == nil)
                }
            }
        }
    }
}
