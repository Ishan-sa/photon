import AppKit
import PhotonCore
import SwiftUI

/// The keys Compose uses now: read when the app starts, changed by the Keyboard Shortcuts dialog's
/// OK, and read again when photon-cli or photon-mcp changed the file. The key handler, the menus,
/// the tool bar and the tooltips all ask here, so they change together.
@MainActor @Observable final class PSKeySettings {
    static let shared = PSKeySettings()

    private(set) var map: PSKeymap
    @ObservationIgnored private var watcher: FolderWatcher?

    private init() {
        map = PSKeymap(changes: PSShortcutStore().current().changes)
        PSKeymap.live = map
        watcher = FolderWatcher { [weak self] in self?.reload() }
        watch()
    }

    func reload() {
        let m = PSKeymap(changes: PSShortcutStore().current().changes)
        if m != map { map = m; PSKeymap.live = m }
        watch()
    }

    /// The folder is there once something's been changed.
    private func watch() { watcher?.watch([PSShortcutStore.defaultFolder]) }
}

/// " (⌘N)" for a tooltip, or nothing when the command has no key.
@MainActor func psKeyHint(_ id: String) -> String { psKeys(id).map { " (\($0))" } ?? "" }

/// "⌘N", or nil.
@MainActor func psKeys(_ id: String) -> String? {
    let k = PSCommandTable.isEditable(id) ? PSKeySettings.shared.map.keys(id) : PSShortcutTable.entry(id)?.combos ?? []
    return k.first?.symbol
}

/// A brush size field's tooltip: "[ and ] change it; ⌃⌥-drag on the canvas".
@MainActor func psBrushSizeHelp(_ more: String = "") -> String { psPair("paint.smaller", "paint.larger", more) }
@MainActor var psBrushHardnessHelp: String { psPair("paint.softer", "paint.harder", "") }

@MainActor private func psPair(_ a: String, _ b: String, _ more: String) -> String {
    let k = [a, b].compactMap(psKeys)
    let change = k.isEmpty ? "" : k.count == 2 ? "\(k[0]) and \(k[1]) change it" : "\(k[0]) changes it"
    return [change, more].filter { !$0.isEmpty }.joined(separator: "; ")
}

/// "Zoom. ⌘0 fits, ⌘1 is 100%", for the keys there are.
@MainActor var psZoomHelp: String {
    let keys = [("view.zoomIn", "zooms in"), ("view.zoomOut", "zooms out"), ("view.fit", "fits"), ("view.actualPixels", "is 100%")]
        .compactMap { id, what in psKeys(id).map { "\($0) \(what)" } }
    return keys.isEmpty ? "Zoom" : "Zoom. " + keys.joined(separator: ", ")
}

/// ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z and ⇧⌘Z edit text in a field whatever commands they were given.
@MainActor enum PSTextKeys {
    private static let standard: [PSKeyCombo: (String, Selector)] = [
        PSKeyCombo("cmd+x"): ("edit.cut", #selector(NSText.cut(_:))), PSKeyCombo("cmd+c"): ("edit.copy", #selector(NSText.copy(_:))),
        PSKeyCombo("cmd+v"): ("edit.paste", #selector(NSText.paste(_:))), PSKeyCombo("cmd+a"): ("select.all", #selector(NSText.selectAll(_:))),
        PSKeyCombo("cmd+z"): ("edit.undo", Selector(("undo:"))), PSKeyCombo("shift+cmd+z"): ("edit.redo", Selector(("redo:"))),
    ]

    /// True when the text took the key. With the default keys the menu items do this themselves, unless they're hidden.
    static func handle(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command), NSApp.keyWindow?.firstResponder is NSTextView, let c = PSShortcutActions.combo(e),
              let (id, action) = standard[c], PSKeySettings.shared.map.command(for: c)?.id != id || MenuSettings.shared.hides(id) else { return false }
        return NSApp.sendAction(action, to: nil, from: nil)
    }
}
