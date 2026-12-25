import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Color panel (Window ▸ Color, F6): the foreground and background boxes, and a cube, a
// wheel or sliders for the active one. Every number is the document's own, as in the Color Picker;
// a Grayscale document has K. ⌥-click sets the other colour.

@MainActor @Observable
final class ColorPanelModel {
    static let shared = ColorPanelModel()

    enum Kind: String, CaseIterable {
        case hueCube, brightnessCube, wheel, gray, rgb, hsb, cmyk, lab, web

        var title: String {
            switch self {
            case .hueCube: "Hue Cube"
            case .brightnessCube: "Brightness Cube"
            case .wheel: "Color Wheel"
            case .gray: "Grayscale Slider"
            case .rgb: "RGB Sliders"
            case .hsb: "HSB Sliders"
            case .cmyk: "CMYK Sliders"
            case .lab: "Lab Sliders"
            case .web: "Web Color Sliders"
            }
        }
        /// The sliders it has; the cubes and the wheel work in HSB.
        var sliders: ColorSliders {
            switch self {
            case .hueCube, .brightnessCube, .wheel, .hsb: .hsb
            case .gray: .gray
            case .rgb: .rgb
            case .cmyk: .cmyk
            case .lab: .lab
            case .web: .web
            }
        }
        var isPicture: Bool { [.hueCube, .brightnessCube, .wheel].contains(self) }
    }

    private static let quiet = CommandLine.arguments.contains("--harness")
    /// What the panel menu picked (Photoshop opens with the Hue Cube).
    var chosen: Kind = quiet ? .hueCube : UserDefaults.standard.string(forKey: "ps.colorPanel").flatMap(Kind.init) ?? .hueCube {
        didSet { if !Self.quiet { UserDefaults.standard.set(chosen.rawValue, forKey: "ps.colorPanel") } }
    }
    /// The active box.
    var isForeground = true

    @ObservationIgnored private let session = DocumentSession.shared
    var space: DocColorSpace { session.active?.canvas.colorSpace ?? .sRGB }
    /// A Grayscale document has only greys: K.
    var kind: Kind { space.isGray ? .gray : chosen }

    func color(_ foreground: Bool) -> RGB { foreground ? session.foreground : session.background }

    // MARK: Where the sliders stand

    /// The sliders as they were left, while the colour is still the one they made: the hue of a grey
    /// and a Lab colour outside the profile stay put under the pointer.
    @ObservationIgnored private var kept: (kind: Kind, space: DocColorSpace, color: RGB, values: [Double])?

    /// Counts the sliders' moves: turning the hue of a grey changes no colour, but the slider has to go along.
    private var moves = 0

    func values() -> [Double] {
        _ = moves
        let c = color(isForeground), k = kind, s = space
        if let x = kept, x.kind == k, x.space == s, x.color == c { return x.values }
        let v = k.sliders.values(DocumentPixels.documentNumbers(parts.color, in: s), in: s, keeping: kept.flatMap { $0.kind.sliders == k.sliders ? $0.values : nil })
        kept = (k, s, c, v)
        return v
    }

    /// Moves the sliders. `other`: the ⌥-click, which leaves them and sets the colour that isn't active.
    func set(_ v: [Double], other: Bool = false) {
        let k = kind, s = space
        let v = zip(v, k.sliders.channels).map { min(max($0, $1.range.lowerBound), $1.range.upperBound) }
        put(k.sliders.numbers(v, in: s), other: other)
        if !other { kept = (k, s, color(isForeground), k == .web ? k.sliders.values(k.sliders.numbers(v, in: s), in: s) : v); moves += 1 }
    }

    /// Sets one of the two colours to the document's numbers `n`.
    func put(_ n: RGB, other: Bool = false) {
        let base = DocumentPixels.compositorColor(n, from: space), stops = stops, c = isFloat ? ColorIntensity.apply(stops, to: base, in: space) : base
        if isForeground != other { session.foreground = c } else { session.background = c }
        if !other, isFloat { bright = (c, base, stops) }
    }

