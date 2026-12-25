import CoreGraphics
import Foundation

/// How Compose's document windows lie side by side (Window ▸ Arrange): columns of panes, each pane with
/// tabs of its own. The ids are the windows', of which a document can have several (New Window).
public struct DocPanes: Equatable, Sendable {
    public struct Pane: Equatable, Sendable, Identifiable {
        public let id: UUID
        /// The tabs, in order, and the one that shows.
        public var tabs: [UUID]
        public var front: UUID?
        /// Its share of the column's height.
        public var weight = 1.0
        public init(_ tabs: [UUID] = [], front: UUID? = nil, id: UUID = UUID()) { self.id = id; self.tabs = tabs; self.front = front ?? tabs.first }
    }
    public struct Column: Equatable, Sendable {
        public var panes: [Pane]
        public var weight = 1.0
        public init(_ panes: [Pane]) { self.panes = panes }
    }

    public enum Arrangement: String, CaseIterable, Sendable {
        case tileVertical, tileHorizontal, twoHorizontal, twoVertical, threeHorizontal, threeVertical, threeStacked, four, six, tile, tabs
        public var label: String {
            switch self {
            case .tileVertical: "Tile All Vertically"
            case .tileHorizontal: "Tile All Horizontally"
            case .twoHorizontal: "2-up Horizontal"
            case .twoVertical: "2-up Vertical"
            case .threeHorizontal: "3-up Horizontal"
            case .threeVertical: "3-up Vertical"
            case .threeStacked: "3-up Stacked"
            case .four: "4-up"
            case .six: "6-up"
            case .tile: "Tile"
            case .tabs: "Consolidate All to Tabs"
            }
        }
        /// The fewest windows it is for.
        public var needs: Int {
            switch self {
            case .tabs: 1
            case .tile, .tileVertical, .tileHorizontal, .twoHorizontal, .twoVertical: 2
            case .threeHorizontal, .threeVertical, .threeStacked: 3
            case .four: 4
            case .six: 6
            }
        }
        /// The panes in each column for `n` windows.
        func rows(_ n: Int) -> [Int] {
            switch self {
            case .tabs: return [1]
            case .tileVertical: return Array(repeating: 1, count: n)
            case .tileHorizontal: return [n]
            case .twoHorizontal: return [2]
            case .twoVertical: return [1, 1]
            case .threeHorizontal: return [3]
            case .threeVertical: return [1, 1, 1]
            case .threeStacked: return [1, 2]
            case .four: return [2, 2]
            case .six: return [2, 2, 2]
            case .tile:
                let columns = Int(Double(n).squareRoot().rounded(.up)), least = n / columns, more = n % columns
                return (0..<columns).map { least + ($0 >= columns - more ? 1 : 0) }
            }
        }
    }

    public private(set) var columns: [Column] = [Column([Pane()])]
    public init() {}

    public var panes: [Pane] { columns.flatMap(\.panes) }
    /// Every window, in the tabs' order.
    public var windows: [UUID] { panes.flatMap(\.tabs) }
    public var isTiled: Bool { panes.count > 1 }
    public func pane(of w: UUID) -> Pane? { panes.first { $0.tabs.contains(w) } }

    private mutating func edit(_ pane: UUID, _ body: (inout Pane) -> Void) {
        for c in columns.indices { if let p = columns[c].panes.firstIndex(where: { $0.id == pane }) { body(&columns[c].panes[p]) } }
    }

    /// Lays all the windows out. The active one comes first; what has no pane of its own goes in the last one's tabs.
    public mutating func arrange(_ a: Arrangement, active: UUID?) {
        var all = windows
        guard all.count >= a.needs else { return }
        if a != .tabs, let active, let i = all.firstIndex(of: active) { all.remove(at: i); all.insert(active, at: 0) }
        let rows = a.rows(all.count), n = rows.reduce(0, +)
        var made = (0..<n).map { i in Pane(i == n - 1 ? Array(all[i...]) : [all[i]]) }
        if n == 1 { made[0].front = active ?? all.first }
        columns = rows.map { k in defer { made.removeFirst(k) }; return Column(Array(made.prefix(k))) }
    }

    /// A new window, in the pane of `beside`, in front of its tabs.
    public mutating func add(_ w: UUID, beside: UUID?) {
        guard !windows.contains(w) else { return }
        let to = beside.flatMap(pane(of:)) ?? panes.last!
        edit(to.id) { p in p.tabs.append(w); p.front = w }
    }

