import Foundation

// Photoshop mode's keyboard shortcuts, as plain data: every row of docs/shortcuts.md's Photoshop
// section maps to entries here (Mac defaults of Adobe Photoshop). The app runs the dispatched
// entries through one key handler (Photoshop/Chrome/PSCommands.swift's PSKeys) and its menus show
// the same keys. These are the defaults: Edit ▸ Keyboard Shortcuts changes the ones PSCommandTable
// has, and PSKeymap holds the result. docs/shortcuts-audit.md is generated from this table
// (PSShortcutTableTests checks it's current).

/// The key itself, without modifiers.
public enum PSKeyBase: Hashable, Sendable {
    /// A printable key as it is unshifted on a US keyboard: "a", "]", "/", "=", "1"…
    case char(String)
    /// F1…F19.
    case function(Int)
    case tab, space, delete, escape, enter
    case left, right, up, down

    public var glyph: String {
        switch self {
        case .char(let c):
            switch c {
            case "-": "−"
            case "=": "+"          // Photoshop writes ⌘+ for the = key
            default: c.uppercased()
            }
        case .function(let n): "F\(n)"
        case .tab: "Tab"
        case .space: "Space"
        case .delete: "Delete"
        case .escape: "Esc"
        case .enter: "Return"
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }
}

/// A key with modifiers, e.g. ⌥⇧⌘N.
public struct PSKeyCombo: Hashable, Sendable, CustomStringConvertible {
    public var key: PSKeyBase
    public var command = false, shift = false, option = false, control = false

    public init(key: PSKeyBase, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key; self.command = command; self.shift = shift; self.option = option; self.control = control
    }

    /// "opt+shift+cmd+n", "f5", "shift+tab", "cmd+=", "delete", "ctrl+cmd+f".
    public init(_ spec: String) {
        var parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" / "shift++": a trailing empty part means the key is "+"
        if parts.count >= 2, parts.last == "", parts[parts.count - 2] == "" { parts.removeLast(2); parts.append("+") }
        let name = parts.last ?? ""
        for m in parts.dropLast() {
            switch m {
            case "cmd": command = true
            case "shift": shift = true
            case "opt": option = true
            case "ctrl": control = true
            default: break
            }
        }
        switch name {
        case "tab": key = .tab
        case "space": key = .space
        case "delete": key = .delete
        case "esc": key = .escape
        case "return": key = .enter
        case "left": key = .left
        case "right": key = .right
        case "up": key = .up
        case "down": key = .down
        default:
            if name.count >= 2, name.hasPrefix("f"), let n = Int(name.dropFirst()) { key = .function(n) } else { key = .char(name) }
        }
    }

    /// Photoshop's order: ⌃⌥⇧⌘ then the key.
    public var symbol: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key.glyph
    }

    public var description: String { symbol }
}

/// Where a row stands in Photon (docs/shortcuts-audit.md's status column).
public enum PSShortcutStatus: String, Sendable {
    /// Bound before this pass, checked.
    case works
    /// Was bound wrong or not at all; now bound to the existing command.
    case fixed
    /// The command was built for its shortcut.
    case new
    /// Photon has no such feature; the keys do nothing (a menu item may show disabled).
    case notApplicable = "n/a"

    public var label: String {
        switch self {
        case .works: "works"
        case .fixed: "fixed"
        case .new: "new feature"
        case .notApplicable: "not applicable"
        }
    }
}

public struct PSShortcut: Sendable, Identifiable {
    public let id: String
    /// The docs/shortcuts.md heading it sits under ("File", "Layer"…).
    public let section: String
    public let title: String
    /// Every key that triggers it (empty for mouse gestures).
    public let combos: [PSKeyCombo]
    /// The Keys cell of the docs/shortcuts.md row it covers, verbatim.
    public let row: String
    /// True: the key handler runs it from this table. False: a tool, panel or gesture handles it
    /// (listed for reference, and so the menus and the Keyboard Shortcuts window show it).
    public let dispatched: Bool
    /// Keys shared with another entry are told apart by context ("painting tool", "Move tool"…).
    public let context: String?
    public let status: PSShortcutStatus
    public let note: String
}

public enum PSShortcutTable {
    public static let sections = ["Tools", "File", "Edit", "Image", "Layer", "Masks (Layers panel gestures)", "Select", "Filter",
                                  "View", "Panels and screen", "Painting and brushes", "Free Transform", "Move tool",
                                  "Type (while editing)", "Type on a path"]

    /// The ⇧⌥ letter of each blend mode, Photoshop's order (Normal … Luminosity).
    public static let blendLetters: [(letter: String, mode: String)] = [
        ("n", "normal"), ("m", "multiply"), ("s", "screen"), ("o", "overlay"), ("f", "softLight"), ("h", "hardLight"),
        ("d", "colorDodge"), ("b", "colorBurn"), ("k", "darken"), ("g", "lighten"), ("e", "difference"), ("x", "exclusion"),
        ("u", "hue"), ("t", "saturation"), ("c", "color"), ("y", "luminosity"),
        // the rest of Photoshop's keyed modes (Darker/Lighter Color, Subtract and Divide have none)
        ("i", "dissolve"), ("a", "linearBurn"), ("w", "linearDodge"), ("v", "vividLight"), ("j", "linearLight"),
        ("z", "pinLight"), ("l", "hardMix"),
    ]

    /// The docs/shortcuts.md row of a ⇧⌥ blend letter (the first 16 share one row, the rest another).
    static func blendRow(_ letter: String) -> String {
        (blendLetters.firstIndex { $0.letter == letter } ?? 0) >= 16
            ? "⇧⌥I, A, W, V, J, Z, L" : "⇧⌥N, M, S, O, F, H, D, B, K, G, E, X, U, T, C, Y"
    }

    public static func entry(_ id: String) -> PSShortcut? { byID[id] }

    /// The dispatched entry for a key press, if any. `context` picks between entries sharing keys.
    public static func dispatched(for combo: PSKeyCombo) -> [PSShortcut] {
        all.filter { $0.dispatched && $0.combos.contains(combo) }
    }

    private static let byID: [String: PSShortcut] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    // MARK: The table

    public static let all: [PSShortcut] = tools + file + edit + image + layer + masks + select + filter + view + panels + painting + transform + move
        + typeEditing + typeOnPath

    private static func e(_ id: String, _ section: String, _ title: String, _ keys: [String], row: String,
                          dispatched: Bool = true, context: String? = nil, _ status: PSShortcutStatus = .works, _ note: String = "") -> PSShortcut {
        PSShortcut(id: id, section: section, title: title, combos: keys.map(PSKeyCombo.init), row: row, dispatched: dispatched,
                   context: context, status: status, note: note)
    }

    private static func tool(_ id: String, _ key: String, _ title: String, row: String, _ status: PSShortcutStatus = .works, _ note: String = "") -> PSShortcut {
        e("tool.\(id)", "Tools", title, [key, "shift+\(key)"], row: row, dispatched: false, context: "tools", status, note)
    }

