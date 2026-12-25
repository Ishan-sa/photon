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
        PSMenuItem(id: "filter.last", title: last.map { $0.label })
        Divider()
        // Photoshop greys it out on a smart object; here it says why
        Button(doc?.activeIsSmartObject == true ? "Convert for Smart Filters (Already a Smart Object)" : "Convert for Smart Filters") {
            PSShortcutActions.perform("filter.convert")
        }
        .psCommand("filter.convert")
    }
}

struct SmartFilterMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        let ok = (doc?.canAddSmartFilter == true || doc?.canRunFilter(.gaussianBlur) == true) && SmartFilterDialog.current == nil
        ForEach(SmartFilterKind.menus, id: \.0) { title, kinds in
            Menu(title) {
                PSMenuItems(kinds.map { "filter.\($0.rawValue)" })
            }
            .disabled(!ok)
            if title == "Blur" { BlurGalleryMenu(doc: doc) }                  // Filters/BlurGalleryWorkspace.swift
        }
        Divider()
        PlugInMenuItems(doc: doc)                                                  // PlugIns/PlugInUI.swift
    }
}
