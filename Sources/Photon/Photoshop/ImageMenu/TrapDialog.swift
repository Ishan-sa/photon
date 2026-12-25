import PhotonCore
import SwiftUI

/// Image ▸ Trap…, in a CMYK document.
struct TrapDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var t = BatchMemory.load(Self.key, Trap())

    static let key = "ps.trap"
    static func canOpen(_ doc: DocumentModel?) -> Bool { doc.map { $0.canvas.isCMYK && !$0.canvas.isFlat && !$0.document.layers.isEmpty && !PSDialog.isOpen } ?? false }
    static func present(_ doc: DocumentModel) { PSDialog.present { close in TrapDialog(doc: doc, close: close) } }

    var body: some View {
        let ppi = doc.document.canvas.ppi, problem = t.problem(ppi: ppi)
        VStack(alignment: .leading, spacing: 12) {
            Text("Trap").font(.headline)
            HStack {
                Text("Width:")
                TextField("", value: $t.width, format: .number.precision(.fractionLength(0...3))).textFieldStyle(.roundedBorder).frame(width: 70).multilineTextAlignment(.trailing)
                Picker("", selection: $t.units) { ForEach(Trap.Units.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 100, alignment: .leading)
                Text(t.units == .pixels ? "" : t.pixels(ppi: ppi).map { $0 == 1 ? "1 pixel" : "\($0) pixels" } ?? "").foregroundStyle(.secondary)
            }
            Text(problem ?? "Where two colors meet, the lighter one goes on under the darker by this much, so a plate that shifts on the press leaves no white line." + (doc.document.layers.count > 1 ? " The layers are flattened." : ""))
                .font(.caption).foregroundStyle(problem == nil ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { t = BatchMemory.load(Self.key, Trap()) })
                Button("OK") { BatchMemory.save(Self.key, t); close(); doc.trap(t) }.keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .frame(width: 360)
    }
}

extension DocumentModel {
    /// Traps the picture, one step in History. False: it couldn't, and says why.
    @discardableResult
    func trap(_ t: Trap) -> Bool {
        if transformState.isActive { commitTransform() }
        var d = document
        do { try t.apply(to: &d, renderer: renderer) } catch { DocumentSession.shared.alert = error.localizedDescription; return false }
        change(label: "Trap") { $0 = d }
        selectedLayerIDs = d.layers.map(\.id)
        return true
    }
}