    static let tools: [PSShortcut] = [
        tool("move", "v", "Move / Artboard", row: "V", .new,
             "The Artboard tool is new: drag to make an artboard, drag its edges to resize it, the + beside it adds another (⌥ copies it); ⇧V cycles Move and Artboard."),
        tool("marquee", "m", "Rectangular / Elliptical Marquee", row: "M", .works,
             "⇧M cycles the two; Single Row / Single Column Marquee share the group without a key, as in Photoshop."),
        tool("lasso", "l", "Lasso / Polygonal Lasso / Magnetic Lasso", row: "L", .new,
             "The Magnetic Lasso is new: it snaps to the composite's edges (Width, Contrast, Frequency, tablet pressure). ⇧L cycles all three."),
        tool("select", "w", "Object Selection / Quick Selection / Magic Wand", row: "W"),
        tool("crop", "c", "Crop / Perspective Crop / Slice / Slice Select", row: "C", .new,
             "Slice and Slice Select are new (Save for Web exports the slices); Perspective Crop squares up something seen at an angle. ⇧C cycles the four."),
        tool("frame", "k", "Frame Tool", row: "K", .new,
             "Draws frames: empty ones wait for a photo, one drawn over a smart object shows it through the frame."),
        tool("eyedropper", "i", "Eyedropper / Color Sampler / Ruler / Note / Count", row: "I", .works,
             "⇧I cycles to the Color Sampler (up to 10 samplers, read out in the Info panel) and the Ruler, with Straighten Layer, then Note (its text is in the Notes panel) and Count."),
        tool("healing", "j", "Spot Healing / Healing / Patch / Content-Aware Move / Red Eye / Remove", row: "J", .new,
             "Patch, Content-Aware Move and Red Eye are new (Patch and Red Eye land on the Retouch layer, Content-Aware Move on a new layer); ⇧J cycles all six."),
        tool("brush", "b", "Brush / Pencil / Mixer Brush", row: "B", .new,
             "The Mixer Brush is new (Wet, Load, Mix, Flow, load / clean after each stroke). Color Replacement doesn't exist."),
        tool("stamp", "s", "Clone Stamp Tool", row: "S", .works, "Pattern Stamp doesn't exist."),
        tool("history", "y", "History Brush", row: "Y", .new,
             "Paints the History panel's source state or snapshot back, non-destructively: strokes on a pixel layer draw its earlier pixels; on other layers a History Brush layer paints the old composite. Art History Brush doesn't exist."),
        tool("eraser", "e", "Eraser / Background Eraser / Magic Eraser", row: "E", .works,
             "⇧E cycles. The Background and Magic Eraser make pixels transparent without losing them, and turn a Background into “Layer 0”."),
        tool("gradient", "g", "Gradient / Paint Bucket", row: "G"),
        tool("dodge", "o", "Dodge / Burn / Sponge", row: "O", .new,
             "Built non-destructively: Dodge and Burn paint white/black onto a 50% grey Overlay layer; Sponge paints the mask of a Hue/Saturation layer. ⇧O cycles."),
        tool("pen", "p", "Pen / Freeform Pen", row: "P", .works, "Curvature Pen doesn't exist."),
        tool("type", "t", "Horizontal / Vertical Type and Type Mask", row: "T", .new, "The Type Mask tools are new: what you type becomes a selection. ⇧T cycles the four."),
        tool("pathSelect", "a", "Path Selection / Direct Selection", row: "A"),
        tool("shape", "u", "Rectangle / Ellipse / Triangle / Polygon / Line / Custom Shape", row: "U", .new,
             "Triangle (Photoshop 2021's, a live shape with a corner radius) and Custom Shape (Photon's own built-in shapes plus those made with Edit ▸ Define Custom Shape…) are new; ⇧U cycles all six."),
        tool("hand", "h", "Hand Tool", row: "H"),
        tool("rotateView", "r", "Rotate View Tool", row: "R", .fixed, "R after H kept the Hand (they share a tool-bar group); now R always picks Rotate View."),
        tool("zoom", "z", "Zoom Tool", row: "Z"),
        e("tool.defaultColors", "Tools", "Default Foreground/Background Colors", ["d"], row: "D", dispatched: false),
        e("tool.swapColors", "Tools", "Swap Foreground/Background Colors", ["x"], row: "X", dispatched: false),
        e("tool.quickMask", "Tools", "Quick Mask", ["q"], row: "Q", dispatched: false),
        e("tool.screenMode", "Tools", "Cycle Screen Modes", ["f", "shift+f"], row: "F", .fixed,
          "Standard → Full Screen with Menu Bar (the window fills the screen, panels stay) → Full Screen (panels and bars hidden too); ⇧F goes back."),
        e("tool.spaceHand", "Tools", "Temporary Hand", ["space"], row: "Space", dispatched: false),
        e("tool.tempZoomIn", "Tools", "Temporary Zoom In", ["cmd+space"], row: "⌘Space / ⌥Space / ⌥⌘Space", dispatched: false, .new,
          "Hold and click (or drag) to zoom. macOS takes ⌘Space for Spotlight unless that shortcut is changed in System Settings."),
        e("tool.tempZoomOut", "Tools", "Temporary Zoom Out", ["opt+space", "opt+cmd+space"], row: "⌘Space / ⌥Space / ⌥⌘Space", dispatched: false, .new),
        e("tool.springLoaded", "Tools", "Spring-Loaded Tools", [], row: "Hold a tool key", dispatched: false, .new,
          "Hold any tool's key (Z, R, H, B, M, L…) to use that tool, let go to get the tool you were on back. A quick tap switches for good."),
        e("tool.birdsEye", "Tools", "Bird's Eye View", [], row: "Hold H + press", dispatched: false, .new,
          "Zoomed in: hold H and press the mouse — the whole image with a frame for the view; let go and it zooms back in where the frame is."),
        e("tool.toolbarDoubleClick", "Tools", "Fit on Screen / 100%", [], row: "Double-click Hand / Zoom tool", dispatched: false, .new,
          "In the tool bar: the Hand fits the image on screen, the Zoom tool goes to 100%."),
        e("tool.scrollZoom", "Tools", "Zoom with the scroll wheel", [], row: "⌥-scroll / ⌥⇧-scroll", dispatched: false, .new,
          "⌥⇧ zooms in finer steps."),
        e("tool.scrollSideways", "Tools", "Scroll left or right", [], row: "⌘-scroll", dispatched: false, .new,
          "⇧ with a mouse wheel too."),
        e("tool.cropSwap", "Tools", "Crop: swap portrait / landscape", [], row: "X (Crop tool)", dispatched: false, .new,
          "With a crop box up; otherwise X swaps the colours."),
        e("tool.cropKeys", "Tools", "Crop: overlay, orientation, cropped area, Classic Mode, shield", [], row: "O / ⇧O / H / P / / (Crop tool)", dispatched: false, .new,
          "With a crop box up. ⌘-drag straightens, ⌘Z takes back the box's last change, Return commits, Esc cancels."),
        e("tool.spaceReposition", "Tools", "Move a marquee or shape while drawing it", [], row: "Space while dragging", dispatched: false, .new),
        e("tool.shiftAxisPaint", "Tools", "Paint a horizontal or vertical line", [], row: "⇧-drag (painting tools)", dispatched: false, .new,
          "The axis the drag sets off along; ⇧-click still draws a straight line from the last point."),
        e("tool.handZoom", "Tools", "Zoom from the Hand tool", [], row: "⌘-click / ⌥-click (Hand tool)", dispatched: false, .new,
          "Zoom in / out; drag to scrub."),
        e("tool.commandMove", "Tools", "Temporary Move Tool", [], row: "Hold ⌘", dispatched: false, .new,
          "With the painting and retouching tools, the gradient and the paint bucket: hold ⌘ and drag to move the layer (⌘⌥ drags a copy). With the selection tools: ⌘-drag inside the selection moves the selected pixels (⌘⌥ copies them)."),
        e("tool.singleLineMarquee", "Tools", "Single Row / Single Column Marquee", [], row: "No key (M group)", dispatched: false, .new,
          "Click: a 1-pixel row or column across the canvas; ⇧ adds, ⌥ subtracts, ⇧⌥ intersects. Feather doesn't apply."),
        e("tool.magneticWidth", "Tools", "Magnetic Lasso: Width −1 / +1", [], row: "[ / ] (Magnetic Lasso)", dispatched: false, .new,
          "Caps Lock shows the Width as the cursor."),
        e("tool.magneticPoints", "Tools", "Magnetic Lasso: remove last point / close / cancel", [], row: "Delete / Return / Esc (Magnetic Lasso)",
          dispatched: false, .new,
          "Double-click or clicking the start also closes; ⌥-Return / ⌥-double-click closes with a straight segment. ⌥-drag draws freehand, ⌥-click straight segments."),
        e("tool.focus", "Tools", "Blur / Sharpen / Smudge", [], row: "No key (Blur group)", dispatched: false, .new,
          "Their own group under the Gradient, without a key as in Photoshop. Each stroke is kept as one stroke in a pixel layer (a new one above anything that isn't pixels)."),
        e("tool.focusOption", "Tools", "Blur ↔ Sharpen / Smudge's Finger Painting", [], row: "⌥ (Blur / Sharpen / Smudge)", dispatched: false, .new),
        e("tool.mixerLoad", "Tools", "Mixer Brush: load paint from the canvas", [], row: "⌥-click (Mixer Brush)", dispatched: false, .new,
          "Load Solid Colors Only (the load swatch's menu) loads the average colour."),
    ]

