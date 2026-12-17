import AppKit
import Observation
import PhotonCore
import SwiftUI

// Owner: shapes agent. The shape tools' options (shared by every document, like Photoshop's
// options bar) and the per-document shape state.

/// Pick tool mode: a shape layer, a path (into the Work Path), or pixels on the active layer.
enum ShapeToolMode: String, CaseIterable, Identifiable {
    case shape, path, pixels
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// What a new shape does: its own layer (Photoshop's "New Layer"), or a path operation with the
/// active shape layer's path.
enum ShapeCombine: Hashable {
    case newLayer
    case op(PathOperation)

    var label: String {
        switch self {
        case .newLayer: "New Layer"
        case .op(let o): o.label
        }
    }
    var symbol: String {
        switch self {
        case .newLayer: "square.on.square"
        case .op(let o): o.symbol
        }
    }
    static let all: [ShapeCombine] = [.newLayer] + PathOperation.allCases.map { .op($0) }
}

/// A fill or stroke swatch's content: nothing, a colour, or a gradient.
enum ShapePaint: Equatable {
    case none
    case solid(RGB)
    case gradient(GradientFill)

    init(_ f: FillContent?) {
        switch f?.kind {
        case nil: self = .none
        case .solid(let c)?: self = .solid(c)
        case .gradient(let g)?: self = .gradient(g)
        case .pattern?: self = .none                       // patterns agent: shapes don't offer pattern fills yet
        }
    }

    var fill: FillContent? {
        switch self {
        case .none: nil
        case .solid(let c): FillContent(.solid(c))
        case .gradient(let g): FillContent(.gradient(g))
        }
    }

    /// The colour a stroke can use (strokes are solid; a gradient gives its first stop).
    var color: RGB? {
        switch self {
        case .none: nil
        case .solid(let c): c
        case .gradient(let g): g.stops.first?.color
        }
    }
}

@MainActor @Observable
final class ShapeOptions {
    static let shared = ShapeOptions()

    var mode: ShapeToolMode = .shape
    /// The Pen tools' Shape mode (their options bar's Path / Shape picker).
    var penShape = false
    var combine: ShapeCombine = .newLayer

    var fill: ShapePaint = .solid(RGB(0.2, 0.2, 0.2))
    var strokePaint: ShapePaint = .none
    /// Stroke settings, kept while the stroke swatch is set to none.
    var strokeWidth: Double = 3
    var strokeAlign: StrokeAlignment = .inside
    var strokeCap: StrokeCap = .butt
    var strokeJoin: StrokeJoin = .miter
    var strokeDash: [Double] = []

    /// Rectangle corner radius (all four), px.
    var cornerRadius: Double = 0
    /// Polygon: sides, star ratio (%, 100 = no star) and corner radius.
    var sides = 5
    var starRatio: Double = 100
    var polygonCorner: Double = 0
    /// Line weight, px, and its arrowheads.
    var lineWeight: Double = 3
    var arrows = LineArrows(start: false, end: false)

    /// The stroke a new shape gets (nil when the swatch is none).
    var stroke: ShapeStroke? {
        guard let c = strokePaint.color, strokeWidth > 0 else { return nil }
        var s = ShapeStroke()
        s.color = c; s.width = strokeWidth; s.alignment = strokeAlign; s.dash = strokeDash
        s.cap = strokeCap == .butt ? nil : strokeCap
        s.join = strokeJoin == .miter ? nil : strokeJoin
        return s
    }

    /// Takes a shape's fill and stroke as the options (Photoshop shows the active shape's).
    func adopt(_ s: ShapeContent) {
        fill = ShapePaint(s.fill)
        if let st = s.stroke {
            strokePaint = .solid(st.color)
            strokeWidth = st.width; strokeAlign = st.alignment; strokeDash = st.dash
            strokeCap = st.cap ?? .butt; strokeJoin = st.join ?? .miter
        } else {
            strokePaint = .none
        }
    }
}

/// Per-document shape state (not part of the file).
@MainActor @Observable
final class ShapeToolState {
    private static var byDocument: [UUID: ShapeToolState] = [:]
    static func of(_ doc: DocumentModel) -> ShapeToolState {
        if let s = byDocument[doc.id] { return s }
        let s = ShapeToolState()
        byDocument[doc.id] = s
        return s
    }

    /// The shape layer whose path was deselected in the Paths panel (another path is the target
    /// while it stays the active layer).
    var pathDeselected: UUID?
    /// The outline being dragged in Path mode (canvas px), drawn by the overlay.
    var preview: VectorPath?
    /// The shape as it was when a path drag on it began (to put back if a live shape stays live).
    @ObservationIgnored var dragStart: (UUID, ShapeContent)?
}

extension DocumentModel {
    var shapeState: ShapeToolState { ShapeToolState.of(self) }

    /// The active layer when it's a shape layer.
    var activeShape: (id: UUID, shape: ShapeContent)? {
        guard let l = activeLayer, case .shape(let s) = l.content else { return nil }
        return (l.id, s)
    }
}

enum ShapeHex {
    /// "#RRGGBB" (or without #) → RGB.
    static func rgb(_ s: String) -> RGB? {
        let h = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return RGB(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    static func string(_ c: RGB) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }
}
