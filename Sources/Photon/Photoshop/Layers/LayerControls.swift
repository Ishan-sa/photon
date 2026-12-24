import AppKit
import PhotonCore
import SwiftUI

/// Photoshop's numeric field with a scrubby label: drag the label sideways to change the value
/// (⌥-drag for finer steps, ⇧-drag for steps of ten), type a value, press ↑ / ↓ in the field
/// (⇧ for ten), or open the little slider with the arrow. A drag, a typed value, an arrow press or
/// the slider is one History step.
struct ScrubbyField: View {
    let label: String
    let value: Double
    var range: ClosedRange<Double> = 0...100
    var suffix = "%"
    var decimals = 0
    var fieldWidth: CGFloat = 34
    /// Points of drag per unit.
    var pointsPerUnit: Double = 2
    var showsSlider = true
    var enabled = true
    let begin: () -> Void
    let set: (Double) -> Void
    let end: () -> Void

    @State private var dragStart: Double?
    /// The value while it's dragged (`PanelsWait`).
    @State private var dragged: Double?
    /// Where the current stretch of the drag began (it restarts when ⌥ or ⇧ changes, so the value
    /// doesn't jump) and which of the two were down.
    @State private var dragOrigin: CGFloat = 0
    @State private var dragKeys = (fine: false, coarse: false)
    @State private var showSlider = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private var step: Double { FieldStepping.naturalStep(decimals: decimals) }
    private func clamp(_ v: Double) -> Double { FieldStepping.clamp(v, range) }
    private func format(_ v: Double) -> String { FieldStepping.format(v, decimals: decimals) }

    var body: some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onHover { inside in
                    guard enabled else { return }
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in scrub(g.translation.width) }
                    .onEnded { _ in
                        guard dragStart != nil else { return }
                        dragStart = nil
                        PanelsWait.isOn = false
                        end()
                        dragged = nil
                    })
                .help("Drag to change (⌥ finer, ⇧ by 10)")
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.caption.monospacedDigit())
                .focused($focused)
                .frame(width: fieldWidth)
                .padding(.horizontal, 3).padding(.vertical, 1)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 3))
                .onSubmit { submit() }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .psArrowSteps(focused: focused) { up, shift in arrow(up: up, shift: shift) }
            if !suffix.isEmpty { Text(suffix).font(.caption).foregroundStyle(.secondary) }
            if showsSlider {
                Button { showSlider.toggle() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showSlider, arrowEdge: .bottom) {
                    Slider(value: Binding(get: { dragged ?? value }, set: { v in
                        let n = clamp(v.rounded())
                        if PanelsWait.isOn { dragged = n; text = format(n) }
                        set(n)
                    }), in: range) { editing in
                        PanelsWait.isOn = editing
                        if editing { begin() } else { end(); dragged = nil }
                    }
                    .controlSize(.small)
                    .frame(width: 160)
                    .padding(10)
                }
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onAppear { text = format(value) }
        .onDisappear { if dragged != nil { PanelsWait.isOn = false } }
        .onChange(of: value) { _, v in if !focused || dragStart != nil { text = format(v) } }
    }

    /// A drag on the label: ⌥ ten times finer, ⇧ in tens (Photoshop's scrubby sliders).
    private func scrub(_ dx: CGFloat) {
        guard enabled else { return }
        let f = NSEvent.modifierFlags
        let keys = (fine: f.contains(.option) && !f.contains(.shift), coarse: f.contains(.shift))
        if dragStart == nil {
            dragStart = value; dragOrigin = 0; dragKeys = keys
            PanelsWait.isOn = true
            begin()
        } else if keys != dragKeys {
            dragStart = dragged ?? value; dragOrigin = dx; dragKeys = keys
        }
        let v = FieldStepping.scrub(start: dragStart!, points: Double(dx - dragOrigin), pointsPerUnit: pointsPerUnit, step: step,
                                    fine: keys.fine, coarse: keys.coarse, in: range)
        dragged = v
        text = format(v)
        set(v)
    }

    /// ↑ / ↓ in the field: from what it shows (typed or not), one History step per press.
    private func arrow(up: Bool, shift: Bool) {
        guard enabled else { return }
        let base = text == format(value) ? value : FieldStepping.parse(text) ?? value
        let v = FieldStepping.arrow(base, up: up, step: step, shift: shift, in: range)
        text = format(v)
        guard v != value else { return }
        begin(); set(v); end()
    }

    /// Enter or leaving the field: the typed value, if it was changed.
    private func submit() {
        guard text != format(value) else { return }
        guard let typed = FieldStepping.parse(text) else { text = format(value); return }
        let v = clamp(FieldStepping.snap(typed, to: step))
        text = format(v)
        if v != value { begin(); set(v); end() }
    }
}