    static let file: [PSShortcut] = [
        e("file.new", "File", "New…", ["cmd+n"], row: "⌘N"),
        e("file.open", "File", "Open…", ["cmd+o"], row: "⌘O"),
        e("file.openAs", "File", "Open As…", ["opt+shift+cmd+o"], row: "⌥⇧⌘O", .fixed, "The Open panel; Photon reads the format from the file."),
        e("file.close", "File", "Close", ["cmd+w"], row: "⌘W"),
        e("file.closeAll", "File", "Close All", ["opt+cmd+w"], row: "⌥⌘W"),
        e("file.closeOthers", "File", "Close Others", ["opt+cmd+p"], row: "⌥⌘P", .new),
        e("file.revert", "File", "Revert", ["f12"], row: "F12", .new, "The document as it was last saved, as one step undo takes back."),
        e("file.info", "File", "File Info…", ["opt+shift+cmd+i"], row: "⌥⇧⌘I", .new),
        e("file.save", "File", "Save", ["cmd+s"], row: "⌘S"),
        e("file.saveAs", "File", "Save As…", ["shift+cmd+s"], row: "⇧⌘S"),
        e("file.saveCopyPSD", "File", "Save a Copy as PSD…", ["opt+cmd+s"], row: "⌥⌘S"),
        e("file.saveForWeb", "File", "Save for Web (Legacy)…", ["opt+shift+cmd+s"], row: "⌥⇧⌘S", .new,
          "Exports the slices as separate JPEG or PNG images (All User Slices, All Slices or the selected ones), into an “images” folder."),
        e("file.exportAs", "File", "Export As…", ["opt+shift+cmd+w"], row: "⌥⇧⌘W"),
        e("file.print", "File", "Print…", ["cmd+p"], row: "⌘P", .new, "Prints the flattened composite through the macOS print panel."),
        e("file.printOne", "File", "Print One Copy", ["opt+shift+cmd+p"], row: "⌥⇧⌘P", .new, "On the printer used last, without the panel."),
        e("file.quit", "File", "Quit", ["cmd+q"], row: "⌘Q", dispatched: false, .works, "The app menu's Quit."),
    ]

