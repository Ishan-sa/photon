import CoreGraphics
import Foundation

// Filter ▸ Adaptive Wide Angle: the correction, the constraints drawn on the picture and how they are stored on
// the smart filter. What it does to the picture is in WideAngleSolve.swift, the drawing in WideAngleRender.swift.
//
// Places are fractions of the layer's frame from its top-left corner, on the picture as it was before the
// filter, so the constraints stay on what they were drawn along when the layer is moved or scaled, and when
// another constraint changes the result.

public struct WideAngle: Codable, Equatable, Hashable, Sendable {
    /// What kind of picture it is: the order of the dialog's Correction menu.
    public enum Correction: Int, CaseIterable, Sendable {
        case fisheye = 0, perspective, auto, spherical
        public var label: String {
            switch self {
            case .fisheye: "Fisheye"
            case .perspective: "Perspective"
            case .auto: "Auto"
            case .spherical: "Full Spherical"
            }
        }
    }

    public struct Point: Codable, Equatable, Hashable, Sendable {
        public var x, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
        var isFinite: Bool { x.isFinite && y.isFinite }
    }

    /// How a constraint has to lie in the result.
    public enum Orientation: Codable, Equatable, Hashable, Sendable {
        case free, horizontal, vertical
        /// Degrees clockwise from level.
        case fixed(Double)

        /// The angle it's held at, nil when it may turn.
        public var angle: Double? {
            switch self {
            case .free: nil
            case .horizontal: 0
            case .vertical: 90
            case .fixed(let a): a
            }
        }
        public var word: String {
            switch self {
            case .free: "free"
            case .horizontal: "horizontal"
            case .vertical: "vertical"
            case .fixed(let a): WideAngle.short(a)
            }
        }
    }