    /// Takes a window out; an empty pane goes, and its neighbours take its room.
    public mutating func remove(_ w: UUID) {
        guard let p = pane(of: w), let i = p.tabs.firstIndex(of: w) else { return }
        edit(p.id) { p in
            p.tabs.remove(at: i)
            if p.front == w { p.front = p.tabs.isEmpty ? nil : p.tabs[min(i, p.tabs.count - 1)] }
        }
        prune()
    }
    private mutating func prune() {
        for c in columns.indices { columns[c].panes.removeAll { $0.tabs.isEmpty } }
        columns.removeAll { $0.panes.isEmpty }
        if columns.isEmpty { columns = [Column([Pane()])] }
    }

    /// Shows a window in its pane.
    public mutating func show(_ w: UUID) { if let p = pane(of: w), p.front != w { edit(p.id) { $0.front = w } } }

    /// A tab dragged into another pane, or along its own: in front of `before`, or at the end.
    public mutating func move(_ w: UUID, to pane: UUID, before: UUID? = nil) {
        guard w != before, panes.contains(where: { $0.id == pane }) else { return }
        if let from = self.pane(of: w), let i = from.tabs.firstIndex(of: w) {
            edit(from.id) { p in
                p.tabs.remove(at: i)
                if p.front == w { p.front = p.tabs.isEmpty ? nil : p.tabs[min(i, p.tabs.count - 1)] }
            }
        }
        edit(pane) { p in p.tabs.insert(w, at: before.flatMap(p.tabs.firstIndex(of:)) ?? p.tabs.count); p.front = w }
        prune()
    }

    // MARK: Places

    public static let gap: CGFloat = 5

    /// Where the panes go in an area, by their ids (top left).
    public func frames(in size: CGSize) -> [UUID: CGRect] {
        var out: [UUID: CGRect] = [:]
        let xs = Self.spans(columns.map(\.weight), size.width)
        for (c, x) in zip(columns, xs) {
            for (p, y) in zip(c.panes, Self.spans(c.panes.map(\.weight), size.height)) { out[p.id] = CGRect(x: x.0, y: y.0, width: x.1, height: y.1) }
        }
        return out
    }
    /// Whole points, with a gap between neighbours: starts and lengths.
    private static func spans(_ w: [Double], _ length: CGFloat) -> [(CGFloat, CGFloat)] {
        let room = max(0, length - gap * CGFloat(w.count - 1)), sum = w.reduce(0, +)
        var at = 0.0
        return w.indices.map { i in
            let a = (room * at / sum).rounded(); at += w[i]
            return (a + gap * CGFloat(i), (room * at / sum).rounded() - a)
        }
    }

    /// The bar after a column (`row` nil), or after a pane in one.
    public struct Divider: Hashable, Sendable {
        public var column: Int, row: Int?
        public init(column: Int, row: Int? = nil) { self.column = column; self.row = row }
    }
    public func dividers(in size: CGSize) -> [(divider: Divider, frame: CGRect)] {
        let f = frames(in: size)
        return columns.indices.flatMap { c -> [(Divider, CGRect)] in
            let boxes = columns[c].panes.compactMap { f[$0.id] }
            var out = boxes.indices.dropLast().map { r in (Divider(column: c, row: r), CGRect(x: boxes[r].minX, y: boxes[r].maxY, width: boxes[r].width, height: Self.gap)) }
            if c < columns.count - 1, let b = boxes.first { out.append((Divider(column: c), CGRect(x: b.maxX, y: 0, width: Self.gap, height: size.height))) }
            return out
        }.map { (divider: $0.0, frame: $0.1) }
    }

    /// Drags a divider: the two beside it share their room anew, neither under `least` points.
    /// `start`: the panes as the drag found them.
    public mutating func drag(_ d: Divider, by delta: CGFloat, from start: DocPanes, in size: CGSize, least: CGFloat = 120) {
        guard start.columns.indices.contains(d.column) else { return }
        func shared(_ w: [Double], _ i: Int, _ length: CGFloat) -> [Double]? {
            guard w.indices.contains(i + 1) else { return nil }
            let room = Double(max(1, length - Self.gap * CGFloat(w.count - 1))), k = w.reduce(0, +) / room, both = w[i] + w[i + 1], low = min(Double(least) * k, both / 2)
            var out = w
            out[i] = min(max(w[i] + Double(delta) * k, low), both - low)
            out[i + 1] = both - out[i]
            return out
        }
        var x = start
        if let r = d.row {
            guard let w = shared(start.columns[d.column].panes.map(\.weight), r, size.height) else { return }
            for i in w.indices { x.columns[d.column].panes[i].weight = w[i] }
        } else {
            guard let w = shared(start.columns.map(\.weight), d.column, size.width) else { return }
            for i in w.indices { x.columns[i].weight = w[i] }
        }
        self = x
    }
}

