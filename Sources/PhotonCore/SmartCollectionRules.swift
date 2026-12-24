import Foundation

// Lightroom Classic's smart collection rules: "Match all / any / none of the following rules",
// rules of a field, an operator and a value, and rule groups nested inside (⌥-click +). Only the
// fields Photon keeps data for are offered.

/// "Match [all / any / none] of the following rules".
public enum SmartMatch: String, Codable, CaseIterable, Sendable {
    case all, any, none
    public var label: String { rawValue }
}

/// What kind of value a field holds: which operators and value controls it gets.
public enum SmartFieldKind: Sendable, Equatable {
    case rating, number, text, multiText, date, bool, choice
}

/// A rule's field, by its name in Lightroom's smart collection rule menu.
public enum SmartField: String, Codable, CaseIterable, Sendable {
    case rating, pickFlag, labelColor, labelText
    case collection, folder
    case fileName, copyName, fileExtension, fileType
    case captureDate, editDate
    case camera, lens, focalLength, shutterSpeed, aperture, iso, flash
    case hasGPS
    case keywords, anyText
    case hasAdjustments, treatment, cropped
    case aspectRatio, width, height, longEdge, shortEdge
    case stack

    public var label: String {
        switch self {
        case .rating: "Rating"
        case .pickFlag: "Pick Flag"
        case .labelColor: "Label Color"
        case .labelText: "Label Text"
        case .collection: "Collection"
        case .folder: "Folder"
        case .fileName: "File Name"
        case .copyName: "Copy Name"
        case .fileExtension: "File Extension"
        case .fileType: "File Type"
        case .captureDate: "Capture Date"
        case .editDate: "Edit Date"
        case .camera: "Camera"
        case .lens: "Lens"
        case .focalLength: "Focal Length"
        case .shutterSpeed: "Shutter Speed"
        case .aperture: "Aperture"
        case .iso: "ISO Speed Rating"
        case .flash: "Flash State"
        case .hasGPS: "GPS Data"
        case .keywords: "Keywords"
        case .anyText: "Any Searchable Text"
        case .hasAdjustments: "Has Adjustments"
        case .treatment: "Treatment"
        case .cropped: "Cropped"
        case .aspectRatio: "Aspect Ratio"
        case .width: "Width"
        case .height: "Height"
        case .longEdge: "Long Edge"
        case .shortEdge: "Short Edge"
        case .stack: "Stack"
        }
    }

    /// The submenu it sits in (nil: the top of the menu), in Lightroom's order.
    public var group: String? {
        switch self {
        case .rating, .pickFlag, .labelColor, .labelText: nil
        case .collection, .folder: "Source"
        case .fileName, .copyName, .fileExtension, .fileType: "File Name / Type"
        case .captureDate, .editDate: "Date"
        case .camera, .lens, .focalLength, .shutterSpeed, .aperture, .iso, .flash: "Camera Info"
        case .hasGPS: "Location"
        case .keywords, .anyText: "Other Metadata"
        case .hasAdjustments, .treatment, .cropped: "Develop"
        case .aspectRatio, .width, .height, .longEdge, .shortEdge: "Size"
        case .stack: "Other"
        }
    }

    /// The submenus, in order.
    public static let groups = ["Source", "File Name / Type", "Date", "Camera Info", "Location", "Other Metadata", "Develop", "Size", "Other"]

    public var kind: SmartFieldKind {
        switch self {
        case .rating: .rating
        case .focalLength, .shutterSpeed, .aperture, .iso, .width, .height, .longEdge, .shortEdge: .number
        case .labelText, .folder, .fileName, .copyName, .fileExtension, .camera, .lens, .anyText: .text
        case .collection, .keywords: .multiText
        case .captureDate, .editDate: .date
        case .hasGPS, .hasAdjustments, .cropped: .bool
        case .pickFlag, .labelColor, .fileType, .treatment, .flash, .aspectRatio, .stack: .choice
        }
    }

