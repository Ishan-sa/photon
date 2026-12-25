import CoreGraphics
import CoreImage
import Foundation

// Moving and transforming alpha channels, as Photoshop's Move tool and Free Transform do when a
// channel is selected: the selected part of the channel (all of it without a selection) is lifted
// out, the hole takes the background colour's grey, and the piece goes back where it was put.
// The app keeps the piece between drags (Channels/ChannelMove.swift), so moving it again doesn't
// cut what is under it now.

/// Part of an alpha channel, lifted out. Maps are in the unit canvas (0…1, y down), so a piece
/// works at any size.
public struct ChannelPiece: Sendable {
    /// The channel with the hole filled.
    public private(set) var rest: SelectionBitmap
    /// The channel as it was.
    public private(set) var piece: SelectionBitmap
    /// How much of each pixel was lifted; nil = everything.
    public private(set) var cover: SelectionBitmap?

    /// `cover` is the selection at `v`'s size. `keep` leaves the channel as it is under the piece (⌥).
    public init(_ v: SelectionBitmap, cover: SelectionBitmap?, fill: UInt8, keep: Bool = false) {
        piece = v; self.cover = cover; rest = v
        guard !keep else { return }
        guard let cover else { rest = SelectionBitmap(width: v.width, height: v.height, value: fill); return }          // (black, white or a grey of the colours' own 8 bits)
        rest = SelectionBitmap(width: v.width, height: v.height, value: fill).laid(over: v, by: cover)
    }

    /// The canvas map `H` (canvas px, y down) in the unit canvas.
    public static func unit(_ H: Matrix3, canvas: CGSize) -> Matrix3 {
        let w = Double(max(canvas.width, 1)), h = Double(max(canvas.height, 1))
        return Matrix3.scale(1 / w, 1 / h) * H * Matrix3.scale(w, h)
    }

    /// A smaller copy, for showing a drag.
    public func scaled(maxEdge: Int) -> ChannelPiece {
        let k = Double(maxEdge) / Double(max(piece.width, piece.height, 1))
        guard k < 1 else { return self }
        let w = max(1, Int((Double(piece.width) * k).rounded())), h = max(1, Int((Double(piece.height) * k).rounded()))
        func small(_ b: SelectionBitmap) -> SelectionBitmap {
            let m = CGAffineTransform(scaleX: CGFloat(w) / CGFloat(b.width), y: CGFloat(h) / CGFloat(b.height))
            return SelectionBitmap(b.ciImage.clampedToExtent().transformed(by: m, highQualityDownsample: true), width: w, height: h, deep: b.deep != nil)
        }
        var o = self
        o.rest = small(rest); o.piece = small(piece); o.cover = cover.map(small)
        return o
    }

    /// The channel with the piece put down through `map`.
    public func placed(_ map: Matrix3) -> SelectionBitmap {
        let w = piece.width, h = piece.height
        let H = (Matrix3.scale(Double(w), Double(h)) * map * Matrix3.scale(1 / Double(w), 1 / Double(h))).normalized
        let dx = H.m[2].rounded(), dy = H.m[5].rounded()
        if (H * Matrix3.translate(-dx, -dy)).isApproximatelyIdentity(1e-7), abs(H.m[2] - dx) < 1e-6, abs(H.m[5] - dy) < 1e-6,
           abs(dx) < 1e6, abs(dy) < 1e6 { return shifted(Int(dx), Int(dy)) }
        return SelectionBitmap(image(map), width: w, height: h, deep: piece.deep != nil)
    }

    /// The piece put down through `map` and left there: a copy of it is what moves on (⌥).
    public func stamped(_ map: Matrix3) -> ChannelPiece {
        var o = self
        o.rest = placed(map)
        return o
    }

