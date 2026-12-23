import AppKit
import PhotonCore
import SwiftUI

// The Slideshow module's views: the slide in the middle, the show, and the panels at the sides
// (Lightroom's: Template Browser and Collections; Options, Layout, Overlays, Backdrop, Titles, Music, Playback).

/// One slide at its size, its photo growing in its frame while it shows.
struct SlideStage: View {
    let slide: Slide
    let scale: CGFloat
    var zoom: CGFloat = 1
    var seconds = 0.0
    var fade = 0.0
    /// Every other photo shrinks instead, from another side.
    var turn = 0
    @State private var on = false
    @State private var visible = false

    var body: some View {
        let c = slide.cell.applying(.init(scaleX: 1 / scale, y: 1 / scale)), grows = turn % 2 == 0
        ZStack(alignment: .topLeading) {
            Image(decorative: slide.under, scale: scale)
            if let p = slide.photo {
                Image(decorative: p, scale: scale).resizable().interpolation(.high)
                    .frame(width: c.width, height: c.height)
                    .scaleEffect(on == grows ? zoom : 1, anchor: [UnitPoint(x: 0.3, y: 0.4), UnitPoint(x: 0.7, y: 0.6), UnitPoint(x: 0.6, y: 0.3), UnitPoint(x: 0.4, y: 0.7)][turn % 4])
                    .frame(width: c.width, height: c.height).clipped()
                    .offset(x: c.minX, y: c.minY)
            }
            if let o = slide.over { Image(decorative: o, scale: scale) }
        }
        .opacity(fade == 0 || visible ? 1 : 0)
        .onAppear {
            if zoom > 1 { withAnimation(.linear(duration: seconds)) { on = true } }
            withAnimation(.linear(duration: fade)) { visible = true }
        }
        .accessibilityLabel("Slide")
    }
}

struct SlideshowPlayerView: View {
    let player: SlideshowPlayer
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                ForEach(player.stack) { s in
                    SlideStage(slide: s.slide, scale: scale, zoom: player.zoom, seconds: player.show.slideLength + 2 * player.show.crossfade, fade: s.fade, turn: s.id)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .onAppear { player.begin(CGSize(width: g.size.width * scale, height: g.size.height * scale)) }
            .onChange(of: g.size) { _, z in player.begin(CGSize(width: z.width * scale, height: z.height * scale)) }
        }
    }
}

