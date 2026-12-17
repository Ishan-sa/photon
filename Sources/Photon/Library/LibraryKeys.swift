import AppKit
import PhotonCore

/// Lightroom Classic's rating, flag and label keys in Lightroom mode (the mapping is
/// `LibraryEdit.forKey`). ⇧ with any of them, or Caps Lock on, moves on to the next photo.
enum LibraryKeys {
    /// Handles a key-down; false when it isn't one of these keys, or the key belongs to the tool
    /// in use ([ ] size a brush, X swaps a mask brush's paint).
    @MainActor static func handle(_ e: NSEvent, model: LibraryModel) -> Bool {
        let flags = e.modifierFlags
        let mods = flags.intersection([.command, .option, .control])
        guard mods.isEmpty || mods == .command,
              let edit = LibraryEdit.forKey(e.keyCode, command: mods == .command, brushSizing: model.toolHasBrush,
                                            maskPainting: [Tool.brush, .eraser].contains(model.tool)) else { return false }
        let advance = flags.contains(.shift) || flags.contains(.capsLock)
        // holding a key down repeats only the steps (] [ ⌘↑ ⌘↓); toggles and set-and-move fire once
        if e.isARepeat && (!edit.repeats || advance) { return true }
        model.applyLibrary(edit, advance: advance)
        return true
    }
}
