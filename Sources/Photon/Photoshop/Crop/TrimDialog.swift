import PhotonCore
import SwiftUI

/// Image ▸ Trim…: Based On, and Trim Away. Opens with what was used last.
struct TrimDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var basis: TrimBasis
    @State private var sides: TrimSides
    private let start: (TrimBasis, TrimSides)

    @MainActor static var last: (TrimBasis, TrimSides) = (.transparent, .all)

    static func present(_ doc: DocumentModel?) {
        guard let doc else { return }
        PSDialog.present { close in TrimDialog(doc: doc, close: close) }
    }

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        // a picture without see-through parts has only its colours to go by
        var s = Self.last
        if s.0 == .transparent, doc.document.layers.first?.isBackground == true { s.0 = .topLeftColor }
        start = s
        _basis = State(initialValue: s.0); _sides = State(initialValue: s.1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trim").font(.headline)
            GroupBox("Based On") {
                Picker("", selection: $basis) {
                    Text("Transparent Pixels").tag(TrimBasis.transparent)
                    Text("Top Left Pixel Color").tag(TrimBasis.topLeftColor)
                    Text("Bottom Right Pixel Color").tag(TrimBasis.bottomRightColor)
                }
                .pickerStyle(.radioGroup).labelsHidden().padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Trim Away") {
                Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 6) {
                    GridRow { side("Top", .top); side("Left", .left) }
                    GridRow { side("Bottom", .bottom); side("Right", .right) }
                }
                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { (basis, sides) = start })
                Button("OK") { Self.last = (basis, sides); close(); doc.trim(basis: basis, sides: sides) }.keyboardShortcut(.defaultAction).disabled(sides.isEmpty)
            }
        }
        .frame(width: 280)
    }

    private func side(_ name: String, _ s: TrimSides) -> some View {
        Toggle(name, isOn: Binding(get: { sides.contains(s) }, set: { if $0 { sides.insert(s) } else { sides.remove(s) } }))
    }
}