/// The middle of the module: the current photo's slide with its guides, or the show in Preview.
struct SlideshowCentre: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = SlideshowSession.shared
    @Environment(\.displayScale) private var scale
    @State private var slide: Slide?
    @State private var problem: String?

    private struct Key: Equatable { var show: Slideshow; var id: URL?; var edit: EditSettings; var size: CGSize; var number: Int; var count: Int; var rating: Int }

    var body: some View {
        let items = s.items(model), current = items.first { $0.id == model.currentID } ?? items.first
        VStack(spacing: 0) {
            GeometryReader { g in
                let z = Self.stage(g.size)
                ZStack {
                    Color(white: 0.2)
                    Group {
                        if let p = s.player {
                            SlideshowPlayerView(player: p).id(ObjectIdentifier(p))      // each show begins anew
                        } else if let problem {
                            Text(problem).foregroundStyle(.secondary).padding(30)
                        } else if let slide {
                            Image(decorative: slide.under, scale: scale).resizable()                     // stretched while the window is sized
                                .overlay { still(slide, z) }
                                .overlay { if s.showGuides { guides(z) } }
                        } else { ProgressView().controlSize(.small) }
                    }
                    .frame(width: z.width, height: z.height)
                    .clipped()
                }
                .task(id: Key(show: s.show, id: current?.id, edit: current.map { $0.id == model.currentID ? model.edit : model.settings(for: $0.id) } ?? EditSettings(), size: z,
                              number: (current.flatMap { c in items.firstIndex { $0.id == c.id } } ?? 0) + 1, count: items.count, rating: current.map { model.metadata($0.id).rating } ?? 0)) {
                    await draw(current, items, z)
                }
            }
            transport(items)
        }
    }

    /// The screen's shape, as big as fits.
    static func stage(_ g: CGSize) -> CGSize {
        let f = (WorkspaceController.mainWindow?.screen ?? NSScreen.main)?.frame.size ?? CGSize(width: 16, height: 10)
        let w = max(40, g.width - 40), h = max(40, g.height - 40), k = min(w / f.width, h / f.height)
        return CGSize(width: (f.width * k).rounded(.down), height: (f.height * k).rounded(.down))
    }

    private func draw(_ item: PhotoItem?, _ items: [PhotoItem], _ z: CGSize) async {
        try? await Task.sleep(for: .milliseconds(slide == nil ? 0 : 40))                          // a slider is still moving
        guard !Task.isCancelled else { return }
        let show = s.show, size = CGSize(width: z.width * scale, height: z.height * scale)
        let photo = item.map { SlidePhoto($0, $0.id == model.currentID ? model.edit : model.settings(for: $0.id)) }
        let n = (item.flatMap { i in items.firstIndex { $0.id == i.id } } ?? 0) + 1, of = items.count
        let r = await Task.detached(priority: .userInitiated) { () -> Result<Slide?, Error> in
            Result { try autoreleasepool {
                let r = try SlideshowRenderer(show, size: size, space: CGColorSpace(name: CGColorSpace.displayP3)!)
                return try photo.map { try r.slide($0, number: n, of: of) } ?? r.empty()
            } }
        }.value
        guard !Task.isCancelled else { return }
        switch r {
        case .success(let v): slide = v; problem = nil
        case .failure(let e): problem = e.localizedDescription
        }
    }

    private func still(_ v: Slide, _ z: CGSize) -> some View {
        let w = CGFloat(v.under.width)
        return SlideStage(slide: v, scale: max(w / max(z.width, 1), 0.01))
    }

    private func guides(_ z: CGSize) -> some View {
        let k = z.height / 1080, m = s.show
        return Path { p in
            for x in [m.marginLeft * k, z.width - m.marginRight * k] where x > 0.5 && x < z.width - 0.5 { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: z.height)) }
            for y in [m.marginTop * k, z.height - m.marginBottom * k] where y > 0.5 && y < z.height - 0.5 { p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: z.width, y: y)) }
        }
        .stroke(Color.white.opacity(0.35), lineWidth: 1)
        .allowsHitTesting(false)
    }

    private func transport(_ items: [PhotoItem]) -> some View {
        HStack(spacing: 14) {
            button("stop.fill", "Stop (Esc)", off: !s.isPlaying) { s.stop() }
            button("backward.end.fill", "Previous slide (←)", off: items.count < 2) { move(-1, items) }
            button("forward.end.fill", "Next slide (→)", off: items.count < 2) { move(1, items) }
            button(s.isPlaying && s.player?.paused == false ? "pause.fill" : "play.fill", "Preview the show here (⌥Return); Space pauses", off: items.isEmpty) {
                if let p = s.player { p.paused.toggle() } else { s.preview(model) }
            }
            Picker("Use:", selection: $s.use) { ForEach(SlideshowSession.Use.allCases, id: \.self) { Text($0.label).tag($0) } }
                .fixedSize().controlSize(.small).disabled(s.isPlaying)
            Spacer(minLength: 0)
            let at = s.player.map { $0.position + 1 } ?? (items.firstIndex { $0.id == model.currentID } ?? 0) + 1
            Text(items.isEmpty ? "No photos" : "Slide \(at) of \(s.player?.count ?? items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
    }

    private func move(_ by: Int, _ items: [PhotoItem]) {
        if let p = s.player { p.step(by); return }
        let i = items.firstIndex { $0.id == model.currentID } ?? 0
        model.select(items[((i + by) % items.count + items.count) % items.count].id)
    }

    private func button(_ symbol: String, _ help: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).help(help).accessibilityLabel(help)
    }
}

// MARK: - Panels