    static let edit: [PSShortcut] = [
        e("edit.undo", "Edit", "Undo", ["cmd+z"], row: "⌘Z"),
        e("edit.redo", "Edit", "Redo", ["shift+cmd+z"], row: "⇧⌘Z"),
        e("edit.fade", "Edit", "Fade…", ["shift+cmd+f"], row: "⇧⌘F", .new,
          "Right after a filter, a paint stroke, a fill or an Image ▸ Adjustments command: Opacity and Mode for it over what was there before. Photon keeps the fade on the stroke or fill, the filter's Blending Options or the adjustment layer, so it stays editable."),
        e("edit.toggleLastState", "Edit", "Toggle Last State", ["opt+cmd+z"], row: "⌥⌘Z", .fixed,
          "Was a second Undo; now undoes the last step, and pressed again redoes it."),
        e("edit.cut", "Edit", "Cut", ["cmd+x"], row: "⌘X / ⌘C / ⌘V", .new,
          "Copies the selected pixels of the active layer, then hides them through the layer's mask (non-destructive)."),
        e("edit.copy", "Edit", "Copy", ["cmd+c"], row: "⌘X / ⌘C / ⌘V", .new,
          "The active layer inside the selection's bounds (the whole canvas without one), as a PNG on the pasteboard."),
        e("edit.paste", "Edit", "Paste", ["cmd+v"], row: "⌘X / ⌘C / ⌘V", .works, "A new layer, centred on the view (images and photo files)."),
        e("edit.copyMerged", "Edit", "Copy Merged", ["shift+cmd+c"], row: "⇧⌘C", .new, "Like Copy, from the visible composite."),
        e("edit.pasteInPlace", "Edit", "Paste in Place", ["shift+cmd+v"], row: "⇧⌘V", .new, "Back at the spot it was copied from."),
        e("edit.pasteInto", "Edit", "Paste Into", ["opt+shift+cmd+v"], row: "⌥⇧⌘V", .new,
          "A new layer with a mask from the selection (the selection is dropped, as in Photoshop)."),
        e("edit.search", "Edit", "Search…", ["cmd+f"], row: "⌘F", .new, "Finds a command, a tool or a layer by name and runs or picks it."),
        e("edit.fill", "Edit", "Fill…", ["shift+f5"], row: "⇧F5 / ⇧Delete"),
        e("edit.fillKey", "Edit", "Fill…", ["shift+delete"], row: "⇧F5 / ⇧Delete", .new),
        e("edit.clear", "Edit", "Clear", ["delete"], row: "Delete (with a selection)", dispatched: false, context: "a selection", .new,
          "Hides the selected area through the layer's mask. On the Background, which can't have a hole, it opens Fill set to Content-Aware."),
        e("edit.fillForeground", "Edit", "Fill with Foreground", ["opt+delete"], row: "⌥Delete"),
        e("edit.fillBackground", "Edit", "Fill with Background", ["cmd+delete"], row: "⌘Delete"),
        e("edit.fillForegroundPreserve", "Edit", "Fill with Foreground, Preserve Transparency", ["shift+opt+delete"],
          row: "⇧⌥Delete / ⇧⌘Delete", .fixed, "Was the plain fill; now only where the layer already has pixels."),
        e("edit.fillBackgroundPreserve", "Edit", "Fill with Background, Preserve Transparency", ["shift+cmd+delete"],
          row: "⇧⌥Delete / ⇧⌘Delete", .fixed),
        e("edit.freeTransform", "Edit", "Free Transform", ["cmd+t"], row: "⌘T"),
        e("edit.transformAgain", "Edit", "Transform Again", ["shift+cmd+t"], row: "⇧⌘T"),
        e("edit.contentAwareScale", "Edit", "Content-Aware Scale", ["opt+shift+cmd+c"], row: "⌥⇧⌘C", .new,
          "Seam carving of the active layer: drag the handles, Return commits a new pixel layer (the original is hidden), Esc cancels. Protect: a saved selection or skin tones."),
        e("edit.preferences", "Edit", "Preferences…", ["cmd+k"], row: "⌘K", .new,
          "Compose's preferences: units, ruler units, history states, guide and grid colours. (Photon Settings stays in the app menu.)"),
        e("edit.colorSettings", "Edit", "Color Settings…", ["shift+cmd+k"], row: "⇧⌘K", .new,
          "Blend RGB Colors Using Gamma and Blend Text Colors Using Gamma, for every document. While type is edited ⇧⌘K is All Caps, as in Photoshop."),
        e("edit.keyboardShortcuts", "Edit", "Keyboard Shortcuts…", ["opt+shift+cmd+k"], row: "⌥⇧⌘K", .new,
          "Every menu command and tool with its key, to change, add or take away; the user's sets are files in Photon's support folder."),
        e("edit.menus", "Edit", "Menus…", ["opt+shift+cmd+m"], row: "⌥⇧⌘M", .new,
          "The same dialog's other side: which menu commands show, and their colours."),
    ]

    static let image: [PSShortcut] = [
        e("image.levels", "Image", "Levels…", ["cmd+l"], row: "⌘L", .new, adjustmentNote),
        e("image.curves", "Image", "Curves…", ["cmd+m"], row: "⌘M", .new, adjustmentNote),
        e("image.hueSaturation", "Image", "Hue/Saturation…", ["cmd+u"], row: "⌘U", .new, adjustmentNote),
        e("image.colorBalance", "Image", "Color Balance…", ["cmd+b"], row: "⌘B", .new, adjustmentNote),
        e("image.blackWhite", "Image", "Black & White…", ["opt+shift+cmd+b"], row: "⌥⇧⌘B", .new, adjustmentNote),
        e("image.invert", "Image", "Invert", ["cmd+i"], row: "⌘I", .new, adjustmentNote + " With the mask targeted it inverts the mask, as in Photoshop."),
        e("image.desaturate", "Image", "Desaturate", ["shift+cmd+u"], row: "⇧⌘U", .new, "A clipped Hue/Saturation layer at Saturation −100."),
        e("image.autoTone", "Image", "Auto Tone", ["shift+cmd+l"], row: "⇧⌘L", .new,
          "A clipped Levels layer: each channel's black and white points clip 0.1% of the composite (Enhance Per Channel Contrast)."),
        e("image.autoContrast", "Image", "Auto Contrast", ["opt+shift+cmd+l"], row: "⌥⇧⌘L", .new,
          "A clipped Levels layer: one black and white point for all channels (Enhance Monochromatic Contrast)."),
        e("image.autoColor", "Image", "Auto Color", ["shift+cmd+b"], row: "⇧⌘B", .new,
          "A clipped Levels layer: per-channel points plus gammas that pull the midtones neutral (Find Dark & Light Colors, Snap Neutral Midtones)."),
        e("image.imageSize", "Image", "Image Size…", ["opt+cmd+i"], row: "⌥⌘I"),
        e("image.canvasSize", "Image", "Canvas Size…", ["opt+cmd+c"], row: "⌥⌘C"),
        e("image.recordMeasurements", "Image", "Record Measurements", ["shift+cmd+m"], row: "⇧⌘M", .new,
          "Image ▸ Analysis: the selection, the Ruler's line or the counted markers, into Window ▸ Measurement Log."),
    ]

    static let adjustmentNote = "Photon is non-destructive: adds the adjustment layer clipped to the active layer and opens Properties (Photoshop's destructive version can't touch smart objects anyway)."