    // MARK: 32 Bits/Channel

    var isFloat: Bool { session.active?.canvas.isFloat == true }
    /// The active colour's foot and the stops above it, as the Intensity slider left them.
    @ObservationIgnored private var bright: (color: RGB, base: RGB, stops: Double)?
    private var parts: (color: RGB, stops: Double) {
        let c = color(isForeground)
        guard isFloat else { return (c, 0) }
        if let b = bright, b.color == c { return (b.base, b.stops) }
        return ColorIntensity.split(c, in: space)
    }
    /// The Intensity slider: stops of light over the colour the sliders show.
    var stops: Double {
        get { parts.stops }
        set {
            let v = values(), base = parts.color, x = min(max(newValue, ColorIntensity.range.lowerBound), ColorIntensity.range.upperBound), c = ColorIntensity.apply(x, to: base, in: space)
            bright = (c, base, x)
            if isForeground { session.foreground = c } else { session.background = c }
            kept = (kind, space, c, v)
            moves += 1
        }
    }

    /// The end of a drag, or a number typed: the colour joins the recent ones.
    func finish(other: Bool = false) { PaintSettings.shared.remember(color(isForeground != other)) }

    // MARK: Pictures

    private enum Art: Hashable { case hue(Int), brightness(Int), hues, triangle(Int), spectrum, hueStrip, brightnessStrip(Int, Int), ramp(Kind, Int, [Int]) }
    private struct ArtKey: Hashable { var art: Art; var space: DocColorSpace }
    @ObservationIgnored private var pictures: [ArtKey: CGImage] = [:]
    /// Pictures made so far (the suite counts what a drag costs).
    @ObservationIgnored private(set) var drawn = 0

    private func picture(_ a: Art, _ make: (DocColorSpace) -> CGImage?) -> CGImage? {
        let k = ArtKey(art: a, space: space)
        if let p = pictures[k] { return p }
        if pictures.count > 400 { pictures = [:] }
        let p = make(k.space)
        pictures[k] = p
        drawn += 1
        return p
    }

    /// The square of the Hue or Brightness Cube, for the hue or brightness beside it.
    func field(_ v: [Double]) -> CGImage? {
        if kind == .brightnessCube { let b = Int(v[2].rounded()); return picture(.brightness(b)) { ColorArt.brightnessField(Double(b) / 100, size: 96, $0) } }
        let h = Int(v[0].rounded()) % 360
        return picture(.hue(h)) { ColorArt.hueField(Double(h) / 360, size: 96, $0) }
    }
    /// The strip beside it, top to bottom.
    func strip(_ v: [Double]) -> CGImage? {
        guard kind == .brightnessCube else {
            return picture(.hueStrip) { ColorArt.strip((0...143).map { PSColorMath.rgb(h: 1 - Double($0) / 143, s: 1, b: 1) }, vertical: true, $0) }
        }
        let h = Int(v[0].rounded()) % 360, s = Int(v[1].rounded())
        return picture(.brightnessStrip(h, s)) { ColorArt.strip((0...127).map { PSColorMath.rgb(h: Double(h) / 360, s: Double(s) / 100, b: 1 - Double($0) / 127) }, vertical: true, $0) }
    }
    func hues() -> CGImage? { picture(.hues) { HueWheel.hues(size: 256, $0) } }
    func triangle(_ v: [Double]) -> CGImage? { let h = Int(v[0].rounded()) % 360; return picture(.triangle(h)) { HueWheel.triangle(Double(h) / 360, size: 96, $0) } }
    func spectrum() -> CGImage? { picture(.spectrum) { [gray = kind == .gray] s in gray ? ColorArt.strip((0...127).map { let v = 1 - Double($0) / 127; return RGB(v, v, v) }, s) : ColorArt.spectrum(128, 32, s) } }
    /// A slider's track. The colour along it depends on the other sliders only.
    func ramp(_ i: Int, _ v: [Double]) -> CGImage? {
        let k = kind
        var key = v.map { Int($0.rounded()) }
        key[i] = 0
        return picture(.ramp(k, i, key)) { ColorArt.strip(k.sliders.ramp(i, v, in: $0, count: k == .web ? 6 : 128), $0) }
    }

