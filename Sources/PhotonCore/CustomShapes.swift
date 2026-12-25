import CoreGraphics
import Foundation

// The Custom Shape tool and Edit ▸ Define Custom Shape… (owner: track 3).
//
// A custom shape is a path kept at the size it was defined (its bounds at the origin). The
// built-ins are drawn here in code (Photon's own designs, in the spirit of Photoshop's legacy
// default shapes; no Adobe assets); shapes the user defines are kept in the presets folder
// (`~/Library/Application Support/Photon/Shapes/shapes.json`). The tool drags a shape into a box:
// Unconstrained by default, ⇧ (or Defined Proportions) keeps its proportions, Defined Size its
// size, as in Photoshop's options-bar settings. A custom shape layer isn't live (Photoshop's
// custom shapes have no live properties): its path is plain.

public struct CustomShape: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The outline, bounds at the origin, px at the size it was defined.
    public var path: VectorPath

    public init(id: String = UUID().uuidString, name: String, path: VectorPath) {
        self.id = id; self.name = name
        let b = path.bounds
        self.path = path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
    }

    public var isBuiltIn: Bool { id.hasPrefix("builtin.") }
    public var size: CGSize { path.bounds.size }
}

/// The options bar's custom shape settings (Photoshop's gear menu): how a drag sizes the shape.
public enum CustomShapeSizing: String, Codable, CaseIterable, Sendable {
    case unconstrained, definedProportions, definedSize
    public var label: String {
        switch self {
        case .unconstrained: "Unconstrained"
        case .definedProportions: "Defined Proportions"
        case .definedSize: "Defined Size"
        }
    }
}

public enum CustomShapes {
    // MARK: Placing

    /// The box a drag from `a` to `b` (canvas px) gives `shape`: ⇧ or Defined Proportions keep its
    /// proportions, ⌥ draws from the centre, Defined Size ignores the drag's size.
    public static func box(for shape: CustomShape, from a: CGPoint, to b: CGPoint, shift: Bool, option: Bool,
                           sizing: CustomShapeSizing = .unconstrained) -> CGRect {
        let sz = shape.size
        var dx = b.x - a.x, dy = b.y - a.y
        if sizing == .definedSize {
            return CGRect(x: a.x - sz.width / 2, y: a.y - sz.height / 2, width: max(sz.width, 1), height: max(sz.height, 1))
        }
        if shift || sizing == .definedProportions, sz.width > 0, sz.height > 0 {
            let k = max(abs(dx) / sz.width, abs(dy) / sz.height)
            dx = (dx < 0 ? -1 : 1) * sz.width * k
            dy = (dy < 0 ? -1 : 1) * sz.height * k
        }
        let r = option ? CGRect(x: a.x - abs(dx), y: a.y - abs(dy), width: 2 * abs(dx), height: 2 * abs(dy))
                       : CGRect(x: min(a.x, a.x + dx), y: min(a.y, a.y + dy), width: abs(dx), height: abs(dy))
        return CGRect(x: r.minX, y: r.minY, width: max(r.width, 1), height: max(r.height, 1))
    }

