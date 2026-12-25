import Foundation

// Edit ▸ Menus…: which of Compose's menu commands show, and in what colour. A hidden command keeps its
// key; "Show All Menu Items" at the bottom of its menu brings it back for one look.

public enum MenuColor: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, violet, gray
    public var label: String { rawValue.capitalized }
    /// sRGB.
    public var rgb: RGB {
        switch self {
        case .red: RGB(0.90, 0.33, 0.31)
        case .orange: RGB(0.95, 0.60, 0.25)
        case .yellow: RGB(0.93, 0.82, 0.29)
        case .green: RGB(0.42, 0.74, 0.40)
        case .blue: RGB(0.32, 0.60, 0.92)
        case .violet: RGB(0.67, 0.47, 0.86)
        case .gray: RGB(0.60, 0.60, 0.62)
        }
    }
}

public struct MenuLayout: NamedSetValue {
    /// The commands that don't show, by id.
    public var hidden: Set<String> = []
    public var colors: [String: MenuColor] = [:]
    public init(hidden: Set<String> = [], colors: [String: MenuColor] = [:]) { self.hidden = hidden; self.colors = colors }

    public static let defaults = MenuLayout()
    public static func store(in support: URL = DocumentPackage.supportDirectory) -> NamedSetStore<MenuLayout> {
        NamedSetStore(folder: support.appendingPathComponent("Menus", isDirectory: true), defaultName: "Photon Defaults")
    }

    enum CodingKeys: String, CodingKey { case hidden, colors }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        hidden = (try? c.decodeIfPresent(Set<String>.self, forKey: .hidden)) ?? []
        colors = ((try? c.decodeIfPresent([String: String].self, forKey: .colors)) ?? [:]).compactMapValues(MenuColor.init)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(hidden.sorted(), forKey: .hidden)
        try c.encode(colors.mapValues(\.rawValue), forKey: .colors)
    }

    public var checked: MenuLayout {
        func known(_ id: String) -> Bool { PSCommandTable.command(id)?.area == .menus }
        return MenuLayout(hidden: hidden.filter(known), colors: colors.filter { known($0.key) })
    }

    public mutating func show(_ on: Bool, _ ids: [String]) { if on { hidden.subtract(ids) } else { hidden.formUnion(ids) } }
    public mutating func color(_ c: MenuColor?, _ ids: [String]) { for id in ids { colors[id] = c } }

    /// The commands of a menu ("Layer") or a submenu in it (["Layer", "Layer Mask"]).
    public static func commands(in path: [String]) -> [PSCommand] { PSCommandTable.commands(.menus).filter { $0.path.starts(with: path) } }

    /// The ids of a command named by id or menu path ("Edit ▸ Cut", "edit > cut"), or of all in a menu.
    public static func ids(named ref: String) throws -> [String] {
        let r = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = PSCommandTable.command(r), c.area == .menus { return [c.id] }
        func key(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces).lowercased() }
        let parts = r.replacingOccurrences(of: ">", with: "▸").split(separator: "▸").map { key(String($0)) }
        let all = PSCommandTable.commands(.menus)
        let one = all.filter { ($0.path + [$0.title]).map(key) == parts }
        if !one.isEmpty { return one.map(\.id) }
        let menu = all.filter { $0.path.map(key).starts(with: parts) }
        if !parts.isEmpty, !menu.isEmpty { return menu.map(\.id) }
        throw PresetProblem("There's no menu command “\(r)”. Name one by its id or its place, like “Edit ▸ Fill”.")
    }

    public func hides(_ path: [String]) -> Bool { let c = Self.commands(in: path); return !c.isEmpty && c.allSatisfy { hidden.contains($0.id) } }
}
