import CoreGraphics
import Foundation

// Compose's canvas cursors, Photoshop's set redrawn as our own vector art (no Adobe bitmaps):
// what each tool shows for the modifier keys held (PSCursorLogic) and the shapes themselves
// (PSCursorArt). The app renders a spec into an NSCursor (Photoshop/Chrome/PSCursors.swift);
// everything here is plain CoreGraphics so the tests can check it.

/// The small mark next to a cursor: the selection op a click would do (+ add, − subtract,
/// × intersect), or the Pen's state (* new path, o close, / continue, ^ convert).
public enum PSCursorBadge: String, CaseIterable, Hashable, Sendable {
    case plus, minus, cross, star, circle, slash, caret

    /// The badge for a selection op (none for New).
    public init?(_ op: SelectionOp) {
        switch op {
        case .replace: return nil
        case .add: self = .plus
        case .subtract: self = .minus
        case .intersect: self = .cross
        }
    }
}

public enum PSZoomSign: String, Hashable, Sendable { case zoomIn, zoomOut, limit }

/// One drawing of a cursor (the badge is separate).
public enum PSCursorGlyph: Hashable, Sendable {
    /// Thin crosshair: the marquees, shapes, gradient.
    case crosshair
    /// Caps Lock's precise cursor: a crosshair with an open centre and a dot.
    case precise
    /// The centre of a brush tip (the ring itself is drawn over the canvas).
    case brushCentre
    /// Quick Selection / Select and Mask brushes: the sign in the middle of the ring.
    case brushSign(PSCursorBadge)
    case lasso, polygonLasso, magicWand, objectSelection
    /// The Magnetic Lasso: the lasso with a horseshoe magnet.
    case magneticLasso
    /// Pointer inside the selection with a selection tool: drag moves the outline.
    case moveSelection
    /// Move tool, and ⌥ (drag copies).
    case move, moveDuplicate
    /// Path Selection (black) and Direct Selection (white) arrows.
    case blackArrow, whiteArrow
    case eyedropper, colorSampler, ruler, note, count, scissors, paintBucket, magicEraser
    /// ⌥ with Clone Stamp / Healing Brush: define the source.
    case target
    case patch, contentAwareMove, redEye
    /// I-beam; `newText` adds the dotted box (click starts a new text layer).
    case type(vertical: Bool, newText: Bool)
    /// The I-beam where a click starts type along a path (a wavy line through it), or inside a
    /// closed one (a dotted ring round it).
    case typeOnPath(vertical: Bool), typeInShape(vertical: Bool)
    /// Path Selection over type on a path: the I-beam with an arrow the way its mark moves.
    case typeGrip(PSTypeGrip)
    case zoom(PSZoomSign)
    case hand, closedHand
    case rotateView
    /// Transform handles: straight double arrow / curved rotate arrow, at `angle` degrees
    /// (0 = pointing right, clockwise on screen, multiples of 15).
    case scale(angle: Int)
    case rotate(angle: Int)
    /// ⇧⌘ on a side handle: the white arrowhead with a small double arrow along the side.
    case skew(angle: Int)
    case pen, freeformPen, convertPoint
    case crop, perspectiveCrop
    /// The Artboard tool: the arrow with a small artboard; the Slice tool's knife; Slice
    /// Select's arrow with the knife (Artboards & Slice, Photoshop/Artboards/).
    case artboard, slice, sliceSelect
}

public enum PSTypeGrip: String, CaseIterable, Hashable, Sendable { case start, end, text }

public struct PSCursorSpec: Hashable, Sendable {
    public var glyph: PSCursorGlyph
    public var badge: PSCursorBadge?
    public init(_ glyph: PSCursorGlyph, badge: PSCursorBadge? = nil) { self.glyph = glyph; self.badge = badge }
}

/// Modifier keys, independent of AppKit.
public struct PSCursorKeys: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = PSCursorKeys(rawValue: 1)
    public static let option = PSCursorKeys(rawValue: 2)
    public static let command = PSCursorKeys(rawValue: 4)
    public static let control = PSCursorKeys(rawValue: 8)
    public static let capsLock = PSCursorKeys(rawValue: 16)
}

// MARK: - Which cursor

/// Photoshop's cursor for a tool (by `PSTool.rawValue`) in a state: modifier keys, the options
/// bar's selection mode, and a few things about what's under the pointer. Tools that look at
/// the pointer's target in more detail (Pen, Move/Free Transform handles, Crop) refine this.
public enum PSCursorLogic {
    public struct Input: Hashable, Sendable {
        public var tool: String
        public var keys: PSCursorKeys = []
        /// The options bar's New / Add / Subtract / Intersect.
        public var mode: SelectionOp = .replace
        /// The pointer is inside the selection (selection tools move the outline from there).
        public var insideSelection = false
        /// Type tools: over an existing text layer.
        public var overText = false
        /// Type tools: over the outline of the path that shows, or inside a closed one.
        public var overPath = false
        public var insidePath = false
        /// Shape tools: there's an active shape layer ⇧ would combine with.
        public var shapeCombines = false
        /// Zoom tool: already at the largest / smallest zoom.
        public var zoomAtMax = false
        public var zoomAtMin = false

        public init(tool: String, keys: PSCursorKeys = [], mode: SelectionOp = .replace) {
            self.tool = tool; self.keys = keys; self.mode = mode
        }
    }

    /// The op a click would do: ⇧ add, ⌥ subtract, ⇧⌥ intersect, else the options bar's mode.
    public static func op(_ keys: PSCursorKeys, mode: SelectionOp) -> SelectionOp {
        SelectionOp.from(shift: keys.contains(.shift), option: keys.contains(.option)) ?? mode
    }

