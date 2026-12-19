import AppKit
import PhotonCore
import SwiftUI

// Owner: pixels & colour agent. Edit ▸ Fade… (⇧⌘F), as Photoshop: right after a filter, a paint
// stroke, a fill or an Image ▸ Adjustments command, a dialog with Opacity and Mode blends the
// result over the state before it (greyed out otherwise). The menu item names what it fades
// ("Fade Brush Tool…"); the History step is "Fade <that>". DocumentFade (PhotonCore) does the work.

@MainActor enum FadeCommand {
    /// The adjustment layer each document's last Image ▸ Adjustments command made (Layer ▸ New
    /// Adjustment Layer makes them too, and Photoshop can't fade those).
    static var imageAdjustments: [UUID: UUID] = [:]

    /// What Fade would act on now, if anything (the last History step must be a fadeable one).
    static func target(_ doc: DocumentModel) -> DocumentFade.Target? {
        guard !doc.transformState.isActive, let last = doc.undoStack.last, !last.label.hasPrefix("Fade ") else { return nil }
        guard let t = DocumentFade.target(before: last.document, after: doc.document) else { return nil }
        if case .adjustment(let id) = t, imageAdjustments[doc.id] != id { return nil }
        return t
    }

    /// The name of what is faded, as Photoshop's menu item says it ("Brush Tool", "Gaussian Blur", "Levels").
    static func name(_ doc: DocumentModel, _ t: DocumentFade.Target) -> String {
        switch t {
        case .filter(let id, let i):
            return doc.document.layer(id).flatMap { $0.filters.indices.contains(i) ? $0.filters[i].kind.label : nil } ?? "Filter"
        case .adjustment(let id):
            if case .adjustment(let a)? = doc.document.layer(id)?.content { return a.kind.label }
            return "Adjustment"
        case .paint:
            return doc.undoLabel ?? "Paint"
        }
    }

    /// Edit ▸ Fade's title: "Fade Brush Tool…", or "Fade…" when there is nothing to fade.
    static func menuTitle(_ doc: DocumentModel?) -> String {
        guard let doc, let t = target(doc) else { return "Fade…" }
        return "Fade \(name(doc, t))…"
    }

    static var closeCurrent: (() -> Void)?
    /// Cancels the open dialog (the harness).
    static var cancelCurrent: (() -> Void)?

    struct Values: Equatable {
        var opacity: Double = 100
        var mode: PhotonCore.BlendMode = .normal
        var preview = true
    }

    /// ⇧⌘F: the Fade dialog (beeps when there is nothing to fade).
    static func present(_ doc: DocumentModel) {
        guard let t = target(doc) else { NSSound.beep(); return }
        let start = doc.document
        let label = "Fade \(name(doc, t))"
        doc.beginGesture(label: label)
        let shown = PSDialog.present { close in
            closeCurrent = { close(); closeCurrent = nil; cancelCurrent = nil }
            cancelCurrent = { finish(false, Values(), target: t, label: label, doc: doc, start: start); closeCurrent?() }
            return FadeView(values: Values(),
                            preview: { preview($0, target: t, doc: doc, start: start) },
                            finish: { ok, v in finish(ok, v, target: t, label: label, doc: doc, start: start); closeCurrent?() })
        }
        if !shown { doc.endGesture() }
    }

    static func preview(_ v: Values, target t: DocumentFade.Target, doc: DocumentModel, start: PhotonDocument) {
        var d = start
        if v.preview { DocumentFade.apply(t, opacity: v.opacity / 100, mode: v.mode, to: &d) }
        let result = d
        doc.live { $0 = result }
    }

    static func finish(_ ok: Bool, _ v: Values, target t: DocumentFade.Target, label: String, doc: DocumentModel, start: PhotonDocument) {
        var d = start
        if ok { DocumentFade.apply(t, opacity: v.opacity / 100, mode: v.mode, to: &d) }
        let result = d
        doc.live { $0 = result }
        doc.endGesture(label: label)
    }

    /// Fades without the dialog (the harness, Actions): one History step.
    static func fade(_ doc: DocumentModel, opacity: Double, mode: PhotonCore.BlendMode) -> Bool {
        guard let t = target(doc) else { return false }
        let label = "Fade \(name(doc, t))"
        doc.change(label: label) { DocumentFade.apply(t, opacity: opacity / 100, mode: mode, to: &$0) }
        return true
    }
}

struct FadeView: View {
    @State var values: FadeCommand.Values
    let preview: (FadeCommand.Values) -> Void
    let finish: (Bool, FadeCommand.Values) -> Void
    @State private var opening: FadeCommand.Values?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Fade").font(.headline)
                HStack {
                    Text("Opacity:")
                    TextField("", value: $values.opacity, format: .number.precision(.fractionLength(0)))
                        .frame(width: 48)
                        .onSubmit { values.opacity = min(max(values.opacity, 0), 100) }
                    Text("%")
                }
                Slider(value: $values.opacity, in: 0...100).frame(width: 260)
                HStack {
                    Text("Mode:")
                    Picker("", selection: $values.mode) { BlendModePickerItems() }
                        .labelsHidden().frame(width: 160, alignment: .leading)
                }
            }
            .frame(width: 300, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true, values) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false, values) }, reset: { if let o = opening { values = o } }).frame(width: 90)
                Toggle("Preview", isOn: $values.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear { if opening == nil { opening = values }; preview(values) }
        .onChange(of: values) { _, v in preview(v) }
    }
}
