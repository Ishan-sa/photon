import AppKit
import PhotonCore
import SwiftUI

/// The Filter menu's filters (PSCommands' Filter section): Last Filter, Convert for Smart Filters
/// (every filter is already smart here, so it's shown disabled), then Photoshop's submenus.
/// Everything is disabled on adjustment, fill and group layers, as in Photoshop.
struct SmartFilterMenuTop: View {
    let doc: DocumentModel?

    var body: some View {
        let last = SmartFilterUI.shared.last
        Button(last.map { $0.kind.label } ?? "Last Filter") { doc?.applyLastFilter() }
            .keyboardShortcut("f", modifiers: [.command, .control])
            .disabled(last == nil || doc?.canAddSmartFilter != true || SmartFilterDialog.current != nil)
        Divider()
        Button("Convert for Smart Filters") {}
            .disabled(true)
            .help("Every filter in Photon is a smart filter")
    }
}

struct SmartFilterMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        let ok = doc?.canAddSmartFilter == true && SmartFilterDialog.current == nil
        ForEach(SmartFilterKind.menus, id: \.0) { title, kinds in
            Menu(title) {
                ForEach(kinds, id: \.self) { k in
                    Button(k.label + (k.hasDialog ? "…" : "")) { SmartFilterDialog.open(k, in: doc) }
                }
            }
            .disabled(!ok)
        }
    }
}
