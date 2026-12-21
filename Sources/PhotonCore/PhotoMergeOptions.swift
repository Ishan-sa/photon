import Foundation

/// Lightroom Classic's Photo ▸ Photo Merge: HDR…, Panorama…, HDR Panorama….
public enum PhotoMergeKind: String, Codable, CaseIterable, Sendable {
    case hdr, pano, hdrPano = "hdr-pano"

    /// The menu item ("HDR…" etc. carry the ellipsis in the menu).
    public var title: String {
        switch self { case .hdr: "HDR"; case .pano: "Panorama"; case .hdrPano: "HDR Panorama" }
    }
    /// The dialog's title: "HDR Merge Preview", "Panorama Merge Preview", "HDR Panorama Merge Preview".
    public var dialogTitle: String { title + " Merge Preview" }
    /// What Lightroom adds to the first photo's name: "-HDR", "-Pano", "-HDR-Pano".
    public var suffix: String {
        switch self { case .hdr: "-HDR"; case .pano: "-Pano"; case .hdrPano: "-HDR-Pano" }
    }
}

/// HDR Merge Preview's options (Lightroom's defaults: Auto Align and Auto Settings on, Deghost
/// Amount None, Create Stack off).
public struct HDRMergeOptions: Codable, Equatable, Sendable {
    public enum Deghost: String, Codable, CaseIterable, Sendable {
        case none, low, medium, high
        public var label: String { rawValue.capitalized }
    }
    public var autoAlign = true
    public var autoSettings = true
    public var deghost: Deghost = .none
    public var showDeghostOverlay = false
    public var createStack = false
    public init() {}
}

/// Panorama Merge Preview's options (Lightroom's defaults: Auto Select Projection on, Boundary
/// Warp 0, Fill Edges off, Auto Crop on, Create Stack off).
public struct PanoMergeOptions: Codable, Equatable, Sendable {
    public enum Projection: String, Codable, CaseIterable, Sendable {
        case spherical, cylindrical, perspective
        public var label: String { rawValue.capitalized }
    }
    public var autoSelectProjection = true
    public var projection: Projection = .spherical
    /// 0…100.
    public var boundaryWarp: Double = 0
    public var fillEdges = false
    public var autoCrop = true
    public var createStack = false
    /// HDR Panorama: the HDR merge of each bracket (Lightroom uses its HDR settings here).
    public var autoSettings = true
    public init() {}
}

/// The last settings used, for the "headless" ⇧ variants (Lightroom keeps them between merges).
public struct PhotoMergeMemory: Codable, Equatable, Sendable {
    public var hdr = HDRMergeOptions()
    public var pano = PanoMergeOptions()
    public init() {}

    static let key = "photoMerge.lastSettings"

    public static func load(_ defaults: UserDefaults = .standard) -> PhotoMergeMemory {
        guard let d = defaults.data(forKey: key), let m = try? JSONDecoder().decode(PhotoMergeMemory.self, from: d) else { return PhotoMergeMemory() }
        return m
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.key) }
    }
}

public enum PhotoMergeError: Error, LocalizedError, Equatable {
    case needTwo
    case cantAlign(String)
    case cantStitch(String)
    case unreadable(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .needTwo: "Select two or more photos to merge."
        case .cantAlign(let s): "Unable to merge: \(s)"
        case .cantStitch(let s): "Unable to merge the photos. \(s)"
        case .unreadable(let s): "Can't read \(s)."
        case .cancelled: "Cancelled."
        }
    }
}

public enum PhotoMergeNaming {
    /// "<first>-HDR.dng" beside the first photo; "-HDR-2.dng" etc. when that's taken.
    public static func outputURL(for sources: [URL], kind: PhotoMergeKind, fileManager: FileManager = .default) -> URL {
        let first = sources.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.first ?? sources[0]
        let dir = first.deletingLastPathComponent()
        let stem = first.deletingPathExtension().lastPathComponent + kind.suffix
        var url = dir.appendingPathComponent(stem + ".dng")
        var n = 2
        while fileManager.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(stem)-\(n).dng"); n += 1
        }
        return url
    }
}