/// All of Compose's document windows: the panes in the main window, and those floating in windows of their own.
public struct DocWindows: Equatable, Sendable {
    public struct Floating: Equatable, Sendable, Identifiable {
        public let id: UUID
        public var panes: DocPanes
    }
    public private(set) var main = DocPanes()
    public private(set) var floating: [Floating] = []
    public init() {}

    /// The panes of the main window (nil), or of a floating one.
    public subscript(group: UUID?) -> DocPanes {
        get { group.map { g in floating.first { $0.id == g }?.panes ?? DocPanes() } ?? main }
        set {
            guard let group else { main = newValue; return }
            if let i = floating.firstIndex(where: { $0.id == group }) { floating[i].panes = newValue }
        }
    }
    private var groups: [UUID?] { [nil] + floating.map(\.id) }

    /// Every window, the main one's first.
    public var windows: [UUID] { groups.flatMap { self[$0].windows } }
    /// The floating window a document window is in; nil in the main one.
    public func group(of w: UUID) -> UUID? { floating.first { $0.panes.windows.contains(w) }?.id }
    public func pane(of w: UUID) -> DocPanes.Pane? { self[group(of: w)].pane(of: w) }
    /// The tab a pane shows; nil when the pane is gone.
    public func front(of pane: UUID?) -> UUID? { groups.lazy.flatMap { self[$0].panes }.first { $0.id == pane }?.front }
    /// What shows: the front tab of every pane.
    public var shown: [UUID] { groups.flatMap { self[$0].panes.compactMap(\.front) } }

    public mutating func add(_ w: UUID, beside: UUID?) {
        guard !windows.contains(w) else { return }
        self[beside.flatMap(group(of:))].add(w, beside: beside)
    }
    public mutating func remove(_ w: UUID) {
        self[group(of: w)].remove(w)
        prune()
    }
    private mutating func prune() { floating.removeAll { $0.panes.windows.isEmpty } }
    public mutating func show(_ w: UUID) { self[group(of: w)].show(w) }

    /// A tab dragged into a pane of any window.
    public mutating func move(_ w: UUID, to pane: UUID, before: UUID? = nil) {
        guard windows.contains(w), let to = groups.first(where: { g in self[g].panes.contains { $0.id == pane } }) else { return }
        let from = group(of: w)
        if from != to { self[from].remove(w) }
        self[to].move(w, to: pane, before: before)
        prune()
    }

    /// Float in Window. Returns the window it is in then.
    @discardableResult public mutating func float(_ w: UUID) -> UUID? {
        guard windows.contains(w) else { return nil }
        if let g = group(of: w), self[g].windows == [w] { return g }
        remove(w)
        var p = DocPanes()
        p.add(w, beside: nil)
        floating.append(Floating(id: UUID(), panes: p))
        return floating.last?.id
    }
    public mutating func floatAll() { for w in windows { float(w) } }

    /// One of Arrange's layouts, of all the windows in the main one.
    public mutating func arrange(_ a: DocPanes.Arrangement, active: UUID?) {
        guard windows.count >= a.needs else { return }
        for w in floating.flatMap(\.panes.windows) { main.add(w, beside: nil) }
        floating = []
        main.arrange(a, active: active)
    }

    /// Places for `n` floating windows edge to edge in an area (Tile), or one a step below and beside the other (Cascade).
    public static func places(_ n: Int, cascade: Bool, in area: CGRect) -> [CGRect] {
        guard n > 0 else { return [] }
        if cascade {
            let step: CGFloat = 28, fit = max(1, Int(min(area.width, area.height) * 0.35 / step))
            let size = CGSize(width: (area.width * 0.65).rounded(), height: (area.height * 0.65).rounded())
            return (0..<n).map { CGRect(x: area.minX + CGFloat($0 % fit) * step, y: area.minY + CGFloat($0 % fit) * step, width: size.width, height: size.height) }
        }
        var p = DocPanes()
        for _ in 0..<n { p.add(UUID(), beside: nil) }
        if n > 1 { p.arrange(.tile, active: nil) }
        let f = p.frames(in: area.size)
        return p.panes.compactMap { f[$0.id]?.offsetBy(dx: area.minX, dy: area.minY) }
    }
}
