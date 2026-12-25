import PhotonCore
import SwiftUI

/// The Layers panel's filter, and what the Select and Layer menus ask the panel to do. One filter a
/// document, for as long as it's open; the picture isn't changed.
@MainActor @Observable final class LayersPanelState {
    static let shared = LayersPanelState()
    private var filters: [UUID: LayerFilter] = [:]
    /// The switch at the bar's end is off (the filter is kept).
    private var off: Set<UUID> = []
    /// Layer ▸ Rename Layer…: the row that should start editing its name.
    var rename: UUID?
    /// Select ▸ Find Layers: counts up when the Name field should take the keyboard.
    var findSerial = 0

    func filter(_ doc: DocumentModel) -> LayerFilter { filters[doc.id] ?? .kind([]) }
    func isOn(_ doc: DocumentModel) -> Bool { !off.contains(doc.id) }
    /// The filter the list goes by; nil = every layer.
    func active(_ doc: DocumentModel) -> LayerFilter? {
        let f = filter(doc)
        return isOn(doc) && f.narrows ? f : nil
    }
    func set(_ f: LayerFilter, for doc: DocumentModel) { filters[doc.id] = f; off.remove(doc.id) }
    func toggle(_ doc: DocumentModel) { if off.remove(doc.id) == nil { off.insert(doc.id) } }
    func clear(_ doc: DocumentModel) { filters[doc.id] = nil; off.remove(doc.id) }

    func isIsolating(_ doc: DocumentModel?) -> Bool { doc.map { active($0)?.family == .selected } ?? false }
}

extension LayerFilter.Kind {
    var symbol: String {
        switch self {
        case .pixel: "photo"
        case .adjustment: "circle.lefthalf.filled"
        case .type: "textformat"
        case .shape: "square.on.circle"
        case .smartObject: "doc.richtext"
        }
    }
    var help: String {
        switch self {
        case .pixel: "Filter for pixel layers"
        case .adjustment: "Filter for adjustment and fill layers"
        case .type: "Filter for type layers"
        case .shape: "Filter for shape layers"
        case .smartObject: "Filter for smart objects"
        }
    }
}

/// The bar over the blend mode: what to filter by, its choice, and the switch.
struct LayerFilterBar: View {
    @Bindable var doc: DocumentModel
    @Bindable var state = LayersPanelState.shared
    @FocusState private var nameFocused: Bool

    private var filter: LayerFilter { state.filter(doc) }

    var body: some View {
        let on = state.isOn(doc)
        HStack(spacing: 6) {
            Picker("", selection: Binding(get: { filter.family }, set: { choose($0) })) {
                ForEach(LayerFilter.Family.allCases, id: \.self) { f in
                    if f != .artboard || doc.document.hasArtboards { Text(f.rawValue).tag(f) }
                }
            }
            .labelsHidden().controlSize(.mini).fixedSize()
            .help("Pick a filter type")
            choice.disabled(!on).opacity(on ? 1 : 0.5)
            Spacer(minLength: 0)
            Button { state.toggle(doc) } label: {
                Image(systemName: on ? "lightswitch.on" : "lightswitch.off").font(.system(size: 11))
                    .foregroundStyle(state.active(doc) != nil ? Color.red : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Turn layer filtering on/off")
        }
        .frame(height: 20)
        .onChange(of: state.findSerial) { nameFocused = true }
        .onAppear {
            if state.findSerial > 0, filter.family == .name { nameFocused = true }
        }
    }

    /// Another type starts at its first choice, or the active layer's.
    private func choose(_ f: LayerFilter.Family) {
        let l = doc.activeLayer
        switch f {
        case .kind: state.set(.kind([]), for: doc)
        case .name: state.set(.name(""), for: doc)
        case .effect: state.set(.effect(l?.styles.first?.kind ?? .bevel), for: doc)
        case .mode: state.set(.mode(l?.blend ?? .normal), for: doc)
        case .attribute: state.set(.attribute(.visible), for: doc)
        case .color: state.set(.color(l?.colorLabel ?? .none), for: doc)
        case .smartObject: state.set(.smartObject(.upToDate), for: doc)
        case .selected: state.set(.selected(Set(doc.selectedLayerIDs)), for: doc)
        case .artboard: if let a = doc.document.layers.last(where: \.isArtboard) { state.set(.artboard(a.id), for: doc) }
        }
    }

    private func menu<T: Hashable>(_ v: T, _ all: [T], _ label: @escaping (T) -> String, _ make: @escaping (T) -> LayerFilter) -> some View {
        Picker("", selection: Binding(get: { v }, set: { state.set(make($0), for: doc) })) {
            ForEach(all, id: \.self) { Text(label($0)).tag($0) }
        }
        .labelsHidden().controlSize(.mini)
    }

    @ViewBuilder private var choice: some View {
        switch filter {
        case .kind(let kinds):
            ForEach(LayerFilter.Kind.allCases, id: \.self) { k in
                Button { state.set(.kind(kinds.symmetricDifference([k])), for: doc) } label: {
                    Image(systemName: k.symbol).font(.system(size: 10))
                        .frame(width: 18, height: 16)
                        .foregroundStyle(kinds.contains(k) ? Color.white : Color.secondary)
                        .background(kinds.contains(k) ? Color(white: 0.32) : .clear, in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain).help(k.help)
            }
        case .name(let n):
            TextField("", text: Binding(get: { n }, set: { state.set(.name($0), for: doc) }))
                .textFieldStyle(.plain).font(.caption)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 3))
                .focused($nameFocused)
                .help("Layers whose name contains this")
        case .effect(let k): menu(k, LayerStyleKind.allCases, \.label) { .effect($0) }
        case .mode(let m): menu(m, BlendMode.allCases, \.label) { .mode($0) }
        case .attribute(let a, let not):
            Picker("", selection: Binding(get: { not }, set: { state.set(.attribute(a, not: $0), for: doc) })) {
                Text("is").tag(false)
                Text("is not").tag(true)
            }
            .labelsHidden().controlSize(.mini).fixedSize()
            menu(a, LayerFilter.Attribute.allCases, \.label) { .attribute($0, not: not) }
        case .color(let c): menu(c, LayerColorLabel.allCases, \.label) { .color($0) }
        case .smartObject(let s): menu(s, LayerFilter.SmartObject.allCases, \.label) { .smartObject($0) }
        case .selected(let ids): Text("\(ids.count) layer\(ids.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
        case .artboard(let id):
            menu(id, doc.document.layers.filter(\.isArtboard).map(\.id).reversed(), { doc.document.layer($0)?.name ?? "" }) { .artboard($0) }
        }
    }
}
