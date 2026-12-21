import CoreGraphics
import Foundation

/// Writes packages' `preview.jpg` (filmstrip, Start screen, Quick Look) in the background.
///
/// A save writes `document.json` straight away and calls `refresh`, which deletes the package's
/// old preview at once and renders the new one off the main thread: the preview on disk is
/// always either the saved document's or missing, never an older state's. A newer refresh of
/// the same package wins over an older one still rendering. Quitting waits for the renders in
/// flight (`waitForPending`), so a quit right after ⌘S still leaves the right preview.
public final class PackagePreviews: @unchecked Sendable {
    public static let shared = PackagePreviews()

    private let lock = NSLock()
    private var latest: [String: Int] = [:]
    /// Packages a save has refreshed: `fillIn` leaves them alone.
    private var refreshed: Set<String> = []
    private var counter = 0
    private let group = DispatchGroup()
    // user-initiated, not utility: ⌘S asked for it, and Quit may be waiting on it (a busy Mac starved
    // utility renders for over 10 s in the tests)
    private let queue = DispatchQueue(label: "com.ishansachdeva.photon.previews", qos: .userInitiated, attributes: .concurrent)

    public init() {}

    private static func key(_ p: DocumentPackage) -> String { p.directory.standardizedFileURL.path }

    /// Marks `package`'s preview out of date (removes it now) and writes `render()`'s image there
    /// in the background, unless a newer refresh of the package came first. `written` runs (on
    /// the background queue) after the file is written.
    public func refresh(_ package: DocumentPackage, quality: Double = 0.85, render: @escaping @Sendable () -> CGImage?,
                        written: (@Sendable () -> Void)? = nil) {
        let key = Self.key(package)
        lock.lock()
        counter += 1
        let generation = counter
        latest[key] = generation
        refreshed.insert(key)
        try? FileManager.default.removeItem(at: package.previewURL)
        lock.unlock()
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            let image = render()
            lock.lock()
            defer { lock.unlock() }
            guard latest[key] == generation else { return }
            latest[key] = nil
            guard let image, FileManager.default.fileExists(atPath: package.directory.path) else { return }
            do { try DocumentPackage.writeJPEG(image, to: package.previewURL, quality: quality) } catch { return }
            written?()
        }
    }

    /// Writes a preview only if the package has none and no refresh is pending (a new package's
    /// first preview, which a save may beat).
    public func fillIn(_ package: DocumentPackage, quality: Double = 0.85, render: @escaping @Sendable () -> CGImage?,
                       written: (@Sendable () -> Void)? = nil) {
        let key = Self.key(package)
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            let image = render()
            lock.lock()
            defer { lock.unlock() }
            guard !refreshed.contains(key), let image, FileManager.default.fileExists(atPath: package.directory.path),
                  !FileManager.default.fileExists(atPath: package.previewURL.path) else { return }
            do { try DocumentPackage.writeJPEG(image, to: package.previewURL, quality: quality) } catch { return }
            written?()
        }
    }

    /// True while a preview is being made for `package`.
    public func isPending(_ package: DocumentPackage) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return latest[Self.key(package)] != nil
    }

    /// Blocks until every preview in flight is written (quitting). False on timeout.
    @discardableResult
    public func waitForPending(timeout: TimeInterval = 60) -> Bool {
        group.wait(timeout: .now() + timeout) == .success
    }
}