    static let layer: [PSShortcut] = [
        e("layer.newDialog", "Layer", "New Layer…", ["shift+cmd+n"], row: "⇧⌘N", .new,
          "The New Layer dialog: name, colour, mode, opacity, use previous layer to create clipping mask."),
        e("layer.new", "Layer", "New Layer", ["opt+shift+cmd+n"], row: "⌥⇧⌘N", .fixed),
        e("layer.viaCopy", "Layer", "Layer via Copy", ["cmd+j"], row: "⌘J"),
        e("layer.viaCut", "Layer", "Layer via Cut", ["shift+cmd+j"], row: "⇧⌘J"),
        e("layer.quickExport", "Layer", "Quick Export as PNG", ["shift+cmd+'"], row: "⇧⌘'", .new, "The selected layers, each as a file of its own."),
        e("layer.exportAs", "Layer", "Export As…", ["opt+shift+cmd+'"], row: "⌥⇧⌘'", .new, "The selected layers, each as a file of its own."),
        e("layer.group", "Layer", "Group Layers", ["cmd+g"], row: "⌘G / ⇧⌘G"),
        e("layer.ungroup", "Layer", "Ungroup Layers", ["shift+cmd+g"], row: "⌘G / ⇧⌘G"),
        e("layer.clip", "Layer", "Create/Release Clipping Mask", ["opt+cmd+g"], row: "⌥⌘G"),
        e("layer.forward", "Layer", "Bring Forward", ["cmd+]"], row: "⌘] / ⌘["),
        e("layer.backward", "Layer", "Send Backward", ["cmd+["], row: "⌘] / ⌘["),
        e("layer.front", "Layer", "Bring to Front", ["shift+cmd+]"], row: "⇧⌘] / ⇧⌘["),
        e("layer.back", "Layer", "Send to Back", ["shift+cmd+["], row: "⇧⌘] / ⇧⌘["),
        e("layer.merge", "Layer", "Merge Down / Merge Layers", ["cmd+e"], row: "⌘E"),
        e("layer.mergeVisible", "Layer", "Merge Visible", ["shift+cmd+e"], row: "⇧⌘E"),
        e("layer.stampVisible", "Layer", "Stamp Visible", ["opt+shift+cmd+e"], row: "⌥⇧⌘E"),
        e("layer.lock", "Layer", "Lock Layers", ["cmd+/"], row: "⌘/", .new, "Toggles Lock All on the selected layers."),
        e("layer.hide", "Layer", "Hide Layers", ["cmd+,"], row: "⌘,", .new, "Hides the selected layers (again: shows them). In Compose ⌘, no longer opens Photon's Settings (the app menu item still does); Photoshop's Preferences are ⌘K."),
        e("layer.selectAll", "Layer", "Select All Layers", ["opt+cmd+a"], row: "⌥⌘A"),
        e("layer.find", "Layer", "Find Layers", ["opt+shift+cmd+f"], row: "⌥⇧⌘F", .new, "Shows the Layers panel filtered by name, with the keyboard in the field."),
        e("layer.selectNext", "Layer", "Select Next Layer (up)", ["opt+]"], row: "⌥] / ⌥[", .new),
        e("layer.selectPrevious", "Layer", "Select Previous Layer (down)", ["opt+["], row: "⌥] / ⌥[", .new),
        e("layer.addNext", "Layer", "Add Next Layer to Selection", ["shift+opt+]"], row: "⇧⌥] / ⇧⌥[", .new),
        e("layer.addPrevious", "Layer", "Add Previous Layer to Selection", ["shift+opt+["], row: "⇧⌥] / ⇧⌥[", .new),
        e("layer.selectTop", "Layer", "Select Top Layer", ["opt+."], row: "⌥. / ⌥,", .new),
        e("layer.selectBottom", "Layer", "Select Bottom Layer", ["opt+,"], row: "⌥. / ⌥,", .new),
        e("layer.opacity", "Layer", "Layer Opacity 10%…100%", digits(shift: false), row: "1–0 (non-painting tool)", dispatched: false,
          context: "non-painting tool", .works, "Two quick digits set an exact value."),
        e("layer.fill", "Layer", "Layer Fill 10%…100%", digits(shift: true), row: "⇧1–0", dispatched: false, context: "non-painting tool"),
        e("layer.blendNext", "Layer", "Next Blend Mode", ["shift+="], row: "⇧+ / ⇧−", .new, blendNote),
        e("layer.blendPrevious", "Layer", "Previous Blend Mode", ["shift+-"], row: "⇧+ / ⇧−", .new, blendNote),
    ] + blendLetters.map { b in
        e("layer.blend.\(b.mode)", "Layer", "Blend Mode: \(blendTitle(b.mode))", ["shift+opt+\(b.letter)"],
          row: blendRow(b.letter), .new, blendNote)
    } + [
        e("layer.blendExtra", "Layer", "Brush Mode: Behind / Clear", ["shift+opt+q", "shift+opt+r"],
          row: "⇧⌥Q / ⇧⌥R", .new, "Brush and Pencil only (Photoshop's brush-only modes): Behind paints under the layer's pixels, Clear erases."),
        e("layer.lockTransparency", "Layer", "Lock Transparent Pixels", ["/"], row: "/", .new, "Toggles the lock on the selected layers."),
    ]

    static let blendNote = "On the selected layers; with the Brush or Pencil, the brush's Mode in the options bar instead, as in Photoshop."

    static func blendTitle(_ mode: String) -> String { BlendMode(rawValue: mode)?.label ?? mode }

    static func digits(shift: Bool) -> [String] { (0...9).map { (shift ? "shift+" : "") + String($0) } }

    static let masks: [PSShortcut] = [
        gesture("mask.viewOnly", "Masks (Layers panel gestures)", "View Mask Only", "⌥-click mask thumbnail"),
        gesture("mask.disable", "Masks (Layers panel gestures)", "Disable/Enable Mask", "⇧-click mask thumbnail"),
        gesture("mask.loadSelection", "Masks (Layers panel gestures)", "Load as Selection", "⌘-click thumbnail"),
        gesture("mask.combineSelection", "Masks (Layers panel gestures)", "Add / Subtract / Intersect with Selection",
                "⇧⌘-click / ⌥⌘-click / ⇧⌥⌘-click"),
        gesture("mask.hideAll", "Masks (Layers panel gestures)", "Hide-All Mask", "⌥-click Add Mask"),
        e("mask.overlay", "Masks (Layers panel gestures)", "Mask Overlay (rubylith)", ["\\"], row: "\\", dispatched: false),
        e("mask.target", "Masks (Layers panel gestures)", "Target Layer Mask", ["cmd+\\"], row: "⌘\\"),
        e("mask.targetComposite", "Masks (Layers panel gestures)", "Target Layer (RGB)", ["cmd+2"], row: "⌘2"),
        e("channel.select", "Masks (Layers panel gestures)", "Select Channel", (3...9).map { "cmd+\($0)" }, row: "⌘3–⌘9", .new,
          "Red, Green, Blue, then the alpha channels, as the Channels panel lists them (in a Grayscale document ⌘3 is the first alpha channel)."),
        e("channel.load", "Masks (Layers panel gestures)", "Load Channel as Selection", (2...9).map { "opt+cmd+\($0)" }, row: "⌥⌘2–⌥⌘9", .new,
          "⌥⌘2: the composite's brightness; then the channels in ⌘3–⌘9's order."),
        gesture("mask.clipLine", "Masks (Layers panel gestures)", "Create/Release Clipping Mask", "⌥-click line between layers"),
        gesture("mask.solo", "Masks (Layers panel gestures)", "Show Only This Layer", "⌥-click eye"),
        gesture("fx.moveAll", "Masks (Layers panel gestures)", "Move Effects", "Drag fx icon / Effects row to a layer"),
        gesture("fx.copyAll", "Masks (Layers panel gestures)", "Copy Effects", "⌥-drag fx icon / Effects row to a layer"),
        gesture("fx.moveOne", "Masks (Layers panel gestures)", "Move / Copy One Effect", "Drag / ⌥-drag one effect row to a layer"),
        gesture("layers.eyeStroke", "Masks (Layers panel gestures)", "Show/Hide Layers in One Stroke", "Drag down the eye column", .new, "Each row passed takes the state the first eye set; one History step for the stroke."),
        gesture("layers.newLayerDialog", "Masks (Layers panel gestures)", "New Layer Dialog", "⌥-click New Layer", .new, "⌥⌘-click: the dialog, then the layer goes below the active one."),
        gesture("layers.newLayerBelow", "Masks (Layers panel gestures)", "New Layer Below", "⌘-click New Layer", .new, "Under a clipped layer it joins the clipping mask; never under the Background."),
        gesture("layers.newGroupDialog", "Masks (Layers panel gestures)", "New Group Dialog", "⌥-click New Group", .new, "Name, Color, Mode (Pass Through) and Opacity."),
        gesture("layers.deleteNoAsk", "Masks (Layers panel gestures)", "Delete Without Asking", "⌥-click Trash / drag layers to Trash", .new, "A plain Trash click now asks “Delete the layer …?” (Don't show again), or Group and Contents / Group Only for a group. The Delete key never asks."),
        gesture("layers.duplicateDrag", "Masks (Layers panel gestures)", "Duplicate Layer by Dragging", "⌥-drag a layer", .new, "The ⌥ state at the drop decides; plain drag still reorders."),
        gesture("layers.foldNested", "Masks (Layers panel gestures)", "Expand/Collapse Nested Groups", "⌥-click group triangle", .new, ""),
        gesture("layers.foldAll", "Masks (Layers panel gestures)", "Expand/Collapse All Groups", "⌘-click group triangle", .new, ""),
        gesture("layers.foldEffects", "Masks (Layers panel gestures)", "Expand/Collapse All Effects", "⌥-click fx triangle", .new, ""),
        gesture("layers.doubleClickStyle", "Masks (Layers panel gestures)", "Layer Style / Layer Settings", "Double-click thumbnail / empty area", .fixed, "Adjustment layers and the Background used to beep: adjustment and fill layers now show their settings (Pattern: Pattern Fill), the Background becomes a layer."),
        gesture("layers.rename", "Masks (Layers panel gestures)", "Rename Layer", "Double-click layer name"),
    ]

