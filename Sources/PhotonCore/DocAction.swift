import Foundation

// Photoshop's Actions as plain data: an action is a list of high-level document commands (make an
// adjustment layer, set a layer's blend and opacity, add a style or smart filter, image size,
// flatten, export…). The app records them from its History steps (DocActionRecorder), plays them on
// the active document or a batch of files (DocActionPlayer, DocActionBatch), and keeps them in
// Application Support/Photon/Actions.json, which photon-cli/MCP read too (`doc action`).

/// Which layer a step works on, as Photoshop records it: the current layer, or one by name.
public enum DocActionLayerRef: Codable, Equatable, Hashable, Sendable {
    case active
    case named(String)
    case top
    case bottom

    public var label: String {
        switch self {
        case .active: "current layer"
        case .named(let n): "layer “\(n)”"
        case .top: "top layer"
        case .bottom: "bottom layer"
        }
    }
}

/// Where a new layer goes.
public enum DocActionLayerPlace: Codable, Equatable, Hashable, Sendable {
    /// Above the current layer (inside it when it's a group), like the New Layer buttons.
    case aboveActive
    case top
    case bottom
    /// Directly above the layer with this name.
    case above(String)
}

/// Some of a layer's properties, as set by one step (the rest of the layer is left alone).
public struct DocLayerPatch: Codable, Equatable, Sendable {
    /// The properties this patch sets: name, visible, opacity, fill, blend, locks, colorLabel,
    /// clipped, mask, vectorMask, frame, styles, blendIf, advancedBlending, filters, filterMask, content.
    public var fields: [String]
    /// Their values (a group's children are not part of it).
    public var layer: DocLayer

    public init(fields: [String], layer: DocLayer) {
        self.fields = fields
        self.layer = DocLayerPatch.stripped(layer)
    }

    public static let allFields = ["name", "visible", "opacity", "fill", "blend", "locks", "colorLabel", "clipped",
                                   "mask", "vectorMask", "frame", "styles", "blendIf", "advancedBlending", "filters", "filterMask", "content"]

    /// The layer without its children (a group's own settings only).
    public static func stripped(_ l: DocLayer) -> DocLayer {
        guard case .group(var g) = l.content else { return l }
        var x = l
        g.children = []
        x.content = .group(g)
        return x
    }

    /// What differs from `a` to `b` (ids aside), or nil when nothing does.
    public static func between(_ a: DocLayer, _ b: DocLayer) -> DocLayerPatch? {
        let x = stripped(a), y = stripped(b)
        var f: [String] = []
        if x.name != y.name { f.append("name") }
        if x.visible != y.visible { f.append("visible") }
        if x.opacity != y.opacity { f.append("opacity") }
        if x.fill != y.fill { f.append("fill") }
        if x.blend != y.blend { f.append("blend") }
        if x.locks != y.locks { f.append("locks") }
        if x.colorLabel != y.colorLabel { f.append("colorLabel") }
        if x.clipped != y.clipped { f.append("clipped") }
        if x.mask != y.mask { f.append("mask") }
        if x.vectorMask != y.vectorMask { f.append("vectorMask") }
        if x.frame != y.frame { f.append("frame") }
        if x.styles != y.styles { f.append("styles") }
        if x.blendIf != y.blendIf { f.append("blendIf") }
        if x.advancedBlending != y.advancedBlending { f.append("advancedBlending") }
        if x.filters != y.filters { f.append("filters") }
        if x.filterMask != y.filterMask { f.append("filterMask") }
        if x.backgroundFills != y.backgroundFills { f.append("backgroundFills") }
        if x.content != y.content { f.append("content") }
        return f.isEmpty ? nil : DocLayerPatch(fields: f, layer: b)
    }

    public func apply(to l: inout DocLayer) {
        let v = layer
        for f in fields {
            switch f {
            case "name": l.name = v.name
            case "visible": l.visible = v.visible
            case "opacity": l.opacity = v.opacity
            case "fill": l.fill = v.fill
            case "blend": l.blend = v.blend
            case "locks": l.locks = v.locks
            case "colorLabel": l.colorLabel = v.colorLabel
            case "clipped": l.clipped = v.clipped
            case "mask": l.mask = v.mask
            case "backgroundFills": l.backgroundFills = v.backgroundFills
            case "vectorMask": l.vectorMask = v.vectorMask
            case "frame": l.frame = v.frame
            case "styles": l.styles = v.styles
            case "blendIf": l.blendIf = v.blendIf
            case "advancedBlending": l.advancedBlending = v.advancedBlending
            case "filters": l.filters = v.filters
            case "filterMask": l.filterMask = v.filterMask
            case "content":
                if case .group(var g) = v.content, case .group(let old) = l.content {
                    g.children = old.children                       // a group keeps its layers
                    l.content = .group(g)
                } else {
                    l.content = v.content
                }
            default: break
            }
        }
    }

