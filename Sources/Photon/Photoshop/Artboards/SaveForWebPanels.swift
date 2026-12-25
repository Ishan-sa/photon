import AppKit
import PhotonCore
import SwiftUI

// Save for Web's parts: the tool column, the preview panes with their annotations, the settings
// column (Preset and the Optimize menu, the format's options, Color Table, Image Size) and the
// bottom bar (zoom, colour readout, Preview…, Save…, Cancel, Done). SaveForWeb.swift has the model.

// MARK: - Tools

struct SaveForWebTools: View {
    @Bindable var model: SaveForWebModel

    var body: some View {
        VStack(spacing: 6) {
            tool(.hand, "hand.raised", "Hand Tool (H)")
            tool(.sliceSelect, "square.dashed.inset.filled", "Slice Select Tool (C)")
            tool(.zoom, "magnifyingglass", "Zoom Tool (Z)")
            tool(.eyedropper, "eyedropper", "Eyedropper Tool (I)")
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(red: model.eyedropper.r, green: model.eyedropper.g, blue: model.eyedropper.b))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary))
                .frame(width: 22, height: 22).help("Eyedropper Color")
            Divider().frame(width: 24)
            Button { model.showSlices.toggle() } label: {
                Image(systemName: "squareshape.split.2x2.dotted").frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundStyle(model.showSlices ? Color.accentColor : .secondary)
            .help("Toggle Slices Visibility (Q)")
            Spacer()
        }
        .frame(width: 30)
    }

    private func tool(_ t: SaveForWebModel.Tool, _ icon: String, _ help: String) -> some View {
        Button { model.tool = t } label: {
            Image(systemName: icon).frame(width: 24, height: 24)
                .background(model.tool == t ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain).help(help)
    }
}

// MARK: - Panes

struct SaveForWebPanes: View {
    @Bindable var model: SaveForWebModel