    static func gesture(_ id: String, _ section: String, _ title: String, _ row: String, _ status: PSShortcutStatus = .works, _ note: String = "") -> PSShortcut {
        PSShortcut(id: id, section: section, title: title, combos: [], row: row, dispatched: false, context: nil, status: status, note: note)
    }

    static let select: [PSShortcut] = [
        e("select.all", "Select", "All", ["cmd+a"], row: "⌘A"),
        e("select.deselect", "Select", "Deselect", ["cmd+d"], row: "⌘D"),
        e("select.reselect", "Select", "Reselect", ["shift+cmd+d"], row: "⇧⌘D"),
        e("select.inverse", "Select", "Inverse", ["shift+cmd+i"], row: "⇧⌘I"),
        e("select.selectAndMask", "Select", "Select and Mask…", ["opt+cmd+r"], row: "⌥⌘R"),
        e("select.feather", "Select", "Feather…", ["shift+f6"], row: "⇧F6"),
        gesture("select.modifiers", "Select", "Add / Subtract / Intersect", "⇧ / ⌥ / ⇧⌥ while selecting"),
        e("select.nudge", "Select", "Nudge the Selection Outline", ["left", "right", "up", "down", "shift+left", "shift+right", "shift+up", "shift+down"],
          row: "Arrows (selection tool)", dispatched: false, context: "selection tool"),
    ]

    static let filter: [PSShortcut] = [
        e("filter.cameraRaw", "Filter", "Camera Raw Filter…", ["shift+cmd+a"], row: "⇧⌘A"),
        e("filter.adaptiveWideAngle", "Filter", "Adaptive Wide Angle…", ["opt+shift+cmd+a"], row: "⌥⇧⌘A", .new,
          "Opens the Adaptive Wide Angle window: lines and polygons drawn along what should be straight; OK adds a smart filter (double-click its row to edit it)."),
        e("filter.liquify", "Filter", "Liquify…", ["shift+cmd+x"], row: "⇧⌘X", .new,
          "Opens the Liquify workspace; OK adds a Liquify smart filter (double-click its row to edit the mesh)."),
        e("filter.lensCorrection", "Filter", "Lens Correction…", ["shift+cmd+r"], row: "⇧⌘R", .new,
          "Opens Lens Correction (Remove Distortion, fringes, vignette, perspective, angle, scale, edge) as a smart filter; no lens-profile database."),
        e("filter.vanishingPoint", "Filter", "Vanishing Point…", ["opt+cmd+v"], row: "⌥⌘V", .new,
          "Opens the Vanishing Point window: planes, Marquee, Stamp, Brush, Transform and Measure in perspective; no DXF, 3DS or After Effects export."),
        e("filter.last", "Filter", "Last Filter", ["ctrl+cmd+f"], row: "⌃⌘F"),
    ]

    static let view: [PSShortcut] = [
        e("view.zoomIn", "View", "Zoom In", ["cmd+=", "shift+cmd+="], row: "⌘+ / ⌘−"),
        e("view.zoomOut", "View", "Zoom Out", ["cmd+-"], row: "⌘+ / ⌘−"),
        e("view.fit", "View", "Fit on Screen", ["cmd+0"], row: "⌘0"),
        e("view.actualPixels", "View", "100%", ["cmd+1"], row: "⌘1"),
        e("view.proofColors", "View", "Proof Colors", ["cmd+y"], row: "⌘Y", .new, "The Photos mode's soft proof on the canvas (sRGB until set up)."),
        e("view.gamutWarning", "View", "Gamut Warning", ["shift+cmd+y"], row: "⇧⌘Y", .new, "Colours outside the proof profile's gamut show in the Photos mode's warning colour."),
        e("view.rulers", "View", "Rulers", ["cmd+r"], row: "⌘R", .new, "Along the canvas top and left in the Preferences' units; drag from one to make a guide."),
        e("view.extras", "View", "Extras", ["cmd+h"], row: "⌘H", .new,
          "Shows/hides guides, grid and the selection edges together. Hide Photon moves to ⌃⌘H, as in Photoshop."),
        e("view.grid", "View", "Grid", ["cmd+'"], row: "⌘'", .new),
        e("view.guides", "View", "Guides", ["cmd+;"], row: "⌘;", .new),
        e("view.snap", "View", "Snap", ["shift+cmd+;"], row: "⇧⌘;", .new, "Moving, transforming, shapes, Marquee and Crop land on guides, the grid, other layers, slices and the canvas edges and centre: View ▸ Snap To picks which. ⌃ held during a drag turns it off."),
        e("view.lockGuides", "View", "Lock Guides", ["opt+cmd+;"], row: "⌥⌘;", .new),
    ]

    static let panels: [PSShortcut] = [
        e("panels.hideAll", "Panels and screen", "Hide Panels and Tool Bar", ["tab"], row: "Tab", .fixed, "Was ⇧Tab's job; Tab now hides the tool bar and options bar too."),
        e("panels.hideKeepTools", "Panels and screen", "Hide Panels, Keep the Tool Bar", ["shift+tab"], row: "⇧Tab", .fixed),
        e("panels.brushSettings", "Panels and screen", "Brush Settings", ["f5"], row: "F5", .new,
          "The Brush Settings panel: the tip, Shape Dynamics, Scattering, Texture, Dual Brush, Color Dynamics, Transfer, Brush Pose, the ticks and their locks, and the stroke."),
        e("panels.color", "Panels and screen", "Color", ["f6"], row: "F6", .new,
          "The Color panel: cubes, the wheel, or Grayscale, RGB, HSB, Lab and Web Color sliders. It was the foreground Color Picker, which a click on the panel's active box opens."),
        e("panels.layers", "Panels and screen", "Layers", ["f7"], row: "F7", .fixed, "Was the Photos mode's Left Panel."),
        e("panels.info", "Panels and screen", "Info", ["f8"], row: "F8", .new,
          "The Info panel: RGB/HSB/Lab under the pointer, X/Y in the ruler units, the selection's or transform's W/H, colour samplers, the document size and the tool's hint."),
        e("panels.actions", "Panels and screen", "Actions", ["opt+f9"], row: "⌥F9", .new,
          "The Actions panel: record document commands, play them on the active document, or File ▸ Automate ▸ Batch on a folder (also photon-cli doc action)."),
        e("panels.nextTab", "Panels and screen", "Next Document", ["ctrl+tab"], row: "⌃Tab / ⌃⇧Tab", dispatched: false),
        e("panels.previousTab", "Panels and screen", "Previous Document", ["ctrl+shift+tab"], row: "⌃Tab / ⌃⇧Tab", dispatched: false),
    ]

