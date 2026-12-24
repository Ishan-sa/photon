import Foundation

/// Lightroom's pick flag. Ordered reject < none < pick, the steps ⌘↑ / ⌘↓ move through.
public enum PhotoFlag: String, Codable, CaseIterable, Sendable, Comparable {
    case reject, none, pick

    public var label: String {
        switch self {
        case .pick: "Pick"
        case .none: "Unflagged"
        case .reject: "Rejected"
        }
    }

    private var rank: Int { self == .reject ? 0 : self == .none ? 1 : 2 }
    public static func < (a: PhotoFlag, b: PhotoFlag) -> Bool { a.rank < b.rank }

    /// ⌘↑: rejected → unflagged → pick.
    public var raised: PhotoFlag { self == .reject ? .none : .pick }
    /// ⌘↓: pick → unflagged → rejected.
    public var lowered: PhotoFlag { self == .pick ? .none : .reject }
}

/// Lightroom's colour labels (6–9 set red, yellow, green, blue; purple has no key).
public enum ColorLabel: String, Codable, CaseIterable, Sendable {
    case none, red, yellow, green, blue, purple

    public var label: String { self == .none ? "No Label" : rawValue.capitalized }
    /// The text Lightroom writes to `xmp:Label`.
    public var xmpValue: String? { self == .none ? nil : rawValue.capitalized }

    public init(xmp: String?) {
        let s = (xmp ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        self = ColorLabel(rawValue: s).flatMap { $0 == .none ? nil : $0 } ?? .none
    }
}

/// A photo's (or virtual copy's) library metadata: star rating, pick flag, colour label, keywords,
/// Quick Collection membership, stack and a location set over the photo's own. Kept in the sidecar's own `metadata` object, never in the
/// edit settings, so presets, Copy/Paste Settings, Sync and snapshots never carry it.
public struct LibraryMetadata: Codable, Equatable, Hashable, Sendable {
    public var rating: Int { didSet { rating = Self.clamp(rating) } }
    public var flag: PhotoFlag
    public var label: ColorLabel
    /// Keywords, in the order they were added (no duplicates, case-insensitively).
    public var keywords: [String] { didSet { keywords = Self.cleanKeywords(keywords) } }
    /// In the folder's Quick Collection (B).
    public var quick: Bool
    /// The stack this photo belongs to (⌘G).
    public var stack: PhotoStack?
    /// The location set (or taken away) in Photon; nil: the one in the photo's files, which isn't
    /// copied here (`PhotoLocation.shown`).
    public var location: LocationOverride?
    /// Title, caption, creator and copyright set over the photo's own.
    public var texts = PhotoTexts()
    /// Faces somebody named, drew or took away (Faces.swift). The ones only found are in the library's own list.
    public var faces: [PhotoFace] = []

    public init(rating: Int = 0, flag: PhotoFlag = .none, label: ColorLabel = .none,
                keywords: [String] = [], quick: Bool = false, stack: PhotoStack? = nil, location: LocationOverride? = nil, texts: PhotoTexts = PhotoTexts(), faces: [PhotoFace] = []) {
        self.rating = Self.clamp(rating); self.flag = flag; self.label = label
        self.keywords = Self.cleanKeywords(keywords); self.quick = quick; self.stack = stack; self.location = location; self.texts = texts; self.faces = faces
    }

    public static func clamp(_ r: Int) -> Int { min(max(r, 0), 5) }

    /// Trimmed, empty ones dropped, the first spelling of each kept (case-insensitively).
    public static func cleanKeywords(_ list: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for k in list {
            let t = k.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
        }
        return out
    }

    /// "sunset, beach; Dubai" → ["sunset", "beach", "Dubai"] (Lightroom takes commas; semicolons too).
    public static func parseKeywords(_ text: String) -> [String] {
        cleanKeywords(text.components(separatedBy: CharacterSet(charactersIn: ",;\n")))
    }