    // MARK: Copying

    /// The harness leaves the person's clipboard alone.
    static let pasteboard = quiet ? NSPasteboard(name: NSPasteboard.Name("photon-color-panel")) : .general

    func copy(_ text: String) {
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(text, forType: .string)
    }
    func copyHTML() { copy(PSColorMath.html(numbers)) }
    func copyHex() { copy(PSColorMath.hexCode(numbers)) }
    /// The active colour's numbers in the document.
    var numbers: RGB { DocumentPixels.documentNumbers(parts.color, in: space) }

    /// A click on one of the boxes: the active one opens the Color Picker, the other becomes active.
    func click(foreground: Bool) {
        if isForeground == foreground { session.sheet = .colorPicker(foreground: foreground) } else { isForeground = foreground }
    }
}

/// Presses and drags on a track or a cube, with the ⌥ key as it was at the press.
struct ColorTrack: NSViewRepresentable {
    enum Phase { case began, moved, ended }
    /// The pointer as a fraction across and down (outside 0…1 past the edges).
    let on: (CGPoint, Phase, _ other: Bool) -> Void

    func makeNSView(context: Context) -> TrackView { TrackView() }
    func updateNSView(_ v: TrackView, context: Context) { v.on = on }

    final class TrackView: NSView {
        var on: ((CGPoint, Phase, Bool) -> Void)?
        private var other = false
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        private func send(_ e: NSEvent, _ p: Phase) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let q = convert(e.locationInWindow, from: nil)
            on?(CGPoint(x: q.x / bounds.width, y: q.y / bounds.height), p, other)
        }
        override func mouseDown(with e: NSEvent) { other = e.modifierFlags.contains(.option); send(e, .began) }
        override func mouseDragged(with e: NSEvent) { send(e, .moved) }
        override func mouseUp(with e: NSEvent) { send(e, .ended) }
    }
}

extension Color {
    /// A colour layers keep (the compositor's numbers, outside sRGB too).
    init(layer c: RGB) {
        self.init(cgColor: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), 1])!)
    }
}

struct ColorPanel: View {
    @Bindable var session: DocumentSession
    @Bindable private var model = ColorPanelModel.shared
    @State private var onRing = false

