import Foundation

// Tethered capture talks to a camera through these: ImageCaptureCore's (TetherHardware.swift) when a
// person starts it, and a made-up one (FakeCamera.swift) in tests and check runs. There is nothing here
// that deletes: what's on the camera's card stays there.

/// One file on a camera.
public struct TetherFile: Hashable, Sendable, Identifiable {
    /// The camera's handle for it while it stays connected.
    public var id: String
    public var name: String
    /// The folder it's in on the card ("100MSDCF").
    public var folder: String
    /// As the camera announces it; 0 when it doesn't say.
    public var size: Int64
    public var date: Date?

    public init(id: String, name: String, folder: String = "", size: Int64 = 0, date: Date? = nil) {
        self.id = id; self.name = name; self.folder = folder; self.size = size; self.date = date
    }

    /// The same file after the camera was unplugged and its handles were given out again.
    var key: String { "\(folder)/\(name)|\(size)|\(date.map { Int($0.timeIntervalSince1970) } ?? 0)" }
    /// The frame it belongs to: a RAW and its JPEG have the same.
    var frame: String { (folder + "/" + (name as NSString).deletingPathExtension).lowercased() }
}

/// What the camera says it's set to; nil where it doesn't say.
public struct TetherSettings: Equatable, Sendable {
    public var shutter: String?, aperture: String?, iso: String?, whiteBalance: String?
    public init(shutter: String? = nil, aperture: String? = nil, iso: String? = nil, whiteBalance: String? = nil) {
        self.shutter = shutter; self.aperture = aperture; self.iso = iso; self.whiteBalance = whiteBalance
    }
    public var isEmpty: Bool { self == TetherSettings() }
    /// The ones it reported, with Lightroom's names.
    public var shown: [(name: String, value: String)] {
        [("Shutter", shutter), ("Aperture", aperture), ("ISO", iso), ("WB", whiteBalance)].compactMap { n, v in v.map { (n, $0) } }
    }
}

public enum TetherFailure: LocalizedError, Equatable, Sendable {
    /// The cable, or the camera went to sleep.
    case disconnected
    case cannotTrigger
    /// Looking for cameras isn't allowed here (a test, a check run, an agent).
    case refused(String)
    case camera(String)

    public var errorDescription: String? {
        switch self {
        case .disconnected: "The camera isn't connected any more."
        case .cannotTrigger: "This camera doesn't let macOS press its shutter. Use the camera's own button: the photos still come over."
        case .refused(let why): why
        case .camera(let words): words
        }
    }
}

public enum TetherEvent: Sendable {
    /// Its card has been read: these files were there already.
    case ready([TetherFile])
    case added([TetherFile])
    case settings(TetherSettings)
    /// What it can do changed (`canTrigger`).
    case capabilities
    case gone
    case failed(String)
}

@MainActor public protocol TetherCamera: AnyObject {
    /// The same for the same camera each time it's plugged in.
    var id: String { get }
    var name: String { get }
    /// Whether macOS may press its shutter; only the camera knows, and it can change with its USB mode.
    var canTrigger: Bool { get }
    var settings: TetherSettings { get }
    var onEvent: ((TetherEvent) -> Void)? { get set }
    func connect()
    func takePicture() async throws
    /// Copies `file` into `folder` as `name`, which isn't there yet.
    func download(_ file: TetherFile, into folder: URL, as name: String) async throws -> URL
    func disconnect()
}

@MainActor public protocol TetherCameraSource: AnyObject {
    var cameras: [any TetherCamera] { get }
    var onChange: (() -> Void)? { get set }
    /// Starts looking. The real one can make macOS ask, so only a person's click calls this.
    func start() throws
    func stop()
}
