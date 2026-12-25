import AppKit
import Foundation

/// The only way Photon starts another program with a photo.
public protocol ExternalLauncher: Sendable {
    func open(_ files: [URL], with app: ExternalApp) async throws
}

/// Nothing is started: the app's test harness and the tests.
public final class StubLauncher: ExternalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(files: [URL], app: ExternalApp)] = []
    public init() {}
    public var opened: [(files: [URL], app: ExternalApp)] { lock.withLock { list } }
    public func open(_ files: [URL], with app: ExternalApp) async throws { lock.withLock { list.append((files, app)) } }
}

public struct WorkspaceLauncher: ExternalLauncher {
    public init() {}

    /// Never from a harness run or a test, whoever asks.
    static var isAutomated: Bool {
        let p = ProcessInfo.processInfo
        return p.arguments.contains("--harness") || p.environment["PHOTON_NO_LAUNCH"] != nil || p.processName.contains("xctest") || p.processName.contains("swiftpm-testing")
            || NSClassFromString("XCTestCase") != nil
    }

    public func open(_ files: [URL], with app: ExternalApp) async throws {
        guard !Self.isAutomated else { throw ExternalEditError.launching("Automated runs don't start other programs.") }
        var url = URL(fileURLWithPath: app.path)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard let id = app.bundleID, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { throw ExternalEditError.missing(app.name) }
            url = u
        }
        do { _ = try await NSWorkspace.shared.open(files, withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration()) }
        catch { throw ExternalEditError.launching("“\(app.name)” couldn't be opened: \(error.localizedDescription)") }
    }
}

public enum ExternalEditing {
    nonisolated(unsafe) public static var launcher: any ExternalLauncher = WorkspaceLauncher.isAutomated ? StubLauncher() : WorkspaceLauncher()
}

/// Files handed to other programs: tells when one was saved, once it's all there.
public struct ExternalEditTracker: Sendable {
    private struct File: Sendable { var shown: String?; var last: String? }
    private var files: [URL: File] = [:]

    public init() {}
    public var isEmpty: Bool { files.isEmpty }
    public var tracked: [URL] { files.keys.sorted { $0.path < $1.path } }

    public mutating func track(_ url: URL) { let s = SafeFiles.stamp(url); files[url] = File(shown: s, last: s) }
    public mutating func forget(_ url: URL) { files[url] = nil }

    /// The files saved since they were last shown. One that's still being written (it changed since
    /// the last look, or its format says it isn't finished) waits: `more` says to look again soon.
    public mutating func check() -> (saved: [URL], more: Bool) {
        var saved: [URL] = [], more = false
        for (u, f) in files {
            guard let now = SafeFiles.stamp(u) else { continue }                // between a delete and a rename
            if now == f.shown { files[u]?.last = now; continue }
            if now != f.last { files[u]?.last = now; more = true; continue }
            if FileWholeness.problem(u) != nil { continue }                     // the next change is noticed again
            files[u]?.shown = now
            saved.append(u)
        }
        return (saved.sorted { $0.path < $1.path }, more)
    }
}
