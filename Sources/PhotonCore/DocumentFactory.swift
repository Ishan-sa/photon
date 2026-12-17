import CoreGraphics
import Foundation

/// Making documents and layers from files (owner: files agent). Shared by the app and photon-cli.
public enum DocumentBackground: String, Codable, CaseIterable, Sendable { case white, black, transparent, color }

public struct DocumentPreset: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var width: Int
    public var height: Int
    public var ppi: Double
    public static let all: [DocumentPreset] = [
        DocumentPreset(name: "A4", width: 2480, height: 3508, ppi: 300),
        DocumentPreset(name: "Instagram Portrait", width: 1080, height: 1350, ppi: 72),
        DocumentPreset(name: "Instagram Square", width: 1080, height: 1080, ppi: 72),
        DocumentPreset(name: "Story", width: 1080, height: 1920, ppi: 72),
        DocumentPreset(name: "HD 1920 × 1080", width: 1920, height: 1080, ppi: 72),
        DocumentPreset(name: "4K 3840 × 2160", width: 3840, height: 2160, ppi: 72),
    ]
}

public enum DocumentFactory {
    /// A new blank document; non-transparent backgrounds get a locked Background fill layer.
    public static func blank(width: Int, height: Int, ppi: Double = 300, background: DocumentBackground = .white,
                             color: RGB = RGB(1, 1, 1), colorSpace: DocColorSpace = .sRGB) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: width, height: height, ppi: ppi, colorSpace: colorSpace))   // stub
    }

    /// Edit in Photoshop Mode: a document the size of the photo's cropped output whose locked
    /// Background is the photo (embedded into `package`, with a copy of `settings`).
    public static func fromPhoto(_ photo: URL, settings: EditSettings, into package: DocumentPackage) throws -> PhotonDocument {
        throw DocumentError.unreadable(photo, "not implemented")   // stub
    }

    /// Place Embedded: an image layer for `file`, embedded into `package`, fitted inside the canvas.
    public static func imageLayer(for file: URL, canvas: DocCanvas, into package: DocumentPackage,
                                  settings: EditSettings? = nil) throws -> DocLayer {
        throw DocumentError.unreadable(file, "not implemented")   // stub
    }

    /// A pasted / merged bitmap as an image layer (embedded PNG), placed at `at` (canvas px centre).
    public static func imageLayer(for image: CGImage, name: String, canvas: DocCanvas, into package: DocumentPackage,
                                  center: CGPoint? = nil) throws -> DocLayer {
        throw DocumentError.unreadable(package.directory, "not implemented")   // stub
    }

    /// Where Edit in Photoshop saves: `<photo name>.photon` beside it, or `-2`, `-3`… if taken.
    public static func documentURL(besides photo: URL) -> URL {
        let dir = photo.deletingLastPathComponent(), base = photo.deletingPathExtension().lastPathComponent
        var url = dir.appendingPathComponent("\(base).\(DocumentPackage.pathExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(n).\(DocumentPackage.pathExtension)"); n += 1
        }
        return url
    }
}
