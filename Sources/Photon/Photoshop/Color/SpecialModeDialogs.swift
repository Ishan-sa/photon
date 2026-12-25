import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Image ▸ Mode ▸ Bitmap…, Duotone…, Indexed Color…, Multichannel and Color Table… (SpecialModes.swift in
// PhotonCore does the work). The dialogs with a Preview work it out in the background, on the open document.

/// macOS has a `ColorTable` of its own.
typealias IndexTable = PhotonCore.ColorTable

extension DocumentModel {
    /// One of the special modes, or a change to its table or inks, as one History step. False when it couldn't.
    @discardableResult
    func special(_ label: String, _ body: (inout PhotonDocument) throws -> Void) -> Bool {
        var d = document
        do { try body(&d) } catch { DocumentSession.shared.alert = error.localizedDescription; return false }
        let result = d
        change(label: label) { $0 = result }
        keepLayerSelected()
        if result.canvas.isMultichannel, let first = result.savedSelections.first { clickChannel(.alpha(first.id)) }
        return true
    }

    /// After layers became one: that one is the active layer.
    func keepLayerSelected() {
        guard document.canvas.special != nil, activeLayer == nil, let l = document.layers.last else { return }
        select([l.id])
    }

    func toMultichannel() { let r = renderer; special("Multichannel") { try Multichannel.convert(&$0, renderer: r) } }

    /// An edit of a Bitmap, Indexed or Multichannel document as that mode keeps it (SpecialModes.swift).
    func settled(_ d: PhotonDocument) -> PhotonDocument {
        guard d.canvas.isFlat else { return d }
        var s = d
        do { try SpecialModes.settle(&s, renderer: renderer) } catch { return d }
        return s
    }
}

/// A dialog's Preview: the last state asked for is made in the background and shown in the document,
/// whose own state comes back with Cancel.
@MainActor final class SpecialPreview {
    let doc: DocumentModel
    let start: PhotonDocument
    private var asked = 0
    private(set) var isWorking = false

    init(_ doc: DocumentModel, _ label: String) {
        self.doc = doc; start = doc.document
        doc.beginGesture(label: label)
    }

    func show(_ on: Bool, _ body: @escaping @Sendable (inout PhotonDocument) throws -> Void) {
        asked += 1
        let n = asked, start = start
        guard on else { isWorking = false; doc.live { $0 = start }; return }
        isWorking = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard n == asked else { return }
            let made = await Task.detached(priority: .userInitiated) { () -> PhotonDocument? in
                var d = start
                do { try body(&d); return d } catch { return nil }
            }.value
            guard n == asked else { return }
            isWorking = false
            doc.live { $0 = made ?? start }
        }
    }

    func end() {
        asked += 1; isWorking = false
        let start = start
        doc.live { $0 = start }
        doc.endGesture()
        doc.keepLayerSelected()
    }
}

@MainActor enum SpecialModeDialogs {
    /// For the harness: the open dialog's values and buttons.
    static var closeCurrent: (() -> Void)?
    static var preview: SpecialPreview?

    static func present(_ kind: SpecialMode.Kind, _ doc: DocumentModel) {
        guard SpecialModes.available(kind, for: doc.document.canvas) else { NSSound.beep(); return }
        switch kind {
        case .multichannel: if !doc.document.canvas.isMultichannel { flattening(doc) { doc.toMultichannel() } }
        case .bitmap: flattening(doc) { open { BitmapModeView(doc: doc, close: $0) } }
        case .indexed: flattening(doc) { open(doc, "Indexed Color") { p, c in IndexedColorView(doc: doc, preview: p, close: c) } }
        case .duotone:
            let v = doc.document.canvas.duotone ?? DuotoneView.last
            open(doc, "Duotone") { p, c in DuotoneView(doc: doc, preview: p, values: v, start: v, close: c) }
        }
    }

    static func presentTable(_ doc: DocumentModel) {
        guard let t = doc.document.canvas.colorTable else { NSSound.beep(); return }
        open(doc, "Color Table") { p, c in ColorTableView(doc: doc, preview: p, colors: t.colors, start: t.colors, close: c) }
    }