    /// Moved by whole pixels: the numbers as they were.
    private func shifted(_ dx: Int, _ dy: Int) -> SelectionBitmap {
        var out = rest
        let w = piece.width, h = piece.height
        let xs = max(0, dx)..<max(max(0, dx), min(w, w + dx)), ys = max(0, dy)..<max(max(0, dy), min(h, h + dy))
        guard !xs.isEmpty else { return out }
        if let from16 = piece.deep {
            var to16 = rest.wide
            let m = cover?.wide
            for y in ys {
                let to = y * w, from = (y - dy) * w - dx
                for x in xs {
                    let a = m.map { Int($0[from + x]) } ?? 65535
                    guard a > 0 else { continue }
                    let over = Int(from16[from + x]) * a, below = Int(to16[to + x]) * (65535 - a)
                    to16[to + x] = UInt16((over + below + 32767) / 65535)
                }
            }
            return SelectionBitmap(width: w, height: h, deep: to16)
        }
        for y in ys {
            let to = y * w, from = (y - dy) * w - dx
            guard let cover else {
                out.pixels.replaceSubrange((to + xs.lowerBound)..<(to + xs.upperBound), with: piece.pixels[(from + xs.lowerBound)..<(from + xs.upperBound)])
                continue
            }
            for x in xs where cover.pixels[from + x] > 0 {
                let a = Int(cover.pixels[from + x])
                out.pixels[to + x] = UInt8((Int(piece.pixels[from + x]) * a + Int(out.pixels[to + x]) * (255 - a) + 127) / 255)
            }
        }
        return out
    }

    /// The same as a grey image, the piece's size.
    public func image(_ map: Matrix3) -> CIImage {
        let w = Double(piece.width), h = Double(piece.height), ext = CGRect(x: 0, y: 0, width: w, height: h)
        let H = Matrix3.scale(w, h) * map * Matrix3.scale(1 / w, 1 / h)
        // edges: the piece carries on past its own, its cover stops there
        let pad = ext.insetBy(dx: -2, dy: -2)
        let values = piece.ciImage.clampedToExtent().cropped(to: pad)
        let shown = (cover?.ciImage ?? CIImage(color: .white).cropped(to: ext)).composited(over: CIImage(color: .black)).cropped(to: pad)
        let m = Self.warp(shown, H, height: h).composited(over: CIImage(color: .black)).cropped(to: ext)
        return Self.warp(values, H, height: h).composited(over: CIImage(color: .black)).cropped(to: ext)
            .applyingFilter("CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: rest.ciImage, kCIInputMaskImageKey: m]).cropped(to: ext)
    }

    /// `i` (y up) through `H` (px, y down, in a picture `h` tall).
    private static func warp(_ i: CIImage, _ H: Matrix3, height h: Double) -> CIImage {
        let flip = Matrix3([1, 0, 0, 0, -1, h, 0, 0, 1]), U = (flip * H * flip).normalized
        if abs(U.m[6]) < 1e-9, abs(U.m[7]) < 1e-9 {
            return i.transformed(by: CGAffineTransform(a: U.m[0], b: U.m[3], c: U.m[1], d: U.m[4], tx: U.m[2], ty: U.m[5]), highQualityDownsample: true)
        }
        let e = i.extent
        func at(_ x: CGFloat, _ y: CGFloat) -> CIVector { CIVector(cgPoint: U.map(CGPoint(x: x, y: y)) ?? CGPoint(x: x, y: y)) }
        return i.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": at(e.minX, e.maxY), "inputTopRight": at(e.maxX, e.maxY), "inputBottomRight": at(e.maxX, e.minY), "inputBottomLeft": at(e.minX, e.minY),
        ])
    }
}

extension DocumentChannels {
    /// The selected part of an alpha channel (`selection` nil: all of it), lifted out.
    public static func lift(_ id: UUID, selection: Mask?, background: RGB, keep: Bool = false, in doc: PhotonDocument, package: DocumentPackage) throws -> ChannelPiece {
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        let v = values(s, in: doc, package: package)
        let cover = selection.map { DocumentSelection.bitmap($0, width: v.width, height: v.height, rasters: DocumentSelection.rasters(package), deep: doc.canvas.deepMasks) }
        if let cover, cover.isEmpty(threshold: 1) { throw ChannelError.failed("Could not complete your request because the selected area is empty.") }
        return ChannelPiece(v, cover: cover, fill: UInt8((min(max(DocumentMasks.grey(background), 0), 1) * 255).rounded()), keep: keep)
    }

    /// Moves, scales, turns or distorts (the canvas map `H`, px, y down) the selected part of an
    /// alpha channel, or all of it.
    public static func transform(_ id: UUID, by H: Matrix3, selection: Mask? = nil, background: RGB, keep: Bool = false,
                                 in doc: inout PhotonDocument, package: DocumentPackage) throws {
        let p = try lift(id, selection: selection, background: background, keep: keep, in: doc, package: package)
        try set(id, to: p.placed(ChannelPiece.unit(H, canvas: doc.size)), in: &doc, package: package)
    }
}