    var body: some View {
        PanelSection(title: "Color", accessory: AnyView(menu)) {
            let v = model.values()
            HStack(alignment: .top, spacing: 12) {
                boxes
                switch model.kind {
                case .hueCube, .brightnessCube: cube(v)
                case .wheel: wheel(v)
                default: sliders(v)
                }
            }
            if model.isFloat {
                HStack(spacing: 6) {
                    Text("Intensity").font(.system(size: 11)).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { model.stops }, set: { model.stops = $0 }), in: ColorIntensity.range) { on in if !on { model.finish() } }.controlSize(.mini)
                    ColorField(value: model.stops, range: ColorIntensity.range, hex: false, decimals: true, name: "Intensity") { x in model.stops = x; model.finish() }
                }
                .help("Stops of light over the colour above: +1 is twice as bright")
            }
        }
    }

    // MARK: The menu

    private var menu: some View {
        PresetPanelMenu {
            ForEach(ColorPanelModel.Kind.allCases, id: \.self) { k in
                Toggle(k.title, isOn: Binding(get: { model.kind == k }, set: { _ in model.chosen = k })).disabled(model.space.isGray && k != .gray)
            }
            Divider()
            Button("Copy Color as HTML") { model.copyHTML() }
            Button("Copy Color's Hex Code") { model.copyHex() }
        }
    }

    // MARK: Foreground and background

    private var boxes: some View {
        ZStack(alignment: .topLeading) {
            box(false).offset(x: 14, y: 14)
            box(true)
        }
        .frame(width: 40, height: 40, alignment: .topLeading)
    }

    private func box(_ foreground: Bool) -> some View {
        let active = model.isForeground == foreground, name = foreground ? "foreground" : "background"
        return Button { model.click(foreground: foreground) } label: {
            Rectangle().fill(Color(layer: model.color(foreground)))
                .frame(width: 24, height: 24)
                .overlay(Rectangle().stroke(Color.black, lineWidth: 1))
                .padding(1.5)
                .overlay(Rectangle().stroke(Color.white.opacity(active ? 0.95 : 0.3), lineWidth: active ? 1.5 : 1))
                .suiteSpot("Set \(name) color")
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(active ? "Set \(name) color: click for the Color Picker" : "Set \(name) color: click to make it the one the panel changes")
        .accessibilityLabel("Set \(name) color")
    }

    // MARK: Cubes

    private func cube(_ v: [Double]) -> some View {
        let hue = model.kind == .hueCube
        let at = hue ? CGPoint(x: v[1] / 100, y: 1 - v[2] / 100) : CGPoint(x: v[0] / 360, y: 1 - v[1] / 100)
        let up = hue ? v[0] / 360 : v[2] / 100
        return HStack(spacing: 8) {
            art(model.field(v))
                .overlay { GeometryReader { g in dot(v).position(x: at.x * g.size.width, y: at.y * g.size.height) } }
                .clipped()
                .overlay(ColorTrack { p, phase, other in
                    let x = unit(p.x), y = 1 - unit(p.y)
                    apply(hue ? [v[0], x * 100, y * 100] : [x * 360, y * 100, v[2]], phase, other)
                })
                .accessibilityLabel(hue ? "Saturation and brightness" : "Hue and saturation")
            art(model.strip(v)).frame(width: 16)
                .overlay {
                    GeometryReader { g in
                        ForEach([-1.0, 1], id: \.self) { side in
                            Pointer().fill(Color.white).frame(width: 6, height: 8).rotationEffect(.degrees(side < 0 ? 90 : -90))
                                .position(x: g.size.width / 2 + side * (g.size.width / 2 + 3), y: (1 - up) * g.size.height)
                        }
                    }
                }
                .overlay(ColorTrack { p, phase, other in
                    let y = 1 - unit(p.y)
                    apply(hue ? [min(y * 360, 359.9), v[1], v[2]] : [v[0], v[1], y * 100], phase, other)
                }.padding(.horizontal, -5))
                .padding(.trailing, 5)
                .accessibilityLabel(hue ? "Hue" : "Brightness")
        }
        .frame(height: 150)
    }

    private func dot(_ v: [Double]) -> some View {
        Circle().stroke(v[2] > 60 && v[1] < 40 ? Color.black : .white, lineWidth: 1.5).frame(width: 10, height: 10)
    }

    // MARK: Wheel

    private func wheel(_ v: [Double]) -> some View {
        let side = 160.0
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x + 1) / 2 * side, y: (p.y + 1) / 2 * side) }
        return ZStack {
            art(model.hues()).clipShape(Annulus(inner: HueWheel.inner), style: FillStyle(eoFill: true))
            art(model.triangle(v)).clipShape(WheelTriangle())
            dot([0, 0, 100]).position(at(HueWheel.point(hue: v[0] / 360, radius: (1 + HueWheel.inner) / 2)))
            dot(v).position(at(HueWheel.point(s: v[1] / 100, b: v[2] / 100)))
        }
        .frame(width: side, height: side)
        .overlay(ColorTrack { q, phase, other in
            let p = CGPoint(x: q.x * 2 - 1, y: q.y * 2 - 1)
            if phase == .began { onRing = !HueWheel.isInTriangle(p) }
            if onRing { apply([HueWheel.hue(at: p) * 360, v[1], v[2]], phase, other) } else {
                let x = HueWheel.saturationBrightness(at: p)
                apply([v[0], x.s * 100, x.b * 100], phase, other)
            }
        })
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Color wheel")
    }

    // MARK: Sliders

    private func sliders(_ v: [Double]) -> some View {
        let s = model.kind.sliders
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(s.channels.enumerated()), id: \.offset) { i, c in
                HStack(alignment: .top, spacing: 6) {
                    Text(c.label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 10)
                    slider(i, c, v)
                    ColorField(value: v[i], range: c.range, hex: s == .web, name: c.label) { x in
                        var n = v
                        n[i] = x
                        model.set(n); model.finish()
                    }
                    Text(c.unit).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 10, alignment: .leading)
                }
            }
            art(model.spectrum()).frame(height: 18)
                .overlay(ColorTrack { p, phase, other in
                    let x = unit(p.x), y = unit(p.y)
                    if phase != .ended { model.put(model.kind == .gray ? RGB(1 - x, 1 - x, 1 - x) : ColorArt.spectrum(at: x, y), other: other) } else { model.finish(other: other) }
                })
                .help("Click to take a colour (⌥-click: for the other box)")
                .accessibilityLabel("Color ramp")
        }
    }

    private func slider(_ i: Int, _ c: ColorSliders.Channel, _ v: [Double]) -> some View {
        let t = (v[i] - c.range.lowerBound) / (c.range.upperBound - c.range.lowerBound)
        return VStack(spacing: 0) {
            art(model.ramp(i, v), smooth: model.kind != .web).frame(height: 10)
            GeometryReader { g in Pointer().fill(Color(white: 0.85)).frame(width: 9, height: 7).position(x: unit(t) * g.size.width, y: 4) }.frame(height: 8)
        }
        .overlay(ColorTrack { p, phase, other in
            var n = v
            n[i] = c.range.lowerBound + unit(p.x) * (c.range.upperBound - c.range.lowerBound)
            apply(n, phase, other)
        })
        .accessibilityLabel(c.label)
    }

    // MARK: Parts

    private func unit(_ x: Double) -> Double { min(max(x, 0), 1) }

    private func apply(_ v: [Double], _ phase: ColorTrack.Phase, _ other: Bool) {
        if phase == .ended { model.finish(other: other) } else { model.set(v, other: other) }
    }

    @ViewBuilder private func art(_ i: CGImage?, smooth: Bool = true) -> some View {
        if let i { Image(decorative: i, scale: 1).resizable().interpolation(smooth ? .high : .none) } else { Color.clear }
    }
}

