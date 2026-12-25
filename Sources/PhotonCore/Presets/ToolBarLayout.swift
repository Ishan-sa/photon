import Foundation

// Edit ▸ Toolbar…: the tools on Compose's tool bar in their groups, the ones put away in Extra Tools
// (behind the bar's "…"), and the widgets at the bottom. Tools go by their raw value ("rectMarquee").

public enum ToolBarWidget: String, Codable, CaseIterable, Sendable {
    /// The "…" with the Extra Tools.
    case editToolbar
    case colors, quickMask, screenMode
    public var label: String {
        switch self {
        case .editToolbar: "Edit Toolbar and Extra Tools"
        case .colors: "Foreground and Background Colors"
        case .quickMask: "Quick Mask Mode"
        case .screenMode: "Screen Mode"
        }
    }
}

public struct ToolBarLayout: NamedSetValue {
    public enum List: String, Codable, CaseIterable, Sendable {
        case toolbar, extras
        public var label: String { self == .toolbar ? "Toolbar" : "Extra Tools" }
    }
    /// Top to bottom; the first tool of a group is the one it shows until another is picked.
    public var toolbar: [[String]]
    public var extras: [[String]]
    public var widgets: Set<ToolBarWidget>
    /// Disable Shortcuts for Hidden Toolbar Extras.
    public var disablesExtraShortcuts: Bool

    public init(toolbar: [[String]] = ToolBarLayout.allGroups, extras: [[String]] = [], widgets: Set<ToolBarWidget> = Set(ToolBarWidget.allCases), disablesExtraShortcuts: Bool = false) {
        self.toolbar = toolbar; self.extras = extras; self.widgets = widgets; self.disablesExtraShortcuts = disablesExtraShortcuts
    }

    public static let allGroups: [[String]] = PSCommandTable.toolGroups.map { $0.map(\.0) }
    public static let allTools: [String] = allGroups.flatMap { $0 }
    public static func name(_ tool: String) -> String { PSCommandTable.command("tool:" + tool)?.title ?? tool }

    public static let defaults = ToolBarLayout()
    public static func store(in support: URL = DocumentPackage.supportDirectory) -> NamedSetStore<ToolBarLayout> {
        NamedSetStore(folder: support.appendingPathComponent("Toolbar", isDirectory: true), defaultName: "Photon Defaults")
    }

