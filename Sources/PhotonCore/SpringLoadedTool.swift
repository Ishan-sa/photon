import Foundation

/// Photoshop's spring-loaded tools: hold a tool's key and that tool is yours until the key comes
/// back up, then the tool you were on returns. A quick tap (shorter than `holdThreshold`, with the
/// tool unused) switches for good, as before. Released in the middle of a drag, the return waits
/// for the drag to end.
///
/// The app feeds it key and pointer events and applies the tool it hands back; it knows nothing
/// of tools itself, so it is the same for Compose's tools or any other set.
public struct SpringLoadedTool<Tool: Hashable & Sendable>: Sendable {
    /// Longer than this between key down and key up counts as a hold. Photoshop's own is about
    /// a third of a second.
    public static var holdThreshold: TimeInterval { 0.3 }

    /// A key held right now with a borrowed tool.
    public struct Hold: Sendable, Equatable {
        public var keyCode: UInt16
        /// The tool to go back to.
        public var previous: Tool
        /// The tool the key gave.
        public var borrowed: Tool
        public var downAt: TimeInterval
        /// The borrowed tool was used (a click or drag on the canvas) while the key was down.
        public var used = false
        /// The key came up mid-drag: return when the drag ends.
        public var releasePending = false
    }

    public private(set) var hold: Hold?

    public init() {}

    public var isHolding: Bool { hold != nil }

    /// A tool key went down and switched `from` → `to` (call it only when the tool did change).
    /// A second tool key while one is held keeps the first tool as the one to return to.
    public mutating func keyDown(keyCode: UInt16, from: Tool, to: Tool, at time: TimeInterval) {
        guard from != to else { return }
        let back = hold?.previous ?? from
        hold = back == to ? nil : Hold(keyCode: keyCode, previous: back, borrowed: to, downAt: time)
    }

    /// The pointer went down on the canvas.
    public mutating func noteUse() {
        hold?.used = true
    }

    /// A key came up. Returns the tool to switch back to, if it's time.
    /// `current` is the tool now (if it's no longer the borrowed one, the user picked another
    /// tool some other way and nothing is returned); `dragging` says a canvas drag is on.
    public mutating func keyUp(keyCode: UInt16, at time: TimeInterval, current: Tool, dragging: Bool) -> Tool? {
        guard let h = hold, h.keyCode == keyCode else { return nil }
        guard current == h.borrowed else { hold = nil; return nil }
        guard h.used || time - h.downAt >= Self.holdThreshold else {
            hold = nil                                       // a tap: the new tool stays
            return nil
        }
        if dragging {
            hold?.releasePending = true
            return nil
        }
        hold = nil
        return h.previous
    }

    /// A canvas drag ended. Returns the tool to switch back to if the key came up during it.
    public mutating func dragEnded(current: Tool) -> Tool? {
        guard let h = hold, h.releasePending else { return nil }
        hold = nil
        return current == h.borrowed ? h.previous : nil
    }

    /// The app lost the keyboard (another app came forward, a sheet opened) with a key still
    /// down: the key-up will never come, so return now.
    public mutating func abandon(current: Tool) -> Tool? {
        guard let h = hold else { return nil }
        hold = nil
        return current == h.borrowed ? h.previous : nil
    }

    /// Forget the hold without returning (the tool was changed some other way).
    public mutating func cancel() { hold = nil }
}
