import AppKit
import PhotonCore
import SwiftUI

/// Harness for Photon ▸ Settings (with --harness):
///   --settings-png <file>   draws the Settings window to a PNG, on throwaway settings and keys
///   --settings-custom       first sets Select Subject's own-server engine up (a localhost URL; no keys)
///   --settings-scroll <y>   scrolls the form down by y points before drawing
///   --settings-tab general  draws the General tab (default: AI & Remove)
@MainActor enum SettingsHarness {
    static var window: NSWindow?

    static func run(_ a: [String]) {
        func value(_ f: String) -> String? { a.firstIndex(of: f).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard let out = value("--settings-png") else { return }
        // never the person's own settings or keys
        let suite = "com.ishansachdeva.photon.settings-harness"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        CloudProvider.store = UserDefaults(suiteName: suite)!
        KeychainStore.service = "com.ishansachdeva.photon.settings-harness"
        SubjectModel.folder = FileManager.default.temporaryDirectory.appendingPathComponent("photon-settings-harness-models")
        if a.contains("--settings-custom") { SubjectSettings.customEndpoint = "http://localhost:9999/subject" }
        let host = NSHostingView(rootView: SettingsView(tab: value("--settings-tab") == "general" ? .general : .engines))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 720), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Settings"
        w.contentView = host
        if let screen = AppDelegate.targetScreen {
            w.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - w.frame.width - 20, y: screen.visibleFrame.maxY - w.frame.height - 20))
        }
        w.orderFrontRegardless()
        window = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if let y = value("--settings-scroll").flatMap(Double.init), let sv = find(NSScrollView.self, in: host) {
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                print("settings-png:", out, "now uses:", SubjectEngines.plan().primary.id)
            }
        }
    }

    static func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? {
        if let t = v as? T { return t }
        for s in v.subviews { if let t = find(type, in: s) { return t } }
        return nil
    }
}
