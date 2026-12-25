import CoreGraphics
import CoreImage
import Foundation

// Photoshop's variables (Image ▸ Variables): what changes from one data set to the next. A layer can
// have three: whether it shows, the picture in it, and its text. A data set holds a value for each
// variable; applying one gives them to the layers.

/// The variables a layer has.
public struct LayerVariables: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case visibility, pixels, text
        public var label: String {
            switch self {
            case .visibility: "Visibility"
            case .pixels: "Pixel Replacement"
            case .text: "Text Replacement"
            }
        }
        /// The name one gets before you type another.
        var stem: String { label.replacingOccurrences(of: " ", with: "") }
    }

    /// Pixel Replacement ▸ Method: the picture's size in the layer's bounding box.
    public enum Method: String, Codable, CaseIterable, Sendable {
        case fit, fill, asIs, conform
        public var label: String { switch self { case .fit: "Fit"; case .fill: "Fill"; case .asIs: "As Is"; case .conform: "Conform" } }
        /// Whether a picture can go past the box, so that Clip to Bounding Box does something.
        public var clips: Bool { self == .fill || self == .asIs }
    }

    /// Their names; nil = the layer hasn't that variable.
    public var visibility: String?
    public var pixels: String?
    public var text: String?
    public var method: Method = .fit
    public var alignment: CanvasAnchor = .center
    /// Clip to Bounding Box (Fill and As Is).
    public var clip = false

    /// The bounding box the pictures go in: the layer's as it was before the first of them, canvas px, with
    /// the picture that was put there last. While that's still in the layer, the box goes where it goes.
    struct Box: Codable, Equatable, Sendable {
        var rect: CGRect
        var transform: LayerTransform
        var size: CGSize
        var asset: String
        /// Clip to Bounding Box added the vector mask's last component.
        var clipped = false
    }
    var box: Box?

    public init(visibility: String? = nil, pixels: String? = nil, text: String? = nil, method: Method = .fit, alignment: CanvasAnchor = .center, clip: Bool = false) {
        self.visibility = visibility; self.pixels = pixels; self.text = text
        self.method = method; self.alignment = alignment; self.clip = clip
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visibility = (try? c.decodeIfPresent(String.self, forKey: .visibility)) ?? nil
        pixels = (try? c.decodeIfPresent(String.self, forKey: .pixels)) ?? nil
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil
        method = (try? c.decodeIfPresent(Method.self, forKey: .method)) ?? .fit
        alignment = (try? c.decodeIfPresent(CanvasAnchor.self, forKey: .alignment)) ?? .center
        clip = (try? c.decodeIfPresent(Bool.self, forKey: .clip)) ?? false
        box = (try? c.decodeIfPresent(Box.self, forKey: .box)) ?? nil
    }

    public subscript(_ k: Kind) -> String? {
        get { switch k { case .visibility: visibility; case .pixels: pixels; case .text: text } }
        set { switch k { case .visibility: visibility = newValue; case .pixels: pixels = newValue; case .text: text = newValue } }
    }
    public var isEmpty: Bool { visibility == nil && pixels == nil && text == nil }

    /// What's wrong with a name: it starts with a letter, an underscore or a colon, and has no spaces or
    /// special characters but periods, hyphens, underscores and colons.
    public static func problem(_ name: String) -> String? {
        guard let first = name.unicodeScalars.first else { return "A variable needs a name." }
        let letters = CharacterSet.letters
        guard letters.contains(first) || first == "_" || first == ":" else { return "“\(name)”: a variable's name starts with a letter, an underscore or a colon." }
        guard name.unicodeScalars.allSatisfy({ letters.contains($0) || CharacterSet.decimalDigits.contains($0) || ".-_:".unicodeScalars.contains($0) }) else {
            return "“\(name)”: a variable's name has no spaces or special characters, except periods, hyphens, underscores and colons."
        }
        return nil
    }
}

/// A data set: a value for each variable, by the variable's name.
public struct DataSet: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    /// Visibility: true or false. Pixel Replacement: the picture's path, empty for Do Not Replace. Text Replacement: the text.
    public var values: [String: String]
    public init(name: String, values: [String: String] = [:]) { self.name = name; self.values = values }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Data Set"
        values = (try? c.decodeIfPresent([String: String].self, forKey: .values)) ?? [:]
    }
}