    /// "Opacity 50%, Blend Multiply, Layer Style".
    public var summary: String {
        let v = layer
        return fields.map { f -> String in
            switch f {
            case "name": "Name “\(v.name)”"
            case "visible": v.visible ? "Show" : "Hide"
            case "opacity": "Opacity \(Int((v.opacity * 100).rounded()))%"
            case "fill": "Fill \(Int((v.fill * 100).rounded()))%"
            case "blend": "Blend \(v.blend.label)"
            case "locks": "Locks"
            case "colorLabel": "Color \(v.colorLabel.rawValue)"
            case "clipped": v.clipped ? "Clipping Mask" : "Release Clipping Mask"
            case "mask": v.mask == nil ? "Delete Mask" : "Mask"
            case "vectorMask": v.vectorMask == nil ? "Delete Vector Mask" : "Vector Mask"
            case "frame": v.frame == nil ? "Remove Frame" : "Frame"
            case "styles": v.styles.isEmpty ? "Clear Layer Style" : "Layer Style"
            case "blendIf": "Blend If"
            case "advancedBlending": "Advanced Blending"
            case "filters": v.filters.isEmpty ? "Clear Smart Filters" : "Smart Filters (\(v.filters.count))"
            case "filterMask": "Filter Mask"
            case "content": DocLayerPatch.contentSummary(v.content)
            default: f
            }
        }.joined(separator: ", ")
    }

    static func contentSummary(_ c: LayerContent) -> String {
        switch c {
        case .adjustment(let a): "\(a.kind.label) settings"
        case .paint: "Pixels"
        case .text: "Text"
        case .shape: "Shape"
        case .fill: "Fill"
        case .image: "Smart Object"
        case .group: "Group settings"
        }
    }
}

/// One command of an action.
public enum DocActionCommand: Codable, Equatable, Sendable {
    /// Makes the layer the current one.
    case selectLayer(DocActionLayerRef)
    /// A new layer like `layer` (fresh ids; numbered names renumber), made current.
    case addLayer(DocLayer, place: DocActionLayerPlace)
    case duplicateLayer(DocActionLayerRef)
    case deleteLayer(DocActionLayerRef)
    case moveLayer(DocActionLayerRef, to: DocActionLayerPlace)
    case setLayer(DocActionLayerRef, DocLayerPatch)
    /// `doc set`-style properties: opacity=50, blend=multiply, visible=false, name=…
    case setProperties(DocActionLayerRef, [String: String])
    /// Image ▸ Image Size; `height` nil keeps the aspect ratio.
    case imageSize(width: Int, height: Int?, ppi: Double?)
    /// Image ▸ Canvas Size; `color` is what the Background's new area takes (nil: nothing).
    case canvasSize(width: Int, height: Int, anchor: CanvasAnchor, color: RGB? = nil)
    case rotateCanvas(quarterTurns: Int, flipHorizontal: Bool, flipVertical: Bool)
    case flatten
    case mergeVisible
    case stampVisible
    /// Writes the flattened document (format jpeg/png/tiff/heic) where the run says (a batch's
    /// destination, or next to the document); `longEdge` resizes.
    case export(format: String, quality: Int, longEdge: Int?)
    /// Photoshop's Insert Stop: shows the message and lets you continue or stop.
    case stop(String)
    /// A History step that couldn't be recorded as a command (played as nothing).
    case unsupported(String)

    public var summary: String {
        switch self {
        case .selectLayer(let r): "Select \(r.label)"
        case .addLayer(let l, let place):
            "Make \(l.kindLabel.lowercased()) “\(l.name)”" + (place == .aboveActive ? "" : " (\(Self.placeLabel(place)))")
        case .duplicateLayer(let r): "Duplicate \(r.label)"
        case .deleteLayer(let r): "Delete \(r.label)"
        case .moveLayer(let r, let p): "Move \(r.label) \(Self.placeLabel(p))"
        case .setLayer(let r, let p): "Set \(r.label): \(p.summary)"
        case .setProperties(let r, let kv): "Set \(r.label): " + kv.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        case .imageSize(let w, let h, let ppi):
            "Image Size \(w)" + (h.map { " × \($0)" } ?? " px wide") + (ppi.map { " at \(Int($0)) ppi" } ?? "")
        case .canvasSize(let w, let h, let a, _): "Canvas Size \(w) × \(h) (\(a.rawValue))"
        case .rotateCanvas(let q, let fh, let fv):
            fh ? "Flip Canvas Horizontal" : fv ? "Flip Canvas Vertical" : q == 2 ? "Rotate Canvas 180°" : q == 1 ? "Rotate Canvas 90° Clockwise" : "Rotate Canvas 90° Counter Clockwise"
        case .flatten: "Flatten Image"
        case .mergeVisible: "Merge Visible"
        case .stampVisible: "Stamp Visible"
        case .export(let f, let q, let e): "Export \(f.uppercased())" + (f == "jpeg" || f == "heic" ? " quality \(q)" : "") + (e.map { ", \($0) px long edge" } ?? "")
        case .stop(let m): "Stop: \(m)"
        case .unsupported(let l): "\(l) (not recordable)"
        }
    }

