import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. Photoshop's Color Picker: a saturation/brightness field for the current
// hue, the hue strip beside it, new/current swatches, H S B, R G B and hex fields, and a row of
// recently picked colours (a small Swatches panel).

/// Photoshop's Color Picker (click a swatch).
struct PSColorPickerSheet: View {
    @Bindable var session: DocumentSession
    let foreground: Bool
    @Environment(\.dismiss) private var dismiss
    private var settings: PaintSettings { .shared }

    @State private var h: Double = 0
    @State private var s: Double = 0
    @State private var b: Double = 0
    /// Inks typed, or the colour's own in a CMYK document: kept as they are until something else is changed.
    @State private var inks: Ink?
    @State private var original = RGB.black
    /// 32 Bits/Channel: stops of light over what the fields show (the Intensity slider).
    @State private var stops = 0.0
    private var float: Bool { session.active?.canvas.isFloat == true }
    /// Hue, saturation and brightness as the picker opened (⌥ Reset; the hue of a grey too).
    @State private var opening = (h: 0.0, s: 0.0, b: 0.0, inks: Ink?.none, stops: 0.0)
    @State private var hexText = ""
    @State private var loaded = false

    /// The numbers the picker shows and edits: the active document's (its profile, as Photoshop's
    /// Color Picker shows them; a Grayscale document takes their grey, which K tells); colours are kept as the compositor's numbers (DocumentPixels).
    private var current: RGB { PSColorMath.rgb(h: h, s: s, b: b) }
    private var space: DocColorSpace { session.active?.canvas.colorSpace ?? .sRGB }
    /// `current` as a colour layers keep.
    private var currentColour: RGB { float ? ColorIntensity.apply(stops, to: baseColour, in: space) : baseColour }
    /// … without its intensity.
    private var baseColour: RGB {
        if let inks { return DocumentPixels.compositorColor(numbers(inks), from: space) }
        return DocumentPixels.compositorColor(current, from: space)
    }
    /// The inks a colour is separated into: the document's profile's, or the working one's.
    private var profile: InkProfile { space.isCMYK ? space.ink ?? .working : .working }
    private var currentInks: Ink { inks.flatMap { $0.isLab ? nil : $0 } ?? profile.ink(baseColour.plain) }
    private var currentLab: LabColor { inks?.lab ?? LabColor(baseColour.plain) }
    /// Inks (or a Lab colour) as the document's numbers (holding them, in CMYK; Lab ones in Lab).
    private func numbers(_ i: Ink) -> RGB {
        if let l = i.lab { return ColorSliders.lab.numbers([l.l, l.a, l.b], in: space) }
        let c = profile.color(i)
        return space.isCMYK ? c : DocumentPixels.documentNumbers(c.plain, in: space)
    }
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
                            Button("Add to Swatches") { SwatchesPanelModel.shared.add(currentColour) }.frame(width: 128).suiteSpot("Add to Swatches")
                        }
                        .controlSize(.regular)
                    }
                    fields
                }
                .frame(width: 272)
            }
            if float { intensity }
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
        .overlay(alignment: .topTrailing) {
            if !space.isGray, inks.map(\.isLab) ?? true, !float, !profile.holds(currentColour.plain) {
                Button { setInks(currentInks) } label: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(.system(size: 13)) }
                    .buttonStyle(.plain).offset(x: 20, y: 16).suiteSpot("Out of gamut for printing")
                    .help("Warning: out of gamut for printing. Click to select the closest colour \(profile.name) can print.")
                    .accessibilityLabel("Out of gamut for printing")
            }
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
                    .onSubmit { if hexText == PSColorMath.hex(current) { return }; if let c = PSColorMath.rgb(hex: hexText) { setNumbers(c) } else { syncHex() } }
                    .gridCellColumns(3)
            }
            if !space.isGray {
                GridRow {
                    label("L:"); number(labBinding(\.l, 0...100))
                    label("a:"); number(labBinding(\.a, -128...127))
                }
                GridRow {
                    Text(""); Text(""); Text("")
                    label("b:"); number(labBinding(\.b, -128...127))
                }
                GridRow {
                    label("C:"); number(inkBinding(\.c)); unit("%")
                    label("Y:"); number(inkBinding(\.y)); unit("%")
                }
                GridRow {
                    label("M:"); number(inkBinding(\.m)); unit("%")
                    label("K:"); number(inkBinding(\.k)); unit("%")
                }
            }
            if space.isGray {
                GridRow {
                    label("K:"); number(Binding(get: { DocumentPixels.inkPercent(number: DocumentPixels.documentNumbers(baseColour, in: space).r) },
                                                set: { let v = 1 - Double(min(max($0, 0), 100)) / 100; setNumbers(RGB(v, v, v)) })); unit("%")
                }
            }
        }
        .font(.system(size: 12))
    }

    /// Photoshop's Intensity, in stops: the light doubles with each. Beside it the colour a stop or two either way.
    private var intensity: some View {
        HStack(spacing: 8) {
            Text("Intensity:").font(.system(size: 12)).foregroundStyle(.secondary)
            Slider(value: $stops, in: ColorIntensity.range).controlSize(.small).suiteSpot("Intensity")
            TextField("", value: Binding(get: { stops }, set: { stops = min(max($0, ColorIntensity.range.lowerBound), ColorIntensity.range.upperBound) }), format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).frame(width: 52).multilineTextAlignment(.trailing).font(.system(size: 12))
            HStack(spacing: 0) {
                ForEach([-2.0, -1, 0, 1, 2], id: \.self) { d in
                    let x = min(max(stops + d, ColorIntensity.range.lowerBound), ColorIntensity.range.upperBound)
                    chip(shown(ColorIntensity.apply(x, to: baseColour, in: space))).frame(width: 26, height: 20).clipped()
                        .overlay(Rectangle().stroke(Color.white.opacity(d == 0 ? 0.9 : 0.25), lineWidth: 1))
                        .onTapGesture { stops = x }
                        .help(d == 0 ? "The new colour" : "\(d > 0 ? "+" : "−")\(Int(abs(d))) stop\(abs(d) == 1 ? "" : "s")")
                }
            }
        }
        .help("Stops of light over the colour above. 0 is what the fields say, +1 is twice as bright")
    }
    /// A colour as the document is shown: moved by its preview exposure.
    private func shown(_ c: RGB) -> RGB { ColorIntensity.apply(session.active?.canvas.floatPreview?.exposure ?? 0, to: c, in: space) }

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
        // a field writes its value back when the cursor leaves it: unchanged, it must leave the inks alone
        TextField("", value: Binding(get: { v.wrappedValue }, set: { if $0 != v.wrappedValue { v.wrappedValue = $0 } }), format: .number)
            .textFieldStyle(.roundedBorder).frame(width: 52).multilineTextAlignment(.trailing)
    }

    private func rgbBinding(_ kp: WritableKeyPath<RGB, Double>) -> Binding<Int> {
        Binding(get: { PSColorMath.byte(current[keyPath: kp]) }, set: { v in
            var c = current
            c[keyPath: kp] = Double(min(max(v, 0), 255)) / 255
            setNumbers(c)
        })
    }

    private func inkBinding(_ kp: WritableKeyPath<Ink, Double>) -> Binding<Int> {
        Binding(get: { Int((currentInks[keyPath: kp] * 100).rounded()) }, set: { v in
            var i = currentInks
            // the others as they read, so what is shown is what the colour holds
            i = Ink((i.c * 100).rounded() / 100, (i.m * 100).rounded() / 100, (i.y * 100).rounded() / 100, (i.k * 100).rounded() / 100)
            i[keyPath: kp] = Double(min(max(v, 0), 100)) / 100
            setInks(i)
        })
    }

    private func labBinding(_ kp: WritableKeyPath<LabColor, Double>, _ r: ClosedRange<Double>) -> Binding<Int> {
        Binding(get: { Int(currentLab[keyPath: kp].rounded()) }, set: { v in
            var c = currentLab
            c = LabColor(l: c.l.rounded(), a: c.a.rounded(), b: c.b.rounded())
            c[keyPath: kp] = min(max(Double(v), r.lowerBound), r.upperBound)
            setInks(Ink(lab: c))
        })
    }

    // MARK: State

    /// Shows these inks and keeps them.
    private func setInks(_ i: Ink) {
        setNumbers(numbers(i).plain)
        inks = i
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        original = foreground ? session.foreground : session.background
        set(original)
        opening = (h, s, b, inks, stops)
    }

    private func reset() {
        h = opening.h; s = opening.s; b = opening.b
        syncHex()
        inks = opening.inks; stops = opening.stops
    }

    /// Shows colour `c` (the compositor's numbers) as the document's numbers.
    private func set(_ c: RGB) {
        let x = float ? ColorIntensity.split(c, in: space) : (color: c, stops: 0)
        stops = x.stops
        setNumbers(DocumentPixels.documentNumbers(x.color, in: space))
    }

    /// Shows the document's numbers `n`.
    private func setNumbers(_ n: RGB) {
        func u(_ v: Double) -> Double { min(max(v, 0), 1) }                    // a Lab colour can lie outside sRGB
        let x = PSColorMath.hsb(space.isLab ? RGB(u(n.r), u(n.g), u(n.b)) : n, keepHue: h)
        h = x.h; s = x.s; b = x.b
        syncHex()
        inks = space.hasPlanes ? n.ink : nil
    }

    /// What was changed is the look: its inks are worked out again.
    private func syncHex() { inks = nil; hexText = PSColorMath.hex(current) }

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
