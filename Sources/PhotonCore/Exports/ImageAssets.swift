import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Generate ▸ Image Assets: layers and groups named like files become those files, in a folder
/// called `<document>-assets` beside the document.
///
///     logo.png                        a file as big as the layer
///     50% hero@0.5x.jpg8              half the size, JPEG quality 8 of 10 (.jpg80% says it too)
///     200x100 a.png, 48x? b.gif       a size: px, in, cm or mm; ? keeps the shape
///     logo.png, 2x/200% logo@2x.png   several from one layer: commas or +, folders with /
///     default 50% lo/ + 200% hi/@2x   a layer that adds sizes, folders and endings for all of them
public enum ImageAssets {
    public enum Kind: String, Codable, Sendable { case png8, png24, png32, jpg, gif, svg }

    /// "50%", "200x100", "3in x ?".
    public struct Size: Equatable, Sendable {
        public var percent: Double?
        /// Px; nil on one side keeps the shape.
        public var width: Double?, height: Double?
    }

    /// One file a layer's name asks for.
    public struct Spec: Equatable, Sendable {
        /// Inside the assets folder, "/" between folders: "icons/logo".
        public var path: String
        public var ext: String
        public var kind: Kind
        /// JPEG: 1–100.
        public var quality = 90
        public var size: Size?
        /// The default layer's, on top of `size`.
        public var scale = 1.0
        public var file: String { path + "." + ext }
    }

    /// One entry of a `default` layer.
    struct Preset: Equatable { var scale = 1.0, folder = "", ending = "" }

    public struct Wrong: Equatable, Sendable {
        public var layer: String
        public var why: String
        public var text: String { why.hasPrefix("“\(layer)”") ? why : "“\(layer)”: \(why)" }
    }

    // MARK: Names

    private static let sizePattern = #"(?:(\d+(?:\.\d+)?)\s*%|(\d+(?:\.\d+)?|\?)\s*(px|in|cm|mm)?\s*x\s*(\d+(?:\.\d+)?|\?)\s*(px|in|cm|mm)?)"#

    private static func match(_ pattern: String, _ s: String) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    private static func size(_ g: ArraySlice<String?>, ppi: Double) -> Size {
        let g = Array(g)
        if let p = g[0] { return Size(percent: Double(p)) }
        func px(_ v: String?, _ unit: String?) -> Double? {
            guard let v, let n = Double(v) else { return nil }
            return switch unit?.lowercased() { case "in": n * ppi; case "cm": n * ppi / 2.54; case "mm": n * ppi / 25.4; default: n }
        }
        // "3 x 4 in": the unit is for both
        return Size(width: px(g[1], g[2] ?? g[4]), height: px(g[3], g[4] ?? g[2]))
    }