    /// The operators Lightroom offers for it, in its order.
    public var operators: [SmartOperator] {
        switch kind {
        case .rating, .number: [.is, .isNot, .greaterThan, .lessThan, .atLeast, .atMost, .inRange]
        case .text:
            [.contains, .containsAll, .containsWords, .doesNotContain, .startsWith, .endsWith]
                + ([.labelText, .copyName, .camera, .lens].contains(self) ? [.isEmpty, .isNotEmpty] : [])
        case .multiText:
            [.contains, .containsAll, .containsWords, .doesNotContain, .startsWith, .endsWith]
                + (self == .keywords ? [.isEmpty, .isNotEmpty] : [])
        case .date: [.is, .isNot, .isAfter, .isBefore, .inLast, .notInLast, .inRange, .isToday]
        case .bool: [.isTrue, .isFalse]
        case .choice: [.is, .isNot]
        }
    }

    /// The values a choice field takes: (stored value, menu title).
    public var choices: [(value: String, title: String)] {
        switch self {
        case .pickFlag: [("flagged", "flagged"), ("unflagged", "unflagged"), ("rejected", "rejected")]
        case .labelColor: ColorLabel.allCases.filter { $0 != .none }.map { ($0.rawValue, $0.label.lowercased()) } + [("none", "none")]
        case .fileType: SmartFileType.allCases.map { ($0.rawValue, $0.label) }
        case .treatment: [("color", "Color"), ("blackAndWhite", "Black & White")]
        case .flash: [("fired", "Fired"), ("notFired", "Did not fire")]
        case .aspectRatio: [("portrait", "portrait"), ("landscape", "landscape"), ("square", "square")]
        case .stack: [("top", "top of a stack"), ("inStack", "in a stack"), ("none", "not in a stack")]
        default: []
        }
    }

    /// The unit after a number field's value ("mm", "sec").
    public var unitLabel: String? {
        switch self {
        case .focalLength: "mm"
        case .shutterSpeed: "sec"
        case .width, .height, .longEdge, .shortEdge: "px"
        default: nil
        }
    }

    /// The rule a new row of this field starts with.
    public var defaultRule: SmartRule {
        switch kind {
        case .rating: SmartRule(self, .atLeast, "3")
        case .number: SmartRule(self, .atLeast, self == .shutterSpeed ? "1/60" : self == .aperture ? "4" : self == .iso ? "800" : self == .focalLength ? "50" : "2000")
        case .text, .multiText: SmartRule(self, .contains, "")
        case .date: SmartRule(self, .inLast, "1", unit: .months)
        case .bool: SmartRule(self, .isTrue)
        case .choice: SmartRule(self, .is, choices.first?.value ?? "")
        }
    }

    /// Whether reading the field needs the photo's EXIF, or its edit settings.
    var needsEXIF: Bool {
        [.captureDate, .camera, .lens, .focalLength, .shutterSpeed, .aperture, .iso, .flash, .hasGPS, .anyText,
         .aspectRatio, .width, .height, .longEdge, .shortEdge].contains(self)
    }
    var needsDevelop: Bool { [.hasAdjustments, .treatment, .cropped].contains(self) }
}

/// The file types Lightroom's File Type rule names.
public enum SmartFileType: String, CaseIterable, Sendable {
    case raw, dng, jpeg, tiff, psd, png, heif, video, other

    public var label: String {
        switch self {
        case .raw: "Raw"
        case .dng: "Digital Negative (DNG)"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .psd: "Photoshop Document (PSD)"
        case .png: "PNG"
        case .heif: "HEIF"
        case .video: "Video"
        case .other: "Other"
        }
    }

    public static func of(_ url: URL) -> SmartFileType {
        let e = url.pathExtension.lowercased()
        switch e {
        case "dng": return .dng
        case "jpg", "jpeg": return .jpeg
        case "tif", "tiff": return .tiff
        case "psd", "psb": return .psd
        case "png": return .png
        case "heic", "heif", "hif": return .heif
        default: return PhotoScanner.rawExtensions.contains(e) ? .raw : PhotoScanner.videoExtensions.contains(e) ? .video : .other
        }
    }
}

public enum SmartOperator: String, Codable, CaseIterable, Sendable {
    case `is`, isNot, greaterThan, lessThan, atLeast, atMost, inRange
    case contains, containsAll, containsWords, doesNotContain, startsWith, endsWith, isEmpty, isNotEmpty
    case isTrue, isFalse
    case isAfter, isBefore, inLast, notInLast, isToday