/// A variable of the document: several layers can have the same one.
public struct DocVariable: Equatable, Sendable, Identifiable {
    public var name: String
    public var kind: LayerVariables.Kind
    /// The layers that have it, top to bottom.
    public var layers: [UUID]
    public var id: String { name }
}

public enum VariableError: LocalizedError, Equatable {
    case name(String), taken(String, LayerVariables.Kind), background, kind(String, LayerVariables.Kind), mode(String), value(String, String), file(String)
    public var errorDescription: String? {
        switch self {
        case .name(let s), .file(let s): s
        case .taken(let n, let k): "“\(n)” is already a \(k.label) variable. Variables of different kinds need different names."
        case .background: "The Background can't have variables. Make it a layer first."
        case .kind(let l, let k): "“\(l)” can't have a \(k.label) variable."
        case .mode(let m): "Variables aren't available in \(m) mode."
        case .value(let n, let v): "“\(v)” isn't a value for “\(n)”: it is true or false."
        }
    }
}

extension DocLayer {
    /// The variables this kind of layer can have.
    public var variableKinds: [LayerVariables.Kind] {
        if isBackground { return [] }
        switch content {
        case .image, .paint: return [.visibility, .pixels]
        case .text: return [.visibility, .text]
        default: return [.visibility]
        }
    }
}

extension PhotonDocument {
    /// Every variable, from the top layer down.
    public var variables: [DocVariable] {
        var out: [DocVariable] = []
        for l in allLayers.reversed() {
            guard let v = l.variables else { continue }
            for k in l.variableKinds {
                guard let n = v[k] else { continue }
                if let i = out.firstIndex(where: { $0.name == n }) { if out[i].kind == k { out[i].layers.append(l.id) } } else { out.append(DocVariable(name: n, kind: k, layers: [l.id])) }
            }
        }
        return out
    }

    /// The name a new variable of this kind gets.
    public func freeVariableName(_ k: LayerVariables.Kind) -> String {
        let taken = Set(variables.map(\.name))
        var n = 1
        while taken.contains(k.stem + "\(n)") { n += 1 }
        return k.stem + "\(n)"
    }

    /// Image ▸ Variables ▸ Define: gives a layer these variables. A renamed one keeps its values in the data sets.
    public mutating func setVariables(_ v: LayerVariables?, on id: UUID) throws {
        guard let l = layer(id) else { return }
        if canvas.isFlat { throw VariableError.mode(canvas.modeLabel) }
        var v = v
        if let new = v {
            if l.isBackground, !new.isEmpty { throw VariableError.background }
            for k in LayerVariables.Kind.allCases {
                guard let n = new[k] else { continue }
                guard l.variableKinds.contains(k) else { throw VariableError.kind(l.name, k) }
                if let p = LayerVariables.problem(n) { throw VariableError.name(p) }
                if let other = LayerVariables.Kind.allCases.first(where: { $0 != k && new[$0] == n }) { throw VariableError.taken(n, other) }
                for o in allLayers where o.id != id {
                    if let other = o.variableKinds.first(where: { $0 != k && o.variables?[$0] == n }) { throw VariableError.taken(n, other) }
                }
            }
            v!.box = l.variables?.box
            if new.isEmpty { v = nil }
        }
        let old = l.variables
        update(id) { $0.variables = v }
        let left = Set(variables.map(\.name))
        for k in LayerVariables.Kind.allCases {
            guard let was = old?[k], let now = v?[k], was != now, !left.contains(was) else { continue }
            for i in dataSets.indices where dataSets[i].values[now] == nil { dataSets[i].values[now] = dataSets[i].values.removeValue(forKey: was) }
        }
    }

    // MARK: Data sets

    /// The values the layers have now. A picture is Do Not Replace: there's no file to name.
    public var currentValues: [String: String] {
        var out: [String: String] = [:]
        for v in variables {
            guard let l = v.layers.first.flatMap(layer) else { continue }
            switch v.kind {
            case .visibility: out[v.name] = l.visible ? "true" : "false"
            case .pixels: out[v.name] = ""
            case .text: if case .text(let t) = l.content { out[v.name] = t.plainText }
            }
        }
        return out
    }