    static let painting: [PSShortcut] = [
        e("paint.size", "Painting and brushes", "Brush Size", ["[", "]"], row: "[ / ]", dispatched: false),
        e("paint.hardness", "Painting and brushes", "Brush Hardness", ["shift+[", "shift+]"], row: "⇧[ / ⇧]", dispatched: false),
        gesture("paint.resizeDrag", "Painting and brushes", "Resize and Hardness", "⌃⌥-drag"),
        e("paint.opacity", "Painting and brushes", "Tool Opacity 10%…100%", digits(shift: false), row: "1–0",
          dispatched: false, context: "painting tool"),
        e("paint.flow", "Painting and brushes", "Tool Flow", digits(shift: true), row: "⇧1–0", dispatched: false, context: "painting tool"),
        gesture("paint.straightLine", "Painting and brushes", "Straight Line from the Last Point", "⇧-click"),
        gesture("paint.eyedropper", "Painting and brushes", "Temporary Eyedropper", "⌥ (brush)"),
        gesture("paint.cloneSource", "Painting and brushes", "Set the Source", "⌥-click (clone/heal)"),
        gesture("paint.cloneOverlay", "Painting and brushes", "Show the Clone Source Overlay", "⌥⇧ (clone/heal)", .new, "Over the picture while the keys are down, whatever Show Overlay says."),
        gesture("paint.cloneNudge", "Painting and brushes", "Nudge the Clone Source", "⌥⇧-arrows (clone/heal)", .new),
        gesture("paint.cloneScale", "Painting and brushes", "Scale the Clone Source", "⌥⇧[ / ⌥⇧] (clone/heal)", .new),
        gesture("paint.cloneRotate", "Painting and brushes", "Rotate the Clone Source", "⌥⇧< / ⌥⇧> (clone/heal)", .new),
        gesture("paint.eraseToHistory", "Painting and brushes", "Erase to History", "⌥-drag (eraser)"),
        e("paint.previousPreset", "Painting and brushes", "Previous Brush Preset", [","], row: ", / .", .new,
          "Steps through the Brush Settings panel's presets (Photoshop's General Brushes)."),
        e("paint.nextPreset", "Painting and brushes", "Next Brush Preset", ["."], row: ", / .", .new),
    ]