    /// The operator's words in the rule (keywords are plural: "are empty").
    public func label(for field: SmartField? = nil) -> String {
        let plural = field == .keywords
        switch self {
        case .is: return "is"
        case .isNot: return "is not"
        case .greaterThan: return "is greater than"
        case .lessThan: return "is less than"
        case .atLeast: return "is greater than or equal to"
        case .atMost: return "is less than or equal to"
        case .inRange: return "is in the range"
        case .contains: return "contains"
        case .containsAll: return "contains all"
        case .containsWords: return "contains words"
        case .doesNotContain: return "doesn't contain"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        case .isEmpty: return plural ? "are empty" : "is empty"
        case .isNotEmpty: return plural ? "aren't empty" : "isn't empty"
        case .isTrue: return "is true"
        case .isFalse: return "is false"
        case .isAfter: return "is after"
        case .isBefore: return "is before"
        case .inLast: return "is in the last"
        case .notInLast: return "is not in the last"
        case .isToday: return "is today"
        }
    }

    /// How many values the rule row shows.
    public var valueCount: Int {
        switch self {
        case .inRange: 2
        case .isEmpty, .isNotEmpty, .isTrue, .isFalse, .isToday: 0
        default: 1
        }
    }
}

/// "is in the last 3 [days]".
public enum SmartDateUnit: String, Codable, CaseIterable, Sendable {
    case hours, days, weeks, months, years
    public var label: String { rawValue }
    var component: Calendar.Component {
        switch self {
        case .hours: .hour
        case .days: .day
        case .weeks: .weekOfYear
        case .months: .month
        case .years: .year
        }
    }
}

/// One rule: field, operator, value (a second one for "is in the range"; a unit for "in the last").
/// Values are kept as text: numbers ("5", "1/250", "f/4"), dates ("2024-05-01"), words, choice values.
public struct SmartRule: Codable, Equatable, Hashable, Sendable {
    public var field: SmartField
    public var op: SmartOperator
    public var value: String
    public var value2: String
    public var unit: SmartDateUnit

    public init(_ field: SmartField, _ op: SmartOperator, _ value: String = "", _ value2: String = "", unit: SmartDateUnit = .days) {
        self.field = field; self.op = op; self.value = value; self.value2 = value2; self.unit = unit
    }

    private enum CodingKeys: String, CodingKey { case field, op = "operator", value, value2, unit }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decode(SmartField.self, forKey: .field)
        op = try c.decode(SmartOperator.self, forKey: .op)
        func text(_ k: CodingKeys) -> String {
            if let s = try? c.decodeIfPresent(String.self, forKey: k) { return s }
            if let n = try? c.decodeIfPresent(Double.self, forKey: k) { return n == n.rounded() ? String(Int(n)) : String(n) }
            if let b = try? c.decodeIfPresent(Bool.self, forKey: k) { return b ? "true" : "false" }
            return ""
        }
        value = text(.value); value2 = text(.value2)
        unit = (try? c.decodeIfPresent(SmartDateUnit.self, forKey: .unit)) ?? .days
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(field, forKey: .field)
        try c.encode(op, forKey: .op)
        if op.valueCount > 0 { try c.encode(value, forKey: .value) }
        if op == .inRange { try c.encode(value2, forKey: .value2) }
        if op == .inLast || op == .notInLast { try c.encode(unit, forKey: .unit) }
    }

    /// "Rating is greater than or equal to 3", as the rule reads in the dialog.
    public var summary: String {
        var s = "\(field.label) \(op.label(for: field))"
        func shown(_ v: String) -> String { field.choices.first { $0.value == v }?.title ?? v }
        switch op.valueCount {
        case 2: s += " \(shown(value)) to \(shown(value2))"
        case 1: s += " " + shown(value) + (op == .inLast || op == .notInLast ? " \(unit.label)" : field.unitLabel.map { " " + $0 } ?? "")
        default: break
        }
        return s
    }
}

/// A rule or a nested group of rules.
public indirect enum SmartRuleItem: Codable, Equatable, Hashable, Sendable {
    case rule(SmartRule)
    case group(SmartRuleGroup)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Probe.self)
        if c.contains(.match) || c.contains(.rules) { self = .group(try SmartRuleGroup(from: decoder)) }
        else { self = .rule(try SmartRule(from: decoder)) }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .rule(let r): try r.encode(to: encoder)
        case .group(let g): try g.encode(to: encoder)
        }
    }

    private enum Probe: String, CodingKey { case match, rules }
}