    public func nextDataSetName(after more: [DataSet] = []) -> String {
        let names = Set((dataSets + more).map(\.name))
        var n = 1
        while names.contains("Data Set \(n)") { n += 1 }
        return "Data Set \(n)"
    }

    public func dataSet(_ id: UUID) -> DataSet? { dataSets.first { $0.id == id } }
}

/// Pictures already read, so that going back and forth between data sets doesn't embed them again.
public final class DataSetPictures: @unchecked Sendable {
    private var kept: [String: (Date?, LayerContent)] = [:]
    private let lock = NSLock()
    public init() {}

    func content(_ file: URL, canvas: DocCanvas, package: DocumentPackage) throws -> LayerContent {
        let key = file.standardizedFileURL.path, date = LinkedAssets.modified(file)
        lock.lock(); defer { lock.unlock() }
        if let (d, c) = kept[key], d == date { return c }
        let c = try Self.read(file, canvas: canvas, package: package)
        kept[key] = (date, c)
        return c
    }

    /// The file as a smart object's contents, embedded; a photo comes with its Photon edits.
    private static func read(_ file: URL, canvas: DocCanvas, package: DocumentPackage) throws -> LayerContent {
        guard FileManager.default.fileExists(atPath: file.path) else { throw VariableError.file("There's no file at \(file.path).") }
        do {
            if DocumentPackage.isDocument(file) {
                let l = try LinkedAssets.linkedLayer(for: file, canvas: canvas)
                guard case .image(var i) = l.content else { return l.content }
                i.assetID = try package.addAsset(copying: file)
                i.linkedPath = nil
                i.linkedModified = LinkedAssets.modified(package.assetURL(i.assetID))
                return .image(i)
            }
            return try DocumentFactory.imageLayer(for: file, canvas: canvas, into: package, settings: try Sidecar.load(for: file)).content
        } catch { throw VariableError.file("\(file.lastPathComponent) couldn't be read: \(error.localizedDescription)") }
    }
}

extension DataSet {
    /// The document with this set's values. A variable it has no value for stays as it is.
    public func apply(to doc: PhotonDocument, package: DocumentPackage, pictures: DataSetPictures = DataSetPictures()) throws -> PhotonDocument {
        if doc.canvas.isFlat { throw VariableError.mode(doc.canvas.modeLabel) }
        var d = doc
        for v in doc.variables {
            guard let value = values[v.name] else { continue }
            for id in v.layers {
                switch v.kind {
                case .visibility:
                    guard let on = Self.visible(value) else {
                        if value.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                        throw VariableError.value(v.name, value)
                    }
                    d.update(id) { $0.visible = on }
                case .text: d.update(id) { Self.type(value, in: &$0, doc) }
                case .pixels:
                    guard !value.isEmpty, let l = d.layer(id) else { continue }
                    let c = try pictures.content(URL(fileURLWithPath: value), canvas: d.canvas, package: package)
                    let made = try Self.place(c, in: l, d, package: package)
                    d.update(id) { $0 = made }
                }
            }
        }
        return d
    }

    public static func visible(_ s: String) -> Bool? {
        switch s.trimmingCharacters(in: .whitespaces).lowercased() { case "true": true; case "false": false; default: nil }
    }

    /// The text for the layer's, in the style its first letter has. Point text keeps its anchor.
    private static func type(_ s: String, in l: inout DocLayer, _ doc: PhotonDocument) {
        guard case .text(let old) = l.content else { return }
        let s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard old.plainText != s else { return }
        let named = l.content.defaultName
        var t = old.replacing(NSRange(location: 0, length: (old.plainText as NSString).length), with: s, style: old.runs.first)
        if !old.isParagraph {
            t.transform = TextContent.reanchored(old.transform, old: TypeLayout.cached(old, ppi: doc.canvas.ppi), new: TypeLayout.cached(t, ppi: doc.canvas.ppi))
        }
        l.content = .text(t)
        if l.name == named { l.name = l.content.defaultName }
    }

