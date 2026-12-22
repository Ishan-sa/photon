import AppKit
import PhotonCore
import SwiftUI

/// The Filter menu's filters (PSCommands' Filter section): Last Filter, Convert for Smart Filters,
/// then Photoshop's submenus.
/// Everything is disabled on adjustment, fill and group layers, as in Photoshop.
struct SmartFilterMenuTop: View {
    let doc: DocumentModel?

    var body: some View {
        let last = SmartFilterUI.shared.last
        Button(last.map { $0.kind.label } ?? "Last Filter") { doc?.applyLastFilter() }
            .keyboardShortcut("f", modifiers: [.command, .control])
            .disabled(last == nil || doc?.canAddSmartFilter != true || SmartFilterDialog.current != nil)
        Divider()
        // Photoshop greys it out on a smart object; here it says why
        Button(doc?.activeIsSmartObject == true ? "Convert for Smart Filters (Already a Smart Object)" : "Convert for Smart Filters") {
            doc?.convertForSmartFilters()
        }
        .disabled(doc?.canConvertForSmartFilters != true)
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
            if title == "Blur" { BlurGalleryMenu(doc: doc) }                  // Filters/BlurGalleryWorkspace.swift
        }
    }
}