    /// This with a change from `old` to `new` made again (or, the two swapped, taken back): only
    /// what that change touched, so anything set since stays.
    public func changed(from old: LibraryMetadata, to new: LibraryMetadata) -> LibraryMetadata {
        var m = self
        if old.rating != new.rating { m.rating = new.rating }
        if old.flag != new.flag { m.flag = new.flag }
        if old.label != new.label { m.label = new.label }
        if old.keywords != new.keywords { m.keywords = new.keywords }
        if old.quick != new.quick { m.quick = new.quick }
        if old.stack != new.stack { m.stack = new.stack }
        if old.location != new.location { m.location = new.location }
        if old.faces != new.faces { m.faces = new.faces }
        for f in PhotoTexts.fields where old.texts[keyPath: f.path] != new.texts[keyPath: f.path] { m.texts[keyPath: f.path] = new.texts[keyPath: f.path] }
        return m
    }

    /// No rating, flag, label, keywords, Quick Collection, stack, location, texts or faces.
    public var isEmpty: Bool { rating == 0 && flag == .none && label == .none && keywords.isEmpty && !quick && stack == nil && location == nil && texts.isEmpty && faces.isEmpty }

    private enum CodingKeys: String, CodingKey { case rating, flag, label, keywords, quick, stack, location, texts, faces }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rating = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .rating)) ?? (try? c.decodeIfPresent(Double.self, forKey: .rating)).map { Int($0) } ?? 0)
        flag = (try? c.decodeIfPresent(PhotoFlag.self, forKey: .flag)) ?? .none
        label = (try? c.decodeIfPresent(ColorLabel.self, forKey: .label)) ?? .none
        keywords = Self.cleanKeywords((try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? [])
        quick = (try? c.decodeIfPresent(Bool.self, forKey: .quick)) ?? false
        stack = (try? c.decodeIfPresent(PhotoStack.self, forKey: .stack)) ?? nil
        location = (try? c.decodeIfPresent(LocationOverride.self, forKey: .location)) ?? nil
        texts = (try? c.decodeIfPresent(PhotoTexts.self, forKey: .texts)) ?? PhotoTexts()
        faces = (try? c.decodeIfPresent(LossyArray<PhotoFace>.self, forKey: .faces))?.values ?? []
    }

    /// The newer fields are only written when set, so older sidecars stay as they were.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rating, forKey: .rating)
        try c.encode(flag, forKey: .flag)
        try c.encode(label, forKey: .label)
        if !keywords.isEmpty { try c.encode(keywords, forKey: .keywords) }
        if quick { try c.encode(quick, forKey: .quick) }
        try c.encodeIfPresent(stack, forKey: .stack)
        try c.encodeIfPresent(location, forKey: .location)
        if !texts.isEmpty { try c.encode(texts, forKey: .texts) }
        if !faces.isEmpty { try c.encode(faces, forKey: .faces) }
    }
}

/// Lightroom's stacks: photos grouped under a top photo, shown as one when collapsed (S).
public struct PhotoStack: Codable, Equatable, Hashable, Sendable {
    public var id: String
    /// The photo shown when the stack is collapsed.
    public var top: Bool
    public var collapsed: Bool

    public init(id: String = UUID().uuidString, top: Bool = false, collapsed: Bool = true) {
        self.id = id; self.top = top; self.collapsed = collapsed
    }

    private enum CodingKeys: String, CodingKey { case id, top, collapsed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        top = (try? c.decodeIfPresent(Bool.self, forKey: .top)) ?? false
        collapsed = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? false
    }
}

/// Stacks over a list of photos in filmstrip order.
public enum StackLayout {
    /// The photos a collapsed stack hides: every member but its top (the first member when none is
    /// marked top). Expanded stacks hide nothing.
    public static func hidden<ID: Hashable>(_ items: [(id: ID, stack: PhotoStack?)]) -> Set<ID> {
        var byStack: [String: [(ID, PhotoStack)]] = [:]
        for (id, s) in items { if let s { byStack[s.id, default: []].append((id, s)) } }
        var out = Set<ID>()
        for (_, members) in byStack where members.count > 1 {
            guard members.contains(where: { $0.1.collapsed }) else { continue }
            let top = members.first(where: { $0.1.top })?.0 ?? members[0].0
            for (id, _) in members where id != top { out.insert(id) }
        }
        return out
    }