    /// `shape`'s path stretched into `rect` (canvas px).
    public static func canvasPath(_ shape: CustomShape, in rect: CGRect) -> VectorPath {
        let sz = shape.size
        let sx = sz.width > 1e-9 ? rect.width / sz.width : 1, sy = sz.height > 1e-9 ? rect.height / sz.height : 1
        return shape.path.applying(CGAffineTransform(scaleX: sx, y: sy).concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }

    /// A shape layer's content for `shape` in `rect` (canvas px): a plain path, unturned.
    public static func content(_ shape: CustomShape, in rect: CGRect, fill: FillContent?, stroke: ShapeStroke?) -> ShapeContent {
        let p = canvasPath(shape, in: rect)
        let b = p.bounds
        var s = ShapeContent(path: p.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY)), live: nil, fill: fill, stroke: stroke,
                             transform: LayerTransform(x: Double(b.midX), y: Double(b.midY)))
        ShapeGeometry.place(&s, contentPoint: CGPoint(x: b.width / 2, y: b.height / 2), at: CGPoint(x: b.midX, y: b.midY))
        return s
    }

    /// Edit ▸ Define Custom Shape…: the path to keep from a layer (a shape layer's outline as it
    /// sits on the canvas, its rotation and scale included) — nil when it has none.
    public static func definable(_ l: DocLayer) -> VectorPath? {
        if case .shape(let s) = l.content, !s.path.isEmpty { return ShapeGeometry.canvasPath(s) }
        return nil
    }

    // MARK: Built-ins

    /// The shapes Photon comes with, in the picker's order.
    public static let builtIns: [CustomShape] = BuiltIn.allCases.map { CustomShape(id: "builtin." + $0.rawValue, name: $0.label, path: $0.path) }

    public enum BuiltIn: String, CaseIterable, Sendable {
        case heart, star, star6, arrowRight, arrowCurved, checkmark, cross, speechBubble, thoughtBubble, lightning,
             crescent, flower, raindrop, leaf, puzzle, frame, badge, tag, banner, sparkle

        public var label: String {
            switch self {
            case .heart: "Heart"
            case .star: "Star"
            case .star6: "Six-Point Star"
            case .arrowRight: "Arrow"
            case .arrowCurved: "Curved Arrow"
            case .checkmark: "Check Mark"
            case .cross: "Cross"
            case .speechBubble: "Speech Bubble"
            case .thoughtBubble: "Thought Bubble"
            case .lightning: "Lightning"
            case .crescent: "Crescent Moon"
            case .flower: "Flower"
            case .raindrop: "Raindrop"
            case .leaf: "Leaf"
            case .puzzle: "Puzzle Piece"
            case .frame: "Square Frame"
            case .badge: "Seal"
            case .tag: "Tag"
            case .banner: "Banner"
            case .sparkle: "Sparkle"
            }
        }

        /// The outline, drawn on a 100 px grid (y down).
        public var path: VectorPath {
            let p = CGMutablePath()
            func poly(_ pts: [(CGFloat, CGFloat)]) {
                p.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
                for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
                p.closeSubpath()
            }
            func starPoints(_ n: Int, _ r: CGFloat, _ ri: CGFloat, c: CGPoint = CGPoint(x: 50, y: 50)) -> [(CGFloat, CGFloat)] {
                (0..<(2 * n)).map { i in
                    let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(n)
                    let rr = i % 2 == 0 ? r : ri
                    return (c.x + rr * cos(a), c.y + rr * sin(a))
                }
            }
            var holes: [CGPath] = []
            switch self {
            case .heart:
                p.move(to: CGPoint(x: 50, y: 92))
                p.addCurve(to: CGPoint(x: 4, y: 34), control1: CGPoint(x: 30, y: 74), control2: CGPoint(x: 4, y: 58))
                p.addCurve(to: CGPoint(x: 50, y: 22), control1: CGPoint(x: 4, y: 8), control2: CGPoint(x: 40, y: 2))
                p.addCurve(to: CGPoint(x: 96, y: 34), control1: CGPoint(x: 60, y: 2), control2: CGPoint(x: 96, y: 8))
                p.addCurve(to: CGPoint(x: 50, y: 92), control1: CGPoint(x: 96, y: 58), control2: CGPoint(x: 70, y: 74))
                p.closeSubpath()
            case .star: poly(starPoints(5, 50, 20))
            case .star6: poly(starPoints(6, 50, 29))
            case .sparkle: poly(starPoints(4, 50, 12))
            case .arrowRight: poly([(0, 35), (58, 35), (58, 12), (100, 50), (58, 88), (58, 65), (0, 65)])
            case .arrowCurved:
                p.move(to: CGPoint(x: 8, y: 92))
                p.addCurve(to: CGPoint(x: 66, y: 26), control1: CGPoint(x: 8, y: 52), control2: CGPoint(x: 30, y: 26))
                p.addLine(to: CGPoint(x: 66, y: 6)); p.addLine(to: CGPoint(x: 98, y: 38)); p.addLine(to: CGPoint(x: 66, y: 70))
                p.addLine(to: CGPoint(x: 66, y: 48))
                p.addCurve(to: CGPoint(x: 28, y: 92), control1: CGPoint(x: 44, y: 48), control2: CGPoint(x: 28, y: 64))
                p.closeSubpath()
            case .checkmark: poly([(4, 54), (18, 40), (38, 60), (84, 12), (98, 26), (38, 88)])
            case .cross: poly([(36, 0), (64, 0), (64, 36), (100, 36), (100, 64), (64, 64), (64, 100), (36, 100), (36, 64), (0, 64), (0, 36), (36, 36)])
            case .speechBubble:
                p.addRoundedRect(in: CGRect(x: 0, y: 0, width: 100, height: 70), cornerWidth: 16, cornerHeight: 16)
                poly([(22, 60), (44, 60), (14, 98)])
            case .thoughtBubble:
                p.addEllipse(in: CGRect(x: 0, y: 0, width: 100, height: 66))
                p.addEllipse(in: CGRect(x: 18, y: 70, width: 16, height: 12))
                p.addEllipse(in: CGRect(x: 6, y: 88, width: 10, height: 8))
            case .lightning: poly([(58, 0), (14, 56), (44, 56), (32, 100), (86, 38), (54, 38), (70, 0)])
            case .crescent:
                p.addEllipse(in: CGRect(x: 0, y: 0, width: 100, height: 100))
                holes.append(CGPath(ellipseIn: CGRect(x: 28, y: -6, width: 92, height: 92), transform: nil))
            case .flower:
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3
                    let c = CGPoint(x: 50 + 27 * cos(a), y: 50 + 27 * sin(a))
                    p.addEllipse(in: CGRect(x: c.x - 23, y: c.y - 23, width: 46, height: 46))
                }
                p.addEllipse(in: CGRect(x: 30, y: 30, width: 40, height: 40))
            case .raindrop:
                p.move(to: CGPoint(x: 50, y: 0))
                p.addCurve(to: CGPoint(x: 86, y: 64), control1: CGPoint(x: 62, y: 22), control2: CGPoint(x: 86, y: 40))
                p.addCurve(to: CGPoint(x: 14, y: 64), control1: CGPoint(x: 86, y: 112), control2: CGPoint(x: 14, y: 112))
                p.addCurve(to: CGPoint(x: 50, y: 0), control1: CGPoint(x: 14, y: 40), control2: CGPoint(x: 38, y: 22))
                p.closeSubpath()
            case .leaf:
                p.move(to: CGPoint(x: 4, y: 96))
                p.addCurve(to: CGPoint(x: 96, y: 4), control1: CGPoint(x: 0, y: 40), control2: CGPoint(x: 40, y: 0))
                p.addCurve(to: CGPoint(x: 4, y: 96), control1: CGPoint(x: 100, y: 60), control2: CGPoint(x: 60, y: 100))
                p.closeSubpath()
            case .puzzle:
                p.move(to: CGPoint(x: 0, y: 20)); p.addLine(to: CGPoint(x: 38, y: 20))
                p.addCurve(to: CGPoint(x: 62, y: 20), control1: CGPoint(x: 26, y: -6), control2: CGPoint(x: 74, y: -6))
                p.addLine(to: CGPoint(x: 80, y: 20)); p.addLine(to: CGPoint(x: 80, y: 42))
                p.addCurve(to: CGPoint(x: 80, y: 66), control1: CGPoint(x: 106, y: 30), control2: CGPoint(x: 106, y: 78))
                p.addLine(to: CGPoint(x: 80, y: 100)); p.addLine(to: CGPoint(x: 0, y: 100)); p.addLine(to: CGPoint(x: 0, y: 66))
                p.addCurve(to: CGPoint(x: 0, y: 42), control1: CGPoint(x: 26, y: 78), control2: CGPoint(x: 26, y: 30))
                p.closeSubpath()
            case .frame:
                p.addRect(CGRect(x: 0, y: 0, width: 100, height: 100))
                holes.append(CGPath(rect: CGRect(x: 14, y: 14, width: 72, height: 72), transform: nil))
            case .badge: poly(starPoints(16, 50, 43))
            case .tag:
                poly([(0, 18), (64, 18), (100, 50), (64, 82), (0, 82)])
                holes.append(CGPath(ellipseIn: CGRect(x: 66, y: 42, width: 16, height: 16), transform: nil))
            case .banner: poly([(0, 20), (100, 20), (84, 50), (100, 80), (0, 80), (16, 50)])
            }
            var subs = TypeLayout.subpaths(of: p)
            for h in holes {
                subs += TypeLayout.subpaths(of: h).map { var s = $0; s.operation = .subtract; return s }
            }
            return VectorPath(subpaths: subs)
        }
    }
}

