import Foundation

/// Window ▸ Measurement Log: what Record Measurements measured, from every document, with the data points
/// that are chosen and the scale presets.
public struct MeasurementSheet: Codable, Equatable, Sendable {
    public var rows: [MeasurementRow] = []
    /// The next "Measurement n".
    public var next = 1
    /// The data points turned off, by source.
    public var off: [String: [DataPoint]] = [:]
    public var presets: [ScalePreset] = []

    public struct ScalePreset: Codable, Equatable, Sendable {
        public var name: String, scale: MeasurementScale
        public init(name: String, scale: MeasurementScale) { self.name = name; self.scale = scale }
    }

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = (try? c.decodeIfPresent(LossyArray<MeasurementRow>.self, forKey: .rows))?.values ?? []
        next = max(1, (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? 1)
        off = (try? c.decodeIfPresent([String: [DataPoint]].self, forKey: .off)) ?? [:]
        presets = (try? c.decodeIfPresent(LossyArray<ScalePreset>.self, forKey: .presets))?.values ?? []
    }

    public func points(_ s: MeasurementSource) -> Set<DataPoint> { Set(s.points).subtracting(off[s.rawValue] ?? []) }
    public mutating func setPoints(_ p: Set<DataPoint>, for s: MeasurementSource) { off[s.rawValue] = s.points.filter { !p.contains($0) } }

    /// The columns after Label: what the rows have, or while there are none what a measurement would.
    public var columns: [DataPoint] {
        if rows.isEmpty { let p = MeasurementSource.allCases.reduce(into: Set<DataPoint>()) { $0.formUnion(points($1)) }; return DataPoint.allCases.filter(p.contains) }
        return DataPoint.allCases.filter { p in rows.contains { $0.has(p) } }
    }

    /// Adds a measurement's rows, which it gives back.
    @discardableResult
    public mutating func record(_ what: Measuring.What, document: String, scale: MeasurementScale, date: Date = Date()) -> [MeasurementRow] {
        if rows.isEmpty { next = 1 }
        let r = Measuring.rows(what, number: next, document: document, scale: scale, points: points(what.source), date: date)
        rows += r; next += 1
        return r
    }

    public func sorted(by p: DataPoint?, ascending: Bool) -> [MeasurementRow] {
        rows.enumerated().sorted { a, b in
            if MeasurementRow.before(a.element, b.element, p, ascending: ascending) { return true }
            return !MeasurementRow.before(b.element, a.element, p, ascending: ascending) && a.offset < b.offset
        }.map(\.element)
    }

    /// Tab-delimited text: the columns' names, then a line for each row.
    public static func text(_ rows: [MeasurementRow], columns: [DataPoint]) -> String {
        func cell(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\t", with: " ") }
        return ([["Label"] + columns.map(\.label)] + rows.map { r in [r.label] + columns.map(r.text) }).map { $0.map(cell).joined(separator: "\t") + "\n" }.joined()
    }

    /// Export: Unicode text (UTF-16), which spreadsheets open in columns.
    public static func export(_ rows: [MeasurementRow], columns: [DataPoint], to url: URL) throws {
        guard !rows.isEmpty else { throw DocExporter.Failure("The Measurement Log is empty.") }
        try (Data([0xFF, 0xFE]) + (text(rows, columns: columns).data(using: .utf16LittleEndian) ?? Data())).write(to: url, options: .atomic)
    }
}

/// The user's log, shared by the app, photon-cli and photon-mcp.
public final class MeasurementLog: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("MeasurementLog.json") }
    nonisolated(unsafe) public static var shared = MeasurementLog(file: defaultFile)

    public var sheet: MeasurementSheet {
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(MeasurementSheet.self, from: d) else { return MeasurementSheet() }
        return s
    }

    /// Reads, changes and saves the log, one program at a time.
    @discardableResult
    public func change<T>(_ body: (inout MeasurementSheet) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var s = sheet
            let r = try body(&s)
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
            try LibraryFile.write(try e.encode(s), to: file, replacing: MeasurementSheet.self)
            return r
        }
    }
}

