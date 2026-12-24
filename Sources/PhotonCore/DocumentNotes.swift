import CoreGraphics
import Foundation

// Photoshop's Note and Count tools: remarks pinned to a spot, and numbered markers in groups. Both
// are kept in the document, follow crops, resizes and turns as guides do, and never print or export.

public struct DocNote: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// Canvas px.
    public var x: Double
    public var y: Double
    public var author = ""
    public var text = ""
    public var color = DocNote.yellow
    public static let yellow = RGB(1, 0.93, 0.36)

    public init(_ p: CGPoint, text: String = "", author: String = "", color: RGB = DocNote.yellow) {
        x = p.x; y = p.y; self.text = text; self.author = author; self.color = color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x); y = try c.decode(Double.self, forKey: .y)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? ""
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? DocNote.yellow
    }

    public var point: CGPoint { get { CGPoint(x: x, y: y) } set { x = newValue.x; y = newValue.y } }
}

public struct CountGroup: Codable, Equatable, Identifiable, Sendable {
    public struct Marker: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(_ p: CGPoint) { x = p.x; y = p.y }
        public var point: CGPoint { get { CGPoint(x: x, y: y) } set { x = newValue.x; y = newValue.y } }
    }

    public var id = UUID()
    public var name: String
    public var color = CountGroup.blue
    /// The dot, 1…10, and the number beside it, 8…72 (points on the screen).
    public var markerSize: Double = 2
    public var labelSize: Double = 12
    public var visible = true
    /// In the order they were clicked: the first is 1.
    public var markers: [Marker] = []
    public static let blue = RGB(0.2, 0.65, 1)
    public static let markerSizes = 1.0...10.0, labelSizes = 8.0...72.0

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Count Group"
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? CountGroup.blue
        func size(_ k: CodingKeys, _ r: ClosedRange<Double>, _ d: Double) -> Double { min(max((try? c.decodeIfPresent(Double.self, forKey: k)) ?? d, r.lowerBound), r.upperBound) }
        markerSize = size(.markerSize, Self.markerSizes, 2); labelSize = size(.labelSize, Self.labelSizes, 12)
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? true
        markers = (try? c.decodeIfPresent([Marker].self, forKey: .markers)) ?? []
    }
}

extension PhotonDocument {
    /// The group new markers go in: the one picked last, or the first.
    public var activeCountGroup: CountGroup? { counts.first { $0.id == activeCount } ?? counts.first }

    /// A name no group has yet.
    public var nextCountGroupName: String {
        var n = counts.count + 1
        while counts.contains(where: { $0.name == "Count Group \(n)" }) { n += 1 }
        return "Count Group \(n)"
    }

    @discardableResult public mutating func addCountGroup(_ name: String? = nil) -> UUID {
        var g = CountGroup(name: name ?? nextCountGroupName)
        if let a = activeCountGroup { g.markerSize = a.markerSize; g.labelSize = a.labelSize }
        // a colour of its own, so that groups can be told apart
        let colors = [CountGroup.blue, RGB(1, 0.35, 0.3), RGB(0.3, 0.85, 0.4), RGB(1, 0.75, 0.2), RGB(0.8, 0.45, 1), RGB(0.2, 0.9, 0.9)]
        g.color = colors.first { c in !counts.contains { $0.color == c } } ?? colors[counts.count % colors.count]
        counts.append(g)
        activeCount = g.id
        return g.id
    }

    /// Another marker in the active group (made if there is none).
    public mutating func addCount(at p: CGPoint) {
        let id = activeCountGroup?.id ?? addCountGroup()
        updateCountGroup(id) { $0.markers.append(.init(p)); $0.visible = true }
    }

    public mutating func updateCountGroup(_ id: UUID, _ body: (inout CountGroup) -> Void) {
        if let i = counts.firstIndex(where: { $0.id == id }) { body(&counts[i]) }
    }

    public mutating func deleteCountGroup(_ id: UUID) {
        guard let i = counts.firstIndex(where: { $0.id == id }) else { return }
        counts.remove(at: i)
        if activeCount == id { activeCount = counts.isEmpty ? nil : counts[max(0, i - 1)].id }
    }

    /// Notes and markers put where `map` sends them; the ones it can't place go.
    mutating func moveRemarks(_ map: (CGPoint) -> CGPoint?) {
        notes = notes.compactMap { var n = $0; guard let p = map(n.point) else { return nil }; n.point = p; return n }
        for i in counts.indices { counts[i].markers = counts[i].markers.compactMap { map($0.point).map(CountGroup.Marker.init) } }
    }

    mutating func clearRemarks() { notes = []; counts = []; activeCount = nil; planes = [] }
}
