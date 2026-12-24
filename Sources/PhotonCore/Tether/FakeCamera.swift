import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A made-up camera for tests and check runs: it takes pictures, and can be unplugged in the middle of
/// one, send a name twice, or send a file that's damaged.
@MainActor public final class FakeCamera: TetherCamera {
    public let id: String
    public let name: String
    public private(set) var canTrigger: Bool
    public var settings: TetherSettings
    public var onEvent: ((TetherEvent) -> Void)?

    /// The card, in the order things were put on it. Nothing here ever takes a file off.
    public private(set) var card: [(file: TetherFile, data: Data)] = []
    public private(set) var plugged = true
    /// How many files were asked for.
    public private(set) var downloads = 0
    /// The next so many transfers come over scrambled.
    public var garbleNext = 0
    /// What the shutter makes: names without an extension get these.
    public var shootsRaw = false
    /// Seconds a transfer takes, for the pictures of the bar.
    public var delay = 0.0
    private var pullAfter: Int?
    private var connected = false
    private var handle = 0, number = 100

    public init(id: String = "fake-1", name: String = "Test Camera", canTrigger: Bool = true, settings: TetherSettings = TetherSettings()) {
        self.id = id; self.name = name; self.canTrigger = canTrigger; self.settings = settings
    }

    public func connect() {
        guard plugged else { onEvent?(.gone); return }
        connected = true
        onEvent?(.ready(card.map(\.file)))
    }

    public func disconnect() { connected = false }

    public func takePicture() async throws {
        guard plugged, connected else { throw TetherFailure.disconnected }
        guard canTrigger else { throw TetherFailure.cannotTrigger }
        number += 1
        let stem = String(format: "DSC%05d", number)
        let shade = UInt8(60 + number * 37 % 160)
        press((shootsRaw ? ["ARW", "JPG"] : ["JPG"]).map { ("\(stem).\($0)", Self.picture("a.\($0)", shade: shade, width: $0 == "ARW" ? 120 : 300, height: $0 == "ARW" ? 80 : 200)) })
    }

    public func download(_ file: TetherFile, into folder: URL, as name: String) async throws -> URL {
        guard plugged, let d = card.first(where: { $0.file.id == file.id })?.data else { throw TetherFailure.disconnected }
        downloads += 1
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        let out = folder.appendingPathComponent(name)
        if let n = pullAfter {
            pullAfter = nil
            try d.prefix(n).write(to: out)
            pullCable()
            throw TetherFailure.disconnected
        }
        if !plugged { throw TetherFailure.disconnected }
        if garbleNext > 0 { garbleNext -= 1; try Data(d.map { $0 ^ 0x5A }).write(to: out) } else { try d.write(to: out) }
        return out
    }

    // MARK: What happens to it

    /// Puts a file on the card without a word (a photo taken while the cable was out).
    @discardableResult
    public func put(_ name: String, _ data: Data, folder: String = "100TEST", date: Date = Date()) -> TetherFile {
        handle += 1
        let f = TetherFile(id: "h\(handle)", name: name, folder: folder, size: Int64(data.count), date: date)
        card.append((f, data))
        return f
    }

    /// The camera's own shutter: these files appear on the card, and the camera says so.
    public func press(_ files: [(String, Data)], folder: String = "100TEST") {
        let new = files.map { put($0.0, $0.1, folder: folder) }
        if plugged, connected { onEvent?(.added(new)) }
    }

    public func change(_ s: TetherSettings) { settings = s; onEvent?(.settings(s)) }
    public func allowTrigger(_ on: Bool) { canTrigger = on; onEvent?(.capabilities) }

    /// Unplugs it now, or once `afterBytes` of the next file have come over.
    public func pullCable(afterBytes: Int? = nil) {
        if let afterBytes { pullAfter = afterBytes; return }
        plugged = false; connected = false
        onEvent?(.gone)
    }

    /// The same camera plugged in again, its files under new handles.
    public func replugged(emptyCard: Bool = false) -> FakeCamera {
        let c = FakeCamera(id: id, name: name, canTrigger: canTrigger, settings: settings)
        c.handle = handle + 1000; c.number = number; c.shootsRaw = shootsRaw; c.delay = delay
        if !emptyCard { for (f, d) in card { c.put(f.name, d, folder: f.folder, date: f.date ?? Date()) } }
        return c
    }

    /// A small picture in the format `name` says. A RAW's is a TIFF, which macOS
    /// only takes for one while it's small.
    public nonisolated static func picture(_ name: String, shade: UInt8 = 120, width w: Int = 64, height h: Int = 48) -> Data {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, v = Int(shade) + (x * 60 / w) - (y * 40 / h) + (x &* 31 &+ y &* 17) % 9
            px[i] = UInt8(clamping: v + 12); px[i + 1] = UInt8(clamping: v); px[i + 2] = UInt8(clamping: v - 18)
        } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                         decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let ext = (name as NSString).pathExtension.lowercased()
        let type: UTType = PhotoScanner.rawExtensions.contains(ext) || ext.hasPrefix("tif") ? .tiff : ext == "png" ? .png : .jpeg
        let out = NSMutableData(), d = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(d)
        return out as Data
    }
}

/// Where the made-up cameras are plugged in.
@MainActor public final class FakeCameraSource: TetherCameraSource {
    public private(set) var cameras: [any TetherCamera] = []
    public var onChange: (() -> Void)?
    public private(set) var isLooking = false
    private var plugged: [FakeCamera]

    public init(_ cameras: [FakeCamera] = []) { plugged = cameras }

    public func start() throws { isLooking = true; publish() }
    public func stop() { isLooking = false; cameras = [] }
    public func plug(_ c: FakeCamera) { plugged.removeAll { $0.id == c.id }; plugged.append(c); publish() }
    public func unplug(_ c: FakeCamera) { plugged.removeAll { $0 === c }; c.pullCable(); publish() }

    private func publish() {
        guard isLooking else { return }
        cameras = plugged.filter(\.plugged)
        onChange?()
    }
}
