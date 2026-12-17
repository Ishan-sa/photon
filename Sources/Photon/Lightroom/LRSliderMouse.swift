import AppKit
import PhotonCore
import SwiftUI

/// The Develop slider under the pointer: Lightroom moves it with ↑ / ↓ (⇧ for more) while the
/// pointer is over it. Each slider row marks itself with an invisible AppKit view; LRKeys asks
/// here, before anything else uses the arrows, which marked row is under the pointer.
@MainActor
enum HoveredSlider {
    private static let markers = NSHashTable<NudgeMarkerView>.weakObjects()
    /// Harness: where the pointer is (window points, top-left origin) instead of the real one.
    static var harnessPoint: CGPoint?

    static func register(_ v: NudgeMarkerView) { markers.add(v) }

    /// The marked row under the pointer in `window`.
    static func marker(in window: NSWindow) -> NudgeMarkerView? {
        var p = window.mouseLocationOutsideOfEventStream
        if let h = harnessPoint { p = NSPoint(x: h.x, y: (window.contentView?.bounds.height ?? 0) - h.y) }
        return markers.allObjects
            .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.shownRect.contains($0.convert(p, from: nil)) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// ↑ / ↓ (⇧ for the large step) with the pointer over a slider: true if one took it.
    static func handle(_ e: NSEvent) -> Bool {
        guard e.keyCode == LRKeyCode.up || e.keyCode == LRKeyCode.down,
              e.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let w = e.window ?? NSApp.keyWindow, let m = marker(in: w), let nudge = m.nudge else { return false }
        nudge(e.keyCode == LRKeyCode.up, e.modifierFlags.contains(.shift))
        return true
    }
}

extension View {
    /// ↑ / ↓ move this slider row while the pointer is over it (Lightroom).
    func nudgesWithArrows(_ nudge: @escaping (_ up: Bool, _ large: Bool) -> Void) -> some View {
        background(NudgeMarker(nudge: nudge))
    }
}

private struct NudgeMarker: NSViewRepresentable {
    let nudge: (Bool, Bool) -> Void
    func makeNSView(context: Context) -> NudgeMarkerView {
        let v = NudgeMarkerView()
        v.nudge = nudge
        HoveredSlider.register(v)
        return v
    }
    func updateNSView(_ v: NudgeMarkerView, context: Context) { v.nudge = nudge }
}

final class NudgeMarkerView: NSView {
    var nudge: ((Bool, Bool) -> Void)?
    var shownRect: NSRect { bounds.intersection(visibleRect) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A slider's number, Lightroom's way: drag it left or right to scrub the value, click it to
/// type one (Return sets it, Esc puts the old one back).
struct ScrubbyValue: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: FloatingPointFormatStyle<Double>
    var width: CGFloat = 52
    var dimmed = false
    /// A drag: begin, live values, end (one undo step).
    let begin: () -> Void
    let live: (Double) -> Void
    let end: () -> Void
    /// A typed value.
    let commit: (Double) -> Void

    @State private var editing = false
    @State private var text = ""
    @State private var start: Double?
    @State private var began = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .focused($focused)
                    .onAppear { text = value.formatted(format); focused = true }
                    .onSubmit { finish(commit: true) }
                    .onExitCommand { finish(commit: false) }                // Esc: the old value stays
                    .onChange(of: focused) { _, f in if !f { finish(commit: true) } }
            } else {
                Text(value.formatted(format))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(dimmed ? .secondary : .primary)
                    .overlay {
                        MouseTracker(cursor: .resizeLeftRight, threshold: 2,
                                     onClick: { editing = true },
                                     onDrag: { m in
                                         guard let s = start else { return }
                                         if !began { began = true; begin() }
                                         live(SliderNudge.scrubbed(s, dx: m.translation.width, range: range, step: step))
                                     },
                                     onEnd: { _ in
                                         start = nil
                                         if began { began = false; end() }
                                     },
                                     onPress: { _ in start = value })
                    }
                    .help("Drag left or right to change, click to type a value")
            }
        }
        .multilineTextAlignment(.trailing)
        .textFieldStyle(.plain)
        .font(.callout.monospacedDigit())
        .frame(width: width)
    }

    private func finish(commit ok: Bool) {
        guard editing else { return }
        editing = false
        guard ok else { return }
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "+", with: "")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "%°K")))
        if let v = Double(cleaned), v != value { commit(min(max(v, range.lowerBound), range.upperBound)) }
    }
}

/// Lightroom's target icon beside a panel's group: turns the Targeted Adjustment Tool on for it.
struct TargetButton: View {
    @Bindable var model: LibraryModel
    let target: TargetedAdjustment

    private var keys: String {
        switch target {
        case .toneCurve: "⌥⇧⌘T"
        case .hue: "⌥⇧⌘H"
        case .saturation: "⌥⇧⌘S"
        case .luminance: "⌥⇧⌘L"
        case .bwMix: "⌥⇧⌘G"
        }
    }

    var body: some View {
        let on = model.targeted == target
        Button { model.toggleTargeted(target) } label: {
            Image(systemName: "scope").font(.system(size: 11, weight: on ? .bold : .regular))
                .foregroundStyle(on ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .help("Targeted Adjustment (\(keys)): drag up or down on the photo to change the \(target.label.lowercased()) of what's under the pointer")
    }
}
