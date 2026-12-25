import CoreGraphics
import Foundation

/// File ▸ Automate ▸ Photomerge…: the files as layers of a new document, lined up and, with Blend
/// Images Together, masked and evened out. Unlike Photo ▸ Photo Merge ▸ Panorama, which makes a DNG,
/// every photo stays a layer of its own.
public enum Photomerge {
    public struct Options: Codable, Equatable, Sendable {
        public var layout = AutoAlign.Projection.auto
        public var blend = true
        public var fill = false
        public init(layout: AutoAlign.Projection = .auto, blend: Bool = true, fill: Bool = false) { self.layout = layout; self.blend = blend; self.fill = fill }
    }

    /// Photoshop's name for what it makes; a number follows it.
    public static let name = "Untitled_Panorama"

    public static func make(_ sources: [LoadStack.Source], options o: Options, package: () throws -> DocumentPackage,
                            progress: (Int) -> Bool = { _ in true }) throws -> LoadStack.Made {
        guard sources.count > 1 else { throw AutoAlign.Failure("Photomerge needs two or more photos.") }
        var (made, focal) = try LoadStack.load(sources, package: package, progress: progress)
        let renderer = DocumentRenderer(package: made.package), stop = { !progress(sources.count) }
        guard made.layers.count > 1 else { throw AutoAlign.Failure("Only one of the photos could be read. \(made.failed.first.map { "\($0.photo.lastPathComponent): \($0.why)" } ?? "")") }
        let lined = try LoadStack.lineUp(&made, o.layout, allWays: true, focal35: focal, renderer: renderer, cancelled: stop)
        // those that don't belong are kept, hidden, so they don't cover the rest
        let joined = made.layers.filter(lined.aligned.contains)
        for id in lined.unaligned { made.document.update(id) { $0.visible = false } }
        let boxes = joined.compactMap { made.document.layer($0) }.compactMap { made.document.bounds(of: $0) }
        if let r = AutoAlign.growth(made.document.canvasRect, boxes, keeping: false) { made.document = r.apply(to: made.document) }
        if o.blend {
            let r = try AutoBlend.blend(joined, options: .init(method: .panorama, seamlessTones: true, fill: o.fill), in: &made.document, renderer: renderer, cancelled: stop)
            made.toned = r.toned; made.filled = r.filled; made.selection = r.selection
        } else if o.fill, let f = try AutoBlend.fillTransparent(joined, in: &made.document, renderer: renderer) {
            made.filled = f.layer; made.selection = f.selection
        }
        var kept = made.document                                                        // the selection's own file stays
        if let m = made.selection { kept.savedSelections.append(NamedSelection(name: "", mask: m)) }
        made.package.collectGarbage(keeping: kept)
        return made
    }
}