    public static let selectionTools: Set<String> = ["rectMarquee", "ellipseMarquee", "lasso", "polygonLasso",
                                                      "magicWand", "quickSelection", "objectSelection",
                                                      "singleRowMarquee", "singleColumnMarquee", "magneticLasso"]
    /// Painting tools: brush-tip centre, Caps Lock precise.
    public static let brushTools: Set<String> = ["brush", "pencil", "eraser", "historyBrush", "spotHealing", "healing",
                                                  "remove", "cloneStamp", "dodge", "burn", "sponge",
                                                  "blur", "sharpen", "smudge", "mixerBrush", "backgroundEraser"]
    /// Tools that lend ⌘ to the Move tool, as in Photoshop: hold ⌘ and the cursor and a drag are
    /// the Move tool's (⌘⌥ duplicates). With the selection tools that moves the selected pixels
    /// (a drag inside the selection), as the Move tool does with a selection.
    public static let commandBorrowsMove: Set<String> = brushTools.union(["gradient", "paintBucket", "magicEraser"]).union(selectionTools)
    /// Tools whose cursor Photoshop leaves alone with Caps Lock.
    public static let capsLockExempt: Set<String> = ["rectMarquee", "ellipseMarquee", "singleRowMarquee", "singleColumnMarquee", "move", "artboard", "type", "verticalType", "typeMask", "verticalTypeMask",
                                                      "pathSelection", "directSelection", "hand", "zoom", "rotateView",
                                                      "rectangle", "ellipse", "polygon", "line", "gradient", "triangle", "customShape", "sliceSelect", "frame"]

    public static func spec(_ i: Input) -> PSCursorSpec {
        let k = i.keys
        let caps = k.contains(.capsLock) && !capsLockExempt.contains(i.tool)
        let selOp = op(k, mode: i.mode)
        let selBadge = PSCursorBadge(selOp)
        /// Photoshop: inside the selection, with nothing held, in New mode, the selection tools move the outline.
        let movesOutline = i.insideSelection && k.isDisjoint(with: [.shift, .option, .command]) && i.mode == .replace
        switch i.tool {
        case "rectMarquee", "ellipseMarquee", "singleRowMarquee", "singleColumnMarquee":
            return movesOutline ? PSCursorSpec(.moveSelection) : PSCursorSpec(.crosshair, badge: selBadge)
        case "lasso", "polygonLasso":
            if movesOutline { return PSCursorSpec(.moveSelection) }
            return PSCursorSpec(caps ? .precise : i.tool == "lasso" ? .lasso : .polygonLasso, badge: selBadge)
        case "magneticLasso":
            // Caps Lock: the app draws the Width circle instead (MagneticLassoToolHandler)
            if movesOutline { return PSCursorSpec(.moveSelection) }
            return PSCursorSpec(caps ? .precise : .magneticLasso, badge: selBadge)
        case "magicWand":
            return PSCursorSpec(caps ? .precise : .magicWand, badge: selBadge)
        case "objectSelection":
            return PSCursorSpec(caps ? .precise : .objectSelection, badge: selBadge)
        case "quickSelection":
            // a brush: the sign sits in the ring (− subtracts, × intersects, + otherwise)
            let sign: PSCursorBadge = selOp == .subtract ? .minus : selOp == .intersect ? .cross : .plus
            return caps ? PSCursorSpec(.precise, badge: sign) : PSCursorSpec(.brushSign(sign))
        case "patch", "contentAwareMove":
            if caps { return PSCursorSpec(.precise, badge: selBadge) }
            return PSCursorSpec(i.tool == "patch" ? .patch : .contentAwareMove, badge: selBadge)
        case "redEye": return PSCursorSpec(caps ? .precise : .redEye)
        case "crop": return PSCursorSpec(caps ? .precise : .crop)
        case "perspectiveCrop": return PSCursorSpec(caps ? .precise : .perspectiveCrop)
        case "eyedropper": return PSCursorSpec(caps ? .precise : .eyedropper)
        case "colorSampler": return PSCursorSpec(caps ? .precise : .colorSampler)
        case "ruler": return PSCursorSpec(caps ? .precise : .ruler)
        case "note": return PSCursorSpec(caps ? .precise : .note)
        case "count": return PSCursorSpec(caps ? .precise : .count)
        case "paintBucket":
            if k.contains(.option) { return PSCursorSpec(.eyedropper) }      // ⌥ samples the foreground
            return PSCursorSpec(caps ? .precise : .paintBucket)
        case "magicEraser": return PSCursorSpec(caps ? .precise : .magicEraser)
        case "gradient":
            return PSCursorSpec(.crosshair)
        case "cloneStamp", "healing":
            if k.contains(.option) { return PSCursorSpec(.target) }           // ⌥-click sets the source
            return PSCursorSpec(caps ? .precise : .brushCentre)
        case "brush", "pencil", "backgroundEraser":
            if k.contains(.option) { return PSCursorSpec(.eyedropper) }       // ⌥ samples the foreground
            return PSCursorSpec(caps ? .precise : .brushCentre)
        case "mixerBrush":
            if k.contains(.option) { return PSCursorSpec(.target) }           // ⌥-click loads paint from the canvas
            return PSCursorSpec(caps ? .precise : .brushCentre)
        case _ where brushTools.contains(i.tool):
            return PSCursorSpec(caps ? .precise : .brushCentre)
        case "pen", "freeformPen", "addAnchor", "deleteAnchor", "convertPoint":
            if k.contains(.command) { return PSCursorSpec(.whiteArrow) }      // ⌘: Direct Selection for the moment
            if caps { return PSCursorSpec(.precise) }
            switch i.tool {
            case "freeformPen": return PSCursorSpec(.freeformPen)
            case "addAnchor": return PSCursorSpec(.pen, badge: .plus)
            case "deleteAnchor": return PSCursorSpec(.pen, badge: .minus)
            case "convertPoint": return PSCursorSpec(.convertPoint)
            default: return PSCursorSpec(.pen, badge: .star)               // a click starts a new path
            }
        case "pathSelection":
            return PSCursorSpec(.blackArrow, badge: k.contains(.option) ? .plus : nil)    // ⌥-drag copies the path
        case "directSelection":
            return PSCursorSpec(.whiteArrow, badge: k.contains(.option) ? .plus : nil)    // ⌥-click takes the whole path
        case "type", "verticalType", "typeMask", "verticalTypeMask":
            let vertical = i.tool.hasPrefix("vertical")
            if !i.overText, !k.contains(.shift) {               // ⇧: ordinary type whatever is under it
                if i.overPath { return PSCursorSpec(.typeOnPath(vertical: vertical)) }
                if i.insidePath { return PSCursorSpec(.typeInShape(vertical: vertical)) }
            }
            return PSCursorSpec(.type(vertical: vertical, newText: !i.overText))
        case "rectangle", "ellipse", "polygon", "line", "triangle", "customShape", "frame":
            return PSCursorSpec(.crosshair, badge: k.contains(.shift) && i.shapeCombines ? .plus : nil)
        case "move":
            return PSCursorSpec(k.contains(.option) ? .moveDuplicate : .move)
        case "artboard": return PSCursorSpec(.artboard)
        case "slice": return PSCursorSpec(caps ? .precise : .slice)
        case "sliceSelect": return PSCursorSpec(.sliceSelect)
        case "hand": return PSCursorSpec(.hand)
        case "rotateView": return PSCursorSpec(.rotateView)
        case "zoom":
            if k.contains(.option) { return PSCursorSpec(.zoom(i.zoomAtMin ? .limit : .zoomOut)) }
            return PSCursorSpec(.zoom(i.zoomAtMax ? .limit : .zoomIn))
        default:
            return PSCursorSpec(.crosshair)
        }
    }

