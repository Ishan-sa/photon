import CoreGraphics
import CoreImage
import Foundation

// Liquify's Load Mesh Options: Save Mesh…, Load Mesh…, Load Last Mesh.
//
// Photoshop's .msh files are proprietary, so Photon writes its own: a `.photonmesh` file, UTF-8
// JSON, one object:
//
//     {
//       "format":  "photon.liquify-mesh",
//       "version": 1,
//       "mesh": {
//         "cols": 256, "rows": 171,          // nodes across and down (2…256)
//         "width": 6000, "height": 4000,     // the area the mesh spans, px (the layer it came from)
//         "offsets": "<base64>"              // optional: zlib-compressed little-endian Float32 pairs
//       }                                    //   (dx, dy per node, rows from the top, px, y down): the
//     }                                      //   content shown at a node comes from node + offset
//
// The offsets are the whole distortion (brush work and Face-Aware Liquify baked together), as
// Photoshop's mesh is; the freeze mask and the faces' landmarks aren't saved. Loading a mesh onto a
// layer of another size stretches it to that layer (offsets scale with it), as Photoshop does.

public enum LiquifyMeshFile {
    public static let format = "photon.liquify-mesh"
    public static let version = 1
    public static let fileExtension = "photonmesh"

    public enum Failure: Error, LocalizedError, Equatable {
        case notAMesh, newerVersion(Int)
        public var errorDescription: String? {
            switch self {
            case .notAMesh: "This file isn't a Liquify mesh."
            case .newerVersion(let v): "This mesh was saved by a newer Photon (format version \(v))."
            }
        }
    }

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var mesh: LiquifyMesh
    }

    /// The file's bytes for `mesh` (its distortion baked; no freeze mask, no faces).
    public static func data(_ mesh: LiquifyMesh) throws -> Data {
        var m = mesh.baked()
        m.faces = []
        m.thawAll()
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(Envelope(format: format, version: version, mesh: m))
    }

    public static func mesh(from data: Data) throws -> LiquifyMesh {
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data), e.format == format else { throw Failure.notAMesh }
        guard e.version <= version else { throw Failure.newerVersion(e.version) }
        return e.mesh
    }

    public static func write(_ mesh: LiquifyMesh, to url: URL) throws { try data(mesh).write(to: url, options: .atomic) }
    public static func read(_ url: URL) throws -> LiquifyMesh { try mesh(from: Data(contentsOf: url)) }
}

// MARK: - Mask Options' sources as node values

extension LiquifyRender {
    /// A grey or alpha image over the canvas (Core Image's y-up, extent 0, 0, canvas × `scale`) as
    /// one value per node of `mesh` laid over `rect` (document px): Mask Options' Selection,
    /// Transparency (alpha) or Layer Mask.
    public static func nodeValues(_ image: CIImage, alpha: Bool, scale: CGFloat, canvasHeight: CGFloat,
                                  mesh: LiquifyMesh, rect: CGRect) -> [UInt8] {
        let ext = CGRect(x: 0, y: 0, width: max(1, (rect.maxX * scale).rounded(.up)), height: max(1, (canvasHeight * scale).rounded(.up)))
        let w = Int(ext.width), h = Int(ext.height)
        var px = [Float](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(image.composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext)),
                                        toBitmap: &px, rowBytes: w * 16, bounds: ext, format: .RGBAf, colorSpace: nil)
        var out = [UInt8](repeating: 0, count: mesh.nodeCount)
        for j in 0..<mesh.rows {
            for i in 0..<mesh.cols {
                // the node in document px, then in the bitmap (row 0 at the bottom)
                let dx = rect.minX + mesh.node(i, j).x * rect.width / mesh.width
                let dy = rect.minY + mesh.node(i, j).y * rect.height / mesh.height
                let x = min(max(Int(dx * scale), 0), w - 1)
                let y = min(max(Int((canvasHeight - dy) * scale), 0), h - 1)
                let k = (y * w + x) * 4
                let a = px[k + 3]
                let v = alpha ? a : (a > 0 ? px[k] / a : 0)
                out[j * mesh.cols + i] = UInt8(min(max(v, 0), 1) * 255 + 0.5)
            }
        }
        return out
    }
}
