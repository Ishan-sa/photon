import AppKit
import Observation

/// What menu commands go by that SwiftUI can't see change: the clipboard, an open dialog, what has the
/// keyboard. Reading it while a menu is made has the menu made again when it changes.
@MainActor @Observable final class MenuConditions {
    static let shared = MenuConditions()
    private var turn = 0

    private init() {
        // another app's copy, and what has the keyboard, by the time a menu opens
        let c = NotificationCenter.default
        c.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            let menu = (n.object as? NSMenu).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { if menu == NSApp.mainMenu.map(ObjectIdentifier.init) { Self.changed() } }
        }
        c.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Self.changed() } }
    }

    static func read() { _ = shared.turn }
    static func changed() { shared.turn &+= 1 }
}