/// Photoshop's blend-mode list, grouped as in its popup (Pass Through first for groups).
enum BlendMenu {
    static let groups: [[PhotonCore.BlendMode]] = PhotonCore.BlendMode.menuGroups
    /// Whether the front document's mode has it (Lab lacks some).
    @MainActor static func has(_ m: PhotonCore.BlendMode) -> Bool { m.available(in: DocumentSession.shared.active?.document.canvas.colorSpace ?? .sRGB) }
}

/// A Picker's items for every blend mode, in Photoshop's groups with separators between them.
struct BlendModePickerItems: View {
    var body: some View {
        ForEach(Array(BlendMenu.groups.enumerated()), id: \.offset) { i, g in
            if i > 0 { Divider() }
            ForEach(g, id: \.self) { m in Text(m.label).tag(m).selectionDisabled(!BlendMenu.has(m)) }
        }
    }
}

/// The blend popup at the top of the Layers panel; nil = Pass Through.
struct BlendModePopup: View {
    let mode: PhotonCore.BlendMode?
    let allowsPassThrough: Bool
    var enabled = true
    let set: (PhotonCore.BlendMode?) -> Void

    var body: some View {
        Menu {
            if allowsPassThrough {
                Button("Pass Through") { set(nil) }
                Divider()
            }
            ForEach(Array(BlendMenu.groups.enumerated()), id: \.offset) { i, g in
                if i > 0 { Divider() }
                ForEach(g, id: \.self) { m in
                    Button { set(m) } label: {
                        if m == mode { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                    }
                    .disabled(!BlendMenu.has(m))
                }
            }
        } label: {
            Text(mode?.label ?? "Pass Through").font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
        .disabled(!enabled)
        .help("Blend mode")
    }
}

/// Lock: transparency, pixels, position, all.
struct LockButtons: View {
    let locks: LayerLocks?
    let isBackground: Bool
    let toggle: (DocumentModel.LockKind, Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Text("Lock:").font(.caption).foregroundStyle(.secondary)
            button(.transparency, "checkerboard.rectangle", "Lock transparent pixels", locks?.transparency ?? false)
            button(.pixels, "paintbrush.pointed.fill", "Lock image pixels", locks?.pixels ?? false)
            button(.position, "arrow.up.and.down.and.arrow.left.and.right", "Lock position", locks?.position ?? false)
            button(.all, "lock.fill", "Lock all", (locks?.all ?? false) || isBackground)
        }
    }

    private func button(_ kind: DocumentModel.LockKind, _ symbol: String, _ help: String, _ on: Bool) -> some View {
        Button { toggle(kind, !on) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .frame(width: 20, height: 18)
                .foregroundStyle(on ? Color.white : Color.secondary)
                .background(on ? Color(white: 0.32) : .clear, in: RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .disabled(locks == nil || isBackground)
        .help(help)
    }
}

/// The Layers panel's "Kind" filter: show only some kinds of layer.
enum LayerKindFilter: String, CaseIterable, Identifiable {
    case pixel, adjustment, type, shape, smartObject
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .pixel: "photo"
        case .adjustment: "circle.lefthalf.filled"
        case .type: "textformat"
        case .shape: "square.on.circle"
        case .smartObject: "doc.richtext"
        }
    }
    var help: String {
        switch self {
        case .pixel: "Pixel layers"
        case .adjustment: "Adjustment and fill layers"
        case .type: "Type layers"
        case .shape: "Shape layers"
        case .smartObject: "Smart objects"
        }
    }
    func matches(_ l: DocLayer) -> Bool {
        switch (self, l.content) {
        case (.pixel, .paint): true
        case (.adjustment, .adjustment), (.adjustment, .fill): true
        case (.type, .text): true
        case (.shape, .shape): true
        case (.smartObject, .image): true
        default: false
        }
    }
}

/// A small icon for a layer kind, for rows without a pixel thumbnail and as the fallback.
struct LayerKindIcon: View {
    let layer: DocLayer
    var size: CGFloat = 30