    /// Each photo's place in its stack: (1-based position with the top first, count). Photos alone
    /// in a "stack" (the others removed) count as unstacked.
    public static func positions<ID: Hashable>(_ items: [(id: ID, stack: PhotoStack?)]) -> [ID: (index: Int, count: Int)] {
        var byStack: [String: [(ID, PhotoStack)]] = [:]
        for (id, s) in items { if let s { byStack[s.id, default: []].append((id, s)) } }
        var out: [ID: (Int, Int)] = [:]
        for (_, members) in byStack where members.count > 1 {
            let ordered = members.filter { $0.1.top } + members.filter { !$0.1.top }
            for (i, m) in ordered.enumerated() { out[m.0] = (i + 1, ordered.count) }
        }
        return out
    }
}

// MARK: - Edits

/// One library change, as a key, a menu item or photon-cli makes it. Applied to each target photo.
public enum LibraryEdit: Equatable, Sendable {
    case rating(Int)
    case raiseRating, lowerRating
    case flag(PhotoFlag)
    case raiseFlag, lowerFlag
    case togglePick
    case label(ColorLabel)
    /// 6–9: set the label, or clear it when every target already has it (Lightroom toggles).
    case toggleLabel(ColorLabel)
    /// B: add to the Quick Collection, or take out when every target is already in it.
    case toggleQuickCollection
    /// ⌘K: add keywords (kept once each).
    case addKeywords([String])
    /// ⇧⌘K: replace the keywords.
    case setKeywords([String])

    /// The metadata after this change. `all` is every target's metadata, for the toggles.
    public func apply(to m: LibraryMetadata, all: [LibraryMetadata] = []) -> LibraryMetadata {
        var m = m
        switch self {
        case .rating(let r): m.rating = r
        case .raiseRating: m.rating += 1
        case .lowerRating: m.rating -= 1
        case .flag(let f): m.flag = f
        case .raiseFlag: m.flag = m.flag.raised
        case .lowerFlag: m.flag = m.flag.lowered
        case .togglePick: m.flag = m.flag == .pick ? .none : .pick
        case .label(let l): m.label = l
        case .toggleLabel(let l): m.label = (all.isEmpty ? [m] : all).allSatisfy { $0.label == l } ? .none : l
        case .toggleQuickCollection: m.quick = !(all.isEmpty ? [m] : all).allSatisfy(\.quick)
        case .addKeywords(let k): m.keywords += k
        case .setKeywords(let k): m.keywords = k
        }
        return m
    }

    /// What it's called when it's undone ("Undo Rating").
    public var name: String {
        switch self {
        case .rating, .raiseRating, .lowerRating: "Rating"
        case .flag, .raiseFlag, .lowerFlag, .togglePick: "Flag"
        case .label, .toggleLabel: "Color Label"
        case .toggleQuickCollection: "Quick Collection"
        case .addKeywords, .setKeywords: "Keywords"
        }
    }

    /// The change on every target at once (the selected photos): toggles look at all of them.
    public func apply(toAll list: [LibraryMetadata]) -> [LibraryMetadata] {
        list.map { apply(to: $0, all: list) }
    }

    /// Lightroom Classic's key for a change (docs/shortcuts.md): 0–5 rating, ] / [ up and down,
    /// P pick, X reject, U unflag, ` toggle pick, ⌘↑ / ⌘↓ flag up and down, 6–9 red, yellow, green,
    /// blue (top row or keypad). `brushSizing`: [ ] size the brush in use instead; `maskPainting`:
    /// X swaps the mask brush's paint instead. ⇧ (set and move on) is the caller's.
    public static func forKey(_ keyCode: UInt16, command: Bool = false, brushSizing: Bool = false, maskPainting: Bool = false) -> LibraryEdit? {
        if command {
            switch keyCode {
            case 126: return .raiseFlag
            case 125: return .lowerFlag
            default: return nil
            }
        }
        if let n = digit(keyCode) {
            switch n {
            case 0...5: return .rating(n)
            case 6: return .toggleLabel(.red)
            case 7: return .toggleLabel(.yellow)
            case 8: return .toggleLabel(.green)
            default: return .toggleLabel(.blue)
            }
        }
        switch keyCode {
        case 30: return brushSizing ? nil : .raiseRating        // ]
        case 33: return brushSizing ? nil : .lowerRating        // [
        case 35: return .flag(.pick)                             // P
        case 7: return maskPainting ? nil : .flag(.reject)       // X
        case 32: return .flag(.none)                             // U
        case 50: return .togglePick                              // `
        default: return nil
        }
    }

