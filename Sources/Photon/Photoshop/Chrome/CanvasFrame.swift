import AppKit
import CoreImage
import IOSurface
import PhotonCore

/// One finished picture of the canvas, in memory the screen reads directly. (As a CGImage it was
/// copied on the main thread each time, about 10 ms a frame, which every drag felt.)
struct CanvasFrame: @unchecked Sendable {
    let surface: IOSurface
    let colorSpace: CGColorSpace
    /// Canvas px, top-left origin.
    let rect: CGRect

    /// The picture as an image, for snapshots.
    var image: CGImage? {
        let ci = CIImage(ioSurface: surface, options: [.colorSpace: colorSpace])
        return DocCanvasNSView.context.createCGImage(ci, from: ci.extent, format: surface.pixelFormat == CanvasFramePool.deep ? .RGBA16 : .RGBA8,
                                                     colorSpace: colorSpace)
    }
}

/// The canvas's surfaces, used in turn: one on screen, one the screen may still be letting go of,
/// one being drawn. Used on the canvas's render queue only.
final class CanvasFramePool: @unchecked Sendable {
    static let deep = OSType(0x52476841)            // 'RGhA', half floats
    private static let plain = OSType(0x42475241)   // 'BGRA'

    private var surfaces: [IOSurface] = []
    private var last: IOSurface?

    /// Draws `area` of `image` (Core Image coordinates). `deep`: 16 bits, so a 16-bit document has
    /// no 8-bit steps before the display's own.
    func render(_ image: CIImage, area: CGRect, rect: CGRect, deep: Bool, colorSpace: CGColorSpace, context: CIContext) -> CanvasFrame? {
        let w = Int(area.width), h = Int(area.height)
        guard w > 0, h > 0, let s = surface(w, h, deep ? Self.deep : Self.plain, colorSpace) else { return nil }
        let to = CIRenderDestination(ioSurface: unsafeBitCast(s, to: IOSurfaceRef.self))
        to.colorSpace = colorSpace
        to.alphaMode = .premultiplied
        do {
            _ = try context.startTask(toClear: to)
            _ = try context.startTask(toRender: image, from: area, to: to, at: .zero).waitUntilCompleted()
        } catch { return nil }
        last = s
        return CanvasFrame(surface: s, colorSpace: colorSpace, rect: rect)
    }

    private func surface(_ w: Int, _ h: Int, _ format: OSType, _ space: CGColorSpace) -> IOSurface? {
        surfaces.removeAll { $0.width != w || $0.height != h || $0.pixelFormat != format }
        // never the one handed over last: it may not have reached the screen yet
        if let s = surfaces.first(where: { !$0.isInUse && $0 !== last }) { tag(s, space); return s }
        guard let s = IOSurface(properties: [.width: w, .height: h, .pixelFormat: format, .bytesPerElement: format == Self.deep ? 8 : 4]) else { return nil }
        tag(s, space)
        if surfaces.count >= 4 { surfaces.removeFirst() }
        surfaces.append(s)
        return s
    }

    private func tag(_ s: IOSurface, _ space: CGColorSpace) {
        if let p = space.copyPropertyList() { IOSurfaceSetValue(unsafeBitCast(s, to: IOSurfaceRef.self), kIOSurfaceColorSpace, p) }
    }
}