    /// The box the layer's pictures go in, canvas px.
    static func box(of l: DocLayer, in doc: PhotonDocument, package: DocumentPackage) -> CGRect? {
        if let r = FrameOps.rect(of: l, in: doc) { return r }
        if let b = l.variables?.box, case .image(let i) = l.content, i.assetID == b.asset {
            let was = b.transform.affine(content: b.size)
            guard i.transform != b.transform, abs(was.a * was.d - was.b * was.c) > 1e-9 else { return b.rect }
            return b.rect.applying(was.inverted()).applying(i.transform.affine(content: i.contentSize))
        }
        let renderer = DocumentRenderer(package: package)
        if case .image(let i) = l.content, DocumentPackage.isDocument(package.assetURL(i.assetID)) { return shown(l, in: doc, renderer) ?? doc.bounds(of: l) }
        return renderer.visibleBounds(of: l, in: doc)
    }

    /// A smart object of layers is as big as its canvas, much of it empty: the box is what shows.
    private static func shown(_ l: DocLayer, in doc: PhotonDocument, _ renderer: DocumentRenderer) -> CGRect? {
        var one = DocLayer(l.content), d = doc
        one.id = l.id; one.visible = true
        d.layers = [one]; d.animation = nil; d.video = nil
        let w = doc.canvas.width, h = doc.canvas.height, full = CGRect(x: 0, y: 0, width: w, height: h)
        let alpha = DocumentSelection.alphaAsGrey(renderer.render(d, scale: 1).composited(over: CIImage(color: .clear).cropped(to: full)).cropped(to: full))
        let b = SelectionBitmap(alpha, width: w, height: h)
        var r = CGRect.null
        for y in 0..<h {
            guard let x0 = (0..<w).first(where: { b[$0, y] > 0 }), let x1 = (0..<w).last(where: { b[$0, y] > 0 }) else { continue }
            r = r.union(CGRect(x: x0, y: y, width: x1 - x0 + 1, height: 1))
        }
        return r.isNull ? nil : r
    }

    /// Where a picture of `s` px goes in the box.
    static func placement(_ s: CGSize, in r: CGRect, _ v: LayerVariables) -> LayerTransform {
        let a = r.width / max(s.width, 1), b = r.height / max(s.height, 1), f = v.alignment.fraction
        let (x, y): (CGFloat, CGFloat)
        switch v.method {
        case .fit: x = min(a, b); y = x
        case .fill: x = max(a, b); y = x
        case .asIs: x = 1; y = 1
        case .conform: x = a; y = b
        }
        let w = s.width * x, h = s.height * y
        return LayerTransform(x: r.minX + (r.width - w) * f.x + w / 2, y: r.minY + (r.height - h) * f.y + h / 2, scaleX: x, scaleY: y)
    }

    private static func place(_ c: LayerContent, in old: DocLayer, _ doc: PhotonDocument, package: DocumentPackage) throws -> DocLayer {
        guard case .image(var i) = c, var v = old.variables else { return old }
        guard let r = box(of: old, in: doc, package: package), r.width >= 1, r.height >= 1 else { throw VariableError.file("“\(old.name)” is empty, so there's no box for the picture to go in.") }
        var l = old
        if v.box?.clipped == true, var p = PathEditing.canvasPath(ofVectorMaskOf: l, in: doc) {
            // last time's clip goes; the layer's own vector mask stays
            p.subpaths = Array(p.subpaths.dropLast())
            l.vectorMask = p.subpaths.isEmpty ? nil : PathEditing.vectorMask(canvasPath: p, for: l, in: doc)
        }
        i.transform = placement(i.contentSize, in: r, v)
        l.generative = nil
        l = try DocumentPixelMove.replacingContent(l, with: .image(i), in: doc, package: package)
        let clips = v.clip && v.method.clips && !old.isFrame
        if clips {
            var p = PathEditing.canvasPath(ofVectorMaskOf: l, in: doc) ?? VectorPath()
            var edge = VectorPath.rectangle(r).subpaths
            if !p.subpaths.isEmpty { for n in edge.indices { edge[n].operation = .intersect } }
            p.subpaths += edge
            l.vectorMask = PathEditing.vectorMask(canvasPath: p, for: l, in: doc)
        }
        v.box = .init(rect: r, transform: i.transform, size: i.contentSize, asset: i.assetID, clipped: clips)
        l.variables = v
        return l
    }
}
