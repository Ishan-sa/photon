import Foundation

/// File ▸ Automate ▸ Lens Correction: files corrected with the profile of the camera and lens they were
/// taken with, written to a folder. The files stay as they are.
public struct LensCorrectionBatch: Codable, Equatable, Sendable {
    /// Lens Correction's Edge menu.
    public enum Edge: String, Codable, CaseIterable, Sendable {
        case extend, transparent, black, white
        public var label: String { self == .extend ? "Edge Extension" : self == .transparent ? "Transparency" : self == .black ? "Black Color" : "White Color" }
        var value: Double { Double((self == .extend ? LensCorrection.Edge.extend : self == .transparent ? .transparent : self == .black ? .black : .white).rawValue) }
    }

    /// "auto" (Match Best Lens Profile), a profile's name, or an .lcp file.
    public var profile = "auto"
    public var geometric = true
    public var chromatic = true
    public var vignette = true
    public var autoScale = true
    public var edge = Edge.transparent
    public var type = ImageProcessor.Kind.psd
    /// 0–12, for JPEG.
    public var quality = 10

    public init() {}

    public var problem: String? {
        guard geometric || chromatic || vignette else { return "Choose at least one correction." }
        return (0...12).contains(quality) ? nil : "The JPEG quality is 0 to 12."
    }

    public struct Made: Sendable {
        public var source: URL
        public var file: URL?
        /// The profile it was corrected with.
        public var profile: String?
        public var error: String?
    }

    public func run(_ sources: [ContactSheet.Source], to folder: URL, library: LensProfileLibrary = .shared, progress: (Int) -> Bool = { _ in true }) throws -> [Made] {
        if let problem { throw DocExporter.Failure(problem) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var writer = ImageProcessor(), out: [Made] = []
        writer.quality = quality; writer.lzw = true
        for (n, s) in sources.enumerated() {
            guard progress(n) else { throw CancellationError() }
            autoreleasepool {
                var m = Made(source: s.url), notes: [String] = []
                do {
                    let o = try OpenedSource(s)
                    m.profile = try correct(o, library)
                    m.file = try writer.save(o.doc, type, from: o, in: folder, notes: &notes)
                } catch { m.error = "\((error as? LocalizedError)?.errorDescription ?? "\(error)")" }
                out.append(m)
            }
        }
        _ = progress(sources.count)
        return out
    }

    /// Puts the correction on the document's picture; several layers are flattened into one first.
    private func correct(_ o: OpenedSource, _ library: LensProfileLibrary) throws -> String {
        if o.doc.canvas.special != nil { try DocumentMode.setMode(&o.doc, to: o.doc.canvas.isGray ? .workingGray : .workingRGB, renderer: DocumentRenderer(package: o.package)) }
        if o.doc.canvas.isFloat { try DocumentMode.setBitDepth(&o.doc, to: 16, package: o.package) }
        var photo = false
        if o.doc.layers.count == 1, case .image(var i) = o.doc.layers[0].content, !LinkedAssets.holdsDocument(i) {
            photo = true
            i.settings.lens.profile = false                       // the RAW decoder's own correction would come on top
            o.doc.layers[0].content = .image(i)
        } else { _ = try DocumentLayerOps.flatten(in: &o.doc, renderer: DocumentRenderer(package: o.package)) }
        var l = o.doc.layers[0], context = LensProfileContext.layer(l, in: o.doc, package: o.package)
        if !photo || context.shot == nil { context.shot = LensShotInfo.read(o.photo) }
        guard var c = try LensProfileOptions.resolve(profile, old: nil, context: context, library: library) else { throw DocExporter.Failure("Choose a lens profile.") }
        c.geometric = geometric; c.chromatic = chromatic; c.vignette = vignette; c.autoScale = autoScale
        var f = SmartFilter(.lensCorrection, ["edge": edge.value])
        f.lensProfile = c
        l.filters.append(f)
        if edge == .transparent, l.isBackground { l.isBackground = false; l.locks = LayerLocks(); l.name = "Layer 0" }     // a Background has no transparency
        o.doc.layers[0] = l
        return c.profileName
    }
}