    /// The angle (degrees, multiple of 15) a transform handle's cursor points, from the box's
    /// centre to the handle in view space.
    public static func handleAngle(from center: CGPoint, to handle: CGPoint) -> Int {
        let a = atan2(handle.y - center.y, handle.x - center.x) * 180 / .pi
        let q = Int((a / 15).rounded()) * 15
        return ((q % 360) + 360) % 360
    }
}

// MARK: - The drawings

/// Cursor art on a 32 × 32 point canvas, top-left origin (as NSCursor's hot spot). Black shapes
/// with a white halo, so they read on any photo.
public enum PSCursorArt {
    public static let size: CGFloat = 32

    public enum Kind: Equatable, Sendable {
        /// A black line of this width (white halo around it).
        case line(CGFloat)
        /// A dashed black line over a white one.
        case dashed(CGFloat)
        /// A filled black shape with a white edge.
        case solid
        /// A white shape with a black edge (the white arrow, lenses).
        case hollow
        /// A white line drawn over earlier black shapes (the Pen nib's slit).
        case white(CGFloat)
    }

    public struct Element {
        public var path: CGPath
        public var kind: Kind
    }

    public struct Drawing {
        public var elements: [Element]
        public var hotSpot: CGPoint
        /// Where a badge goes (its centre).
        public var badgeCenter: CGPoint
        /// Everything drawn, halo included.
        public var bounds: CGRect {
            elements.reduce(CGRect.null) { r, e in
                let w: CGFloat
                switch e.kind {
                case .line(let x), .dashed(let x), .white(let x): w = x + 2
                case .solid, .hollow: w = 2.5
                }
                return r.union(e.path.boundingBoxOfPath.insetBy(dx: -w / 2, dy: -w / 2))
            }
        }
    }

    /// The glyph with its badge.
    public static func drawing(_ spec: PSCursorSpec) -> Drawing {
        var d = drawing(spec.glyph)
        if let b = spec.badge { d.elements += badge(b, at: d.badgeCenter) }
        return d
    }