    /// Image ▸ Mode ▸ Grayscale from a Bitmap asks for the Size Ratio.
    static func presentGray(_ doc: DocumentModel) { open { BitmapToGrayView(doc: doc, close: $0) } }

    private static func open<V: View>(_ make: (@escaping () -> Void) -> V) {
        PSDialog.present { close in
            let done = { closeCurrent = nil; close() }
            closeCurrent = done
            return make(done)
        }
    }
    private static func open<V: View>(_ doc: DocumentModel, _ label: String, _ make: (SpecialPreview, @escaping () -> Void) -> V) {
        guard !PSDialog.isOpen else { NSSound.beep(); return }
        let p = SpecialPreview(doc, label)
        preview = p
        let shown = PSDialog.present { close in
            let done = { p.end(); preview = nil; closeCurrent = nil; close() }
            closeCurrent = done
            return make(p, done)
        }
        if !shown { p.end(); preview = nil }
    }

    /// These modes have one layer: Photoshop asks before it flattens several.
    private static func flattening(_ doc: DocumentModel, then: @escaping () -> Void) {
        guard doc.document.allLayers.count > 1 else { return then() }
        ColorModeCommand.ask("Flatten layers?", yes: "OK", no: nil) { a in if a == true { then() } }
    }
}

// MARK: - Indexed Color

struct IndexedColorView: View {
    static var last = IndexedOptions()
    let doc: DocumentModel
    let preview: SpecialPreview
    @State var values = IndexedColorView.last
    @State private var showing = true
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Indexed Color").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Palette:").gridColumnAlignment(.trailing)
                        Picker("", selection: Binding(get: { values.palette }, set: { setPalette($0) })) {
                            ForEach(IndexedOptions.Palette.listed, id: \.self) { Text($0.label).tag($0) }
                            if case .custom = values.palette { Text("Custom…").tag(values.palette) } else { Text("Custom…").tag(IndexedOptions.Palette.custom([])) }
                        }.labelsHidden().frame(width: 190)
                    }
                    GridRow {
                        Text("Colors:")
                        TextField("", value: Binding(get: { values.colors }, set: { values.colors = min(max($0, 2), 256) }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 56)
                    }.disabled(!values.palette.counts)
                    GridRow {
                        Text("Forced:")
                        Picker("", selection: $values.forced) { ForEach(IndexedOptions.Forced.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 190)
                    }.disabled(!values.palette.counts || values.palette == .uniform)
                    GridRow { Text(""); Toggle("Transparency", isOn: $values.transparency).toggleStyle(.checkbox) }
                }
                GroupBox("Options") {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow { Text("Matte:").gridColumnAlignment(.trailing); FXColorWell(color: $values.matte) }
                        GridRow {
                            Text("Dither:")
                            Picker("", selection: $values.dither) { ForEach(WebDither.allCases, id: \.self) { Text($0 == .none ? "None" : $0.label).tag($0) } }.labelsHidden().frame(width: 150)
                        }
                        GridRow {
                            Text("Amount:")
                            HStack(spacing: 4) {
                                TextField("", value: Binding(get: { values.amount }, set: { values.amount = min(max($0, 1), 100) }), format: .number)
                                    .textFieldStyle(.roundedBorder).frame(width: 48)
                                Text("%")
                            }
                        }.disabled(values.dither != .diffusion)
                        GridRow { Text(""); Toggle("Preserve Exact Colors", isOn: $values.preserveExact).toggleStyle(.checkbox) }.disabled(values.dither == .none)
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 300)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { values = Self.last }).frame(width: 80)
                Toggle("Preview", isOn: $showing).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear(perform: show)
        .onChange(of: values) { _, _ in show() }
        .onChange(of: showing) { _, _ in show() }
    }

    private func setPalette(_ p: IndexedOptions.Palette) {
        guard case .custom(let c) = p, c.isEmpty else { values.palette = p; return }
        SpecialModeFiles.open("act", "Choose a color table") { d in IndexTable(act: d).map { values.palette = .custom($0.colors) } }
    }
    private func show() {
        let v = values, r = doc.renderer
        preview.show(showing) { try IndexedColor.convert(&$0, v, renderer: r) }
    }
    private func ok() {
        let v = values, r = doc.renderer
        Self.last = v
        close()
        doc.special("Indexed Color") { try IndexedColor.convert(&$0, v, renderer: r) }
    }
}