/// The shapes a picker offers: the built-ins, then the ones defined with Edit ▸ Define Custom
/// Shape…, kept in the presets folder.
public final class CustomShapeLibrary: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()

    public init(folder: URL) { self.folder = folder }

    public static var defaultFolder: URL { DocumentPackage.supportDirectory.appendingPathComponent("Shapes", isDirectory: true) }
    /// The app's library (tests point it elsewhere).
    nonisolated(unsafe) public static var shared = CustomShapeLibrary(folder: defaultFolder)

    private var indexURL: URL { folder.appendingPathComponent("shapes.json") }

    /// Defined shapes, oldest first.
    public var defined: [CustomShape] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<CustomShape>.self, from: data))?.values ?? []
    }

    public var all: [CustomShape] { CustomShapes.builtIns + defined }

    /// By id, then by name (case-insensitive), then by the built-ins' raw names ("heart").
    public func find(_ key: String) -> CustomShape? {
        let k = key.trimmingCharacters(in: .whitespaces)
        let list = all
        return list.first { $0.id == k } ?? list.first { $0.name.caseInsensitiveCompare(k) == .orderedSame }
            ?? list.first { $0.id.caseInsensitiveCompare("builtin." + k.replacingOccurrences(of: "-", with: "")) == .orderedSame }
    }

    private func write(_ list: [CustomShape]) throws {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        try LibraryFile.write(try e.encode(list), to: indexURL, replacing: LossyArray<CustomShape>.self)
    }

    /// Reads, changes and saves the list, one program at a time.
    @discardableResult
    func change<T>(_ body: (inout [CustomShape]) throws -> T) throws -> T {
        try FileLock.hold(indexURL) {
            var list = defined
            let r = try body(&list)
            lock.lock(); defer { lock.unlock() }
            try write(list)
            return r
        }
    }

    /// Edit ▸ Define Custom Shape…: keeps `path` (any space; its bounds move to the origin).
    @discardableResult
    public func add(name: String, path: VectorPath) throws -> CustomShape {
        try FileLock.hold(indexURL) {
            var list = defined
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let s = CustomShape(name: n.isEmpty ? "Shape \(list.count + 1)" : n, path: path)
            list.append(s)
            lock.lock(); defer { lock.unlock() }
            try write(list)
            return s
        }
    }

    public func remove(_ id: String) throws {
        try FileLock.hold(indexURL) {
            let list = defined.filter { $0.id != id }
            lock.lock(); defer { lock.unlock() }
            try write(list)
        }
    }

    public func rename(_ id: String, to name: String) throws {
        try FileLock.hold(indexURL) {
            var list = defined
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].name = name
            lock.lock(); defer { lock.unlock() }
            try write(list)
        }
    }

    /// The name Define Custom Shape suggests ("Shape 1", "Shape 2"…).
    public var nextName: String {
        let names = Set(defined.map(\.name))
        var n = 1
        while names.contains("Shape \(n)") { n += 1 }
        return "Shape \(n)"
    }
}