    public static func drawing(_ g: PSCursorGlyph) -> Drawing {
        let c = CGPoint(x: 15.5, y: 15.5)
        switch g {
        case .crosshair:
            return Drawing(elements: [line(seg(CGPoint(x: 8, y: c.y), CGPoint(x: 23, y: c.y))),
                                      line(seg(CGPoint(x: c.x, y: 8), CGPoint(x: c.x, y: 23)))],
                           hotSpot: c, badgeCenter: CGPoint(x: 24, y: 24))
        case .precise:
            var e: [Element] = []
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
                e.append(line(seg(CGPoint(x: c.x + dx * 3, y: c.y + dy * 3), CGPoint(x: c.x + dx * 10, y: c.y + dy * 10))))
            }
            e.append(Element(path: circle(c, 0.9), kind: .solid))
            return Drawing(elements: e, hotSpot: c, badgeCenter: CGPoint(x: 25, y: 25))
        case .brushCentre:
            return Drawing(elements: [line(seg(CGPoint(x: c.x - 4, y: c.y), CGPoint(x: c.x + 4, y: c.y))),
                                      line(seg(CGPoint(x: c.x, y: c.y - 4), CGPoint(x: c.x, y: c.y + 4)))],
                           hotSpot: c, badgeCenter: CGPoint(x: 22, y: 22))
        case .brushSign(let b):
            return Drawing(elements: badge(b, at: c, half: 4, width: 1.25), hotSpot: c, badgeCenter: CGPoint(x: 23, y: 23))
        case .lasso:
            let loop = CGMutablePath()
            loop.addEllipse(in: CGRect(x: -9, y: -5.5, width: 18, height: 11),
                            transform: CGAffineTransform(translationX: 19.5, y: 10).rotated(by: -0.3))
            let rope = CGMutablePath()
            rope.move(to: CGPoint(x: 12.5, y: 14.5))
            rope.addCurve(to: CGPoint(x: 4.5, y: 27.5), control1: CGPoint(x: 6, y: 17), control2: CGPoint(x: 10, y: 24))
            return Drawing(elements: [line(loop, 1.5), line(rope, 1.5)], hotSpot: CGPoint(x: 4.5, y: 27.5),
                           badgeCenter: CGPoint(x: 15, y: 25))
        case .magneticLasso:
            let loop = CGMutablePath()
            loop.addEllipse(in: CGRect(x: -8, y: -5, width: 16, height: 10),
                            transform: CGAffineTransform(translationX: 13.5, y: 9).rotated(by: -0.3))
            let rope = CGMutablePath()
            rope.move(to: CGPoint(x: 8, y: 13))
            rope.addCurve(to: CGPoint(x: 4.5, y: 27.5), control1: CGPoint(x: 3.5, y: 16), control2: CGPoint(x: 7, y: 23))
            // a horseshoe magnet, poles down-left
            let magnet = CGMutablePath()
            magnet.addArc(center: CGPoint(x: 23, y: 21), radius: 5, startAngle: .pi * 0.75, endAngle: .pi * 1.75, clockwise: true)
            let pole1 = CGPoint(x: 23 + cos(.pi * 0.75) * 5, y: 21 + sin(.pi * 0.75) * 5)
            let pole2 = CGPoint(x: 23 + cos(.pi * 1.75) * 5, y: 21 + sin(.pi * 1.75) * 5)
            return Drawing(elements: [line(loop, 1.5), line(rope, 1.5), line(magnet, 3),
                                      line(seg(pole1, CGPoint(x: pole1.x - 2.5, y: pole1.y - 2.5)), 3),
                                      line(seg(pole2, CGPoint(x: pole2.x - 2.5, y: pole2.y - 2.5)), 3)],
                           hotSpot: CGPoint(x: 4.5, y: 27.5), badgeCenter: CGPoint(x: 15, y: 26))
        case .polygonLasso:
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: 12, y: 14), CGPoint(x: 9.5, y: 6), CGPoint(x: 18, y: 2.5), CGPoint(x: 28.5, y: 6),
                                 CGPoint(x: 26, y: 13.5)])
            p.closeSubpath()
            let tail = CGMutablePath()
            tail.addLines(between: [CGPoint(x: 12, y: 14), CGPoint(x: 9, y: 20), CGPoint(x: 4.5, y: 27.5)])
            return Drawing(elements: [line(p, 1.5), line(tail, 1.5)], hotSpot: CGPoint(x: 4.5, y: 27.5),
                           badgeCenter: CGPoint(x: 15, y: 25))
        case .magicWand:
            let s = CGPoint(x: 8, y: 8)
            var e: [Element] = []
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4, long = i % 2 == 0
                e.append(line(seg(CGPoint(x: s.x + cos(a) * 2.5, y: s.y + sin(a) * 2.5),
                                  CGPoint(x: s.x + cos(a) * (long ? 6.5 : 4.5), y: s.y + sin(a) * (long ? 6.5 : 4.5))), 1.2))
            }
            e.append(Element(path: capsule(CGPoint(x: 12.5, y: 12.5), CGPoint(x: 26, y: 26), 3.6), kind: .solid))
            return Drawing(elements: e, hotSpot: s, badgeCenter: CGPoint(x: 24, y: 9))
        case .objectSelection:
            let box = CGMutablePath()
            box.addRect(CGRect(x: 14.5, y: 14.5, width: 13, height: 13))
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: false) + [Element(path: box, kind: .dashed(1))],
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 21, y: 21))
        case .moveSelection:
            let box = CGMutablePath()
            box.addRect(CGRect(x: 14.5, y: 17.5, width: 11, height: 8))
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: true) + [Element(path: box, kind: .dashed(1))],
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 22, y: 12))
        case .move:
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: false) + fourWay(CGPoint(x: 21.5, y: 21.5), 6.5),
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 22, y: 10))
        case .moveDuplicate:
            return Drawing(elements: arrow(tip: CGPoint(x: 9, y: 6), hollow: true) + arrow(tip: CGPoint(x: 3, y: 2), hollow: false),
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 23, y: 22))
        case .blackArrow:
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: false), hotSpot: CGPoint(x: 3, y: 2),
                           badgeCenter: CGPoint(x: 17, y: 21))
        case .whiteArrow:
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: true), hotSpot: CGPoint(x: 3, y: 2),
                           badgeCenter: CGPoint(x: 17, y: 21))
        case .eyedropper:
            return Drawing(elements: eyedropper(), hotSpot: CGPoint(x: 3.5, y: 28.5), badgeCenter: CGPoint(x: 14, y: 26))
        case .colorSampler:
            let t = CGPoint(x: 16, y: 25)
            return Drawing(elements: eyedropper() + [line(circle(t, 3.2), 1),
                                                    line(seg(CGPoint(x: t.x - 5.5, y: t.y), CGPoint(x: t.x + 5.5, y: t.y)), 1),
                                                    line(seg(CGPoint(x: t.x, y: t.y - 5.5), CGPoint(x: t.x, y: t.y + 5.5)), 1)],
                           hotSpot: CGPoint(x: 3.5, y: 28.5), badgeCenter: CGPoint(x: 25, y: 26))
        case .ruler:
            // a crosshair to measure from, and a small ruler beside it
            let o = CGPoint(x: 9, y: 9), cross = CGMutablePath(), body = CGMutablePath(), ticks = CGMutablePath()
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
                cross.move(to: CGPoint(x: o.x + dx * 2, y: o.y + dy * 2)); cross.addLine(to: CGPoint(x: o.x + dx * 7, y: o.y + dy * 7))
            }
            body.addRect(CGRect(x: 13, y: 20, width: 17, height: 7))
            for (i, x) in stride(from: 16.0, through: 27.0, by: 2.75).enumerated() {
                ticks.move(to: CGPoint(x: x, y: 20)); ticks.addLine(to: CGPoint(x: x, y: i % 2 == 0 ? 23.5 : 22.2))
            }
            return Drawing(elements: [line(cross, 1), line(body, 1.2), line(ticks, 0.9)], hotSpot: o, badgeCenter: CGPoint(x: 24, y: 9))
        case .note:
            // a sheet with its corner turned; it lands with its top left corner
            let sheet = CGMutablePath(), fold = CGMutablePath(), lines = CGMutablePath()
            sheet.addLines(between: [CGPoint(x: 4, y: 4), CGPoint(x: 24, y: 4), CGPoint(x: 24, y: 17), CGPoint(x: 17, y: 24), CGPoint(x: 4, y: 24)]); sheet.closeSubpath()
            fold.addLines(between: [CGPoint(x: 24, y: 17), CGPoint(x: 17, y: 17), CGPoint(x: 17, y: 24)])
            for y in [9.0, 13.0] { lines.move(to: CGPoint(x: 8, y: y)); lines.addLine(to: CGPoint(x: 20, y: y)) }
            return Drawing(elements: [Element(path: sheet, kind: .hollow), line(fold, 1), line(lines, 1)], hotSpot: CGPoint(x: 4, y: 4), badgeCenter: CGPoint(x: 26, y: 27))
        case .count:
            // a crosshair and a 1
            let o = CGPoint(x: 9, y: 9), cross = CGMutablePath(), one = CGMutablePath()
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
                cross.move(to: CGPoint(x: o.x + dx * 2, y: o.y + dy * 2)); cross.addLine(to: CGPoint(x: o.x + dx * 7, y: o.y + dy * 7))
            }
            one.addLines(between: [CGPoint(x: 19, y: 18), CGPoint(x: 22, y: 15.5), CGPoint(x: 22, y: 27)])
            return Drawing(elements: [line(cross, 1), line(one, 1.8)], hotSpot: o, badgeCenter: CGPoint(x: 26, y: 9))
        case .scissors:
            let pivot = CGPoint(x: 12, y: 12)
            return Drawing(elements: [line(seg(pivot, CGPoint(x: 3, y: 5)), 1.6), line(seg(pivot, CGPoint(x: 5, y: 3)), 1.6),
                                      line(seg(pivot, CGPoint(x: 19, y: 16)), 1.6), line(seg(pivot, CGPoint(x: 16, y: 19)), 1.6),
                                      Element(path: circle(CGPoint(x: 22, y: 17.5), 3.4), kind: .hollow),
                                      Element(path: circle(CGPoint(x: 17.5, y: 22), 3.4), kind: .hollow)],
                           hotSpot: CGPoint(x: 4, y: 4), badgeCenter: CGPoint(x: 24, y: 26))
        case .paintBucket:
            let b = CGMutablePath()
            b.addLines(between: [CGPoint(x: 10, y: 14), CGPoint(x: 18, y: 6), CGPoint(x: 27, y: 15), CGPoint(x: 19, y: 23)])
            b.closeSubpath()
            let handle = CGMutablePath()
            handle.move(to: CGPoint(x: 14, y: 10))
            handle.addQuadCurve(to: CGPoint(x: 23, y: 19), control: CGPoint(x: 26, y: 6))
            return Drawing(elements: [Element(path: b, kind: .hollow), line(handle, 1.2),
                                      line(seg(CGPoint(x: 10, y: 14), CGPoint(x: 6, y: 22.5)), 2),
                                      Element(path: circle(CGPoint(x: 6, y: 24), 2.2), kind: .solid)],
                           hotSpot: CGPoint(x: 6, y: 26), badgeCenter: CGPoint(x: 15, y: 27))
        case .magicEraser:
            // the eraser, with the wand's star at its corner
            let s = CGPoint(x: 7, y: 8)
            var e: [Element] = []
            for i in 0..<4 {
                let a = CGFloat(i) * .pi / 2
                e.append(line(seg(CGPoint(x: s.x + cos(a) * 2, y: s.y + sin(a) * 2), CGPoint(x: s.x + cos(a) * 5.5, y: s.y + sin(a) * 5.5)), 1.2))
            }
            let b = CGMutablePath()
            b.addLines(between: [CGPoint(x: 9, y: 20), CGPoint(x: 19, y: 10), CGPoint(x: 27, y: 18), CGPoint(x: 17, y: 28)])
            b.closeSubpath()
            e.append(Element(path: b, kind: .hollow))
            e.append(line(seg(CGPoint(x: 13, y: 16), CGPoint(x: 21, y: 24)), 1.2))
            return Drawing(elements: e, hotSpot: s, badgeCenter: CGPoint(x: 24, y: 6))
        case .target:
            var e: [Element] = [line(circle(c, 7), 1.2)]
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
                e.append(line(seg(CGPoint(x: c.x + dx * 3, y: c.y + dy * 3), CGPoint(x: c.x + dx * 11, y: c.y + dy * 11)), 1))
            }
            return Drawing(elements: e, hotSpot: c, badgeCenter: CGPoint(x: 26, y: 26))
        case .patch:
            let p = CGMutablePath()
            p.addRoundedRect(in: CGRect(x: 13, y: 13, width: 15, height: 15), cornerWidth: 2, cornerHeight: 2)
            let stitch = CGMutablePath()
            stitch.addRect(CGRect(x: 16, y: 16, width: 9, height: 9))
            return Drawing(elements: smallCross(CGPoint(x: 5.5, y: 5.5)) + [Element(path: p, kind: .hollow), Element(path: stitch, kind: .dashed(1))],
                           hotSpot: CGPoint(x: 5.5, y: 5.5), badgeCenter: CGPoint(x: 7, y: 23))
        case .contentAwareMove:
            let box = CGMutablePath()
            box.addRect(CGRect(x: 12.5, y: 12.5, width: 17, height: 17))
            return Drawing(elements: smallCross(CGPoint(x: 5.5, y: 5.5)) + [Element(path: box, kind: .dashed(1))] + fourWay(CGPoint(x: 21, y: 21), 5.5),
                           hotSpot: CGPoint(x: 5.5, y: 5.5), badgeCenter: CGPoint(x: 6, y: 24))
        case .redEye:
            let eye = CGMutablePath()
            eye.move(to: CGPoint(x: 11, y: 21))
            eye.addQuadCurve(to: CGPoint(x: 29, y: 21), control: CGPoint(x: 20, y: 12))
            eye.addQuadCurve(to: CGPoint(x: 11, y: 21), control: CGPoint(x: 20, y: 30))
            eye.closeSubpath()
            return Drawing(elements: smallCross(CGPoint(x: 5.5, y: 5.5)) + [Element(path: eye, kind: .hollow),
                                                                         Element(path: circle(CGPoint(x: 20, y: 21), 2.6), kind: .solid)],
                           hotSpot: CGPoint(x: 5.5, y: 5.5), badgeCenter: CGPoint(x: 6, y: 25))
        case .typeOnPath(let vertical), .typeInShape(let vertical):
            // the plain I-beam, and the path or shape it would write on
            let beam = drawing(.type(vertical: vertical, newText: false))
            let p = CGMutablePath()
            if case .typeInShape = g {
                p.addEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24))
                return Drawing(elements: [Element(path: p, kind: .dashed(1))] + beam.elements, hotSpot: beam.hotSpot, badgeCenter: beam.badgeCenter)
            }
            if vertical {
                p.move(to: CGPoint(x: 20.5, y: 5)); p.addCurve(to: CGPoint(x: 11.5, y: 27), control1: CGPoint(x: 8, y: 13), control2: CGPoint(x: 24, y: 19))
            } else {
                p.move(to: CGPoint(x: 5, y: 24)); p.addCurve(to: CGPoint(x: 27, y: 17), control1: CGPoint(x: 12, y: 10), control2: CGPoint(x: 20, y: 31))
            }
            return Drawing(elements: [line(p)] + beam.elements, hotSpot: beam.hotSpot, badgeCenter: beam.badgeCenter)
        case .typeGrip(let g):
            let beam = drawing(.type(vertical: false, newText: false))
            func arrow(_ x: CGFloat, _ d: CGFloat) -> [Element] {
                let head = CGMutablePath()
                head.move(to: CGPoint(x: x + 5 * d, y: 16)); head.addLine(to: CGPoint(x: x, y: 12.5)); head.addLine(to: CGPoint(x: x, y: 19.5)); head.closeSubpath()
                return [Element(path: head, kind: .solid)]
            }
            let arrows = (g != .end ? arrow(21, 1) : []) + (g != .start ? arrow(10, -1) : [])
            return Drawing(elements: beam.elements + arrows, hotSpot: beam.hotSpot, badgeCenter: beam.badgeCenter)
        case .type(let vertical, let newText):
            var e: [Element] = [line(seg(CGPoint(x: c.x, y: 7.5), CGPoint(x: c.x, y: 24))),
                                line(seg(CGPoint(x: 12.5, y: 7), CGPoint(x: 18.5, y: 7))),
                                line(seg(CGPoint(x: 12.5, y: 24.5), CGPoint(x: 18.5, y: 24.5))),
                                line(seg(CGPoint(x: 13.5, y: 20.5), CGPoint(x: 17.5, y: 20.5)))]
            if newText {
                let box = CGMutablePath()
                box.addRect(CGRect(x: 8.5, y: 3.5, width: 14, height: 25))
                e.insert(Element(path: box, kind: .dashed(1)), at: 0)
            }
            var hot = CGPoint(x: c.x, y: 20.5)
            if vertical {
                // turned a quarter, the baseline mark with it
                let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: .pi / 2).translatedBy(x: -c.x, y: -c.y)
                e = e.map { Element(path: $0.path.copy(using: [t]) ?? $0.path, kind: $0.kind) }
                hot = hot.applying(t)
            }
            return Drawing(elements: e, hotSpot: hot, badgeCenter: CGPoint(x: 26, y: 26))
        case .zoom(let sign):
            let lens = CGPoint(x: 12.5, y: 12.5)
            var e: [Element] = [Element(path: capsule(CGPoint(x: 17.5, y: 17.5), CGPoint(x: 26, y: 26), 3.6), kind: .solid),
                                Element(path: circle(lens, 7), kind: .hollow)]
            if sign != .limit { e.append(line(seg(CGPoint(x: lens.x - 3.5, y: lens.y), CGPoint(x: lens.x + 3.5, y: lens.y)), 1.3)) }
            if sign == .zoomIn { e.append(line(seg(CGPoint(x: lens.x, y: lens.y - 3.5), CGPoint(x: lens.x, y: lens.y + 3.5)), 1.3)) }
            return Drawing(elements: e, hotSpot: lens, badgeCenter: CGPoint(x: 26, y: 12))
        case .hand, .closedHand:
            // drawn by the system (NSCursor.openHand / closedHand); a simple palm for the sheet
            let palm = CGMutablePath()
            palm.addRoundedRect(in: CGRect(x: 9, y: 12, width: 14, height: 14), cornerWidth: 5, cornerHeight: 5)
            var e: [Element] = [Element(path: palm, kind: .hollow)]
            if g == .hand {
                for i in 0..<4 { e.append(Element(path: capsule(CGPoint(x: 10.5 + CGFloat(i) * 3.6, y: 6), CGPoint(x: 10.5 + CGFloat(i) * 3.6, y: 14), 3), kind: .hollow)) }
            }
            return Drawing(elements: e, hotSpot: c, badgeCenter: CGPoint(x: 26, y: 26))
        case .rotateView:
            let arc = CGMutablePath()
            arc.addArc(center: c, radius: 9, startAngle: .pi * 0.7, endAngle: .pi * 2.35, clockwise: false)
            let end = CGPoint(x: c.x + cos(.pi * 2.35) * 9, y: c.y + sin(.pi * 2.35) * 9)
            let needle = CGMutablePath()
            needle.addLines(between: [CGPoint(x: c.x, y: c.y - 5), CGPoint(x: c.x + 2, y: c.y), CGPoint(x: c.x, y: c.y + 5), CGPoint(x: c.x - 2, y: c.y)])
            needle.closeSubpath()
            return Drawing(elements: [line(arc, 1.5), Element(path: head(at: end, direction: .pi * 2.35 + .pi / 2, size: 4.5), kind: .solid),
                                      Element(path: needle, kind: .solid)],
                           hotSpot: c, badgeCenter: CGPoint(x: 27, y: 27))
        case .scale(let angle):
            let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: CGFloat(angle) * .pi / 180)
            let a = CGPoint(x: -9, y: 0).applying(t), b = CGPoint(x: 9, y: 0).applying(t)
            let dir = CGFloat(angle) * .pi / 180
            return Drawing(elements: [line(seg(CGPoint(x: -6, y: 0).applying(t), CGPoint(x: 6, y: 0).applying(t)), 1.5),
                                      Element(path: head(at: b, direction: dir, size: 5), kind: .solid),
                                      Element(path: head(at: a, direction: dir + .pi, size: 5), kind: .solid)],
                           hotSpot: c, badgeCenter: CGPoint(x: 26, y: 26))
        case .rotate(let angle):
            // a quarter circle bulging toward `angle`, arrowheads at both ends
            let dir = CGFloat(angle) * .pi / 180
            let centre = CGPoint(x: c.x - cos(dir) * 6, y: c.y - sin(dir) * 6)
            let r: CGFloat = 10, span: CGFloat = .pi / 3.2
            let arc = CGMutablePath()
            arc.addArc(center: centre, radius: r, startAngle: dir - span, endAngle: dir + span, clockwise: false)
            let p0 = CGPoint(x: centre.x + cos(dir - span) * r, y: centre.y + sin(dir - span) * r)
            let p1 = CGPoint(x: centre.x + cos(dir + span) * r, y: centre.y + sin(dir + span) * r)
            return Drawing(elements: [line(arc, 1.5),
                                      Element(path: head(at: p0, direction: dir - span - .pi / 2, size: 4.5), kind: .solid),
                                      Element(path: head(at: p1, direction: dir + span + .pi / 2, size: 4.5), kind: .solid)],
                           hotSpot: c, badgeCenter: CGPoint(x: 26, y: 26))
        case .skew(let angle):
            let m = CGPoint(x: 21.5, y: 21.5), dir = CGFloat(angle) * .pi / 180
            let a = CGPoint(x: m.x - cos(dir) * 6, y: m.y - sin(dir) * 6), b = CGPoint(x: m.x + cos(dir) * 6, y: m.y + sin(dir) * 6)
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: true) +
                                     [line(seg(CGPoint(x: m.x - cos(dir) * 3, y: m.y - sin(dir) * 3), CGPoint(x: m.x + cos(dir) * 3, y: m.y + sin(dir) * 3)), 1.2),
                                      Element(path: head(at: b, direction: dir, size: 3.5), kind: .solid),
                                      Element(path: head(at: a, direction: dir + .pi, size: 3.5), kind: .solid)],
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 26, y: 10))
        case .pen:
            return Drawing(elements: nib(), hotSpot: CGPoint(x: 4, y: 4), badgeCenter: CGPoint(x: 21.5, y: 22.5))
        case .freeformPen:
            let w = CGMutablePath()
            w.move(to: CGPoint(x: 17, y: 25))
            w.addCurve(to: CGPoint(x: 29, y: 25), control1: CGPoint(x: 20, y: 19), control2: CGPoint(x: 25, y: 31))
            return Drawing(elements: nib() + [line(w, 1.2)], hotSpot: CGPoint(x: 4, y: 4), badgeCenter: CGPoint(x: 24, y: 15))
        case .convertPoint:
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: 8, y: 22), CGPoint(x: c.x, y: 8.5), CGPoint(x: 23, y: 22)])
            return Drawing(elements: [line(p, 1.6)], hotSpot: CGPoint(x: c.x, y: 8.5), badgeCenter: CGPoint(x: 26, y: 26))
        case .crop:
            let a = CGMutablePath(), b = CGMutablePath()
            a.addLines(between: [CGPoint(x: 9, y: 2), CGPoint(x: 9, y: 23), CGPoint(x: 30, y: 23)])
            b.addLines(between: [CGPoint(x: 2, y: 9), CGPoint(x: 23, y: 9), CGPoint(x: 23, y: 30)])
            return Drawing(elements: [line(a, 1.6), line(b, 1.6)], hotSpot: CGPoint(x: 9, y: 9), badgeCenter: CGPoint(x: 16, y: 16))
        case .perspectiveCrop:
            // a sheet seen from the side, ruled like the tool's grid; its near corner is the hot spot
            let q = [CGPoint(x: 6, y: 9), CGPoint(x: 27, y: 4), CGPoint(x: 27, y: 28), CGPoint(x: 6, y: 23)]
            func at(_ t: CGFloat, _ a: Int, _ b: Int) -> CGPoint { CGPoint(x: q[a].x + (q[b].x - q[a].x) * t, y: q[a].y + (q[b].y - q[a].y) * t) }
            let sheet = CGMutablePath(), rules = CGMutablePath()
            sheet.addLines(between: q); sheet.closeSubpath()
            for t in [0.36, 0.7] as [CGFloat] { rules.addLines(between: [at(t, 0, 1), at(t, 3, 2)]) }
            for t in [1.0 / 3, 2.0 / 3] as [CGFloat] { rules.addLines(between: [at(t, 0, 3), at(t, 1, 2)]) }
            return Drawing(elements: [line(sheet, 1.6), line(rules, 0.9)], hotSpot: q[0], badgeCenter: CGPoint(x: 16, y: 16))
        case .artboard:
            // the arrow, and a small artboard: a box with its corners poking out
            let box = CGMutablePath()
            box.addRect(CGRect(x: 16.5, y: 18.5, width: 10, height: 8))
            let ticks = CGMutablePath()
            for (p, q) in [(CGPoint(x: 14, y: 18.5), CGPoint(x: 16.5, y: 18.5)), (CGPoint(x: 16.5, y: 16), CGPoint(x: 16.5, y: 18.5)),
                           (CGPoint(x: 26.5, y: 26.5), CGPoint(x: 29, y: 26.5)), (CGPoint(x: 26.5, y: 26.5), CGPoint(x: 26.5, y: 29))] {
                ticks.move(to: p); ticks.addLine(to: q)
            }
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: false) + [Element(path: box, kind: .hollow), line(ticks, 1)],
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 23, y: 10))
        case .slice:
            return Drawing(elements: knife(tip: CGPoint(x: 4, y: 27), scale: 1), hotSpot: CGPoint(x: 4, y: 27), badgeCenter: CGPoint(x: 16, y: 27))
        case .sliceSelect:
            return Drawing(elements: arrow(tip: CGPoint(x: 3, y: 2), hollow: false) + knife(tip: CGPoint(x: 15, y: 29), scale: 0.62),
                           hotSpot: CGPoint(x: 3, y: 2), badgeCenter: CGPoint(x: 24, y: 9))
        }
    }

    /// The Slice tool's knife: a blade from `tip` up to the right, then the handle.
    static func knife(tip: CGPoint, scale k: CGFloat) -> [Element] {
        let t = CGAffineTransform(translationX: tip.x, y: tip.y).scaledBy(x: k, y: k)
        let blade = CGMutablePath()
        blade.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 13, y: -15), CGPoint(x: 16, y: -12), CGPoint(x: 4, y: -1)], transform: t)
        blade.closeSubpath()
        let handle = CGMutablePath()
        handle.addLines(between: [CGPoint(x: 13, y: -15), CGPoint(x: 21, y: -24), CGPoint(x: 25, y: -20), CGPoint(x: 16, y: -12)], transform: t)
        handle.closeSubpath()
        return [Element(path: blade, kind: .hollow), Element(path: handle, kind: .solid)]
    }

    // MARK: Badges

    public static func badge(_ b: PSCursorBadge, at p: CGPoint, half h: CGFloat = 3, width w: CGFloat = 1.25) -> [Element] {
        switch b {
        case .plus:
            return [line(seg(CGPoint(x: p.x - h, y: p.y), CGPoint(x: p.x + h, y: p.y)), w),
                    line(seg(CGPoint(x: p.x, y: p.y - h), CGPoint(x: p.x, y: p.y + h)), w)]
        case .minus:
            return [line(seg(CGPoint(x: p.x - h, y: p.y), CGPoint(x: p.x + h, y: p.y)), w)]
        case .cross:
            let d = h * 0.8
            return [line(seg(CGPoint(x: p.x - d, y: p.y - d), CGPoint(x: p.x + d, y: p.y + d)), w),
                    line(seg(CGPoint(x: p.x - d, y: p.y + d), CGPoint(x: p.x + d, y: p.y - d)), w)]
        case .star:
            return (0..<3).map { i in
                let a = CGFloat(i) * .pi / 3 + .pi / 2
                return line(seg(CGPoint(x: p.x - cos(a) * h, y: p.y - sin(a) * h), CGPoint(x: p.x + cos(a) * h, y: p.y + sin(a) * h)), w)
            }
        case .circle:
            return [line(circle(p, h * 0.85), w)]
        case .slash:
            return [line(seg(CGPoint(x: p.x - h * 0.7, y: p.y + h), CGPoint(x: p.x + h * 0.7, y: p.y - h)), w)]
        case .caret:
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: p.x - h, y: p.y + h * 0.7), CGPoint(x: p.x, y: p.y - h * 0.8), CGPoint(x: p.x + h, y: p.y + h * 0.7)])
            return [line(path, w)]
        }
    }

    // MARK: Pieces

    static func line(_ p: CGPath, _ w: CGFloat = 1) -> Element { Element(path: p, kind: .line(w)) }

    static func seg(_ a: CGPoint, _ b: CGPoint) -> CGPath {
        let p = CGMutablePath(); p.move(to: a); p.addLine(to: b); return p
    }

    static func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
    }

    /// A round-ended bar from `a` to `b`.
    static func capsule(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat) -> CGPath {
        let len = hypot(b.x - a.x, b.y - a.y)
        var t = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: atan2(b.y - a.y, b.x - a.x))
        return CGPath(roundedRect: CGRect(x: -w / 2, y: -w / 2, width: len + w, height: w), cornerWidth: w / 2, cornerHeight: w / 2, transform: &t)
    }

    /// A filled arrowhead with its point at `p`, pointing along `direction` (radians).
    static func head(at p: CGPoint, direction: CGFloat, size s: CGFloat) -> CGPath {
        let back = CGPoint(x: p.x - cos(direction) * s, y: p.y - sin(direction) * s)
        let n = CGPoint(x: -sin(direction) * s * 0.6, y: cos(direction) * s * 0.6)
        let path = CGMutablePath()
        path.addLines(between: [p, CGPoint(x: back.x + n.x, y: back.y + n.y), CGPoint(x: back.x - n.x, y: back.y - n.y)])
        path.closeSubpath()
        return path
    }

    /// The pointer arrow, tip at `tip`.
    static func arrow(tip: CGPoint, hollow: Bool) -> [Element] {
        let pts: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 15.5), CGPoint(x: 3.7, y: 12), CGPoint(x: 6.4, y: 18),
                              CGPoint(x: 8.8, y: 17), CGPoint(x: 6.2, y: 11.2), CGPoint(x: 11.2, y: 11.2)]
        let p = CGMutablePath()
        p.addLines(between: pts.map { CGPoint(x: $0.x + tip.x, y: $0.y + tip.y) })
        p.closeSubpath()
        return [Element(path: p, kind: hollow ? .hollow : .solid)]
    }

    /// Four arrows out from `c` (the Move glyph).
    static func fourWay(_ c: CGPoint, _ r: CGFloat) -> [Element] {
        var e: [Element] = [line(seg(CGPoint(x: c.x - r + 2, y: c.y), CGPoint(x: c.x + r - 2, y: c.y)), 1.2),
                            line(seg(CGPoint(x: c.x, y: c.y - r + 2), CGPoint(x: c.x, y: c.y + r - 2)), 1.2)]
        for i in 0..<4 {
            let a = CGFloat(i) * .pi / 2
            e.append(Element(path: head(at: CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r), direction: a, size: 3.5), kind: .solid))
        }
        return e
    }

    /// A small precise cross for the tools whose icon sits beside the hot spot.
    static func smallCross(_ p: CGPoint) -> [Element] {
        [line(seg(CGPoint(x: p.x - 4.5, y: p.y), CGPoint(x: p.x + 4.5, y: p.y))),
         line(seg(CGPoint(x: p.x, y: p.y - 4.5), CGPoint(x: p.x, y: p.y + 4.5)))]
    }

    /// The eyedropper, tip at the bottom left.
    static func eyedropper() -> [Element] {
        [line(seg(CGPoint(x: 3.5, y: 28.5), CGPoint(x: 6, y: 26)), 1.5),
         Element(path: capsule(CGPoint(x: 6, y: 26), CGPoint(x: 16.5, y: 15.5), 4.2), kind: .hollow),
         Element(path: capsule(CGPoint(x: 15, y: 11), CGPoint(x: 21, y: 17), 2.6), kind: .solid),
         Element(path: capsule(CGPoint(x: 20, y: 12), CGPoint(x: 25.5, y: 6.5), 6), kind: .solid)]
    }

    /// The Pen's nib, tip at the top left.
    static func nib() -> [Element] {
        let t = CGAffineTransform(translationX: 4, y: 4).rotated(by: -.pi / 4)
        func tp(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(t) }
        let body = CGMutablePath()
        body.addLines(between: [tp(0, 0), tp(-5, 10), tp(-3.5, 15), tp(3.5, 15), tp(5, 10)])
        body.closeSubpath()
        let collar = CGMutablePath()
        collar.addLines(between: [tp(-4, 16.5), tp(4, 16.5), tp(4, 19.5), tp(-4, 19.5)])
        collar.closeSubpath()
        return [Element(path: body, kind: .solid), Element(path: collar, kind: .solid),
                Element(path: seg(tp(0, 2.5), tp(0, 8.5)), kind: .white(1)),
                Element(path: circle(tp(0, 9.5), 1.2), kind: .white(0.8))]
    }
}