/// Image ▸ Mode ▸ Color Table: click a colour, then change it; a preset or an .act file changes them all.
struct ColorTableView: View {
    let doc: DocumentModel
    let preview: SpecialPreview
    @State var colors: [PaletteColor]
    let start: [PaletteColor]
    @State private var picked = 0
    @State private var showing = true
    let close: () -> Void

    private var table: Binding<IndexTable.Preset?> {
        Binding(get: { IndexTable.Preset.allCases.first { $0.colors == colors } }, set: { if let p = $0 { colors = p.colors; picked = min(picked, colors.count - 1) } })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Color Table").font(.headline)
                HStack {
                    Text("Table:")
                    Picker("", selection: table) {
                        Text("Custom").tag(IndexTable.Preset?.none)
                        ForEach(IndexTable.Preset.allCases, id: \.self) { Text($0.label).tag(IndexTable.Preset?.some($0)) }
                    }.labelsHidden().frame(width: 170)
                }
                VStack(spacing: 1) {
                    ForEach(0..<16, id: \.self) { y in
                        HStack(spacing: 1) { ForEach(0..<16, id: \.self) { x in swatch(y * 16 + x) } }
                    }
                }
                .padding(1).background(Color(white: 0.12))
                HStack(spacing: 10) {
                    Text("Color \(picked):")
                    FXColorWell(color: Binding(get: { colors[min(picked, colors.count - 1)].rgb }, set: { colors[min(picked, colors.count - 1)] = PaletteColor($0.plain) }))
                    Text("#" + colors[min(picked, colors.count - 1)].hex).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { colors = start }).frame(width: 80)
                Button("Load…") { SpecialModeFiles.open("act", "Choose a color table") { d in IndexTable(act: d).map { colors = $0.colors; picked = 0 } } }.frame(width: 80)
                Button("Save…") { SpecialModeFiles.save("act", "Color Table", IndexTable(colors).act) }.frame(width: 80)
                Toggle("Preview", isOn: $showing).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onChange(of: colors) { _, _ in show() }
        .onChange(of: showing) { _, _ in show() }
    }

    @ViewBuilder private func swatch(_ i: Int) -> some View {
        if colors.indices.contains(i) {
            let c = colors[i].rgb
            Button { picked = i } label: {
                Color(.sRGB, red: c.r, green: c.g, blue: c.b).frame(width: 15, height: 15)
                    .overlay { if picked == i { Rectangle().stroke(.white, lineWidth: 2) } }
            }
            .buttonStyle(.plain).accessibilityLabel("Color \(i), #\(colors[i].hex)")
        } else { Color(white: 0.2).frame(width: 15, height: 15) }
    }
    private func show() {
        let c = colors, r = doc.renderer
        preview.show(showing && c != start) { try IndexedColor.setTable(c, in: &$0, renderer: r) }
    }
    private func ok() {
        let c = colors, r = doc.renderer
        close()
        if c != start { doc.special("Color Table") { try IndexedColor.setTable(c, in: &$0, renderer: r) } }
    }
}

// MARK: - Bitmap

struct BitmapModeView: View {
    struct Values: Equatable { var output: Double; var method = 2; var frequency = 53.0; var angle = 45.0; var shape = BitmapOptions.Shape.round; var pattern = PatternFill(.checker) }
    static var last: Values?
    let doc: DocumentModel
    let input: Double
    @State var values: Values
    let close: () -> Void

    init(doc: DocumentModel, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        input = doc.document.canvas.ppi
        var v = Self.last ?? Values(output: input)
        v.output = input
        _values = State(initialValue: v)
    }