    /// The number on a top-row or keypad digit key.
    static func digit(_ keyCode: UInt16) -> Int? {
        let row: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
        let pad: [UInt16: Int] = [82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]
        return row[keyCode] ?? pad[keyCode]
    }

    /// Changes holding the key repeats (the others fire once per press).
    public var repeats: Bool { [.raiseRating, .lowerRating, .raiseFlag, .lowerFlag].contains(self) }

    /// Lightroom's on-canvas message after the change ("Rating set to 3 stars", "Flag as Pick").
    public func message(result: LibraryMetadata, count: Int) -> String {
        let text: String
        switch self {
        case .rating, .raiseRating, .lowerRating:
            text = result.rating == 0 ? "Rating removed" : "Rating set to \(result.rating) star\(result.rating == 1 ? "" : "s")"
        case .flag, .raiseFlag, .lowerFlag, .togglePick:
            text = switch result.flag {
            case .pick: "Flag as Pick"
            case .reject: "Flag as Rejected"
            case .none: "Flag removed"
            }
        case .label, .toggleLabel:
            text = result.label == .none ? "Color label removed" : "Color label set to \(result.label.label)"
        case .toggleQuickCollection:
            text = result.quick ? "Added to Quick Collection" : "Removed from Quick Collection"
        case .addKeywords(let k):
            text = k.isEmpty ? "No keywords added" : "Keyword\(k.count == 1 ? "" : "s") added: \(k.joined(separator: ", "))"
        case .setKeywords:
            text = result.keywords.isEmpty ? "Keywords removed" : "Keywords set: \(result.keywords.joined(separator: ", "))"
        }
        return count > 1 ? "\(text) (\(count) photos)" : text
    }
}

// MARK: - Filter

/// What kind of file a filmstrip entry is, for the filter's Kind menu.
public enum PhotoKind: String, Codable, CaseIterable, Sendable {
    case raw, jpeg, video, virtualCopy, document

    public var label: String {
        switch self {
        case .raw: "RAW"
        case .jpeg: "JPEG / other"
        case .video: "Video"
        case .virtualCopy: "Virtual Copy"
        case .document: "Document"
        }
    }

    /// A photo's kinds: RAW, JPEG/other or video by its file, plus virtual copy for copies.
    public static func of(_ item: PhotoItem) -> Set<PhotoKind> {
        var k: Set<PhotoKind> = [item.isVideo ? .video : item.isRAW ? .raw : .jpeg]
        if item.isVirtualCopy { k.insert(.virtualCopy) }
        return k
    }
}

public enum RatingOperator: String, Codable, CaseIterable, Sendable {
    case atLeast, atMost, exactly

    public var symbol: String { self == .atLeast ? "≥" : self == .atMost ? "≤" : "=" }

    public func test(_ rating: Int, _ against: Int) -> Bool {
        switch self {
        case .atLeast: rating >= against
        case .atMost: rating <= against
        case .exactly: rating == against
        }
    }
}

/// The Library Filter: flags, rating, colour labels, kind and a file name text. Each criterion left
/// empty matches everything; set ones must all match. Within one criterion any choice matches
/// (picks or unflagged; red or blue).
public struct LibraryFilter: Codable, Equatable, Hashable, Sendable {
    public var flags: Set<PhotoFlag> = []
    public var ratingOperator: RatingOperator = .atLeast
    /// nil = any rating.
    public var rating: Int?
    public var labels: Set<ColorLabel> = []
    public var kinds: Set<PhotoKind> = []
    public var text: String = ""

    public init(flags: Set<PhotoFlag> = [], rating: Int? = nil, ratingOperator: RatingOperator = .atLeast,
                labels: Set<ColorLabel> = [], kinds: Set<PhotoKind> = [], text: String = "") {
        self.flags = flags; self.rating = rating; self.ratingOperator = ratingOperator
        self.labels = labels; self.kinds = kinds; self.text = text
    }