    var body: some View {
        GeometryReader { geo in
            let size = model.imageSize
            let wide = size.width / max(1, size.height) > 1.25
            Group {
                switch model.tab {
                case .original: pane(nil)
                case .optimized: pane(0)
                case .twoUp:
                    if wide { VStack(spacing: 4) { pane(nil); pane(0) } } else { HStack(spacing: 4) { pane(nil); pane(0) } }
                case .fourUp:
                    VStack(spacing: 4) {
                        HStack(spacing: 4) { pane(nil); pane(0) }
                        HStack(spacing: 4) { pane(1); pane(2) }
                    }
                }
            }
            .onAppear { fit(geo.size) }
            .onChange(of: model.tab) { _, _ in fit(geo.size) }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    /// Fit on Screen's zoom for one pane of the current layout.
    private func fit(_ area: CGSize) {
        let s = model.imageSize
        let wide = s.width / max(1, s.height) > 1.25
        var pane = area
        pane.height -= 46
        switch model.tab {
        case .original, .optimized: break
        case .twoUp: if wide { pane.height = area.height / 2 - 48 } else { pane.width = area.width / 2 - 2 }
        case .fourUp: pane = CGSize(width: area.width / 2 - 2, height: area.height / 2 - 48)
        }
        model.fitZoom = max(0.01, min(1, min(pane.width / s.width, pane.height / s.height)))
    }

    private func pane(_ i: Int?) -> some View {
        SaveForWebPane(model: model, index: i)
    }
}

/// One preview: the image (original, or an optimized version) at the shared zoom and scroll, the
/// slices over it, the annotation below.
struct SaveForWebPane: View {
    @Bindable var model: SaveForWebModel
    /// nil = Original.
    let index: Int?
    @State private var dragStart: CGSize?

    private var image: CGImage? { index.map { model.results[$0]?.image } ?? model.composite }
    private var isSelected: Bool { index != nil && model.selected == index && model.tab != .original }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let z = model.zoom ?? model.fitZoom
                let s = model.imageSize
                let origin = CGPoint(x: (geo.size.width - s.width * z) / 2 + model.offset.width,
                                     y: (geo.size.height - s.height * z) / 2 + model.offset.height)
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .windowBackgroundColor)
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(z >= 1 ? .none : .high)
                            .frame(width: s.width * z, height: s.height * z)
                            .offset(x: origin.x, y: origin.y)
                    }
                    if model.showSlices { slices(origin: origin, zoom: z) }
                    if let i = index, model.busy.contains(i) {
                        ProgressView().controlSize(.small).padding(6)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)       // not the picture's size, which may be more
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                    guard model.tool == .hand || model.tool == .zoom else { return }
                    if dragStart == nil { dragStart = model.offset }
                    model.offset = CGSize(width: dragStart!.width + g.translation.width, height: dragStart!.height + g.translation.height)
                }.onEnded { _ in dragStart = nil })
                .simultaneousGesture(SpatialTapGesture().onEnded { e in
                    click(CGPoint(x: (e.location.x - origin.x) / z, y: (e.location.y - origin.y) / z))
                })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { model.readout(at: CGPoint(x: (p.x - origin.x) / z, y: (p.y - origin.y) / z), pane: index) }
                }
            }
            .overlay(Rectangle().stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: isSelected ? 2 : 1))
            annotation.frame(height: 44)
        }
    }

    private func click(_ p: CGPoint) {
        if let i = index { model.selected = i; if i != 0 { model.selectedSlice = nil } }
        switch model.tool {
        case .zoom: model.zoomIn(!NSEvent.modifierFlags.contains(.option))
        case .eyedropper:
            model.readout(at: p, pane: index)
            if let c = model.lastPixel { model.eyedropper = c }
        case .sliceSelect: model.pickSlice(at: p)
        case .hand: break
        }
    }

    private func slices(origin: CGPoint, zoom z: Double) -> some View {
        let k = model.percent / 100
        return ForEach(SliceOps.numbered(model.doc.document), id: \.number) { s in
            let r = CGRect(x: origin.x + s.rect.minX * k * z, y: origin.y + s.rect.minY * k * z, width: s.rect.width * k * z, height: s.rect.height * k * z)
            let picked = s.userID != nil && s.userID == model.selectedSlice
            ZStack(alignment: .topLeading) {
                Rectangle().stroke(picked ? Color.orange : (s.isAuto ? Color.gray : Color.blue).opacity(0.8), lineWidth: picked ? 2 : 1)
                Text(String(format: "%02d", s.number)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 3).background(s.isAuto ? Color.gray : (picked ? Color.orange : Color.blue))
            }
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var annotation: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                if let i = index {
                    let s = i == 0 ? model.current(forPane: 0) : model.panes[i]
                    Text(s.format.label)
                    if let r = model.results[i] {
                        Text(WebSize.label(r.bytes))
                        Text(model.speed.annotation(r.bytes))
                    } else {
                        Text("Optimizing…").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Original: “\(model.doc.title)”")
                    Text(model.originalSizeLabel)
                }
            }
            Spacer()
            if let i = index {
                VStack(alignment: .trailing, spacing: 1) {
                    let s = i == 0 ? model.current(forPane: 0) : model.panes[i]
                    ForEach(s.annotation(colorsUsed: model.output(i)?.colorsUsed), id: \.self) { Text($0) }
                }
            }
        }
        .font(.system(size: 10)).monospacedDigit()
        .padding(.horizontal, 6).padding(.vertical, 3)
    }
}

extension SaveForWebModel {
    /// The settings pane `i` shows in its annotation (the first pane follows the selected slice).
    func current(forPane i: Int) -> WebSettings {
        if i == 0, let id = selectedSlice { return sliceSettings[id] ?? panes[0] }
        return panes[i]
    }
}

// MARK: - Settings

struct SaveForWebSettings: View {
    @Bindable var model: SaveForWebModel
    @State private var otherMatte = Color.white

