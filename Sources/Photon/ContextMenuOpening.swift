import AppKit

extension NSMenu {
    /// Opens it as a context menu. An open menu takes the whole Mac's keyboard, even from a hidden
    /// window, so automated runs only say that it opened: what the person at the Mac is typing in
    /// another app must never end up here.
    @MainActor func open(with event: NSEvent, for view: NSView) {
        guard LRSystem.harness else { NSMenu.popUpContextMenu(self, with: event, for: view); return }
        delegate?.menuWillOpen?(self)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: self)
        delegate?.menuDidClose?(self)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: self)
    }
}
