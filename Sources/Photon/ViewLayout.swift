import CoreImage
import Foundation

/// How the centre of the window shows photos (Lightroom's Grid, Loupe, Before/After, Reference,
/// Compare, Survey and People views).
enum ViewLayout: String, CaseIterable, Identifiable {
    case single, beforeAfter, reference, compare, survey, grid, people
    var id: String { rawValue }

    var label: String {
        switch self {
        case .grid: "Grid"
        case .single: "Loupe"
        case .beforeAfter: "Before / After"
        case .reference: "Reference View"
        case .compare: "Compare"
        case .survey: "Survey"
        case .people: "People"
        }
    }
}

/// A one-off pick on the canvas that a panel asked for (Point Color's eyedropper, Select
/// Object's box). Points and rects are normalised mask coordinates (the warped photo before
/// crop, top-left origin), like every mask.
enum CanvasPick {
    case point(prompt: String, done: (CGPoint) -> Void)
    case rect(prompt: String, done: (CGRect) -> Void)
    /// A box or a click, which is a box without a size.
    case area(prompt: String, done: (CGRect) -> Void)
    /// A brush, until Esc puts it away: each point painted, and whether it begins a stroke.
    case paint(prompt: String, point: (CGPoint, Bool) -> Void)

    var prompt: String {
        switch self {
        case .point(let p, _), .rect(let p, _), .area(let p, _), .paint(let p, _): p
        }
    }
}

/// Lightroom's modules as Photon has them: Library (Grid, Loupe, Compare, Survey, with library
/// panels at the sides), Develop (the editing panels), Map (Map/), Book (Book/), Slideshow (Slideshow/), Print (Print/) and Web (Web/).
enum LRModule: String, CaseIterable {
    case library, develop, map, book, slideshow, print, web

    var label: String { rawValue.capitalized }
}

/// ⌘K adds keywords to the selected photos; ⇧⌘K edits the current photo's.
enum KeywordSheetKind: String, Identifiable {
    case add, edit
    var id: String { rawValue }
}

/// ⇧⌘C: which settings Copy takes; ⇧⌘S: which settings Sync sends.
enum SettingsSheetKind: String, Identifiable {
    case copy, sync
    var id: String { rawValue }
}

/// ⇧O with a mask: Lightroom's overlay colours, in its order.
enum LRMaskOverlay {
    struct Tint { let name: String; let ci: CIColor }
    static let colors: [Tint] = [
        Tint(name: "Red", ci: CIColor(red: 1, green: 0.1, blue: 0.1)),
        Tint(name: "Green", ci: CIColor(red: 0.1, green: 0.9, blue: 0.2)),
        Tint(name: "White", ci: CIColor(red: 1, green: 1, blue: 1)),
        Tint(name: "Black", ci: CIColor(red: 0, green: 0, blue: 0)),
    ]
}