    private var s: Binding<WebSettings> { Binding(get: { model.current }, set: { model.current = $0 }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                presetRow
                if let slice = model.editingSlice, model.selected == 0 {
                    Text("Slice \(String(format: "%02d", slice.number))’s settings").font(.caption).foregroundStyle(.secondary)
                }
                // a new format from the menu starts from its defaults (a preset sets its own)
                Picker("", selection: Binding(get: { model.current.format }, set: { formatChanged(from: model.current.format, to: $0) })) {
                    ForEach(WebFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                formatOptions
                Toggle("Convert to sRGB", isOn: $model.convertToSRGB)
                if model.current.format.isIndexed { colorTable }
                imageSize
                if model.frameCount > 1 { SaveForWebAnimation(model: model) }
            }
            .font(.system(size: 11))
            .controlSize(.small)
            .padding(.trailing, 4)
        }
    }

    private var presetRow: some View {
        HStack(spacing: 4) {
            Text("Preset:")
            Picker("", selection: Binding(get: { model.current.presetName }, set: { model.applyPreset($0) })) {
                Text(WebSettings.unnamed).tag(WebSettings.unnamed)
                Divider()
                ForEach(WebSettings.presets, id: \.name) { Text($0.name).tag($0.name) }
            }
            .labelsHidden()
            Menu {
                ForEach(WebSpeed.all) { sp in
                    Button { model.speed = sp } label: {
                        if sp == model.speed { Label("Size/Download Time (\(sp.label))", systemImage: "checkmark") } else { Text("Size/Download Time (\(sp.label))") }
                    }
                }
                Divider()
                Button("Repopulate Views") { model.repopulate() }.disabled(model.tab != .fourUp)
            } label: { Image(systemName: "line.3.horizontal") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("Optimize menu")
        }
    }

    /// A new format starts from its defaults (Photoshop keeps the matte).
    private func formatChanged(from old: WebFormat, to new: WebFormat) {
        guard old != new else { return }
        var d: WebSettings = switch new {
        case .jpeg: WebSettings.preset("JPEG High")!
        case .png24: WebSettings.preset("PNG-24")!
        case .gif: WebSettings.preset("GIF 128 Dithered")!
        case .png8: WebSettings.preset("PNG-8 128 Dithered")!
        }
        d.matte = model.current.matte
        model.current = d
    }

    @ViewBuilder private var formatOptions: some View {
        let f = model.current.format
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            switch f {
            case .jpeg:
                GridRow {
                    Picker("", selection: Binding(get: { WebSettings.qualityName(model.current.quality) },
                                                  set: { n in model.current.quality = WebSettings.qualityNames.first { $0.0 == n }?.1 ?? 60 })) {
                        ForEach(WebSettings.qualityNames, id: \.0) { Text($0.0).tag($0.0) }
                    }.labelsHidden()
                    number("Quality:", s.quality, 0...100, suffix: "")
                }
                GridRow { Toggle("Progressive", isOn: s.progressive); decimal("Blur:", s.blur) }
                GridRow { Toggle("Optimized", isOn: s.optimized); matte }
                GridRow { Toggle("Embed Color Profile", isOn: s.embedProfile).gridCellColumns(2) }
            case .png24:
                GridRow { Toggle("Transparency", isOn: s.transparency); matte }
                GridRow { Toggle("Interlaced", isOn: s.interlaced).gridCellColumns(2) }
            case .gif, .png8:
                GridRow {
                    Picker("", selection: s.reduction) { ForEach(WebReduction.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
                    colors
                }
                GridRow {
                    Picker("", selection: s.dither) { ForEach(WebDither.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
                    number("Dither:", s.ditherAmount, 0...100, suffix: "%").disabled(model.current.dither == .none)
                }
                GridRow { Toggle("Transparency", isOn: s.transparency); matte }
                GridRow {
                    Picker("", selection: s.transparencyDither) { ForEach(WebDither.allCases, id: \.self) { Text($0.transparencyLabel).tag($0) } }
                        .labelsHidden().fixedSize().disabled(!model.current.transparency)
                    number("Amount:", s.transparencyDitherAmount, 0...100, suffix: "%")
                        .disabled(!model.current.transparency || model.current.transparencyDither == .none)
                }
                GridRow { Toggle("Interlaced", isOn: s.interlaced); number("Web Snap:", s.webSnap, 0...100, suffix: "%") }
                if f == .gif { GridRow { Color.clear.frame(height: 1); number("Lossy:", s.lossy, 0...100, suffix: "") } }
            }
        }
    }

    private var colors: some View {
        HStack(spacing: 2) {
            Text("Colors:")
            TextField("", value: s.colors, format: .number).frame(width: 40)
                .disabled(!model.current.reduction.takesColorCount)
            Menu("") { ForEach([2, 4, 8, 16, 32, 64, 128, 256], id: \.self) { n in Button("\(n)") { model.current.colors = n } } }
                .menuStyle(.borderlessButton).frame(width: 14)
        }
    }

    private func number(_ label: String, _ v: Binding<Int>, _ range: ClosedRange<Int>, suffix: String) -> some View {
        HStack(spacing: 2) {
            Text(label)
            TextField("", value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number).frame(width: 40)
            if !suffix.isEmpty { Text(suffix) }
        }
    }

    private func decimal(_ label: String, _ v: Binding<Double>) -> some View {
        HStack(spacing: 2) {
            Text(label)
            TextField("", value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = min(2, max(0, $0)) }),
                      format: .number.precision(.fractionLength(0...2))).frame(width: 40)
        }
    }

    /// Matte: None, Eyedropper Color, White, Black, Other…
    private var matte: some View {
        HStack(spacing: 2) {
            Text("Matte:").fixedSize()
            Menu {
                Button("None") { model.current.matte = nil }
                Button("Eyedropper Color") { model.current.matte = model.eyedropper }
                Button("White") { model.current.matte = .white }
                Button("Black") { model.current.matte = .black }
            } label: {
                if let m = model.current.matte {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: m.r, green: m.g, blue: m.b)).frame(width: 30, height: 12)
                } else { Text("None") }
            }
            .frame(width: 58)
            ColorPicker("", selection: Binding(get: { otherMatte }, set: { c in
                otherMatte = c
                if let n = NSColor(c).usingColorSpace(.sRGB) { model.current.matte = RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)) }
            }), supportsOpacity: false).labelsHidden().help("Other…")
        }
    }

    private var colorTable: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Color Table").font(.system(size: 11, weight: .semibold))
            let table = model.output(model.selected)?.palette ?? []
            let picked = PaletteColor(UInt8(model.eyedropper.r * 255), UInt8(model.eyedropper.g * 255), UInt8(model.eyedropper.b * 255))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(13), spacing: 2), count: 16), spacing: 2) {
                ForEach(Array(table.enumerated()), id: \.offset) { _, c in
                    Rectangle().fill(Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255))
                        .frame(width: 13, height: 13)
                        .overlay(Rectangle().stroke(c == picked ? Color.accentColor : .clear, lineWidth: 2))
                        .help("#\(c.hex)")
                }
            }
            .frame(minHeight: 60, alignment: .top)
            .padding(4).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 3))
            Text("\(model.output(model.selected)?.colorsUsed ?? 0)").foregroundStyle(.secondary)
        }
    }

    private var imageSize: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Image Size").font(.system(size: 11, weight: .semibold))
            let w = Double(model.doc.document.canvas.width), h = Double(model.doc.document.canvas.height)
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                GridRow {
                    Text("W:")
                    TextField("", value: Binding(get: { Int(model.imageSize.width) }, set: { model.percent = max(1, Double($0) / w * 100) }),
                              format: .number.grouping(.never)).frame(width: 56)
                    Text("px")
                    Text("Percent:")
                    TextField("", value: $model.percent, format: .number.precision(.fractionLength(0...2))).frame(width: 48)
                }
                GridRow {
                    Text("H:")
                    TextField("", value: Binding(get: { Int(model.imageSize.height) }, set: { model.percent = max(1, Double($0) / h * 100) }),
                              format: .number.grouping(.never)).frame(width: 56)
                    Text("px")
                    Text("Quality:")
                    Picker("", selection: $model.resample) { ForEach(WebResample.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 96)
                }
            }
        }
    }
}