/// "Match [all] of the following rules:" and the rules (rules and nested groups).
public struct SmartRuleGroup: Codable, Equatable, Hashable, Sendable {
    public var match: SmartMatch
    public var items: [SmartRuleItem]

    public init(match: SmartMatch = .all, _ items: [SmartRuleItem] = []) { self.match = match; self.items = items }
    public init(match: SmartMatch = .all, rules: [SmartRule]) { self.init(match: match, rules.map { .rule($0) }) }

    private enum CodingKeys: String, CodingKey { case match, items = "rules" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        match = (try? c.decodeIfPresent(SmartMatch.self, forKey: .match)) ?? .all
        items = try c.decodeIfPresent([SmartRuleItem].self, forKey: .items) ?? []
    }

    /// Every rule, nested ones included.
    public var allRules: [SmartRule] {
        items.flatMap { item -> [SmartRule] in
            switch item {
            case .rule(let r): [r]
            case .group(let g): g.allRules
            }
        }
    }

    /// What reading the photos for these rules takes.
    public var needs: SmartNeeds {
        var n: SmartNeeds = []
        for r in allRules {
            if r.field.needsEXIF { n.insert(.exif) }
            if r.field.needsDevelop { n.insert(.develop) }
        }
        return n
    }

    /// "Rating is 5; Label Color is red", nested groups in brackets.
    public var summary: String {
        let parts = items.map { item -> String in
            switch item {
            case .rule(let r): r.summary
            case .group(let g): "\(g.match.label) of (\(g.summary))"
            }
        }
        return parts.joined(separator: "; ")
    }
}

/// What has to be read from a photo to test the rules.
public struct SmartNeeds: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Capture date, camera, lens, exposure, size, GPS, flash.
    public static let exif = SmartNeeds(rawValue: 1)
    /// The edit settings: Has Adjustments, Treatment, Cropped.
    public static let develop = SmartNeeds(rawValue: 2)
}

// MARK: - Facts

/// What the rules test about one photo (or virtual copy).
public struct SmartPhotoFacts: Sendable, Equatable {
    public var id: URL
    public var master: URL
    public var companion: URL?
    public var copyIndex: Int?
    public var metadata: LibraryMetadata
    /// EXIF (nil when not read: the rules didn't need it).
    public var info: PhotoInfo?
    public var hasAdjustments = false
    public var cropped = false
    public var monochrome = false
    /// When the photo's sidecar (edits and library marks) was last saved.
    public var editDate: Date?
    /// The regular collections it's in (their names).
    public var collections: [String] = []

    public init(id: URL, master: URL, companion: URL? = nil, copyIndex: Int? = nil, metadata: LibraryMetadata = LibraryMetadata(),
                info: PhotoInfo? = nil, hasAdjustments: Bool = false, cropped: Bool = false, monochrome: Bool = false,
                editDate: Date? = nil, collections: [String] = []) {
        self.id = id; self.master = master; self.companion = companion; self.copyIndex = copyIndex; self.metadata = metadata
        self.info = info; self.hasAdjustments = hasAdjustments; self.cropped = cropped; self.monochrome = monochrome
        self.editDate = editDate; self.collections = collections
    }

    public init(_ item: PhotoItem, metadata: LibraryMetadata = LibraryMetadata()) {
        self.init(id: item.id, master: item.master, companion: item.companion, copyIndex: item.copyIndex, metadata: metadata)
    }

    /// The edit settings' part of the facts.
    public mutating func setDevelop(_ s: EditSettings) {
        hasAdjustments = !s.isDefault
        cropped = !s.crop.isFull
        monochrome = s.light.isMonochrome
    }
}

/// When the rules are tested ("in the last 2 days" counts back from `now`), and how keywords nest
/// ("Keywords contains Places" finds a photo that only has Dubai, inside Places).
public struct SmartContext: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var keywords: KeywordChains
    public init(now: Date = Date(), calendar: Calendar = .current, keywords: KeywordChains = KeywordChains()) {
        self.now = now; self.calendar = calendar; self.keywords = keywords
    }
}

// MARK: - Evaluation

extension SmartRuleGroup {
    /// Whether the photo matches: all / any / none of the rules (an empty group matches everything).
    public func matches(_ f: SmartPhotoFacts, _ ctx: SmartContext = SmartContext()) -> Bool {
        guard !items.isEmpty else { return true }
        func test(_ item: SmartRuleItem) -> Bool {
            switch item {
            case .rule(let r): r.matches(f, ctx)
            case .group(let g): g.matches(f, ctx)
            }
        }
        switch match {
        case .all: return items.allSatisfy(test)
        case .any: return items.contains(where: test)
        case .none: return !items.contains(where: test)
        }
    }

