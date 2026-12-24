import AppKit
import PhotonCore

// Owner: painting agent. Photoshop's number keys: 1…9 = 10…90%, 0 = 100%, two quick digits = the
// exact value (4 then 5 = 45%, 0 then 5 = 5%). With a painting tool they set its opacity (⇧: its
// flow); with any other tool they set the selected layers' Opacity (⇧: Fill).

@MainActor enum PaintKeys {
    /// Tools whose own opacity the number keys set.
    static let paintingTools: Set<PSTool> = [.brush, .pencil, .eraser, .magicEraser, .gradient, .paintBucket, .cloneStamp, .healing,
                                             .dodge, .burn, .sponge]     // O tools: Exposure / Flow (shortcuts agent)
    /// How long a first digit waits for a second one.
    static let window: TimeInterval = 0.8

    private struct Pending { var time: TimeInterval; var digit: Int; var shift: Bool; var tool: PSTool; var doc: UUID }
    private static var pending: Pending?
    private static var gestureToken = 0
    /// The first digit's History step is still open for a second one.
    private static var stepOpen = false

    /// Handles a number key (no ⌘/⌥/⌃; ⇧ allowed). True if it was one.
    static func handle(_ e: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        let digits: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
                                     82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]
        guard let d = digits[e.keyCode] else { return false }
        digit(d, shift: e.modifierFlags.contains(.shift), at: e.timestamp, doc: doc, session: session)
        return true
    }

    /// One digit. `at`: when the key went down (system uptime), not when the app got to it: while a big
    /// document redraws after the 4, a quick 5 waits in line and still makes 45.
    static func digit(_ d: Int, shift: Bool, at time: TimeInterval? = nil, doc: DocumentModel, session: DocumentSession) {
        let now = time ?? ProcessInfo.processInfo.systemUptime
        let tool = session.tool
        var value: Double
        var second = false
        if let p = pending, now - p.time < window, p.shift == shift, p.tool == tool, p.doc == doc.id {
            value = Double(p.digit * 10 + d)
            pending = nil
            second = true
        } else {
            value = d == 0 ? 100 : Double(d * 10)
            pending = Pending(time: now, digit: d, shift: shift, tool: tool, doc: doc.id)
        }
        value = min(max(value, 0), 100)
        if paintingTools.contains(tool) {
            let s = PaintSettings.shared
            switch (tool, shift) {
            case (.gradient, false): s.gradientOpacity = max(1, value)
            case (.paintBucket, false): s.bucketOpacity = max(1, value)
            case (.magicEraser, false): EraserSettings.shared.magicOpacity = max(1, value)
            case (.gradient, true), (.paintBucket, true), (.magicEraser, true): break
            case (_, false): session.brushOpacity = max(1, value)
            case (_, true): session.brushFlow = max(1, value)
            }
            return
        }
        layerOpacity(value / 100, fill: shift, second: second, doc: doc)
    }

    /// The selected layers' Opacity (or Fill). A two-digit value stays one History step.
    private static func layerOpacity(_ v: Double, fill: Bool, second: Bool, doc: DocumentModel) {
        let ids = doc.selectedLayers.filter { !$0.isBackground }.map(\.id)
        guard !ids.isEmpty else { NSSound.beep(); return }
        let label = fill ? "Fill Opacity" : "Opacity Change"
        if !second || !stepOpen { doc.beginGesture(label: label) }
        stepOpen = !second
        doc.live { d in for id in ids { d.update(id) { l in if fill { l.fill = v } else { l.opacity = v } } } }
        gestureToken += 1
        let token = gestureToken
        if second {
            doc.endGesture(label: label)
        } else {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(window))
                if gestureToken == token { stepOpen = false; doc.endGesture(label: label) }
            }
        }
    }
}