    enum CodingKeys: String, CodingKey { case toolbar, extras, widgets, disablesExtraShortcuts }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        toolbar = try c.decode([[String]].self, forKey: .toolbar)
        extras = (try? c.decodeIfPresent([[String]].self, forKey: .extras)) ?? []
        widgets = Set(((try? c.decodeIfPresent([String].self, forKey: .widgets)) ?? ToolBarWidget.allCases.map(\.rawValue)).compactMap(ToolBarWidget.init))
        disablesExtraShortcuts = (try? c.decodeIfPresent(Bool.self, forKey: .disablesExtraShortcuts)) ?? false
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(toolbar, forKey: .toolbar); try c.encode(extras, forKey: .extras)
        try c.encode(widgets.map(\.rawValue).sorted(), forKey: .widgets); try c.encode(disablesExtraShortcuts, forKey: .disablesExtraShortcuts)
    }

    /// Every tool once. One the file doesn't have (it's from an older Photon) goes with the tools it's
    /// grouped with in Photon's own bar.
    public var checked: ToolBarLayout {
        var seen: Set<String> = [], out = self
        let known = Set(Self.allTools)
        func tidy(_ g: [[String]]) -> [[String]] { g.map { $0.filter { known.contains($0) && seen.insert($0).inserted } }.filter { !$0.isEmpty } }
        out.toolbar = tidy(toolbar)
        out.extras = tidy(extras)
        for t in Self.allTools where !seen.contains(t) {
            let mates = Self.allGroups.first { $0.contains(t) }!
            if let i = out.toolbar.firstIndex(where: { !Set($0).isDisjoint(with: mates) }) { out.toolbar[i].append(t) }
            else if let i = out.extras.firstIndex(where: { !Set($0).isDisjoint(with: mates) }) { out.extras[i].append(t) }
            else { out.toolbar.append([t]) }
        }
        return out
    }

    public subscript(_ l: List) -> [[String]] {
        get { l == .toolbar ? toolbar : extras }
        set { if l == .toolbar { toolbar = newValue } else { extras = newValue } }
    }

    public func place(of tool: String) -> (list: List, group: Int, index: Int)? {
        for l in List.allCases { for (g, tools) in self[l].enumerated() { if let i = tools.firstIndex(of: tool) { return (l, g, i) } } }
        return nil
    }
    public func isExtra(_ tool: String) -> Bool { extras.contains { $0.contains(tool) } }

    /// Whether a line goes above a group: where Photon's own bar changes section between the two.
    public static func section(_ group: [String]) -> Int {
        let g = allGroups.firstIndex { $0.contains(group.first ?? "") } ?? 0
        return [1, 4, 6, 11, 15].filter { $0 <= g }.count
    }

    // MARK: Moving

    private mutating func take(_ tools: [String]) {
        for l in List.allCases { self[l] = self[l].map { $0.filter { !tools.contains($0) } } }
    }
    private mutating func sweep() { for l in List.allCases { self[l].removeAll(where: \.isEmpty) } }

    /// Into a group, in front of its `at`th tool (nil: at the end). The group is known by a tool in it.
    public mutating func move(_ tools: [String], intoGroupOf mate: String, before other: String? = nil) {
        let tools = tools.filter { $0 != mate && Self.allTools.contains($0) }
        guard !tools.isEmpty, other.map({ !tools.contains($0) }) ?? true else { return }
        take(tools)
        guard let p = place(of: mate) else { return }
        self[p.list][p.group].insert(contentsOf: tools, at: other.flatMap { self[p.list][p.group].firstIndex(of: $0) } ?? self[p.list][p.group].count)
        sweep()
    }

    /// To a group of their own in a list, above the group `before` is in (nil: at the end).
    public mutating func move(_ tools: [String], to list: List, before: String? = nil) {
        let tools = tools.filter(Self.allTools.contains)
        guard !tools.isEmpty else { return }
        // where the group in front of which they go is once they're gone, even if they were all of it
        let at = before.flatMap { b in place(of: b).flatMap { $0.list == list ? $0.group : nil } } ?? self[list].count
        take(tools)
        self[list].insert(tools, at: at)
        sweep()
    }

    /// Into one group of their own where the first of them is.
    public mutating func group(_ tools: [String]) {
        let tools = tools.filter(Self.allTools.contains)
        guard let first = tools.first, let p = place(of: first) else { return }
        // below a group that keeps tools above the first one
        let below = self[p.list][p.group].prefix(p.index).contains { !tools.contains($0) }
        let next = self[p.list][(p.group + (below ? 1 : 0))...].joined().first { !tools.contains($0) }
        move(tools, to: p.list, before: next)
    }

    /// To the other list, kept in the groups they were in.
    public mutating func send(_ tools: [String], to list: List) {
        for l in List.allCases where l != list {
            for g in self[l] {
                let go = g.filter(tools.contains)
                guard !go.isEmpty else { continue }
                // back beside the tools they're grouped with, when they're there
                let mates = Self.allGroups.filter { !Set($0).isDisjoint(with: go) }.flatMap { $0 }
                if go.count < g.count || self[list].contains(where: { !Set($0).isDisjoint(with: mates) }), let m = self[list].flatMap({ $0 }).first(where: { mates.contains($0) }) {
                    move(go, intoGroupOf: m)
                } else if list == .toolbar {
                    let order = Self.allGroups.firstIndex { $0.contains(go[0]) } ?? 0
                    let next = self[list].first { x in (Self.allGroups.firstIndex { $0.contains(x[0]) } ?? 0) > order }
                    move(go, to: list, before: next?[0])
                } else { move(go, to: list) }
            }
        }
    }

    /// Clear Tools: every tool to Extra Tools, in its group.
    public mutating func clear() { extras += toolbar; toolbar = [] }

    /// A tool by raw value or name ("Lasso Tool", "lasso").
    public static func tool(named ref: String) throws -> String {
        let r = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let t = allTools.first(where: { $0.lowercased() == r || "tool:" + $0.lowercased() == r || name($0).lowercased() == r || name($0).lowercased() == r + " tool" }) { return t }
        throw PresetProblem("There's no tool “\(ref)”. There are: \(allTools.joined(separator: ", ")).")
    }
}
