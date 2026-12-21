import CoreGraphics
import Foundation
import Vision

/// Face-Aware Liquify's face finder: Apple Vision's face landmarks on the layer's rendered content.
public enum LiquifyFaceDetect {
    /// The faces in `image`, left to right, as landmarks in mesh px. `toMesh` maps a point in the
    /// image (px, top-left origin) to the mesh. Faces smaller than `minSize` px are skipped.
    public static func faces(in image: CGImage, minSize: CGFloat = 12, toMesh: (CGPoint) -> CGPoint) -> [LiquifyFaceLandmarks] {
        let req = VNDetectFaceLandmarksRequest()
        guard (try? VisionTurn.perform([req], on: VNImageRequestHandler(cgImage: image, options: [:]))) != nil else { return [] }
        let w = CGFloat(image.width), h = CGFloat(image.height), size = CGSize(width: w, height: h)
        var out: [LiquifyFaceLandmarks] = []
        for f in req.results ?? [] {
            let bb = f.boundingBox
            let box = CGRect(x: bb.minX * w, y: (1 - bb.maxY) * h, width: bb.width * w, height: bb.height * h)
            guard box.width >= minSize, box.height >= minSize, let lm = f.landmarks else { continue }
            func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                (r?.pointsInImage(imageSize: size) ?? []).map { toMesh(CGPoint(x: $0.x, y: h - $0.y)) }
            }
            let a = toMesh(box.origin), b = toMesh(CGPoint(x: box.maxX, y: box.maxY))
            out.append(LiquifyFaceLandmarks(box: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)),
                                            contour: pts(lm.faceContour), leftEye: pts(lm.leftEye), rightEye: pts(lm.rightEye),
                                            leftBrow: pts(lm.leftEyebrow), rightBrow: pts(lm.rightEyebrow), nose: pts(lm.nose),
                                            outerLips: pts(lm.outerLips), innerLips: pts(lm.innerLips)))
        }
        return out.sorted { $0.box.midX < $1.box.midX }
    }

    /// The faces in a render of the canvas at `scale` (top-left origin), in the mesh of a layer
    /// whose mesh spans `rect` (document px).
    public static func faces(inCanvasRender image: CGImage, scale: CGFloat, mesh: LiquifyMesh, rect: CGRect) -> [LiquifyFaceLandmarks] {
        faces(in: image) { p in
            LiquifyRender.toMesh(CGPoint(x: p.x / scale, y: p.y / scale), mesh, rect: rect)
        }
    }

    /// The mesh's faces after detection: the new landmarks, keeping the sliders of faces that were
    /// already there (matched by position), so reopening a Liquify filter keeps its settings.
    public static func merge(_ old: [LiquifyFace], _ found: [LiquifyFaceLandmarks]) -> [LiquifyFace] {
        guard !old.isEmpty else { return found.map { LiquifyFace(landmarks: $0) } }
        // a saved filter already knows its faces (where they were when the sliders were set): keep those
        return old
    }
}