    /// A folder and name that stay inside the assets folder.
    private static func path(_ s: String) -> String? {
        let parts = s.split(separator: "/", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty, !s.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0.contains("\0") }) else { return nil }
        return parts.map { String($0.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "\\", with: "-").prefix(200)) }.joined(separator: "/")
    }

    /// What a layer's name asks for, and what is wrong with it. A name without a file type asks for nothing.
    static func parse(_ name: String, ppi: Double = 72) -> (specs: [Spec], wrong: [String]) {
        var specs: [Spec] = [], wrong: [String] = []
        for part in name.split(whereSeparator: { $0 == "," || $0 == "+" || $0.isNewline }) {
            let s = part.trimmingCharacters(in: .whitespaces)
            // the type is whatever ends the name; "photo.jpg copy" is a plain name
            guard let m = match(#"^(.*)\.(png|jpe?g|gif|svg)[-(]?(\d+)?(%?)\)?$"#, s), let head = m[1], let type = m[2]?.lowercased() else { continue }
            var rest = head.trimmingCharacters(in: .whitespaces), sz: Size?
            if let g = match("^" + sizePattern + #"(?:(?<=%)\s*|\s+)(?=\S)"#, rest), let whole = g[0] {
                sz = size(g[1...], ppi: ppi)
                rest = String(rest.dropFirst(whole.count)).trimmingCharacters(in: .whitespaces)
            }
            guard let p = path(rest) else { wrong.append("“\(s)” isn't a file name."); continue }
            if let z = sz, (z.percent ?? 1) <= 0 || (z.width ?? 1) <= 0 || (z.height ?? 1) <= 0 || (z.percent == nil && z.width == nil && z.height == nil) { wrong.append("“\(s)”: the size isn't one."); continue }
            var x = Spec(path: p, ext: type, kind: .png32, size: sz)
            let number = m[3].flatMap(Int.init), percent = m[4] == "%"
            switch type {
            case "png":
                switch (number, percent) {
                case (nil, false), (32, false): x.kind = .png32
                case (24, false): x.kind = .png24
                case (8, false): x.kind = .png8
                default: wrong.append("“\(s)”: a PNG is png8, png24 or png32."); continue
                }
            case "jpg", "jpeg":
                x.kind = .jpg
                if let n = number {
                    guard percent ? (1...100).contains(n) : (1...10).contains(n) else { wrong.append("“\(s)”: the quality is 1 to 10, or 1% to 100%."); continue }
                    x.quality = percent ? n : n * 10
                }
            default:
                guard number == nil, !percent else { wrong.append("“\(s)”: a \(type.uppercased()) has no quality."); continue }
                x.kind = type == "gif" ? .gif : .svg
            }
            specs.append(x)
        }
        return (specs, wrong)
    }

    /// The entries of a layer called "default …"; nil for any other name.
    static func presets(_ name: String) -> [Preset]? {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard t.lowercased().hasPrefix("default"), let after = t.dropFirst(7).first, after.isWhitespace else { return nil }
        let out = t.dropFirst(7).split(whereSeparator: { $0 == "," || $0 == "+" }).compactMap { part -> Preset? in
            var s = part.trimmingCharacters(in: .whitespaces), p = Preset()
            if let g = match(#"^(\d+(?:\.\d+)?)\s*%\s*"#, s), let whole = g[0], let v = g[1].flatMap(Double.init), v > 0 { p.scale = v / 100; s = String(s.dropFirst(whole.count)) }
            if let i = s.lastIndex(of: "/") { p.folder = String(s[...i]); s = String(s[s.index(after: i)...]) }
            p.ending = s.trimmingCharacters(in: .whitespaces)
            return p == Preset() ? nil : p
        }
        return out.isEmpty ? nil : out
    }

    /// A file to make and the layer it is of.
    struct Job { var spec: Spec, layer: DocLayer }

    static func jobs(_ doc: PhotonDocument) -> (jobs: [Job], wrong: [Wrong]) {
        let presets = doc.allLayers.compactMap { Self.presets($0.name) }.first ?? [Preset()]
        var jobs: [Job] = [], wrong: [Wrong] = [], taken = Set<String>()
        // the Layers panel's order, top first
        func walk(_ ls: [DocLayer]) { for l in ls.reversed() { visit(l); walk(l.children) } }
        func visit(_ l: DocLayer) {
            guard Self.presets(l.name) == nil else { return }
            let (specs, bad) = parse(l.name, ppi: doc.canvas.ppi)
            wrong += bad.map { Wrong(layer: l.name, why: $0) }
            if !specs.isEmpty, case .adjustment = l.content { wrong.append(Wrong(layer: l.name, why: "an adjustment layer has no picture of its own.")); return }
            for s in specs {
                for p in presets {
                    var x = s
                    x.scale = p.scale
                    guard let full = path(p.folder + s.path + p.ending) else { wrong.append(Wrong(layer: l.name, why: "“\(p.folder)” in the default layer isn't a folder name.")); continue }
                    x.path = full
                    guard taken.insert(x.file.lowercased()).inserted else { wrong.append(Wrong(layer: l.name, why: "another layer makes “\(x.file)” already.")); continue }
                    jobs.append(Job(spec: x, layer: l))
                }
            }
        }
        walk(doc.layers)
        return (jobs, wrong)
    }

    /// Whether any layer's name asks for a file.
    public static func hasNames(_ doc: PhotonDocument) -> Bool { let j = jobs(doc); return !j.jobs.isEmpty || !j.wrong.isEmpty }

    // MARK: Making them

    /// What the files in the folder were made from, so that only what changed is made again.
    public struct State: Sendable {
        struct Key: Equatable, Sendable {
            var spec: Spec, layer: DocLayer, canvas: DocCanvas, light: [Double]
            static func == (a: Key, b: Key) -> Bool { a.spec == b.spec && a.canvas == b.canvas && a.light == b.light && StackRoom.with { a.layer == b.layer } }
        }
        var made: [String: Key] = [:]
        var wroteErrors = false
        var folder: URL?
        public init() {}
        /// The files, by name.
        public var files: [String] { made.keys.sorted() }
    }

    public struct Change: Sendable {
        public var state = State()
        public var written: [URL] = []
        public var removed: [URL] = []
        public var wrong: [Wrong] = []
    }

    /// `<document>-assets` beside a saved document.
    public static func folder(for document: URL) -> URL {
        document.deletingLastPathComponent().appendingPathComponent(document.deletingPathExtension().lastPathComponent + "-assets", isDirectory: true)
    }

    /// Brings `folder` up to date with `doc`: makes the files that are new or whose layer changed since `state`,
    /// and removes those of `state` nothing asks for any more. Files it didn't make are left alone.
    /// `errors.txt` lists the names it couldn't make sense of. `going` false stops between files; what is done stays done.
    public static func update(_ doc: PhotonDocument, renderer: DocumentRenderer, folder: URL, state: State = State(), going: () -> Bool = { true }) throws -> Change {
        let fm = FileManager.default, doc = doc.composed(), (jobs, wrong) = Self.jobs(doc)
        var out = Change()
        out.state = state.folder == folder ? state : State()
        out.state.folder = folder
        out.wrong = wrong
        let wanted = Set(jobs.map(\.spec.file))
        for f in out.state.made.keys where !wanted.contains(f) {
            let u = folder.appendingPathComponent(f)
            try? fm.removeItem(at: u)
            out.removed.append(u); out.state.made[f] = nil
            // the folders it was in, when they are empty now
            var d = u.deletingLastPathComponent()
            while d.path.hasPrefix(folder.path + "/"), (try? fm.contentsOfDirectory(atPath: d.path))?.filter({ $0 != ".DS_Store" }).isEmpty == true { try? fm.removeItem(at: d); d.deleteLastPathComponent() }
        }
        for j in jobs {
            let u = folder.appendingPathComponent(j.spec.file)
            let key = State.Key(spec: j.spec, layer: j.layer, canvas: doc.canvas, light: [doc.globalLightAngle, doc.globalLightAltitude])
            if out.state.made[j.spec.file] == key, fm.fileExists(atPath: u.path) { continue }
            guard going() else { return out }
            do {
                try autoreleasepool {
                    let d = try data(j, in: doc, renderer: renderer)
                    try SafeFiles.checkOutput(u, madeFrom: doc.sourceFiles)
                    try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? Data(contentsOf: u)) != d { try d.write(to: u, options: .atomic); out.written.append(u) }
                    out.state.made[j.spec.file] = key
                }
            } catch let e as DocExporter.Failure { out.wrong.append(Wrong(layer: j.layer.name, why: e.localizedDescription)) }
        }
        let errors = folder.appendingPathComponent("errors.txt")
        if !out.wrong.isEmpty {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((out.wrong.map(\.text).joined(separator: "\n") + "\n").utf8).write(to: errors, options: .atomic)
            out.state.wroteErrors = true
        } else if out.state.wroteErrors { try? fm.removeItem(at: errors); out.state.wroteErrors = false }
        return out
    }

    /// The layer on its own, as big as what it shows (past the canvas too), at the size asked for.
    private static func data(_ j: Job, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> Data {
        var l = j.layer
        l.visible = true; l.clipped = false
        var d: PhotonDocument
        if l.isArtboard {
            var whole = doc
            whole.update(l.id) { $0.visible = true }
            guard let a = ArtboardOps.document(for: l.id, in: whole, options: .init()) else { throw DocExporter.Failure("It couldn't be drawn.") }
            d = a
        } else {
            d = doc.holding([l])
            d = d.canvas(on: LayerBaking.frame(of: [l], in: d))
            guard let r = DocumentOps.contentRect(d, renderer: renderer, basis: .transparent) else { throw DocExporter.Failure("It shows nothing.") }
            d = DocumentOps.crop(d, to: r)
        }
        let s = j.spec, w0 = Double(d.canvas.width), h0 = Double(d.canvas.height)
        if s.kind == .svg {
            guard let svg = LayerWebCode.svg(d.layers.map(\.id), in: d, renderer: renderer) else { throw DocExporter.Failure("It shows nothing.") }
            return Data(svg.utf8)
        }
        var w = w0, h = h0
        if let z = s.size {
            if let p = z.percent { w *= p / 100; h *= p / 100 }
            else if let a = z.width, let b = z.height { w = a; h = b }
            else if let a = z.width { h *= a / w; w = a }
            else if let b = z.height { w *= b / h; h = b }
        }
        w = max(1, (w * s.scale).rounded()); h = max(1, (h * s.scale).rounded())
        guard w <= 30_000, h <= 30_000, w * h <= 400_000_000 else { throw DocExporter.Failure("“\(s.file)” would be \(Int(w)) × \(Int(h)) px: a file can be 30000 px each way.") }
        let clear = s.kind != .jpg && s.kind != .png24, k = max(w / w0, h / h0)
        guard var cg = LayerFileOptions.picture(d, renderer: renderer, scale: k, inks: false, transparent: clear, space: .sRGB) else { throw DocExporter.Failure("It couldn't be drawn.") }
        if cg.width != Int(w) || cg.height != Int(h) {
            guard let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { throw DocExporter.Failure("It couldn't be drawn.") }
            c.interpolationQuality = .high
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let i = c.makeImage() else { throw DocExporter.Failure("It couldn't be drawn.") }
            cg = i
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        switch s.kind {
        case .jpg: return ImageWriter.encode(cg, format: .jpeg, quality: s.quality, metadata: [:])
        case .png24, .png32: return ImageWriter.encode(cg, format: .png, quality: 100, metadata: [:])
        case .png8, .gif:
            var o = WebSettings(format: s.kind == .gif ? .gif : .png8)
            o.colors = 256; o.transparency = true; o.matte = nil
            return try WebOptimize.encode(cg, o, space: srgb).data
        case .svg: return Data()
        }
    }
}