    /// The photos that match, in their order.
    public func filter(_ facts: [SmartPhotoFacts], _ ctx: SmartContext = SmartContext()) -> [SmartPhotoFacts] {
        facts.filter { matches($0, ctx) }
    }
}

extension SmartRule {
    public func matches(_ f: SmartPhotoFacts, _ ctx: SmartContext = SmartContext()) -> Bool {
        switch field {
        case .rating: return number(Double(f.metadata.rating))
        case .pickFlag:
            let v = f.metadata.flag == .pick ? "flagged" : f.metadata.flag == .reject ? "rejected" : "unflagged"
            return choice(v)
        case .labelColor: return choice(f.metadata.label.rawValue)
        case .labelText: return text([f.metadata.label.xmpValue ?? ""])
        case .collection: return text(f.collections)
        case .folder: return text([f.master.deletingLastPathComponent().path])
        case .fileName: return text([f.master.lastPathComponent] + (f.companion.map { [$0.lastPathComponent] } ?? []))
        case .copyName: return text([f.copyIndex.map { "Copy \($0)" } ?? ""])
        case .fileExtension: return text([f.master.pathExtension] + (f.companion.map { [$0.pathExtension] } ?? []))
        case .fileType: return choice(SmartFileType.of(f.master).rawValue)
        case .captureDate: return date(f.info?.captureDate, ctx)
        case .editDate: return date(f.editDate, ctx)
        case .camera: return text([f.info?.camera ?? ""])
        case .lens: return text([f.info?.lens ?? ""])
        case .focalLength: return number(f.info?.focalLength)
        case .shutterSpeed: return number(f.info?.exposureTime)
        case .aperture: return number(f.info?.fNumber)
        case .iso: return number(f.info?.iso.map(Double.init))
        case .flash: return choice(f.info?.flashFired.map { $0 ? "fired" : "notFired" })
        case .hasGPS: return bool(f.metadata.location.map { $0 != .removed } ?? f.info?.hasGPS ?? false)
        case .keywords: return text(ctx.keywords.all(f.metadata.keywords))
        case .anyText:
            var all = [f.master.lastPathComponent, f.master.deletingLastPathComponent().lastPathComponent]
            if let c = f.companion { all.append(c.lastPathComponent) }
            if let n = f.copyIndex { all.append("Copy \(n)") }
            all += ctx.keywords.all(f.metadata.keywords) + f.collections
            all += [f.metadata.label.xmpValue, f.info?.camera, f.info?.lens].compactMap { $0 }
            return text(all)
        case .hasAdjustments: return bool(f.hasAdjustments)
        case .treatment: return choice(f.monochrome ? "blackAndWhite" : "color")
        case .cropped: return bool(f.cropped)
        case .aspectRatio:
            guard let s = f.info?.pixelSize, s.width > 0, s.height > 0 else { return choice(nil) }
            let r = s.width / s.height
            return choice(abs(r - 1) < 0.01 ? "square" : r > 1 ? "landscape" : "portrait")
        case .width: return number(f.info?.pixelSize.map { Double($0.width) })
        case .height: return number(f.info?.pixelSize.map { Double($0.height) })
        case .longEdge: return number(f.info?.pixelSize.map { Double(max($0.width, $0.height)) })
        case .shortEdge: return number(f.info?.pixelSize.map { Double(min($0.width, $0.height)) })
        case .stack:
            let s = f.metadata.stack
            switch value {
            case "top": return op == .isNot ? s?.top != true : s?.top == true
            case "inStack": return op == .isNot ? s == nil : s != nil
            default: return op == .isNot ? s != nil : s == nil
            }
        }
    }

    // MARK: by kind

    private func choice(_ v: String?) -> Bool {
        switch op {
        case .is: return v == value
        case .isNot: return v != value
        default: return false
        }
    }

    private func bool(_ v: Bool) -> Bool { op == .isTrue ? v : op == .isFalse ? !v : false }

