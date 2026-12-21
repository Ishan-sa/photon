import CoreGraphics
import Foundation

/// A Pen-tool path: subpaths of anchors with Bézier handles, Photoshop's path model.
/// Used for vector masks, shape layers and the Paths panel. Units are px of whatever space
/// holds the path (canvas or a layer's content).
public struct VectorPath: Codable, Equatable, Hashable, Sendable {
    public var subpaths: [Subpath] = []
    /// Even-odd fill instead of non-zero winding.
    public var evenOdd = false
    public init(subpaths: [Subpath] = [], evenOdd: Bool = false) { self.subpaths = subpaths; self.evenOdd = evenOdd }

    public struct Subpath: Codable, Equatable, Hashable, Sendable {
        public var nodes: [PathNode]
        public var closed: Bool
        /// Photoshop's path operation for this component against the ones before it.
        public var operation: PathOperation = .combine
        public init(nodes: [PathNode], closed: Bool, operation: PathOperation = .combine) {
            self.nodes = nodes; self.closed = closed; self.operation = operation
        }
    }

    public var isEmpty: Bool { subpaths.allSatisfy { $0.nodes.isEmpty } }

    /// A Core Graphics path (y down, same units).
    public var cgPath: CGPath {
        let p = CGMutablePath()
        for s in subpaths where !s.nodes.isEmpty {
            p.move(to: s.nodes[0].anchor)
            for i in 1..<max(1, s.nodes.count) where i < s.nodes.count {
                let a = s.nodes[i - 1], b = s.nodes[i]
                p.addCurve(to: b.anchor, control1: a.outHandle, control2: b.inHandle)
            }
            if s.closed, s.nodes.count > 1, let last = s.nodes.last, let first = s.nodes.first {
                p.addCurve(to: first.anchor, control1: last.outHandle, control2: first.inHandle)
                p.closeSubpath()
            }
        }
        return p
    }

    public var bounds: CGRect { isEmpty ? .zero : cgPath.boundingBoxOfPath }

    public func applying(_ t: CGAffineTransform) -> VectorPath {
        var v = self
        v.subpaths = subpaths.map { s in
            var s = s
            s.nodes = s.nodes.map { $0.applying(t) }
            return s
        }
        return v
    }

    // Shapes

    public static func rectangle(_ r: CGRect, radii: [Double] = [0, 0, 0, 0]) -> VectorPath {
        let rr = radii.count == 4 ? radii.map { min(CGFloat($0), min(r.width, r.height) / 2) } : [0, 0, 0, 0]
        if rr.allSatisfy({ $0 <= 0 }) {
            return VectorPath(subpaths: [Subpath(nodes: [
                PathNode(CGPoint(x: r.minX, y: r.minY)), PathNode(CGPoint(x: r.maxX, y: r.minY)),
                PathNode(CGPoint(x: r.maxX, y: r.maxY)), PathNode(CGPoint(x: r.minX, y: r.maxY)),
            ], closed: true)])
        }
        let k: CGFloat = 0.5523
        var n: [PathNode] = []
        // top-left, top-right, bottom-right, bottom-left corners, each as two nodes
        let tl = rr[0], tr = rr[1], br = rr[2], bl = rr[3]
        n.append(PathNode(CGPoint(x: r.minX + tl, y: r.minY), in: CGPoint(x: r.minX + tl - k * tl, y: r.minY)))
        n.append(PathNode(CGPoint(x: r.maxX - tr, y: r.minY), out: CGPoint(x: r.maxX - tr + k * tr, y: r.minY)))
        n.append(PathNode(CGPoint(x: r.maxX, y: r.minY + tr), in: CGPoint(x: r.maxX, y: r.minY + tr - k * tr)))
        n.append(PathNode(CGPoint(x: r.maxX, y: r.maxY - br), out: CGPoint(x: r.maxX, y: r.maxY - br + k * br)))
        n.append(PathNode(CGPoint(x: r.maxX - br, y: r.maxY), in: CGPoint(x: r.maxX - br + k * br, y: r.maxY)))
        n.append(PathNode(CGPoint(x: r.minX + bl, y: r.maxY), out: CGPoint(x: r.minX + bl - k * bl, y: r.maxY)))
        n.append(PathNode(CGPoint(x: r.minX, y: r.maxY - bl), in: CGPoint(x: r.minX, y: r.maxY - bl + k * bl)))
        n.append(PathNode(CGPoint(x: r.minX, y: r.minY + tl), out: CGPoint(x: r.minX, y: r.minY + tl - k * tl)))
        return VectorPath(subpaths: [Subpath(nodes: n, closed: true)])
    }

    public static func ellipse(in r: CGRect) -> VectorPath {
        let k: CGFloat = 0.5523
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        let nodes = [
            PathNode(CGPoint(x: cx, y: r.minY), in: CGPoint(x: cx - k * rx, y: r.minY), out: CGPoint(x: cx + k * rx, y: r.minY)),
            PathNode(CGPoint(x: r.maxX, y: cy), in: CGPoint(x: r.maxX, y: cy - k * ry), out: CGPoint(x: r.maxX, y: cy + k * ry)),
            PathNode(CGPoint(x: cx, y: r.maxY), in: CGPoint(x: cx + k * rx, y: r.maxY), out: CGPoint(x: cx - k * rx, y: r.maxY)),
            PathNode(CGPoint(x: r.minX, y: cy), in: CGPoint(x: r.minX, y: cy + k * ry), out: CGPoint(x: r.minX, y: cy - k * ry)),
        ].map { var n = $0; n.kind = .smooth; return n }
        return VectorPath(subpaths: [Subpath(nodes: nodes, closed: true)])
    }

    public static func polygon(_ points: [CGPoint], closed: Bool = true) -> VectorPath {
        VectorPath(subpaths: [Subpath(nodes: points.map { PathNode($0) }, closed: closed)])
    }
}

public enum PathOperation: String, Codable, CaseIterable, Sendable { case combine, subtract, intersect, exclude }

public struct PathNode: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case corner, smooth }
    public var anchor: CGPoint
    /// Handle towards the previous node (equal to `anchor` for a straight segment).
    public var inHandle: CGPoint
    /// Handle towards the next node.
    public var outHandle: CGPoint
    public var kind: Kind = .corner

    public init(_ anchor: CGPoint, in i: CGPoint? = nil, out o: CGPoint? = nil, kind: Kind = .corner) {
        self.anchor = anchor; inHandle = i ?? anchor; outHandle = o ?? anchor; self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func p(_ k: CodingKeys) throws -> CGPoint {
            let q = try c.decode(CGPoint.self, forKey: k)
            return CGPoint(x: Double(q.x).within(1e7), y: Double(q.y).within(1e7))
        }
        anchor = try p(.anchor); inHandle = try p(.inHandle); outHandle = try p(.outHandle)
        kind = try c.decode(Kind.self, forKey: .kind)
    }

    public func applying(_ t: CGAffineTransform) -> PathNode {
        var n = self
        n.anchor = anchor.applying(t); n.inHandle = inHandle.applying(t); n.outHandle = outHandle.applying(t)
        return n
    }
}
