import Foundation
import ImageCaptureCore

/// Cameras on the USB cable, through Apple's ImageCaptureCore.
///
/// Looking for them can make macOS ask for permission, so it only happens when a person starts tethered
/// capture: tests, check runs and agents are refused here, before the framework is touched.
public enum TetherHardware {
    /// Why this process mustn't look for cameras; nil when it may.
    public static var refusal: String? {
        let p = ProcessInfo.processInfo
        if p.arguments.contains("--harness") || p.environment["PHOTON_WINDOW_SCREEN"] != nil { return "A check run doesn't look for real cameras." }
        if NSClassFromString("XCTestCase") != nil || p.processName.contains("xctest") || p.processName.contains("swiftpm-testing")
            || Bundle.allBundles.contains(where: { $0.bundlePath.hasSuffix(".xctest") }) || p.arguments.contains(where: { $0.contains(".xctest") }) {
            return "A test doesn't look for real cameras."
        }
        return nil
    }

    @MainActor public static func source() -> any TetherCameraSource { HardwareSource() }
}

@MainActor private final class HardwareSource: NSObject, TetherCameraSource {
    private(set) var cameras: [any TetherCamera] = []
    var onChange: (() -> Void)?
    private var browser: ICDeviceBrowser?

    func start() throws {
        if let r = TetherHardware.refusal { throw TetherFailure.refused(r) }
        guard browser == nil else { return }
        let b = ICDeviceBrowser()
        b.delegate = self
        b.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
        browser = b
        b.start()
    }

    func stop() {
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        cameras = []
    }

    private func add(_ d: ICDevice) {
        guard let c = d as? ICCameraDevice, !cameras.contains(where: { ($0 as? HardwareCamera)?.device === c }) else { return }
        cameras.append(HardwareCamera(c))
        onChange?()
    }

    private func remove(_ d: ICDevice) {
        for c in cameras { if let h = c as? HardwareCamera, h.device === d { h.unplugged() } }
        cameras.removeAll { ($0 as? HardwareCamera)?.device === d }
        onChange?()
    }
}

extension HardwareSource: @preconcurrency ICDeviceBrowserDelegate {
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) { add(device) }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { remove(device) }
}

@MainActor private final class HardwareCamera: NSObject, TetherCamera {
    let device: ICCameraDevice
    let id: String
    var name: String { device.name ?? "Camera" }
    private(set) var settings = TetherSettings()
    var onEvent: ((TetherEvent) -> Void)?

    private var files: [String: ICCameraFile] = [:]
    private var cataloged = false, wanted = false
    private var coming: [UUID: CheckedContinuation<URL, Error>] = [:]
    /// The properties the camera says it has, among those shown.
    private var properties: [UInt16] = []

    init(_ d: ICCameraDevice) {
        device = d
        id = d.persistentIDString ?? d.serialNumberString ?? d.uuidString ?? "\(d.usbVendorID)-\(d.usbProductID)-\(d.usbLocationID)"
        super.init()
    }

    /// Only what the camera lists among its capabilities: many bodies leave it out, Sony's among them in some modes.
    var canTrigger: Bool { device.capabilities.contains(ICDeviceCapability.cameraDeviceCanTakePicture.rawValue) }

    func connect() {
        wanted = true
        device.delegate = self
        if device.hasOpenSession { if cataloged { ready() } } else { device.requestOpenSession() }
    }

    func disconnect() {
        wanted = false
        if device.hasOpenSession { device.requestCloseSession() }
        device.delegate = nil
    }

    func unplugged() {
        coming.values.forEach { $0.resume(throwing: TetherFailure.disconnected) }
        coming = [:]
        cataloged = false
        onEvent?(.gone)
    }

    func takePicture() async throws {
        guard device.hasOpenSession else { throw TetherFailure.disconnected }
        guard canTrigger else { throw TetherFailure.cannotTrigger }
        device.requestTakePicture()
    }

    // MARK: Files

    private func tether(_ f: ICCameraFile) -> TetherFile {
        let id = "\(f.ptpObjectHandle)/\(f.name ?? "")"
        files[id] = f
        return TetherFile(id: id, name: f.name ?? "Photo", folder: f.parentFolder?.name ?? "", size: Int64(f.fileSize), date: f.creationDate ?? f.modificationDate)
    }

