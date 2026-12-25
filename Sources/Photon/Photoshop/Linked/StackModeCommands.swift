import PhotonCore
import SwiftUI

// Layer ▸ Smart Objects ▸ Stack Mode. What it draws is StackMode.swift in PhotonCore.

extension DocumentModel {
    /// One layer is selected and it's a smart object that holds layers.
    var canSetStackMode: Bool { selectedLayerIDs.count <= 1 && LayerStack.applies(to: activeLayer) && activeLayer?.locks.all != true }

    /// nil: None, the layers on top of each other as they are.
    var stackMode: StackMode? { smartObject?.image.stackMode }

    func setStackMode(_ mode: StackMode?) {
        guard canSetStackMode, let l = smartObject, l.image.stackMode != mode else { return }
        change(label: "Stack Mode: \(mode?.label ?? "None")") { d in
            d.update(l.layer.id) { x in
                guard case .image(var i) = x.content else { return }
                i.stackMode = mode
                x.content = .image(i)
            }
        }
    }
}

/// The submenu, with a tick at the smart object's mode.
struct StackModeMenu: View {
    var body: some View {
        let d = DocumentSession.shared.active, on = d?.canSetStackMode == true
        CommandSubmenu("Stack Mode") {
            item("none", on && d?.stackMode == nil)
            Divider()
            ForEach(StackMode.allCases, id: \.self) { m in item(m.rawValue, on && d?.stackMode == m) }
        }
    }

    private func item(_ name: String, _ on: Bool) -> some View {
        let id = "smartObject.stack.\(name)"
        return Toggle(isOn: Binding(get: { on }, set: { _ in PSShortcutActions.perform(id) })) { MenuLabel(id, PSCommandTable.command(id)?.title ?? name) }.psCommand(id)
    }
}