    static func placeLabel(_ p: DocActionLayerPlace) -> String {
        switch p {
        case .aboveActive: "above the current layer"
        case .top: "to the top"
        case .bottom: "to the bottom"
        case .above(let n): "above “\(n)”"
        }
    }
}

public struct DocActionStep: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// The History label it was recorded from ("New Levels Layer"), or a name of its own.
    public var title: String
    /// Unchecked steps are skipped (the Actions panel's tick column).
    public var enabled = true
    public var command: DocActionCommand

    public init(title: String? = nil, enabled: Bool = true, _ command: DocActionCommand) {
        self.title = title ?? command.summary
        self.enabled = enabled
        self.command = command
    }

    enum CodingKeys: String, CodingKey { case id, title, enabled, command }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(DocActionCommand.self, forKey: .command)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? command.summary
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
}

public struct DocAction: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var steps: [DocActionStep]

    public init(name: String, steps: [DocActionStep] = []) {
        self.name = name; self.steps = steps
    }

    enum CodingKeys: String, CodingKey { case id, name, steps }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Action"
        steps = (try? c.decodeIfPresent(LossyArray<DocActionStep>.self, forKey: .steps))?.values ?? []
    }
}

/// The Actions panel's actions, saved as JSON (Application Support/Photon/Actions.json by default).
public enum DocActionStore {
    public static var defaultURL: URL { DocumentPackage.supportDirectory.appendingPathComponent("Actions.json") }

    struct File: Codable {
        var version = 1
        var actions: [DocAction]
    }

    /// The saved actions, or the defaults when nothing is saved yet (or the file can't be read).
    public static func load(from url: URL = defaultURL) -> [DocAction] {
        read(from: url) ?? defaults
    }

    /// The saved actions; nil when there are none or the file can't be read.
    public static func read(from url: URL) -> [DocAction]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.actions
    }

    public static func save(_ actions: [DocAction], to url: URL = defaultURL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try e.encode(File(actions: actions)), to: url, replacing: File.self) { $0.version <= File(actions: []).version }
    }

    /// Reads the saved actions, changes them and saves them; another program doing the same waits its turn.
    @discardableResult
    public static func update<T>(_ url: URL = defaultURL, _ body: (inout [DocAction]) throws -> T) throws -> (result: T, actions: [DocAction]) {
        try FileLock.hold(url) {
            var a = load(from: url)
            let r = try body(&a)
            try save(a, to: url)
            return (r, a)
        }
    }

    /// The list to save when another program changed the file since `base` was read from it (or
    /// saved to it): `ours`, with the actions it added, changed or deleted that we left alone.
    public static func merged(base: [DocAction], ours: [DocAction], theirs: [DocAction]) -> [DocAction] {
        let was = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(theirs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = Set(ours.map(\.id))
        return ours.compactMap { a in was[a.id] == a ? now[a.id] : a }
            + theirs.filter { t in !mine.contains(t.id) && was[t.id] != t }
    }

    /// An action by name (case-insensitive) or id.
    public static func find(_ ref: String, in actions: [DocAction]) -> DocAction? {
        actions.first { $0.id.uuidString.lowercased() == ref.lowercased() }
            ?? actions.first { $0.name == ref }
            ?? actions.first { $0.name.lowercased() == ref.lowercased() }
    }

    /// A few to start with, in the spirit of Photoshop's Default Actions.
    public static var defaults: [DocAction] {
        func adjustment(_ k: Adjustment.Kind, _ a: Adjustment? = nil, name: String? = nil) -> DocActionStep {
            var l = DocLayer(.adjustment(a ?? k.defaultAdjustment), name: name ?? "\(k.label) 1")
            l.mask = LayerMask(Mask())
            return DocActionStep(title: "New \(k.label) Layer", .addLayer(l, place: .top))
        }
        return [
            DocAction(name: "Sepia Toning (layer)", steps: [
                adjustment(.blackWhite),
                adjustment(.photoFilter),
            ]),
            DocAction(name: "Gradient Map", steps: [adjustment(.gradientMap)]),
            DocAction(name: "Flatten and Export JPEG (2048 px)", steps: [
                DocActionStep(.flatten),
                DocActionStep(.export(format: "jpeg", quality: 90, longEdge: 2048)),
            ]),
        ].enumerated().map { i, a in
            var b = a
            b.id = UUID(uuidString: "00000000-0000-4000-8000-00000000000\(i + 1)")!       // the same each time, so they can be named by it
            return b
        }
    }
}