    /// True when any criterion is set.
    public var hasCriteria: Bool {
        !flags.isEmpty || rating != nil || !labels.isEmpty || !kinds.isEmpty || !trimmedText.isEmpty
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func matches(_ m: LibraryMetadata, kinds k: Set<PhotoKind>, names: [String]) -> Bool {
        if !flags.isEmpty, !flags.contains(m.flag) { return false }
        if let r = rating, !ratingOperator.test(m.rating, r) { return false }
        if !labels.isEmpty, !labels.contains(m.label) { return false }
        if !kinds.isEmpty, kinds.isDisjoint(with: k) { return false }
        let t = trimmedText
        if !t.isEmpty, !names.contains(where: { $0.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) { return false }
        return true
    }

    /// A photo (or virtual copy) of the library. `chains`: how keywords nest, for the text to find a
    /// photo by the keywords its own are inside.
    public func matches(_ item: PhotoItem, _ m: LibraryMetadata, keywords chains: KeywordChains = KeywordChains()) -> Bool {
        var names = [item.id.lastPathComponent]
        if let c = item.companion { names.append(c.lastPathComponent) }
        if let l = item.copyLabel { names.append(l) }
        if !trimmedText.isEmpty { names += chains.all(m.keywords) + PhotoTexts.fields.compactMap { m.texts[keyPath: $0.path] } }       // the text also finds keywords and texts (Lightroom's searchable fields)
        return matches(m, kinds: PhotoKind.of(item), names: names)
    }

    /// `>=3`, `≥3`, `<=2`, `=5`, `==0`, `3` (bare = at least, Lightroom's default).
    public static func parseRating(_ s: String) -> (RatingOperator, Int)? {
        var t = s.trimmingCharacters(in: .whitespaces)
        var op = RatingOperator.atLeast
        for (p, o) in [(">=", RatingOperator.atLeast), ("≥", .atLeast), ("<=", .atMost), ("≤", .atMost), ("==", .exactly), ("=", .exactly)]
        where t.hasPrefix(p) {
            op = o; t = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces); break
        }
        guard let n = Int(t), (0...5).contains(n) else { return nil }
        return (op, n)
    }

    /// "≥ 3 stars, Pick, Red" for the CLI and the menu.
    public var summary: String {
        var parts: [String] = []
        if !flags.isEmpty { parts.append(PhotoFlag.allCases.filter(flags.contains).map(\.label).joined(separator: " or ")) }
        if let r = rating { parts.append("\(ratingOperator.symbol) \(r) star\(r == 1 ? "" : "s")") }
        if !labels.isEmpty { parts.append(ColorLabel.allCases.filter(labels.contains).map(\.label).joined(separator: " or ")) }
        if !kinds.isEmpty { parts.append(PhotoKind.allCases.filter(kinds.contains).map(\.label).joined(separator: " or ")) }
        if !trimmedText.isEmpty { parts.append("“\(trimmedText)”") }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }

    private enum CodingKeys: String, CodingKey { case flags, ratingOperator, rating, labels, kinds, text }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flags = Set((try? c.decodeIfPresent(LossyArray<PhotoFlag>.self, forKey: .flags))?.values ?? [])
        ratingOperator = (try? c.decodeIfPresent(RatingOperator.self, forKey: .ratingOperator)) ?? .atLeast
        rating = (try? c.decodeIfPresent(Int.self, forKey: .rating)).flatMap { $0 }.map(LibraryMetadata.clamp)
        labels = Set((try? c.decodeIfPresent(LossyArray<ColorLabel>.self, forKey: .labels))?.values ?? [])
        kinds = Set((try? c.decodeIfPresent(LossyArray<PhotoKind>.self, forKey: .kinds))?.values ?? [])
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(PhotoFlag.allCases.filter(flags.contains), forKey: .flags)
        try c.encode(ratingOperator, forKey: .ratingOperator)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encode(ColorLabel.allCases.filter(labels.contains), forKey: .labels)
        try c.encode(PhotoKind.allCases.filter(kinds.contains), forKey: .kinds)
        try c.encode(text, forKey: .text)
    }
}