    var body: some View {
        switch layer.content {
        case .paint where layer.isEmptyFrame:
            Image(systemName: PSTool.frame.symbol)
                .font(.system(size: size * 0.45))
                .frame(width: size, height: size)
                .background(Color(white: 0.27), in: RoundedRectangle(cornerRadius: 2))
        case .adjustment(let a):
            Image(systemName: a.kind.symbol)
                .font(.system(size: size * 0.45))
                .frame(width: size, height: size)
                .background(Color(white: 0.27), in: RoundedRectangle(cornerRadius: 2))
        case .fill(let f):
            fillSwatch(f).frame(width: size, height: size)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4), lineWidth: 0.5))
        case .group(let g) where g.artboard != nil:
            Image(systemName: "rectangle.on.rectangle.angled")          // an artboard (Artboards/)
                .font(.system(size: size * 0.45))
                .foregroundStyle(Color(white: 0.8))
                .frame(width: size * 0.8, height: size)
        case .group(let g):
            Image(systemName: g.collapsed ? "folder.fill" : "folder")
                .font(.system(size: size * 0.5))
                .foregroundStyle(Color(white: 0.75))
                .frame(width: size * 0.8, height: size)
        default:
            ZStack {
                Checkerboard(cell: size / 8)
                Image(systemName: symbol).font(.system(size: size * 0.42)).foregroundStyle(Color(white: 0.35))
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
    }

    private var symbol: String {
        switch layer.content {
        case .image: "photo"
        case .paint: "paintbrush.pointed"
        case .text: "textformat"
        case .shape: "square.on.circle"
        default: "square"
        }
    }

    @ViewBuilder private func fillSwatch(_ f: FillContent) -> some View {
        switch f.kind {
        case .solid(let c): RoundedRectangle(cornerRadius: 2).fill(c.layerSwatch)
        case .gradient(let g):
            LinearGradient(stops: (g.reverse ? g.stops.reversed().map { GradientStop(1 - $0.location, $0.color) } : g.stops)
                .map { .init(color: $0.color.layerSwatch, location: $0.location) },
                           startPoint: .leading, endPoint: .trailing)
                .clipShape(RoundedRectangle(cornerRadius: 2))
        case .pattern(let p): PatternSwatch(pattern: p, assets: DocumentSession.shared.active?.package.assetsDirectory, size: 28)   // patterns agent
        }
    }
}

@MainActor enum LayerClick {
    /// Modifier keys of the click being handled (the event's own, so posted events work too).
    static var modifiers: NSEvent.ModifierFlags {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).intersection(.deviceIndependentFlagsMask)
    }

    /// The click being handled, so a thumbnail can claim it from its row.
    static var stamp: TimeInterval { NSApp.currentEvent?.timestamp ?? -1 }
    /// The click a thumbnail (or the clip line) already acted on: the row's own click skips it.
    static var consumed: TimeInterval?

    static func consume() { consumed = stamp }

    /// Runs the row's click after the thumbnails had their turn on the same event.
    static func afterThumbnails(_ body: @escaping @MainActor () -> Void) {
        let s = stamp
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if consumed == s { return }
                body()
            }
        }
    }

    /// Photoshop's clipping cursor (a square with the clip arrow), shown on the line between two
    /// layers while ⌥ is held.
    static let clipCursor: NSCursor = {
        let size = NSSize(width: 22, height: 22)
        let img = NSImage(size: size, flipped: false) { r in
            let sq = NSRect(x: 9, y: 2, width: 10, height: 10)
            NSColor.white.setFill(); NSBezierPath(rect: sq.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSColor.black.setFill(); NSBezierPath(rect: sq).fill()
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
            if let a = NSImage(systemSymbolName: "arrow.turn.left.down", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let ar = NSRect(x: 1, y: 8, width: 13, height: 13)
                for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1)] {
                    let tinted = a.copy() as! NSImage
                    tinted.lockFocus(); NSColor.white.set(); NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop); tinted.unlockFocus()
                    tinted.draw(in: ar.offsetBy(dx: dx, dy: dy))
                }
                a.draw(in: ar)
            }
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 11, y: 11))
    }()
}
