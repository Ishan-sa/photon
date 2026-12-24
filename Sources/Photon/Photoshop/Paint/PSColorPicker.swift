import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. Photoshop's Color Picker: a saturation/brightness field for the current
// hue, the hue strip beside it, new/current swatches, H S B, R G B and hex fields, and a row of
// recently picked colours (a small Swatches panel).

enum PSColorMath {
    /// Hue (0…1), saturation and brightness (0…1) → RGB.
    static func rgb(h: Double, s: Double, b: Double) -> RGB {
        let hh = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let i = Int(hh), f = hh - Double(i)
        let p = b * (1 - s), q = b * (1 - s * f), t = b * (1 - s * (1 - f))
        switch i {
        case 0: return RGB(b, t, p)
        case 1: return RGB(q, b, p)
        case 2: return RGB(p, b, t)
        case 3: return RGB(p, q, b)
        case 4: return RGB(t, p, b)
        default: return RGB(b, p, q)
        }
    }

    /// RGB → (hue, saturation, brightness); `keepHue` is used when the colour has no hue (greys).
    static func hsb(_ c: RGB, keepHue: Double = 0) -> (h: Double, s: Double, b: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        let s = mx > 0 ? d / mx : 0
        guard d > 1e-9 else { return (keepHue, s, mx) }
        var h: Double
        if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = 2 + (c.b - c.r) / d } else { h = 4 + (c.r - c.g) / d }
        h /= 6
        if h < 0 { h += 1 }
        return (h, s, mx)
    }

    static func hex(_ c: RGB) -> String {
        String(format: "%02X%02X%02X", byte(c.r), byte(c.g), byte(c.b))
    }

    static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    /// "#rrggbb", "rrggbb" or "rgb".
    static func rgb(hex s: String) -> RGB? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return RGB(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }
}

/// Photoshop's Color Picker (click a swatch).
struct PSColorPickerSheet: View {
    @Bindable var session: DocumentSession
    let foreground: Bool
    @Environment(\.dismiss) private var dismiss
    private var settings: PaintSettings { .shared }

    @State private var h: Double = 0
    @State private var s: Double = 0
    @State private var b: Double = 0
    @State private var original = RGB.black
    /// Hue, saturation and brightness as the picker opened (⌥ Reset; the hue of a grey too).
    @State private var opening = (h: 0.0, s: 0.0, b: 0.0)
    @State private var hexText = ""
    @State private var loaded = false