    var options: BitmapOptions {
        let v = values
        let m: BitmapOptions.Method = switch v.method {
        case 0: .threshold
        case 1: .pattern
        case 3: .halftone(frequency: v.frequency, angle: v.angle, shape: v.shape)
        case 4: .custom(v.pattern)
        default: .diffusion
        }
        return BitmapOptions(output: v.output, method: m)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bitmap").font(.headline)
                GroupBox("Resolution") {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow { Text("Input:").gridColumnAlignment(.trailing); Text("\(input.formatted(.number.precision(.fractionLength(0...3)))) Pixels/Inch") }
                        GridRow { Text("Output:"); HStack { number($values.output, 1...9999.999); Text("Pixels/Inch") } }
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Method") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Use:")
                            Picker("", selection: $values.method) {
                                ForEach(Array(["50% Threshold", "Pattern Dither", "Diffusion Dither", "Halftone Screen…", "Custom Pattern"].enumerated()), id: \.offset) { Text($1).tag($0) }
                            }.labelsHidden().frame(width: 170)
                        }
                        if values.method == 3 {
                            HStack { Text("Frequency:"); number($values.frequency, 1...999.999); Text("Lines/Inch") }
                            HStack { Text("Angle:"); number($values.angle, -180...180); Text("Degrees") }
                            HStack {
                                Text("Shape:")
                                Picker("", selection: $values.shape) { ForEach(BitmapOptions.Shape.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 120)
                            }
                        }
                        if values.method == 4 { HStack { Text("Custom Pattern:"); PatternPickerButton(selection: $values.pattern, size: 32) } }
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 290)
            VStack(spacing: 8) {
                Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { values = Values(output: input) }).frame(width: 80)
            }
        }
    }
    private func number(_ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        TextField("", value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = min(max($0, r.lowerBound), r.upperBound) }), format: .number.precision(.fractionLength(0...3)))
            .textFieldStyle(.roundedBorder).frame(width: 70)
    }
    private func ok() {
        let o = options, r = doc.renderer
        Self.last = values
        close()
        doc.special("Bitmap") { try BitmapMode.convert(&$0, o, renderer: r) }
    }
}

struct BitmapToGrayView: View {
    let doc: DocumentModel
    @State private var ratio = 1
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Grayscale").font(.headline)
                HStack {
                    Text("Size Ratio:")
                    TextField("", value: Binding(get: { ratio }, set: { ratio = min(max($0, 1), 16) }), format: .number).textFieldStyle(.roundedBorder).frame(width: 48)
                }
                Text("That many pixels a side become one grey.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 230, alignment: .leading)
            VStack(spacing: 8) {
                Button("OK") { let n = ratio, r = doc.renderer; close(); doc.special("Grayscale") { try BitmapMode.toGray(&$0, ratio: n, renderer: r) } }
                    .keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { ratio = 1 }).frame(width: 80)
            }
        }
    }
}

// MARK: - Duotone

struct DuotoneView: View {
    static var last = Duotone([DuotoneInk("Black", .black)])
    let doc: DocumentModel
    let preview: SpecialPreview
    @State var values: Duotone
    let start: Duotone
    @State private var showing = true
    @State private var curve: Int?
    let close: () -> Void
    /// Inks of a Type picked down and up again come back.
    @State private var spare: [DuotoneInk] = [DuotoneInk("Black", .black), DuotoneInk("Ink 2", RGB(0.55, 0.42, 0.28)), DuotoneInk("Ink 3", RGB(0.2, 0.4, 0.6)), DuotoneInk("Ink 4", RGB(0.85, 0.75, 0.5))]

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Duotone Options").font(.headline)
                HStack {
                    Text("Type:")
                    Picker("", selection: Binding(get: { values.inks.count }, set: { setCount($0) })) {
                        ForEach(1...4, id: \.self) { Text(Duotone.types[$0 - 1]).tag($0) }
                    }.labelsHidden().frame(width: 130)
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(0..<4, id: \.self) { i in
                        GridRow {
                            Text("Ink \(i + 1):").gridColumnAlignment(.trailing).foregroundStyle(i < values.inks.count ? .primary : .tertiary)
                            if i < values.inks.count {
                                Button { curve = i } label: { DuotoneCurve(curve: values.inks[i].curve).frame(width: 30, height: 30) }.buttonStyle(.plain)
                                    .help("Duotone Curve").accessibilityLabel("Ink \(i + 1) curve")
                                    .popover(isPresented: Binding(get: { curve == i }, set: { if !$0 { curve = nil } })) { DuotoneCurveView(curve: $values.inks[i].curve).padding(14) }
                                FXColorWell(color: $values.inks[i].color)
                                TextField("Name", text: $values.inks[i].name).textFieldStyle(.roundedBorder).frame(width: 170)
                            } else {
                                Color(white: 0.2).frame(width: 30, height: 30); Color(white: 0.2).frame(width: 44, height: 22); Text("")
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Overprint").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 0) {
                        ForEach(0..<32, id: \.self) { k in
                            let c = values.color(Double(k) / 31, in: doc.document.canvas.colorSpace)
                            Color(.sRGB, red: c.r, green: c.g, blue: c.b)
                        }
                    }.frame(height: 16)
                }
            }
            .frame(width: 330)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK", action: ok).keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { values = start }).frame(width: 80)
                Button("Load…") { SpecialModeFiles.open("ado", "Choose duotone options") { d in Duotone(ado: d).map { values = $0 } } }.frame(width: 80)
                Button("Save…") { SpecialModeFiles.save("ado", "Duotone Options", values.ado) }.frame(width: 80)
                Toggle("Preview", isOn: $showing).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear(perform: show)
        .onChange(of: values) { _, _ in show() }
        .onChange(of: showing) { _, _ in show() }
    }

