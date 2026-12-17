import PhotonCore
import SwiftUI

/// Options bars for Magic Wand, Quick Selection and Object Selection (registered with
/// `PSOptionsBar.register` the first time Photoshop mode's menus are built).
@MainActor enum SmartSelectionOptions {
    private static var done = false

    static func install() {
        guard !done else { return }
        done = true
        PSOptionsBar.register(.magicWand) { s, d in AnyView(MagicWandOptions(session: s, doc: d)) }
        PSOptionsBar.register(.quickSelection) { s, d in AnyView(QuickSelectionOptions(session: s, doc: d)) }
        PSOptionsBar.register(.objectSelection) { s, d in AnyView(ObjectSelectionOptions(session: s, doc: d)) }
    }
}

/// Photoshop's New / Add / Subtract / Intersect selection buttons.
struct SelectionModeButtons: View {
    @Binding var mode: SelectionOp
    var modes: [SelectionOp] = SelectionOp.allCases

    var body: some View {
        HStack(spacing: 1) {
            ForEach(modes, id: \.self) { m in
                Button { mode = m } label: {
                    Image(systemName: Self.symbol(m)).font(.system(size: 11))
                        .frame(width: 24, height: 20)
                        .background(mode == m ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Self.help(m))
            }
        }
    }

    static func symbol(_ m: SelectionOp) -> String {
        switch m {
        case .replace: "square"
        case .add: "plus.square.on.square"
        case .subtract: "minus.square"
        case .intersect: "square.on.square.intersection.dashed"
        }
    }

    static func help(_ m: SelectionOp) -> String {
        switch m {
        case .replace: "New selection"
        case .add: "Add to selection (⇧)"
        case .subtract: "Subtract from selection (⌥)"
        case .intersect: "Intersect with selection (⇧⌥)"
        }
    }
}

private struct OptionsDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
}

struct MagicWandOptions: View {
    let session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var st = SmartSelectionState.shared

    var body: some View {
        HStack(spacing: 12) {
            SelectionModeButtons(mode: $st.wandMode)
            OptionsDivider()
            PSValueField(title: "Tolerance", value: $st.tolerance, range: 0...255, unit: "",
                         help: "How different a colour may be from the clicked one (0–255)")
            Toggle("Anti-alias", isOn: $st.antiAlias).toggleStyle(.checkbox).controlSize(.small)
            Toggle("Contiguous", isOn: $st.contiguous).toggleStyle(.checkbox).controlSize(.small)
                .help("Only colours connected to where you click")
            Toggle("Sample All Layers", isOn: $st.sampleAllLayers).toggleStyle(.checkbox).controlSize(.small)
            OptionsDivider()
            PSBarButton(title: "Select Subject", symbol: "person.crop.square") { doc?.selectSubject() }
        }
    }
}

struct QuickSelectionOptions: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var st = SmartSelectionState.shared

    var body: some View {
        HStack(spacing: 12) {
            SelectionModeButtons(mode: $st.quickMode, modes: [.replace, .add, .subtract])
            OptionsDivider()
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it")
            Toggle("Sample All Layers", isOn: $st.sampleAllLayers).toggleStyle(.checkbox).controlSize(.small)
            OptionsDivider()
            PSBarButton(title: "Select Subject", symbol: "person.crop.square") { doc?.selectSubject() }
            Text("Brush over the area; ⌥ subtracts.").foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct ObjectSelectionOptions: View {
    let session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var st = SmartSelectionState.shared

    var body: some View {
        HStack(spacing: 12) {
            SelectionModeButtons(mode: $st.objectMode)
            OptionsDivider()
            PSBarButton(title: "Select Subject", symbol: "person.crop.square") { doc?.selectSubject() }
            if let doc, doc.targetsMask, let l = doc.activeLayer {
                Text("Drag a box around an object: it goes into “\(l.name)”'s mask.").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("Drag a box around an object to select it.").foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