    static let transform: [PSShortcut] = [
        e("transform.commit", "Free Transform", "Commit", ["return"], row: "Return / Enter", dispatched: false, context: "Free Transform"),
        e("transform.cancel", "Free Transform", "Cancel", ["esc"], row: "Esc", dispatched: false, context: "Free Transform"),
        gesture("transform.free", "Free Transform", "Free (Non-Proportional) Scale", "⇧-drag handle"),
        gesture("transform.centre", "Free Transform", "From the Centre", "⌥-drag"),
        gesture("transform.distortDrag", "Free Transform", "Distort", "⌘-drag corner"),
        gesture("transform.skewDrag", "Free Transform", "Skew", "⇧⌘-drag side"),
        gesture("transform.perspectiveDrag", "Free Transform", "Perspective", "⌥⇧⌘-drag corner"),
        gesture("transform.rotate15", "Free Transform", "Rotate in 15° Steps", "⇧-rotate"),
        // track 3: Split Warp and Puppet Warp
        gesture("transform.splitWarp", "Free Transform", "Split Warp at a Point", "⌥-click (Warp)", .new,
                "Splits the warp crosswise where clicked, or across a split line when the click is on one; the options bar's Split buttons arm a split for the next click, and the canvas menu's Split Warp items split where it was opened."),
        e("puppet.commit", "Free Transform", "Commit Puppet Warp", ["return"], row: "Return / Enter", dispatched: false, context: "Puppet Warp", .new),
        e("puppet.cancel", "Free Transform", "Cancel Puppet Warp", ["esc"], row: "Esc", dispatched: false, context: "Puppet Warp", .new),
        gesture("puppet.deletePin", "Free Transform", "Puppet Warp: Delete Pin", "⌥-click pin", .new),
        gesture("puppet.rotatePin", "Free Transform", "Puppet Warp: Rotate Pin", "⌥-drag near a pin", .new,
                "Turns the mesh around the pin and sets its Rotate to Fixed (⇧ snaps to 15°); the ring shows the angle."),
        gesture("puppet.selectPins", "Free Transform", "Puppet Warp: Select Several Pins", "⇧-click pin", .new),
        e("puppet.deletePins", "Free Transform", "Puppet Warp: Delete Selected Pins", ["delete"], row: "Delete (Puppet Warp)", dispatched: false,
          context: "Puppet Warp", .new),
        e("puppet.hideMesh", "Free Transform", "Puppet Warp: Hide / Show Mesh", ["h"], row: "H (Puppet Warp)", dispatched: false, context: "Puppet Warp", .new),
        // Edit ▸ Perspective Warp
        e("perspective.commit", "Free Transform", "Perspective Warp: from Layout to Warp, then Commit", ["return"], row: "Return / Enter (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.cancel", "Free Transform", "Cancel Perspective Warp", ["esc"], row: "Esc", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.layout", "Free Transform", "Perspective Warp: Layout", ["l"], row: "L (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.warp", "Free Transform", "Perspective Warp: Warp", ["w"], row: "W (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.hideGrid", "Free Transform", "Perspective Warp: Hide / Show Grid", ["h"], row: "H (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.deletePlane", "Free Transform", "Perspective Warp: Delete Plane", ["delete"], row: "Delete (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        e("perspective.nudge", "Free Transform", "Perspective Warp: Nudge the Pin 1 / 10 px", ["left", "right", "up", "down", "shift+left", "shift+right", "shift+up", "shift+down"],
          row: "Arrows / ⇧arrows (Perspective Warp)", dispatched: false, context: "Perspective Warp", .new),
        gesture("perspective.straighten", "Free Transform", "Perspective Warp: Straighten a Side, or Free It", "⇧-click side (Warp)", .new,
                "The side turns upright or level, whichever is nearer, and stays so (yellow) while pins are dragged."),
        gesture("perspective.stretch", "Free Transform", "Perspective Warp: Make a Plane Longer or Shorter", "⇧-drag side (Layout)", .new),
    ]

    static let move: [PSShortcut] = [
        e("move.nudge", "Move tool", "Nudge 1 / 10 px", ["left", "right", "up", "down", "shift+left", "shift+right", "shift+up", "shift+down"],
          row: "Arrows / ⇧arrows", dispatched: false, context: "Move tool"),
        gesture("move.duplicate", "Move tool", "Duplicate and Move", "⌥-drag"),
        gesture("move.autoSelect", "Move tool", "Auto-Select Toggle", "⌘-click"),
        gesture("move.constrain", "Move tool", "Constrain", "⇧-drag"),
    ]

    static let typeOnPath: [PSShortcut] = [
        gesture("typePath.click", "Type on a path", "Type on or in a path", "Click on a path (Type tools)"),
        gesture("typePath.plain", "Type on a path", "Ordinary type over a path", "⇧-click"),
        gesture("typePath.marks", "Type on a path", "Move the start or end mark", "Drag × or ○ (A)"),
        gesture("typePath.text", "Type on a path", "Move along the path, or flip", "Drag the text (A)"),
    ]

    /// While type is being edited the text takes these keys first (they mean something else
    /// otherwise: ⇧⌘L is Auto Tone…); the Type tool handles them, so none is dispatched here.
    static let typeEditing: [PSShortcut] = {
        let sec = "Type (while editing)"
        func t(_ id: String, _ title: String, _ keys: [String], _ row: String, _ status: PSShortcutStatus = .works, _ note: String = "") -> PSShortcut {
            e("type.\(id)", sec, title, keys, row: row, dispatched: false, context: "editing type", status, note)
        }
        let perParagraph = "Acts on the paragraphs the caret or selection touches (each paragraph has its own Paragraph panel settings); with the layer selected, the Paragraph panel sets every paragraph."
        return [
            t("alignLeft", "Align Left", ["shift+cmd+l"], "⇧⌘L / ⇧⌘C / ⇧⌘R", .fixed, "Aligned the whole layer before per-paragraph settings. " + perParagraph),
            t("alignCenter", "Align Center", ["shift+cmd+c"], "⇧⌘L / ⇧⌘C / ⇧⌘R", .fixed),
            t("alignRight", "Align Right", ["shift+cmd+r"], "⇧⌘L / ⇧⌘C / ⇧⌘R", .fixed),
            t("justifyLeft", "Justify Last Left", ["shift+cmd+j"], "⇧⌘J", .fixed, perParagraph),
            t("justifyAll", "Justify All", ["shift+cmd+f"], "⇧⌘F", .fixed, perParagraph),
            t("sizeUp", "Font Size +2 pt", ["shift+cmd+."], "⇧⌘> / ⇧⌘<"),
            t("sizeDown", "Font Size −2 pt", ["shift+cmd+,"], "⇧⌘> / ⇧⌘<"),
            t("allCaps", "All Caps", ["shift+cmd+k"], "⇧⌘K / ⇧⌘H"),
            t("smallCaps", "Small Caps", ["shift+cmd+h"], "⇧⌘K / ⇧⌘H"),
            t("underline", "Underline", ["shift+cmd+u"], "⇧⌘U / ⇧⌘/"),
            t("strikethrough", "Strikethrough", ["shift+cmd+/"], "⇧⌘U / ⇧⌘/"),
            t("fauxBold", "Faux Bold", ["shift+cmd+b"], "⇧⌘B / ⇧⌘I"),
            t("fauxItalic", "Faux Italic", ["shift+cmd+i"], "⇧⌘B / ⇧⌘I"),
            t("tracking", "Tracking −20 / +20", ["opt+left", "opt+right"], "⌥← / ⌥→"),
            t("leading", "Leading −2 / +2 pt", ["opt+up", "opt+down"], "⌥↑ / ⌥↓"),
        ]
    }()

    // MARK: Audit

    /// docs/shortcuts-audit.md: every row with its status, grouped as docs/shortcuts.md is.
    public static func auditMarkdown() -> String {
        var out = """
        # Compose shortcut audit (Photoshop keys)

        Generated from `Sources/PhotonCore/PSShortcutTable.swift` (run `PHOTON_WRITE_AUDIT=1 swift test --filter PSShortcutTable`
        to refresh). One line per row of docs/shortcuts.md's Photoshop section; the keys are Adobe Photoshop's Mac defaults.

        Status: **works** (bound before this pass and checked), **fixed** (was wrong or missing, now bound),
        **new feature** (built for the shortcut), **not applicable** (Photon has no such feature; why is in the note).
        Keys in Compose never reach the Photos mode's handlers and vice versa: Compose's key handler
        takes them first and the Photos menus aren't installed in Compose.
        The menus show the same keys, but they don't run them: SwiftUI menu shortcuts didn't fire from posted
        events, so one key handler (PSKeys) runs every dispatched row before the menus see it. SwiftUI keeps
        one menu item per key, so after a mode switch a few items show no key (⌘, stays on Settings…,
        ⌥⌘S on Lightroom's Sync); the keys still do the Photoshop command. Checked on the LG with
        `--ps-shortcut-suite` (real key events through the app's event queue, 171 checks).


        """
        let counts = Dictionary(grouping: rows(), by: \.status).mapValues(\.count)
        out += "Rows: \(rows().count) — " + [PSShortcutStatus.works, .fixed, .new, .notApplicable]
            .map { "\($0.label) \(counts[$0] ?? 0)" }.joined(separator: ", ") + "\n"
        for s in sections {
            let r = rows().filter { $0.section == s }
            guard !r.isEmpty else { continue }
            out += "\n## \(s)\n\n| Keys | Action | Status | Notes |\n|---|---|---|---|\n"
            for x in r {
                out += "| \(escape(x.row)) | \(escape(x.titles)) | \(x.status.label) | \(escape(x.notes)) |\n"
            }
        }
        return out
    }

    /// One audit row per docs row: its entries' titles, the "weakest" status and their notes.
    public struct AuditRow: Sendable {
        public let section: String
        public let row: String
        public let titles: String
        public let status: PSShortcutStatus
        public let notes: String
    }

    public static func rows() -> [AuditRow] {
        var seen: [String] = []
        var byRow: [String: [PSShortcut]] = [:]
        for x in all {
            let k = x.section + "\u{1}" + x.row
            if byRow[k] == nil { seen.append(k) }
            byRow[k, default: []].append(x)
        }
        let rank: [PSShortcutStatus: Int] = [.notApplicable: 0, .new: 1, .fixed: 2, .works: 3]
        return seen.map { k in
            let xs = byRow[k]!
            let status = xs.map(\.status).min { rank[$0]! < rank[$1]! }!
            var titles: [String] = []
            for t in xs.map(\.title) where !titles.contains(t) { titles.append(t) }
            var notes: [String] = []
            for n in xs.map(\.note) where !n.isEmpty && !notes.contains(n) { notes.append(n) }
            return AuditRow(section: xs[0].section, row: xs[0].row, titles: titles.count > 4 ? "\(titles.count) blend modes" : titles.joined(separator: " / "),
                            status: status, notes: notes.joined(separator: " "))
        }
    }

    private static func escape(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|") }
}
