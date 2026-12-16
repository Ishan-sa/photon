import AppKit
import Foundation

/// Calls `onChange` on the main thread, coalesced, when files appear, disappear or are replaced
/// in any watched folder (sidecars are saved by rename, so every save shows up), and whenever the
/// app becomes active, which also covers drives where folder events don't arrive.
@MainActor
final class FolderWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private var activation: NSObjectProtocol?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange() }
        }
    }

    func watch(_ folders: Set<URL>) {
        stop()
        for folder in folders {
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
            s.setCancelHandler { close(fd) }
            s.resume()
            sources.append(s)
        }
    }

    func stop() {
        sources.forEach { $0.cancel() }
        sources = []
        pending?.cancel()
    }

    /// One call for a burst of events (a save is a create, a write and a rename).
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onChange() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    isolated deinit {
        stop()
        if let activation { NotificationCenter.default.removeObserver(activation) }
    }
}
