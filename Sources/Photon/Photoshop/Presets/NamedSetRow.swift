import PhotonCore
import SwiftUI

/// The sets at the top of Edit ▸ Menus… and Edit ▸ Toolbar…, and the settings being changed.
@MainActor @Observable final class NamedSetModel<Value: NamedSetValue> {
    private(set) var editor: NamedSetEditor<Value>
    /// The name being typed for a new set. (A field that goes away writes its text back once more.)
    var naming: String?
    private(set) var problem: String?
    @ObservationIgnored private let store: NamedSetStore<Value>

    init(store: NamedSetStore<Value>) { self.store = store; editor = NamedSetEditor(store: store) }

    var value: Value { editor.value }

    @discardableResult func attempt(_ body: (inout NamedSetEditor<Value>) throws -> Void) -> Bool {
        problem = nil
        do { try body(&editor); return true } catch { problem = error.localizedDescription; return false }
    }
    func change(_ body: (inout Value) -> Void) { problem = nil; editor.change(body) }

    /// Saves to the user's set; Photon's own asks for a name.
    func saveSet() { if editor.isUserSet { attempt { try $0.save(as: $0.setName) } } else { naming = "" } }
    func finishNaming() {
        guard let n = naming else { return }
        let name = n.trimmingCharacters(in: .whitespaces)
        if editor.nameProblem(name) == nil, editor.names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            problem = "There's already a set called “\(name)”. Choose another name."
        } else if attempt({ try $0.save(as: name) }) { naming = nil }
    }
    func commit() -> Bool { attempt { try $0.commit() } }
    func reset() { naming = nil; problem = nil; editor = NamedSetEditor(store: store) }
}

struct NamedSetRow<Value: NamedSetValue>: View {
    @Bindable var model: NamedSetModel<Value>
    @FocusState private var typing: Bool

    var body: some View {
        HStack {
            if model.naming != nil {
                Text("New Set:")
                TextField("Name", text: Binding(get: { model.naming ?? "" }, set: { if model.naming != nil { model.naming = $0 } }))
                    .textFieldStyle(.roundedBorder).frame(width: 240).focused($typing)
                    .onSubmit { model.finishNaming() }.onAppear { typing = true }
                Button("Save") { model.finishNaming() }
            } else {
                Picker("Set:", selection: Binding(get: { model.editor.setName }, set: { n in model.attempt { try $0.use(n) } })) {
                    ForEach(model.editor.names, id: \.self) { n in Text(n == model.editor.setName ? model.editor.title : n).tag(n) }
                }
                .fixedSize()
                Button { model.saveSet() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .help("Save the changes to this set").disabled(!model.editor.isModified)
                Button { model.naming = "" } label: { Label("New Set", systemImage: "plus") }
                    .help("Make a new set of it as it is now")
                Button { model.attempt { try $0.delete($0.setName) } } label: { Label("Delete Set", systemImage: "trash") }
                    .help("Move this set to the Trash").disabled(!model.editor.isUserSet)
            }
            Spacer()
        }
        .labelStyle(.iconOnly)
    }
}