    private func number(_ v: Double?) -> Bool {
        guard let v else { return op == .isNot }
        guard let a = Self.parseNumber(value, field: field) else { return false }
        // shutter speeds and apertures are rounded in EXIF (1/250 is 0.004, f/2.8 may be 2.83)
        let slack = field == .shutterSpeed || field == .aperture ? 0.01 : 0
        func eq(_ x: Double, _ y: Double) -> Bool { abs(x - y) <= max(1e-6, slack * max(abs(x), abs(y))) }
        switch op {
        case .is: return eq(v, a)
        case .isNot: return !eq(v, a)
        case .greaterThan: return v > a && !eq(v, a)
        case .lessThan: return v < a && !eq(v, a)
        case .atLeast: return v >= a || eq(v, a)
        case .atMost: return v <= a || eq(v, a)
        case .inRange:
            guard let b = Self.parseNumber(value2, field: field) else { return false }
            let lo = min(a, b), hi = max(a, b)
            return (v >= lo || eq(v, lo)) && (v <= hi || eq(v, hi))
        default: return false
        }
    }

    /// "1/250", "0.5 sec", "f/4", "50 mm", "3".
    public static func parseNumber(_ s: String, field: SmartField? = nil) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces).lowercased()
        for suffix in ["stars", "star", "sec", "mm", "px", "s"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces); break
        }
        if t.hasPrefix("f/") { t = String(t.dropFirst(2)) } else if t.hasPrefix("iso") { t = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
        if let slash = t.firstIndex(of: "/") {
            guard let n = Double(t[..<slash].trimmingCharacters(in: .whitespaces)), let d = Double(t[t.index(after: slash)...].trimmingCharacters(in: .whitespaces)), d != 0 else { return nil }
            return n / d
        }
        return Double(t)
    }

    private func text(_ values: [String]) -> Bool {
        let vals = values.map(Self.fold).filter { !$0.isEmpty }
        switch op {
        case .isEmpty: return vals.isEmpty
        case .isNotEmpty: return !vals.isEmpty
        default: break
        }
        let whole = Self.fold(value.trimmingCharacters(in: .whitespaces))
        let words = whole.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        switch op {
        case .contains: return !words.isEmpty && words.contains { w in vals.contains { $0.contains(w) } }
        case .containsAll: return !words.isEmpty && words.allSatisfy { w in vals.contains { $0.contains(w) } }
        case .containsWords:
            let tokens = Set(vals.flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) })
            let wanted = words.flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
            return !wanted.isEmpty && wanted.allSatisfy(tokens.contains)
        case .doesNotContain: return !words.contains { w in vals.contains { $0.contains(w) } }
        case .startsWith: return !whole.isEmpty && vals.contains { $0.hasPrefix(whole) }
        case .endsWith: return !whole.isEmpty && vals.contains { $0.hasSuffix(whole) }
        default: return false
        }
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    private func date(_ d: Date?, _ ctx: SmartContext) -> Bool {
        let cal = ctx.calendar
        guard let d else { return op == .isNot }
        switch op {
        case .isToday: return cal.isDate(d, inSameDayAs: ctx.now)
        case .inLast, .notInLast:
            guard let n = Int(value.trimmingCharacters(in: .whitespaces)), let from = cal.date(byAdding: unit.component, value: -n, to: ctx.now) else { return false }
            let within = d >= from && d <= ctx.now
            return op == .inLast ? within : d < from
        default: break
        }
        guard let day = Self.parseDate(value, calendar: cal) else { return false }
        let start = cal.startOfDay(for: day)
        let next = cal.date(byAdding: .day, value: 1, to: start)!
        switch op {
        case .is: return d >= start && d < next
        case .isNot: return !(d >= start && d < next)
        case .isAfter: return d >= next
        case .isBefore: return d < start
        case .inRange:
            guard let day2 = Self.parseDate(value2, calendar: cal) else { return false }
            let a = min(start, cal.startOfDay(for: day2)), b = cal.date(byAdding: .day, value: 1, to: max(start, cal.startOfDay(for: day2)))!
            return d >= a && d < b
        default: return false
        }
    }

    /// "2024-05-01" (also 2024/05/01 and 2024:05:01) in the calendar's time zone.
    public static func parseDate(_ s: String, calendar: Calendar = .current) -> Date? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(whereSeparator: { "-/:. ".contains($0) }).compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
        guard (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return calendar.date(from: c)
    }

    /// Today as a rule value ("2026-12-21").
    public static func dateString(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }
}