    /// The Constraint tool's line: what lies along it becomes straight.
    public struct Line: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var a, b: Point
        public var orientation = Orientation.free
        /// How far its middle was dragged off the curve the lens gives it, square to the line, in frame
        /// half-diagonals: for a lens whose curve isn't quite the one worked out.
        public var bend = 0.0
        public init(_ a: Point, _ b: Point, _ orientation: Orientation = .free, bend: Double = 0) { self.a = a; self.b = b; self.orientation = orientation; self.bend = bend }
    }

    /// The Polygon Constraint tool's shape: something flat, whose sides and inside keep straight lines straight.
    public struct Polygon: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var points: [Point]
        public init(_ points: [Point]) { self.points = points }
    }

    public var lines: [Line] = []
    public var polygons: [Polygon] = []
    /// The Move tool: the result's place in the frame, in frame widths and heights.
    public var moveX = 0.0, moveY = 0.0
    /// The lens profile Auto goes by, resolved for the photo.
    public var profile: LensProfileCorrection?

    public static let most = 200

    public init(lines: [Line] = [], polygons: [Polygon] = [], profile: LensProfileCorrection? = nil) { self.lines = lines; self.polygons = polygons; self.profile = profile }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = ((try? c.decodeIfPresent([Line].self, forKey: .lines)) ?? nil ?? []).filter { $0.a.isFinite && $0.b.isFinite && $0.bend.isFinite }
        polygons = ((try? c.decodeIfPresent([Polygon].self, forKey: .polygons)) ?? nil ?? []).filter { $0.points.count > 2 && $0.points.allSatisfy(\.isFinite) }
        moveX = (try? c.decodeIfPresent(Double.self, forKey: .moveX)) ?? nil ?? 0
        moveY = (try? c.decodeIfPresent(Double.self, forKey: .moveY)) ?? nil ?? 0
        profile = (try? c.decodeIfPresent(LensProfileCorrection.self, forKey: .profile)) ?? nil
    }

    public var isEmpty: Bool { lines.isEmpty && polygons.isEmpty }

    public var summary: String {
        func n(_ c: Int, _ s: String) -> String? { c == 0 ? nil : "\(c) \(s)\(c == 1 ? "" : "s")" }
        let s = [n(lines.count, "constraint"), n(polygons.count, "polygon constraint")].compactMap { $0 }
        return s.isEmpty ? "no constraints" : s.joined(separator: ", ")
    }

    // MARK: key=value

    static func short(_ v: Double) -> String { let r = (v * 100).rounded() / 100; return r == r.rounded() ? String(Int(r)) : String(r) }

    /// `line=x:y:x:y[:horizontal|vertical|<degrees>][:bend=<%>]`, `polygon=x:y:x:y:x:y…` (% of the layer),
    /// `constraints=none` removes them all, `remove-line=<n>`, `remove-polygon=<n>`, `move=x:y` (% of the layer).
    mutating func add(_ key: String, _ value: String) throws {
        func bad(_ s: String) -> SmartFilterParams.BadValue { SmartFilterParams.BadValue("“\(value)”: \(s)") }
        var w = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch key {
        case "constraints":
            guard ["none", "clear"].contains(value.lowercased()) else { throw bad("constraints=none removes every constraint; line= and polygon= add one") }
            lines = []; polygons = []
        case "removeline":
            guard let n = Int(value), lines.indices.contains(n - 1) else { throw bad("there are \(lines.count) line constraints") }
            lines.remove(at: n - 1)
        case "removepolygon":
            guard let n = Int(value), polygons.indices.contains(n - 1) else { throw bad("there are \(polygons.count) polygon constraints") }
            polygons.remove(at: n - 1)
        case "move":
            guard w.count == 2 else { throw bad("move=x:y, % of the layer") }
            moveX = try SmartFilterParams.number(w[0]) / 100; moveY = try SmartFilterParams.number(w[1]) / 100
        case "line":
            let help = "line=x:y:x:y (% of the layer), then :horizontal, :vertical or :<degrees> to hold its direction, and :bend=<%> for its middle"
            var l = Line(Point(0, 0), Point(0, 0))
            if let last = w.last, last.lowercased().hasPrefix("bend=") { l.bend = try SmartFilterParams.number(String(last.dropFirst(5))) / 100; w.removeLast() }
            guard w.count == 4 || w.count == 5 else { throw bad(help) }
            if w.count == 5 {
                switch w[4].lowercased() {
                case "", "free", "unconstrained": break
                case "h", "horizontal": l.orientation = .horizontal
                case "v", "vertical": l.orientation = .vertical
                default: l.orientation = .fixed(try SmartFilterParams.number(w[4]))
                }
            }
            let n = try w.prefix(4).map { try SmartFilterParams.number($0) / 100 }
            l.a = Point(n[0], n[1]); l.b = Point(n[2], n[3])
            guard l.a != l.b else { throw bad("a constraint needs two places") }
            guard lines.count < Self.most else { throw bad("there are \(lines.count) constraints already") }
            lines.append(l)
        case "polygon":
            guard w.count >= 6, w.count % 2 == 0, w.count <= 64 else { throw bad("polygon=x:y:x:y:x:y… (three corners or more, % of the layer)") }
            let n = try w.map { try SmartFilterParams.number($0) / 100 }
            guard polygons.count < Self.most else { throw bad("there are \(polygons.count) polygon constraints already") }
            polygons.append(Polygon(stride(from: 0, to: n.count, by: 2).map { Point(n[$0], n[$0 + 1]) }))
        default: throw bad("Adaptive Wide Angle has no “\(key)”")
        }
    }
    static let words = ["line", "polygon", "constraints", "removeline", "removepolygon", "move"]

    /// The constraints as `add` reads them.
    var words: [String: String] {
        func p(_ v: [Point]) -> String { v.map { Self.short($0.x * 100) + ":" + Self.short($0.y * 100) }.joined(separator: ":") }
        var o: [String: String] = [:]
        if !lines.isEmpty { o["line"] = lines.map { p([$0.a, $0.b]) + ($0.orientation == .free ? "" : ":" + $0.orientation.word) + ($0.bend == 0 ? "" : ":bend=" + Self.short($0.bend * 100)) }.joined(separator: " ") }
        if !polygons.isEmpty { o["polygon"] = polygons.map { p($0.points) }.joined(separator: " ") }
        if moveX != 0 || moveY != 0 { o["move"] = Self.short(moveX * 100) + ":" + Self.short(moveY * 100) }
        return o
    }
}
