import AppKit

/// Automated runs (`--harness`, or `PHOTON_WINDOW_SCREEN` set) never come to the front: the person at the Mac
/// goes on typing in their own app. Not asking for focus isn't enough, since SwiftUI and AppKit ask by themselves
/// when an app starts. So the run has no Dock icon, and every request to be activated does nothing.
enum QuietRun {
    static let on = CommandLine.arguments.contains("--harness") || AppDelegate.wantedScreen != nil
    /// `PHOTON_TRACE_FOCUS=1` prints who asked, and whether the app was ever in front.
    static let traces = ProcessInfo.processInfo.environment["PHOTON_TRACE_FOCUS"] != nil

    /// The style of a floating panel. A "nonactivating" one takes the keyboard while another app stays in front,
    /// which is right for a person clicking in it and wrong for an automated run.
    static var floating: NSWindow.StyleMask { on ? [] : .nonactivatingPanel }

    /// Called before the app object starts up (`PhotonApp`'s first property).
    @MainActor static func start() {
        guard on else { return }
        exchange(NSApplication.self, "activateIgnoringOtherApps:", #selector(NSApplication.photonRefuseIgnoring(_:)))
        exchange(NSApplication.self, "activate", #selector(NSApplication.photonRefuse))
        exchange(NSRunningApplication.self, "activateWithOptions:", #selector(NSRunningApplication.photonRefuseOptions(_:)))
        NSApplication.shared.setActivationPolicy(.accessory)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            print("focus: Photon came to the front")
        }
    }

    private static func exchange(_ c: AnyClass, _ old: String, _ new: Selector) {
        guard let a = class_getInstanceMethod(c, NSSelectorFromString(old)), let b = class_getInstanceMethod(c, new) else { return }
        method_exchangeImplementations(a, b)
    }

    static func asked(_ how: String) {
        guard traces else { return }
        print("focus: refused \(how), asked by", Thread.callStackSymbols.dropFirst(2).prefix(6).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst().prefix(3).joined(separator: " ") }.joined(separator: " < "))
    }
}

extension NSApplication {
    @objc fileprivate func photonRefuseIgnoring(_ others: Bool) { QuietRun.asked("activate(ignoringOtherApps:)") }
    @objc fileprivate func photonRefuse() { QuietRun.asked("activate()") }
}

extension NSRunningApplication {
    @objc fileprivate func photonRefuseOptions(_ options: NSApplication.ActivationOptions) -> Bool { QuietRun.asked("NSRunningApplication.activate"); return false }
}

/// A panel a check clicks in. AppKit takes the first click in a window that isn't key as a click to bring the app
/// forward, except in a nonactivating panel that is key. This one says it is key and can never become it, so clicks
/// arrive and the keyboard stays with the person's own app.
final class QuietPanel: NSPanel {
    override var isKeyWindow: Bool { QuietRun.on || super.isKeyWindow }
    override var canBecomeKey: Bool { !QuietRun.on && super.canBecomeKey }
    override func makeKey() { if !QuietRun.on { super.makeKey() } }
}
