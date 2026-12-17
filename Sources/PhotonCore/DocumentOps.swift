import CoreGraphics
import Foundation

/// Whole-document operations from the Image menu (owner: transform agent). Pure functions on
/// `PhotonDocument`, so photon-cli and the app share them.
public enum CanvasAnchor: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
}

public enum DocumentOps {
    /// Image Size: scales the canvas and every layer (transforms, unlinked masks, paths, text size).
    public static func resizeImage(_ doc: PhotonDocument, width: Int, height: Int) -> PhotonDocument { doc }   // stub
    /// Canvas Size: changes the canvas, keeping layers where they are relative to `anchor`.
    public static func resizeCanvas(_ doc: PhotonDocument, width: Int, height: Int, anchor: CanvasAnchor) -> PhotonDocument { doc }   // stub
    /// Image Rotation: quarter turns clockwise (1…3) and flips of the whole canvas.
    public static func rotateCanvas(_ doc: PhotonDocument, quarterTurns: Int, flipHorizontal: Bool = false, flipVertical: Bool = false) -> PhotonDocument { doc }   // stub
    /// Crop (C) / Crop to Selection: `rect` in canvas px; angle in degrees rotates the canvas first.
    public static func crop(_ doc: PhotonDocument, to rect: CGRect, angle: Double = 0) -> PhotonDocument { doc }   // stub
    /// Reveal All: grows the canvas to show every layer's full bounds.
    public static func revealAll(_ doc: PhotonDocument) -> PhotonDocument { doc }   // stub
    /// Trim: crops away transparent edges (bounds of visible content).
    public static func trimRect(_ doc: PhotonDocument, renderer: DocumentRenderer) -> CGRect? { nil }   // stub
}