    /// Every file among `items`, and a RAW that's only named as its JPEG's partner.
    private func all(_ items: [ICCameraItem]) -> [ICCameraFile] {
        var out: [ICCameraFile] = []
        for f in items.compactMap({ $0 as? ICCameraFile }) {
            for g in [f, f.pairedRawImage].compactMap({ $0 }) where !out.contains(where: { $0 === g }) { out.append(g) }
        }
        return out
    }

    private func ready() {
        cataloged = true
        onEvent?(.ready(all(device.mediaFiles ?? []).map(tether)))
        ask()
    }

    func download(_ file: TetherFile, into folder: URL, as name: String) async throws -> URL {
        guard device.hasOpenSession, let f = files[file.id] else { throw TetherFailure.disconnected }
        let key = UUID()
        // copies only: ICDeleteAfterSuccessfulDownload is never given
        let options: [ICDownloadOption: Any] = [.downloadsDirectoryURL: folder, .saveAsFilename: name, .overwrite: false]
        return try await withCheckedThrowingContinuation { c in
            coming[key] = c
            let progress = f.requestDownload(options: options) { saved, error in
                Task { @MainActor in
                    guard let c = self.coming.removeValue(forKey: key) else { return }
                    if let error { c.resume(throwing: self.failure(error)) } else { c.resume(returning: folder.appendingPathComponent(saved ?? name)) }
                }
            }
            watch(key, progress)
        }
    }

    /// Gives up on a transfer that hasn't moved for a minute, so the ones after it aren't held up for ever.
    private func watch(_ key: UUID, _ progress: Progress?) {
        Task {
            var last = -1.0, still = 0
            while coming[key] != nil {
                try? await Task.sleep(for: .seconds(5))
                let now = progress?.fractionCompleted ?? 0
                still = now == last ? still + 5 : 0
                last = now
                guard still >= 60, let c = coming.removeValue(forKey: key) else { continue }
                progress?.cancel()
                c.resume(throwing: TetherFailure.camera("The camera stopped sending it."))
            }
        }
    }

    private func failure(_ e: Error) -> TetherFailure {
        if !device.hasOpenSession { return .disconnected }
        let n = e as NSError
        // ICReturnConnection…: the driver or the session went away
        return (-21400 ... -21343).contains(n.code) ? .disconnected : .camera(n.localizedDescription)
    }

    // MARK: Settings

    /// Asks which of the four settings the camera has, then what they are. A camera that keeps them to
    /// itself (most Sony bodies use codes of their own) shows none.
    private func ask() {
        guard device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) else { return }
        send(PTP.command(PTP.getDeviceInfo)) { [weak self] d in
            guard let self, let info = d.flatMap(PTP.deviceInfo), info.operations.contains(PTP.getDevicePropValue) else { return }
            properties = PTP.shown.filter(info.properties.contains)
            properties.forEach(read)
        }
    }

    private func read(_ p: UInt16) {
        send(PTP.command(PTP.getDevicePropValue, UInt32(p))) { [weak self] d in
            guard let self else { return }
            let v = d.flatMap { PTP.words(p, $0) }
            switch p {
            case PTP.exposureTime: settings.shutter = v
            case PTP.fNumber: settings.aperture = v
            case PTP.exposureIndex: settings.iso = v
            default: settings.whiteBalance = v
            }
            onEvent?(.settings(settings))
        }
    }

    private func send(_ c: Data, _ done: @escaping @MainActor (Data?) -> Void) {
        device.requestSendPTPCommand(c, outData: nil) { a, b, error in
            let d = error == nil ? PTP.answer(a, b) : nil
            Task { @MainActor in done(d) }
        }
    }
}

extension HardwareCamera: @preconcurrency ICCameraDeviceDelegate {
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        if let error { onEvent?(.failed("The camera couldn't be opened: \(error.localizedDescription) Another program (Photos, Image Capture, Imaging Edge) may be using it.")) }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { if wanted { unplugged() } }
    func didRemove(_ device: ICDevice) { unplugged() }
    func device(_ device: ICDevice, didEncounterError error: (any Error)?) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { ready() }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        // while the card is being read, these are what was on it
        if cataloged { onEvent?(.added(all(items).map(tether))) }
    }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) { onEvent?(.capabilities) }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        if let p = PTP.changedProperty(eventData), properties.contains(p) { read(p) }
    }
}