struct SlideshowDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel
    @Bindable private var s = SlideshowSession.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if side == .left {
                        SlideshowTemplatesPanel(model: model)
                        CollectionsPanel(model: model)
                    } else {
                        SlideshowOptionsPanel()
                        SlideshowLayoutPanel()
                        SlideshowOverlaysPanel(model: model)
                        SlideshowBackdropPanel()
                        SlideshowTitlesPanel()
                        SlideshowMusicPanel(model: model)
                        SlideshowPlaybackPanel()
                    }
                }
                .padding(10)
                .environment(\.panelWidth, max(0, width - 20))
            }
            Divider()
            HStack(spacing: 8) {
                if side == .left {
                    Button("Export PDF…") { s.export(pdf: true, model) }.help("Every slide as a page of a PDF (⌘J)")
                    Button("Export JPEG…") { s.export(pdf: false, model) }.help("Every slide as a JPEG, in a new folder (⇧⌘J)")
                } else {
                    Button("Preview") { s.preview(model) }.help("Play it here (⌥Return)")
                    Button("Play") { s.play(model) }.help("Play it on the whole screen (Return). Space pauses, ← → step, Esc ends it")
                }
            }
            .buttonStyle(.bordered).controlSize(.regular).lineLimit(1)
            .disabled(s.items(model).isEmpty)
            .frame(maxWidth: .infinity).padding(8)
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

/// A named value with a slider; double-click either to reset it.
private struct ShowSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let normal: Double
    var suffix = ""
    var decimals = 0

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                Text(title).font(.callout).lineLimit(1).onTapGesture(count: 2) { value = normal }
                Spacer(minLength: 4)
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.precision(.fractionLength(decimals)).grouping(.never))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.callout.monospacedDigit()).frame(width: 44)
                Text(suffix).font(.callout).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { v in let p = pow(10, Double(decimals)); value = (v * p).rounded() / p }), in: range)
                .controlSize(.mini).resetsOnDoubleClick { value = normal }.accessibilityLabel(title)
        }
    }
}

private struct ShowColor: View {
    let title: String
    @Binding var color: Slideshow.RGB
    var body: some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            ColorPicker("", selection: Binding(get: { Color(.sRGB, red: color.r, green: color.g, blue: color.b) }, set: { c in
                if let n = NSColor(c).usingColorSpace(.sRGB) { color = .init(n.redComponent, n.greenComponent, n.blueComponent) }
            }), supportsOpacity: false).labelsHidden().accessibilityLabel(title)
        }
    }
}

