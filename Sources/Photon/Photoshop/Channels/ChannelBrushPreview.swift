import CoreGraphics
import Foundation
import PhotonCore

/// A Blur, Sharpen or Smudge stroke on alpha channels while the button is down: worked out on small
/// copies of the channels and shown by ChannelPreview. The stroke itself is done at full size when
/// it ends (`DocumentChannels.brush`).
@MainActor final class ChannelBrushPreview {
    private struct One {
        let id: UUID
        let base: SelectionBitmap
        /// Smudge: the channel being worked on. Blur and Sharpen: the channel with the effect all over.
        var patch: PixelPatch
        /// Blur and Sharpen: how much of the effect shows.
        var shown: [Float]
        var finger: PixelBrush.Finger?
    }

    private let doc: DocumentModel
    private let k: CGFloat, w: Int, h: Int, radius: CGFloat, hardness: Float, focus: Bool
    private let selection: SelectionBitmap?
    private var all: [One] = []
    private var dabber: PaintRaster.Dabber

    init(_ job: PixelBrush.Job, on ids: [UUID], doc: DocumentModel, scale: CGFloat) {
        let c = doc.document.canvas
        self.doc = doc
        k = min(1, scale, 1600 / CGFloat(max(c.width, c.height, 1)))
        w = max(1, Int((CGFloat(c.width) * k).rounded())); h = max(1, Int((CGFloat(c.height) * k).rounded()))
        radius = max(job.radius * k, 0.5)
        hardness = Float(min(max(job.hardness / 100, 0), 1))
        focus = job.isFocus
        dabber = PaintRaster.Dabber(spacing: job.spacing(radius))
        let (w, h) = (w, h)
        selection = doc.selection.map { DocumentSelection.bitmap($0, width: w, height: h, rasters: DocumentSelection.rasters(doc.package)) }
        for id in ids {
            let alpha = doc.document.alpha(id).map { SelectionBitmap(DocumentChannels.picture($0, width: w, height: h, package: doc.package), width: w, height: h) }
            guard let base = alpha ?? DocumentChannels.maskPicture(of: id, in: doc.document, width: w, height: h, renderer: doc.renderer), var img = DocumentChannels.brushSource(base) else { continue }
            if job.isFocus, let f = PixelBrush.focus(img, job.kind == .blur ? .blur : .sharpen, strength: job.strength, protectDetail: job.protectDetail, scale: Double(k)) {
                img = PixelBrush.apply(job.mode, result: f, over: img) ?? f
            }
            guard let p = PixelPatch(cgImage: img) else { continue }
            all.append(One(id: id, base: base, patch: p, shown: job.isFocus ? [Float](repeating: 0, count: w * h) : [],
                           finger: job.isFocus ? nil : .init(radius: radius, hardness: job.hardness, strength: job.strength / 100, color: job.finger.map(DocumentChannels.grey))))
        }
    }

    /// More of the stroke, canvas px.
    func add(_ points: [CGPoint]) {
        let dabs = points.flatMap { dabber.add(CGPoint(x: $0.x * k, y: $0.y * k)) }.map(\.0)
        guard !dabs.isEmpty else { return }
        for i in all.indices {
            if focus { stamp(dabs, on: i); continue }
            var finger = all[i].finger
            all[i].finger = nil                       // worked on in place, not copied
            finger?.smudge(&all[i].patch, dabs: dabs)
            all[i].finger = finger
        }
        ChannelPreview.shared.show(.values(Dictionary(uniqueKeysWithValues: all.map { ($0.id, picture($0)) })), on: all.map(\.id), in: doc)
    }

    private func stamp(_ dabs: [CGPoint], on i: Int) {
        for c in dabs {
            let x0 = max(0, Int(c.x - radius)), x1 = min(w - 1, Int(c.x + radius) + 1), y0 = max(0, Int(c.y - radius)), y1 = min(h - 1, Int(c.y + radius) + 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 { for x in x0...x1 {
                let f = PixelBrush.falloff(Float(hypot(CGFloat(x) + 0.5 - c.x, CGFloat(y) + 0.5 - c.y) / radius), hardness: hardness)
                if f > 0 { all[i].shown[y * w + x] += (1 - all[i].shown[y * w + x]) * min(f, 1) }
            } }
        }
    }

    private func picture(_ o: One) -> SelectionBitmap {
        var out = o.base
        out.pixels.withUnsafeMutableBufferPointer { to in
            o.patch.px.withUnsafeBufferPointer { px in
                for n in 0..<(w * h) {
                    var a: Float = focus ? o.shown[n] : 1
                    if let s = selection { a *= Float(s.pixels[n]) / 255 }
                    guard a > 0 else { continue }
                    let was = Float(to[n])
                    to[n] = UInt8(min(max(was + (px[n * 4] * 255 - was) * a, 0), 255).rounded())
                }
            }
        }
        return out
    }
}