/// Image ▸ Analysis ▸ Place Scale Marker: a line as long as so many units, with its length written by it, as
/// a group of two layers at the bottom left.
public struct ScaleMarker: Codable, Equatable, Sendable {
    /// In the scale's units.
    public var length = 1.0
    public var font = "Helvetica"
    public var fontSize = 12.0
    public var displayText = true
    /// The text over the line, or under it.
    public var textOnTop = false
    public var white = false
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = ScaleMarker()
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        length = v(.length, d.length); font = v(.font, d.font); fontSize = v(.fontSize, d.fontSize)
        displayText = v(.displayText, d.displayText); textOnTop = v(.textOnTop, d.textOnTop); white = v(.white, d.white)
    }

    public static let groupName = "Measurement Scale Marker"
    public static func markers(in d: PhotonDocument) -> [UUID] { d.layers.filter { $0.isGroup && $0.name == groupName }.map(\.id) }

    /// The line's length in the document's pixels.
    public func pixels(_ d: PhotonDocument) -> Double { length * d.scale.factor }

    public func problem(_ d: PhotonDocument) -> String? {
        if d.canvas.isFlat { return VariableError.mode(d.canvas.modeLabel).localizedDescription }
        guard length.isFinite, length > 0 else { return "The length is a number over 0." }
        guard fontSize.isFinite, (1...1000).contains(fontSize) else { return "The font size is 1 to 1000 pt." }
        let p = pixels(d)
        if p < 1 { return "\(caption(d)) is less than a pixel at this scale." }
        if p > Double(d.canvas.width) { return "\(caption(d)) is \(Int(p.rounded())) pixels, wider than the document (\(d.canvas.width))." }
        return nil
    }
    func caption(_ d: PhotonDocument) -> String { "\(MeasurementScale.plain(length)) \(d.scale.units)" }

    /// Places it on top of the layers; `replacing`: the markers there go. Gives back the group.
    @discardableResult
    public func place(in d: inout PhotonDocument, replacing: Bool = false) throws -> UUID {
        if let p = problem(d) { throw DocExporter.Failure(p) }
        if replacing { let old = Set(Self.markers(in: d)); d.layers.removeAll { old.contains($0.id) } }
        let c = d.canvas, W = Double(c.width), H = Double(c.height), long = pixels(d), ink = white ? RGB.white : RGB(0, 0, 0)
        let em = fontSize * c.ppi / 72, thick = max(2, (displayText ? em / 6 : min(W, H) / 100).rounded())
        let margin = max(4, (min(W, H) * 0.03).rounded())
        var parts: [DocLayer] = [], high = 0.0, wide = long
        var words: (TextContent, CGSize)?
        if displayText {
            var r = TextRun(caption(d)); r.font = font; r.size = fontSize; r.color = ink
            let t = TextContent(runs: [r], transform: LayerTransform(x: 0, y: 0)), s = TypeLayout.cached(t, ppi: c.ppi).size
            words = (t, s); high = s.height; wide = max(long, s.width)
        }
        // the line and the text are centred on each other, all of it inside the margin
        let left = min(margin, max(0, W - wide)), mid = left + wide / 2, bottom = H - margin
        let y = textOnTop || !displayText ? bottom - thick : bottom - high - thick
        let bar = CGRect(x: (mid - long / 2).rounded(), y: y.rounded(), width: long, height: thick)
        parts.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(origin: .zero, size: bar.size)), fill: FillContent(.solid(ink)), transform: LayerTransform(x: bar.midX, y: bar.midY))), name: "Scale Marker"))
        if var (t, s) = words {
            t.transform.x = mid; t.transform.y = textOnTop ? bar.minY - s.height / 2 : bar.maxY + s.height / 2
            parts.append(DocLayer(.text(t)))
        }
        let g = DocLayer(.group(GroupContent(children: parts)), name: Self.groupName)
        d.layers.append(g)
        return g.id
    }
}