    private func setCount(_ n: Int) {
        for (i, ink) in values.inks.enumerated() { spare[i] = ink }
        values.inks = Array(spare.prefix(n))
    }
    private func show() {
        let v = values
        preview.show(showing) { try SpecialModes.toDuotone(&$0, v) }
    }
    private func ok() {
        let v = values
        Self.last = v
        close()
        doc.special(v.type) { try SpecialModes.toDuotone(&$0, v) }
    }
}

/// The curve, drawn: grey across, ink up.
struct DuotoneCurve: View {
    let curve: [Double?]
    var body: some View {
        let ink = DuotoneInk("", .black, curve: curve)
        Canvas { g, s in
            g.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white))
            for k in 1..<4 {
                let x = s.width * CGFloat(k) / 4
                g.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: s.height)); $0.move(to: CGPoint(x: 0, y: x)); $0.addLine(to: CGPoint(x: s.width, y: x)) }, with: .color(Color(white: 0.85)), lineWidth: 0.5)
            }
            g.stroke(Path { p in
                for i in 0...40 {
                    let v = Double(i) / 40, at = CGPoint(x: s.width * v, y: s.height * (1 - ink.amount(v)))
                    if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
                }
            }, with: .color(.black), lineWidth: 1)
        }
    }
}

/// Duotone Curve: how much ink goes where the picture has each grey; an empty field follows the others.
struct DuotoneCurveView: View {
    @Binding var curve: [Double?]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Duotone Curve").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                DuotoneCurve(curve: curve).frame(width: 180, height: 180)
                Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 3) {
                    ForEach(DuotoneInk.stops.indices, id: \.self) { i in
                        GridRow {
                            Text("\(Int(DuotoneInk.stops[i])):").font(.caption)
                            TextField("", value: Binding(get: { curve[i] }, set: { v in
                                var c = curve; c[i] = v
                                curve = DuotoneInk("", .black, curve: c).curve
                            }), format: .number.precision(.fractionLength(0...1))).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 52)
                            Text("%").font(.caption)
                        }
                    }
                }
            }
            Button { curve = DuotoneInk.curve([]) } label: { Image(systemName: "arrow.counterclockwise") }.controlSize(.small).help("Make the curve straight again")
        }
    }
}

// MARK: - Files

@MainActor enum SpecialModeFiles {
    private static var harness: Bool { CommandLine.arguments.contains("--harness") }

    static func open(_ ext: String, _ message: String, _ read: (Data) -> Void?) {
        guard !harness else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: ext)].compactMap { $0 }
        p.message = message
        guard p.runModal() == .OK, let url = p.url else { return }
        guard let d = try? Data(contentsOf: url), read(d) != nil else { DocumentSession.shared.alert = "“\(url.lastPathComponent)” couldn't be read."; return }
    }
    static func save(_ ext: String, _ name: String, _ data: Data) {
        guard !harness else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: ext)].compactMap { $0 }
        p.nameFieldStringValue = name
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { DocumentSession.shared.alert = error.localizedDescription }
    }
}