    /// The numbers the picker shows and edits: the active document's (its profile, as Photoshop's
    /// Color Picker shows them; a Grayscale document takes their grey, which K tells); colours are kept as the compositor's numbers (DocumentPixels).
    private var current: RGB { PSColorMath.rgb(h: h, s: s, b: b) }
    private var space: DocColorSpace { session.active?.document.canvas.colorSpace ?? .sRGB }
    /// `current` as a colour layers keep.
    private var currentColour: RGB { DocumentPixels.compositorColor(current, from: space) }
    private let field: CGFloat = 256

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Color Picker (\(foreground ? "Foreground" : "Background") Color)").font(.system(size: 13, weight: .semibold))
            HStack(alignment: .top, spacing: 14) {
                saturationField
                hueStrip
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        swatches
                        Spacer(minLength: 0)
                        VStack(spacing: 8) {
                            Button("OK") { commit() }.keyboardShortcut(.defaultAction).frame(width: 128)
                            PSCancelButton(cancel: { dismiss() }, reset: reset).frame(width: 128)
                            Button("Add to Swatches") { settings.remember(currentColour) }.frame(width: 128)
                        }
                        .controlSize(.regular)
                    }
                    fields
                }
                .frame(width: 272)
            }
            recent
        }
        .padding(18)
        .frame(width: 624)
        .onAppear(perform: load)
    }

    // MARK: Parts

    private var saturationField: some View {
        ZStack(alignment: .topLeading) {
            Color(hue: h, saturation: 1, brightness: 1)
            LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
            Circle().stroke(b > 0.6 && s < 0.4 ? Color.black : Color.white, lineWidth: 1.5)
                .frame(width: 11, height: 11)
                .offset(x: s * field - 5.5, y: (1 - b) * field - 5.5)
        }
        .frame(width: field, height: field)
        .clipped()
        .overlay(Rectangle().stroke(Color.white.opacity(0.25), lineWidth: 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            s = min(max(g.location.x / field, 0), 1)
            b = min(max(1 - g.location.y / field, 0), 1)
            syncHex()
        })
        .accessibilityLabel("Saturation and brightness")
    }

    private var hueStrip: some View {
        let colors = stride(from: 1.0, through: 0.0, by: -1.0 / 12).map { Color(hue: $0, saturation: 1, brightness: 1) }
        return ZStack(alignment: .topLeading) {
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).frame(width: 20, height: field)
            HStack(spacing: 20) {
                Triangle().fill(Color.white).frame(width: 6, height: 9)
                Triangle().fill(Color.white).frame(width: 6, height: 9).rotationEffect(.degrees(180))
            }
            .offset(x: -6, y: (1 - h) * field - 4.5)
        }
        .frame(width: 20, height: field)
        .contentShape(Rectangle().inset(by: -6))
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            h = min(max(1 - g.location.y / field, 0), 0.9999)
            syncHex()
        })
        .accessibilityLabel("Hue")
    }

    private var swatches: some View {
        VStack(spacing: 2) {
            Text("new").font(.system(size: 10)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                chip(currentColour)
                chip(original).onTapGesture { set(original) }.help("The current colour: click to go back to it")
            }
            .overlay(Rectangle().stroke(Color.white.opacity(0.3), lineWidth: 1))
            Text("current").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    /// A colour layers keep (outside sRGB too) as a swatch.
    private func chip(_ c: RGB) -> some View {
        Rectangle().fill(Color(cgColor: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                                                components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), 1])!))
            .frame(width: 64, height: 34)
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 5) {
            GridRow {
                label("H:"); number(Binding(get: { Int((h * 360).rounded()) % 360 }, set: { h = Double(min(max($0, 0), 359)) / 360; syncHex() })); unit("°")
                label("R:"); number(rgbBinding(\.r))
            }
            GridRow {
                label("S:"); number(Binding(get: { Int((s * 100).rounded()) }, set: { s = Double(min(max($0, 0), 100)) / 100; syncHex() })); unit("%")
                label("G:"); number(rgbBinding(\.g))
            }
            GridRow {
                label("B:"); number(Binding(get: { Int((b * 100).rounded()) }, set: { b = Double(min(max($0, 0), 100)) / 100; syncHex() })); unit("%")
                label("B:"); number(rgbBinding(\.b))
            }
            GridRow {
                label("#")
                TextField("", text: $hexText)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12).monospaced()).frame(width: 80)
                    .onSubmit { if let c = PSColorMath.rgb(hex: hexText) { setNumbers(c) } else { syncHex() } }
                    .gridCellColumns(3)
            }
            if space.isGray {
                GridRow {
                    label("K:"); number(Binding(get: { DocumentPixels.inkPercent(number: DocumentPixels.documentNumbers(currentColour, in: space).r) },
                                                set: { let v = 1 - Double(min(max($0, 0), 100)) / 100; setNumbers(RGB(v, v, v)) })); unit("%")
                }
            }
        }
        .font(.system(size: 12))
    }

    private var recent: some View {
        HStack(spacing: 4) {
            Text("Swatches").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
            ForEach(Array((settings.recentColors + Self.basics).prefix(22).enumerated()), id: \.offset) { _, c in
                Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
                    .frame(width: 20, height: 20)
                    .overlay(Rectangle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    .onTapGesture { set(c) }
                    .help("#" + PSColorMath.hex(c))
            }
        }
    }

    /// Photoshop's basic swatches, after the recent ones.
    static let basics: [RGB] = [RGB(0, 0, 0), RGB(1, 1, 1), RGB(0.5, 0.5, 0.5), RGB(1, 0, 0), RGB(1, 1, 0), RGB(0, 1, 0),
                                RGB(0, 1, 1), RGB(0, 0, 1), RGB(1, 0, 1), RGB(0.93, 0.11, 0.14), RGB(0.97, 0.58, 0.11),
                                RGB(0, 0.65, 0.31), RGB(0, 0.68, 0.94), RGB(0.18, 0.19, 0.57)]

    private func label(_ t: String) -> some View { Text(t).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing) }
    private func unit(_ t: String) -> some View { Text(t).foregroundStyle(.secondary).frame(width: 14, alignment: .leading) }

    private func number(_ v: Binding<Int>) -> some View {
        TextField("", value: v, format: .number)
            .textFieldStyle(.roundedBorder).frame(width: 52).multilineTextAlignment(.trailing)
    }

    private func rgbBinding(_ kp: WritableKeyPath<RGB, Double>) -> Binding<Int> {
        Binding(get: { PSColorMath.byte(current[keyPath: kp]) }, set: { v in
            var c = current
            c[keyPath: kp] = Double(min(max(v, 0), 255)) / 255
            setNumbers(c)
        })
    }

    // MARK: State

    private func load() {
        guard !loaded else { return }
        loaded = true
        original = foreground ? session.foreground : session.background
        set(original)
        opening = (h, s, b)
    }

    private func reset() {
        h = opening.h; s = opening.s; b = opening.b
        syncHex()
    }

    /// Shows colour `c` (the compositor's numbers) as the document's numbers.
    private func set(_ c: RGB) { setNumbers(DocumentPixels.documentNumbers(c, in: space)) }

    /// Shows the document's numbers `n`.
    private func setNumbers(_ n: RGB) {
        let x = PSColorMath.hsb(n, keepHue: h)
        h = x.h; s = x.s; b = x.b
        syncHex()
    }

    private func syncHex() { hexText = PSColorMath.hex(current) }

    private func commit() {
        let c = currentColour
        if foreground { session.foreground = c } else { session.background = c }
        settings.remember(c)
        dismiss()
        session.sheet = nil
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
        }
    }
}