private struct SlideshowTemplatesPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = SlideshowSession.shared
    var body: some View {
        PanelSection(title: "Template Browser", accessory: AnyView(Button { s.askTemplateName(model) } label: { Image(systemName: "plus") }.buttonStyle(.plain)
            .help("Save these settings as a template").accessibilityLabel("New Template"))) {
            Text("Photon Templates").font(.caption).foregroundStyle(.secondary)
            ForEach(SlideshowTemplate.builtIns) { row($0) }
            if !s.templates.isEmpty {
                Text("User Templates").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(s.templates) { t in
                    row(t).contextMenu {
                        Button("Update with Current Settings") { s.saveTemplate(t.name, model) }
                        Button("Delete Template") { s.deleteTemplate(t, model) }
                    }
                }
            }
        }
    }

    private func row(_ t: SlideshowTemplate) -> some View {
        var same = t.show
        same.music = s.show.music
        return Button { s.apply(t) } label: {
            Text(t.name).font(.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(s.template == t.name && same == s.show ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SlideshowOptionsPanel: View {
    @Bindable private var s = SlideshowSession.shared
    private let d = Slideshow()
    var body: some View {
        PanelSection(title: "Options") {
            Toggle("Zoom to Fill Frame", isOn: $s.show.zoomToFill)
            Toggle("Stroke Border", isOn: $s.show.stroke)
            if s.show.stroke {
                ShowColor(title: "Color", color: $s.show.strokeColor)
                ShowSlider(title: "Width", value: $s.show.strokeWidth, range: 1...50, normal: d.strokeWidth, suffix: "px")
            }
            Toggle("Cast Shadow", isOn: $s.show.castShadow)
            if s.show.castShadow {
                ShowSlider(title: "Opacity", value: $s.show.shadowOpacity, range: 0...100, normal: d.shadowOpacity, suffix: "%")
                ShowSlider(title: "Offset", value: $s.show.shadowOffset, range: 0...100, normal: d.shadowOffset, suffix: "px")
                ShowSlider(title: "Radius", value: $s.show.shadowRadius, range: 0...100, normal: d.shadowRadius, suffix: "px")
                ShowSlider(title: "Angle", value: $s.show.shadowAngle, range: -180...180, normal: d.shadowAngle, suffix: "°")
            }
        }
    }
}

private struct SlideshowLayoutPanel: View {
    @Bindable private var s = SlideshowSession.shared
    @AppStorage("slideshow.linkMargins") private var link = true
    var body: some View {
        PanelSection(title: "Layout") {
            Toggle("Show Guides", isOn: $s.showGuides)
            ForEach([("Left", \Slideshow.marginLeft), ("Right", \.marginRight), ("Top", \.marginTop), ("Bottom", \.marginBottom)], id: \.0) { n, k in
                ShowSlider(title: n, value: Binding(get: { s.show[keyPath: k] }, set: { v in
                    if link { var o = s.show; o.marginLeft = v; o.marginRight = v; o.marginTop = v; o.marginBottom = v; s.show = o } else { s.show[keyPath: k] = v }
                }), range: 0...480, normal: 96, suffix: "px")
            }
            Toggle("Link All", isOn: $link)
        }
    }
}

private struct SlideshowOverlaysPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = SlideshowSession.shared
    var body: some View {
        PanelSection(title: "Overlays") {
            Toggle("Watermarking", isOn: Binding(get: { s.show.watermark != nil }, set: { on in if on { s.chooseWatermark(model) } else { s.show.watermark = nil } }))
            if let w = s.show.watermark {
                HStack {
                    Picker("", selection: Binding(get: { w.corner }, set: { s.show.watermark?.corner = $0 })) { ForEach(WatermarkStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden()
                    Button("Choose…") { s.chooseWatermark(model) }
                }
                .controlSize(.small)
                ShowSlider(title: "Size", value: Binding(get: { w.size * 100 }, set: { s.show.watermark?.size = $0 / 100 }), range: 2...50, normal: 12, suffix: "%")
                ShowSlider(title: "Opacity", value: Binding(get: { w.opacity * 100 }, set: { s.show.watermark?.opacity = $0 / 100 }), range: 10...100, normal: 100, suffix: "%")
            }
            Toggle("Rating Stars", isOn: $s.show.ratingStars)
            if s.show.ratingStars { ShowColor(title: "Color", color: $s.show.starColor) }
            Picker("Text", selection: $s.show.caption) { ForEach(Slideshow.Caption.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            if s.show.caption != .none {
                if s.show.caption == .custom { TextField("Custom text", text: $s.show.customText).textFieldStyle(.roundedBorder).font(.callout) }
                Picker("Position", selection: $s.show.captionAnchor) { ForEach(Slideshow.Anchor.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                ShowSlider(title: "Size", value: $s.show.captionSize, range: 10...120, normal: 28, suffix: "px")
                ShowColor(title: "Color", color: $s.show.captionColor)
            }
        }
    }
}

private struct SlideshowBackdropPanel: View {
    @Bindable private var s = SlideshowSession.shared
    var body: some View {
        PanelSection(title: "Backdrop") {
            Toggle("Color Wash", isOn: $s.show.wash)
            if s.show.wash {
                ShowColor(title: "Color", color: $s.show.washColor)
                ShowSlider(title: "Opacity", value: $s.show.washOpacity, range: 0...100, normal: 100, suffix: "%")
                ShowSlider(title: "Angle", value: $s.show.washAngle, range: -180...180, normal: 45, suffix: "°")
            }
            Toggle("Background Image", isOn: Binding(get: { s.show.backdropImage != nil }, set: { on in if on { s.chooseBackdrop() } else { s.show.backdropImage = nil } }))
            if let p = s.show.backdropImage {
                HStack {
                    Text((p as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { s.chooseBackdrop() }.controlSize(.small)
                }
                ShowSlider(title: "Opacity", value: $s.show.backdropOpacity, range: 0...100, normal: 100, suffix: "%")
            }
            ShowColor(title: "Background Color", color: $s.show.background)
        }
    }
}

private struct SlideshowTitlesPanel: View {
    @Bindable private var s = SlideshowSession.shared
    var body: some View {
        PanelSection(title: "Titles") {
            part("Intro Screen", $s.show.intro)
            part("Ending Screen", $s.show.ending)
        }
    }
    @ViewBuilder private func part(_ n: String, _ t: Binding<Slideshow.TitleScreen>) -> some View {
        Toggle(n, isOn: t.on)
        if t.wrappedValue.on {
            TextField("Text", text: t.text, axis: .vertical).textFieldStyle(.roundedBorder).font(.callout).lineLimit(1...4)
            ShowSlider(title: "Size", value: t.size, range: 12...300, normal: 72, suffix: "px")
            ShowColor(title: "Background", color: t.color)
            ShowColor(title: "Text Color", color: t.textColor)
        }
    }
}

private struct SlideshowMusicPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = SlideshowSession.shared
    var body: some View {
        PanelSection(title: "Music") {
            Toggle("Play Music", isOn: Binding(get: { s.show.music != nil }, set: { on in if on { s.chooseMusic() } else { s.show.music = nil } }))
            if let m = s.show.music {
                Text((m as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack {
                    Button("Choose…") { s.chooseMusic() }
                    Button("Fit to Music") { s.fitToMusic(model) }.help("Set the slides' length so that they all take as long as the song")
                }
                .controlSize(.small)
            }
        }
    }
}

private struct SlideshowPlaybackPanel: View {
    @Bindable private var s = SlideshowSession.shared
    private let d = Slideshow()
    var body: some View {
        PanelSection(title: "Playback") {
            ShowSlider(title: "Slide Length", value: $s.show.slideLength, range: 0.5...30, normal: d.slideLength, suffix: "sec", decimals: 1)
            ShowSlider(title: "Crossfades", value: $s.show.crossfade, range: 0...10, normal: d.crossfade, suffix: "sec", decimals: 1)
            ShowSlider(title: "Pan and Zoom", value: $s.show.panZoom, range: 0...100, normal: d.panZoom)
            Toggle("Repeat Slideshow", isOn: $s.show.repeats)
            Toggle("Random Order", isOn: $s.show.random)
        }
    }
}

struct SlideshowExportAccessory: View {
    @ObservedObject var options: SlideshowExportOptions
    var body: some View {
        HStack(spacing: 16) {
            Picker("Size:", selection: $options.size) { ForEach(SlideshowExport.sizes.indices, id: \.self) { Text(SlideshowExport.sizes[$0].label).tag($0) } }.fixedSize()
            HStack {
                Text("Quality:")
                Slider(value: Binding(get: { Double(options.quality) }, set: { options.quality = Int($0) }), in: 10...100).frame(width: 140)
                Text("\(options.quality)").monospacedDigit().frame(width: 28, alignment: .trailing)
            }
        }
        .padding(12)
    }
}

/// Photos mode's Slideshow menu.
struct SlideshowMenu: Commands {
    let model: LibraryModel
    var body: some Commands {
        let s = SlideshowSession.shared, here = model.module == .slideshow
        CommandMenu("Slideshow") {
            Button("Play Slideshow  (Return)") { s.play(model) }.disabled(!here)
            Button("Preview Slideshow  (⌥Return)") { s.preview(model) }.disabled(model.items.isEmpty)
            Divider()
            Button("New Template…") { s.askTemplateName(model) }.disabled(!here)
            Button("Show Guides  (⇧⌘H)") { s.showGuides.toggle() }.disabled(!here)
            Divider()
            Button("Export PDF Slideshow…  (⌘J)") { s.export(pdf: true, model) }.disabled(!here)
            Button("Export JPEG Slideshow…  (⇧⌘J)") { s.export(pdf: false, model) }.disabled(!here)
        }
    }
}
