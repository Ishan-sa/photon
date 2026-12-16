import Foundation

/// How the centre of the window shows photos (Lightroom's Loupe, Before/After, Reference,
/// Compare and Survey views).
enum ViewLayout: String, CaseIterable, Identifiable {
    case single, beforeAfter, reference, compare, survey
    var id: String { rawValue }

    var label: String {
        switch self {
        case .single: "Loupe"
        case .beforeAfter: "Before / After"
        case .reference: "Reference View"
        case .compare: "Compare"
        case .survey: "Survey"
        }
    }
}

/// A one-off pick on the canvas that a panel asked for (Point Color's eyedropper, Select
/// Object's box). Points and rects are normalised mask coordinates (the warped photo before
/// crop, top-left origin), like every mask.
enum CanvasPick {
    case point(prompt: String, done: (CGPoint) -> Void)
    case rect(prompt: String, done: (CGRect) -> Void)

    var prompt: String {
        switch self {
        case .point(let p, _), .rect(let p, _): p
        }
    }
}