/// A number beside a slider: typed (Return or leaving it), or stepped with ↑ and ↓ (⇧: by ten).
private struct ColorField: View {
    let value: Double
    let range: ClosedRange<Double>
    let hex: Bool
    var decimals = false
    let name: String
    let set: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { hex ? String(format: "%02X", Int(value.rounded())) : decimals ? value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) : String(Int(value.rounded())) }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.system(size: 11).monospacedDigit())
            .focused($focused)
            .frame(width: 30).padding(.horizontal, 3).padding(.vertical, 1)
            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 3))
            .onSubmit(submit)
            .onChange(of: focused) { _, f in if !f { submit() } }
            .onChange(of: shown, initial: true) { _, s in text = s }
            .psArrowSteps(focused: focused) { up, shift in
                set(min(max((decimals ? value : value.rounded()) + (up ? 1 : -1) * (hex ? 51 : shift ? 10 : 1), range.lowerBound), range.upperBound))
            }
            .accessibilityLabel(name)
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        defer { text = shown }
        guard t != shown, let n = hex ? UInt8(t, radix: 16).map(Double.init) : Double(t), n.isFinite else { return }
        set(min(max(n, range.lowerBound), range.upperBound))
    }
}

/// A slider's handle, pointing up.
private struct Pointer: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
        }
    }
}

private struct Annulus: Shape {
    let inner: Double
    func path(in r: CGRect) -> Path {
        Path { p in p.addEllipse(in: r); p.addEllipse(in: r.insetBy(dx: r.width * (1 - inner) / 2, dy: r.height * (1 - inner) / 2)) }
    }
}

private struct WheelTriangle: Shape {
    func path(in r: CGRect) -> Path {
        let place = CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: r.width / 2, y: r.height / 2)
        return Path { p in
            p.addLines(HueWheel.corners.map { $0.applying(place) })
            p.closeSubpath()
        }
    }
}