// MARK: - Bottom bar

struct SaveForWebBottomBar: View {
    @Bindable var model: SaveForWebModel
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: Binding(get: { model.zoom ?? -1 }, set: { model.zoom = $0 < 0 ? nil : $0 })) {
                ForEach(SaveForWebModel.zooms, id: \.self) { Text(SaveForWebModel.zoomLabel($0)).tag($0) }
                Divider()
                Text("Fit on Screen").tag(-1.0)
            }
            .labelsHidden().frame(width: 130)
            Text(model.readout.isEmpty ? "R: --   G: --   B: --   Alpha: --   Hex: --   Index: --" : model.readout)
                .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary).frame(width: 330, alignment: .leading)
            if !model.doc.document.slices.isEmpty {
                Text("Slices:")
                Picker("", selection: $model.which) { ForEach(SliceOps.Which.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 140)
            }
            if let m = model.message { Text(m).font(.caption).lineLimit(1) }
            Spacer()
            Button("Preview…") { model.previewInBrowser() }.disabled(model.results[0] == nil)
            Button("Save…") { model.save(close: close) }.keyboardShortcut(.defaultAction).disabled(model.results[0] == nil)
            PSCancelButton(cancel: close, reset: { model.reset() })
            Button("Done") { model.commit(); close() }
        }
    }
}
