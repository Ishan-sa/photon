import PhotonCore
import SwiftUI

/// A panel card: a header (fold chevron, title, Reset) over its controls.
///
/// Inside a dock or a floating window (`panelHost` set) the top-level section is that panel's
/// chrome: drag the header to move the panel, its menu moves, floats or closes it, and folding
/// is remembered in the workspace. Sections inside another section (the Properties panel's
/// Develop stack, a layer's Mask) draw as lighter inline groups.
struct PanelSection<Content: View>: View {
    let title: String
    var reset: (() -> Void)?
    var accessory: AnyView?
    @ViewBuilder var content: Content
    /// Folding for sections outside the workspace (and nested ones); remembered between launches.
    @AppStorage private var storedCollapsed: Bool
    @Environment(\.panelHost) private var host
    @Environment(\.panelDepth) private var depth
    @Environment(\.panelWidth) private var width
    @Environment(\.panelCardFill) private var cardFill
    @State private var hovering = false

    init(title: String, reset: (() -> Void)? = nil, accessory: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.reset = reset
        self.accessory = accessory
        self.content = content()
        _storedCollapsed = AppStorage(wrappedValue: false, "panel.collapsed.\(title)")
    }

    private var workspace: WorkspaceController { .shared }
    /// The workspace panel this section is the chrome of.
    private var hosted: PanelHost? { depth == 0 ? host : nil }

    private var collapsed: Bool {
        guard let hosted else { return storedCollapsed }
        return !hosted.floating && workspace.layout.collapsed.contains(hosted.id)
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.15)) {
            if let hosted, !hosted.floating, PanelHeaderMenu.click(hosted.id) { return }
            if let hosted { workspace.update(animated: false) { $0.toggleCollapsed(hosted.id) } } else { storedCollapsed.toggle() }
        }
    }

    var body: some View {
        if depth > 0 { nested } else { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if !collapsed {
                content.environment(\.panelDepth, depth + 1)
            }
        }
        .padding(hosted?.floating == true ? 10 : 12)
        .frame(width: width, alignment: .leading)
        .background(hosted?.floating == true ? Color.clear : cardFill, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .opacity(hosted.map { workspace.drag?.id == $0.id } == true ? 0.35 : 1)
        .background {
            if let hosted, !hosted.floating {
                GeometryReader { g in
                    Color.clear.preference(key: PanelFrameKey.self, value: [hosted.id: g.frame(in: .named(WorkspaceController.space))])
                }
            }
        }
        .onHover { hovering = $0 }
    }

    private var titleLabel: some View {
        HStack(spacing: 5) {
            if hosted?.floating != true {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
            }
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .layoutPriority(1)
    }

    @ViewBuilder private var header: some View {
        if let hosted {
            HStack(spacing: 6) {
                if !hosted.floating {                 // a floating window's title bar names it
                    titleLabel.overlay { grip(hosted) }
                }
                if let accessory { accessory }
                Color.clear.frame(minWidth: 4, maxWidth: .infinity).overlay { grip(hosted) }
                if let reset, !collapsed { Button("Reset", action: reset).buttonStyle(.link).font(.caption) }
                if hosted.floating {
                    Button { workspace.update { $0.dockPanel(hosted.id) } } label: {
                        Image(systemName: "rectangle.righthalf.inset.filled").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless).help("Dock: put this panel back in the \(workspace.layout.homeDock(of: hosted.id).label.lowercased()) panel")
                }
                PanelMenu(id: hosted.id, floating: hosted.floating)
                    .opacity(hovering || hosted.floating ? 1 : 0)
            }
            .frame(minHeight: 16)
            .contextMenu { PanelMenuItems(id: hosted.id, floating: hosted.floating) }
            .help(hosted.floating ? "" : "Click to fold. Drag to move the panel; drop it on the photo to float it.")
        } else {
            HStack {
                Button(action: toggle) {
                    titleLabel.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let accessory { accessory }
                Spacer()
                if let reset, !collapsed { Button("Reset", action: reset).buttonStyle(.link).font(.caption) }
            }
        }
    }

    /// The header's grab areas: click folds, drag moves the panel (docked panels only).
    @ViewBuilder private func grip(_ hosted: PanelHost) -> some View {
        if hosted.floating {
            Color.clear
        } else {
            MouseTracker(cursor: workspace.drag?.id == hosted.id ? .closedHand : nil, threshold: 4,
                         onClick: toggle,
                         onDrag: { workspace.dragMoved(hosted.id, $0) },
                         onEnd: { workspace.dragEnded($0) },
                         menu: { PanelHeaderMenu.all(id: hosted.id, floating: hosted.floating) })
        }
    }

    /// A group inside another panel: a slim header and its controls, no card.
    private var nested: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                        Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.primary.opacity(0.85)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let accessory { accessory }
                Spacer()
                if let reset, !collapsed { Button("Reset", action: reset).buttonStyle(.link).font(.caption) }
            }
            if !collapsed { content.environment(\.panelDepth, depth + 1) }
        }
        .padding(.top, 4)
        .padding(.bottom, collapsed ? 0 : 4)
    }
}

struct SliderRow: View {
    @Bindable var model: LibraryModel
    let title: String
    let key: WritableKeyPath<EditSettings, Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    var decimals = 0
    var defaultValue: Double = 0
    /// A colour chip before the name (HSL bands).
    var dot: Color?
    /// When set, the slider's track is this colour strip (Temp, Tint, Calibration, Hue).
    var track: [Color]?

    /// Reads the model (any edit, another photo, the focus) and hands the row what it shows: a
    /// row whose value didn't change isn't drawn or laid out again (`SliderRowContent` compares
    /// what it shows). Switching photos or moving one slider updates only the rows that changed.
    var body: some View {
        SliderRowContent(model: model, title: title, key: key, range: range, step: step, decimals: decimals,
                         defaultValue: defaultValue, dot: dot, track: track,
                         value: model.edit[keyPath: key], focused: model.focusedSlider == key)
            .equatable()
    }
}

/// A Develop slider row: its name, its value (drag or type it) and the slider.
struct SliderRowContent: View, Equatable {
    let model: LibraryModel
    let title: String
    let key: WritableKeyPath<EditSettings, Double>
    let range: ClosedRange<Double>
    let step: Double
    let decimals: Int
    let defaultValue: Double
    let dot: Color?
    let track: [Color]?
    /// The value shown (the photo's), and whether . / , picked this slider: = and − move it
    /// (Lightroom draws a ring round it).
    let value: Double
    let focused: Bool

    /// What it shows; the actions read the model when they run.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.value == b.value && a.focused == b.focused && a.model === b.model && a.key == b.key && a.title == b.title
            && a.range == b.range && a.step == b.step && a.decimals == b.decimals && a.defaultValue == b.defaultValue
            && a.dot == b.dot && a.track == b.track
    }

    /// ⌥-drag shows Lightroom's threshold view for these.
    private var clipKind: ClippingPreview? {
        switch key {
        case \EditSettings.light.exposure, \EditSettings.light.whites: .highlights
        case \EditSettings.light.blacks: .shadows
        case \EditSettings.detail.sharpenAmount, \EditSettings.detail.sharpenRadius, \EditSettings.detail.sharpenDetail,
             \EditSettings.detail.sharpenMasking: .mask
        default: nil
        }
    }

    /// ⇧-double-click: Lightroom's auto value (Whites and Blacks).
    private var autoKey: Bool { key == \EditSettings.light.whites || key == \EditSettings.light.blacks }

    var body: some View {
        let model = model, key = key, title = title
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 9, height: 9) }
                Text(title).font(.callout)
                    .onTapGesture(count: 2) { resetValue() }
                    .help(autoKey ? "Double-click the name or the slider to reset, ⇧-double-click for the auto value" : "Double-click the name or the slider to reset")
                Spacer()
                ScrubbyValue(value: value + 0, range: range, step: step, format: .number.precision(.fractionLength(decimals)),
                             dimmed: value == defaultValue,
                             begin: { model.beginChange() },
                             live: { v in var e = model.edit; e[keyPath: key] = v; model.edit = e },
                             end: { model.endChange() },
                             commit: { v in model.change { $0[keyPath: key] = v } }, name: title)
            }
            if let track {
                GradientSlider(value: binding, range: range, colors: track) { editing in
                    editing ? model.beginChange() : model.endChange()
                }
                .resetsOnDoubleClick(resetValue)
            } else {
                let clipKind = clipKind
                Slider(value: binding, in: range) { editing in
                    if editing {
                        model.beginChange()
                        if let clipKind, NSEvent.modifierFlags.contains(.option) { model.clippingPreview = clipKind }
                    } else {
                        model.endChange()
                        if model.clippingPreview != nil { model.clippingPreview = nil }
                    }
                }
                .controlSize(.small)
                .resetsOnDoubleClick(resetValue)
            }
        }
        .padding(.horizontal, focused ? 4 : 0)
        .padding(.vertical, focused ? 2 : 0)
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor.opacity(0.9), lineWidth: 1.5).allowsHitTesting(false) }
        }
        .padding(.horizontal, focused ? -4 : 0)
        .padding(.vertical, focused ? -2 : 0)
        // Lightroom: ↑ / ↓ move the slider under the pointer (⇧ for a bigger step)
        .nudgesWithArrows { [range, step] up, large in
            let v = SliderNudge.value(model.edit[keyPath: key], range: range, step: step, up: up, large: large)
            if v != model.edit[keyPath: key] { model.change(label: title) { $0[keyPath: key] = v } }
        }
    }

    /// Double-click (name or slider): back to the default; ⇧ on Whites/Blacks: the auto value.
    private func resetValue() {
        if autoKey, NSEvent.modifierFlags.contains(.shift) { model.autoValue(key) } else { model.change { $0[keyPath: key] = defaultValue } }
    }

    private var binding: Binding<Double> {
        let model = model, key = key, step = step, value = value
        return Binding(get: { value }, set: { v in
            guard abs(v - model.edit[keyPath: key]) > 1e-9 else { return }       // a layout echo, not a move
            var e = model.edit
            e[keyPath: key] = (v / step).rounded() * step
            model.edit = e
        })
    }
}

struct BasicSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Basic", reset: { model.change { $0.light = LightParams() } }) {
            ProfileControls(model: model)
            Divider()
            WhiteBalanceControls(model: model)
            Divider()
            HStack {
                GroupLabel(model: model, group: .tone, font: .caption)
                Spacer()
                Button("Auto") { model.autoTone() }.controlSize(.small).help("Set the tone sliders for this photo")
            }
            // a merged HDR / panorama (floating-point DNG) runs ±10 EV, as Lightroom's
            SliderRow(model: model, title: "Exposure", key: \.light.exposure,
                      range: model.source?.isHDR == true ? HDRSource.exposureRange : -5...5, step: 0.05, decimals: 2)
            SliderRow(model: model, title: "Contrast", key: \.light.contrast, range: -100...100)
            SliderRow(model: model, title: "Highlights", key: \.light.highlights, range: -100...100)
            SliderRow(model: model, title: "Shadows", key: \.light.shadows, range: -100...100)
            SliderRow(model: model, title: "Whites", key: \.light.whites, range: -100...100)
            SliderRow(model: model, title: "Blacks", key: \.light.blacks, range: -100...100)
            Divider()
            GroupLabel(model: model, group: .presence, font: .caption)
            SliderRow(model: model, title: "Texture", key: \.light.texture, range: -100...100)
            SliderRow(model: model, title: "Clarity", key: \.light.clarity, range: -100...100)
            SliderRow(model: model, title: "Dehaze", key: \.light.dehaze, range: -100...100)
            Divider()
            Group {
                SliderRow(model: model, title: "Vibrance", key: \.light.vibrance, range: -100...100)
                SliderRow(model: model, title: "Saturation", key: \.light.saturation, range: -100...100)
            }
            .disabled(model.edit.light.isMonochrome)          // no colour to change in Black & White
        }
    }
}

struct TransformSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Transform", reset: { model.change { $0.transform = TransformParams(); $0.guides = [] } }) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { model.mode == .guides }, set: { model.mode = $0 ? .guides : .normal })) {
                    Label("Draw Guides", systemImage: "line.diagonal")
                }
                .toggleStyle(.button).controlSize(.small)
                Button("Straighten") { model.straighten() }
                    .controlSize(.small)
                    .disabled(model.edit.guides.isEmpty)
                Button { model.rotate(clockwise: false) } label: { Image(systemName: "rotate.left") }
                    .controlSize(.small).help("Rotate left 90°  (⌘[)")
                Button { model.rotate(clockwise: true) } label: { Image(systemName: "rotate.right") }
                    .controlSize(.small).help("Rotate right 90°  (⌘])")
                Spacer()
                Button {
                    model.change { $0.guides = [] }
                    model.selectedGuide = nil
                } label: { Image(systemName: "trash") }
                .controlSize(.small).disabled(model.edit.guides.isEmpty).help("Remove all guides")
            }
            if model.mode == .guides {
                Text("Drag along edges that should be straight (2 verticals fixes leaning walls). Click a guide and press ⌫ to remove it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SliderRow(model: model, title: "Vertical", key: \.transform.vertical, range: -100...100, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Horizontal", key: \.transform.horizontal, range: -100...100, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Rotate", key: \.transform.rotate, range: -10...10, step: 0.01, decimals: 2)
            SliderRow(model: model, title: "Aspect", key: \.transform.aspect, range: -50...50)
            SliderRow(model: model, title: "Scale", key: \.transform.scale, range: 50...150, defaultValue: 100)
            SliderRow(model: model, title: "Offset X", key: \.transform.offsetX, range: -30...30, step: 0.1, decimals: 1)
            SliderRow(model: model, title: "Offset Y", key: \.transform.offsetY, range: -30...30, step: 0.1, decimals: 1)
            Toggle("Constrain crop", isOn: Binding(get: { model.edit.transform.constrainCrop },
                                                   set: { v in model.change { $0.transform.constrainCrop = v } }))
                .controlSize(.small)
            HStack {
                Toggle("Grid", isOn: $model.showGrid).controlSize(.small)
                Spacer()
                Stepper("\(model.gridLines) lines", value: $model.gridLines, in: 4...30, step: 2)
                    .controlSize(.small).font(.caption).disabled(!model.showGrid)
            }
        }
    }
}

struct CropSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Crop", reset: { model.change { $0.crop = CropRect() } }) {
            HStack {
                Toggle(isOn: Binding(get: { model.mode == .crop }, set: { model.mode = $0 ? .crop : .normal })) {
                    Label(model.mode == .crop ? "Done" : "Crop", systemImage: "crop")
                }
                .toggleStyle(.button).controlSize(.small)
                Spacer()
                Picker("", selection: Binding(get: { model.edit.crop.ratio }, set: { r in
                    guard let s = model.source, s.url == model.current?.master else { return }
                    model.change { $0.crop = CropGeometry.applyRatio($0.crop, ratio: r, imageSize: $0.workingSize(s.size)) }
                })) {
                    ForEach(CropRatio.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 110).controlSize(.small)
            }
            if model.mode == .crop {
                Text("Drag the corners or the box. Press Return when done.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension ColorBand {
    var swatch: Color {
        switch self {
        case .red: Color(red: 0.93, green: 0.22, blue: 0.2)
        case .orange: Color(red: 0.97, green: 0.55, blue: 0.15)
        case .yellow: Color(red: 0.96, green: 0.84, blue: 0.2)
        case .green: Color(red: 0.3, green: 0.75, blue: 0.3)
        case .aqua: Color(red: 0.2, green: 0.8, blue: 0.82)
        case .blue: Color(red: 0.22, green: 0.42, blue: 0.95)
        case .purple: Color(red: 0.58, green: 0.32, blue: 0.9)
        case .magenta: Color(red: 0.88, green: 0.28, blue: 0.75)
        }
    }
}

/// Lightroom's HSL / Color mixer: eight colour bands, shown one property at a time.
struct HSLSection: View {
    @Bindable var model: LibraryModel
    @AppStorage("panel.hsl.tab") private var tab = 0

    private let tabs = ["Hue", "Saturation", "Luminance"]

    var body: some View {
        // In Black & White, Lightroom's HSL / Color panel becomes the B&W Mix.
        if model.edit.light.isMonochrome {
            PanelSection(title: "B&W", reset: { model.change { $0.light.treatment.mix = [Double](repeating: 0, count: 8) } }) {
                BWMixControls(model: model)
            }
        } else {
            colorMixer
        }
    }

    private var colorMixer: some View {
        PanelSection(title: "HSL / Color", reset: { model.change { $0.hsl = HSLParams() } }) {
            FitSegmented(selection: $tab, labels: tabs, short: ["Hue", "Sat", "Lum"])
            HStack(spacing: 6) {
                GroupLabel(model: model, group: [DevelopGroup.hue, .saturation, .luminance][min(max(tab, 0), 2)])
                TargetButton(model: model, target: [TargetedAdjustment.hue, .saturation, .luminance][min(max(tab, 0), 2)])
                Spacer()
            }
            ForEach(ColorBand.allCases) { band in
                SliderRow(model: model, title: band.label, key: key(band), range: -100...100, dot: band.swatch)
            }
        }
    }

    private func key(_ band: ColorBand) -> WritableKeyPath<EditSettings, Double> {
        switch tab {
        case 1: \.hsl.saturation[band.rawValue]
        case 2: \.hsl.luminance[band.rawValue]
        default: \.hsl.hue[band.rawValue]
        }
    }
}

/// Lightroom's Detail panel: sharpening and noise reduction.
struct DetailSection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        PanelSection(title: "Detail", reset: { model.change { $0.detail = DetailParams() } }) {
            if model.zoom == nil || model.effectiveZoom < 0.99, !model.edit.detail.isDefault {
                Label("Zoom to 100% (⌘1) to judge sharpening and noise.", systemImage: "magnifyingglass")
                    .font(.caption).foregroundStyle(.secondary)
            }
            GroupLabel(model: model, group: .sharpening)
            SliderRow(model: model, title: "Amount", key: \.detail.sharpenAmount, range: 0...150)
            SliderRow(model: model, title: "Radius", key: \.detail.sharpenRadius, range: 0.5...3, step: 0.1, decimals: 1, defaultValue: 1)
            SliderRow(model: model, title: "Detail", key: \.detail.sharpenDetail, range: 0...100, defaultValue: 25)
            SliderRow(model: model, title: "Masking", key: \.detail.sharpenMasking, range: 0...100)
            Divider()
            GroupLabel(model: model, group: .noiseReduction)
            SliderRow(model: model, title: "Luminance", key: \.detail.noiseLuminance, range: 0...100)
            SliderRow(model: model, title: "Color", key: \.detail.noiseColor, range: 0...100)
        }
    }
}

/// A segmented picker that fits its panel: full labels, then short ones, then a pop-up menu,
/// whichever fits the width it gets (a segmented control can't shrink below its labels).
struct FitSegmented: View {
    @Binding var selection: Int
    let labels: [String]
    var short: [String]?
    /// Fill the row (like a plain segmented control), or keep to the labels' width.
    var stretch = true

    var body: some View {
        ViewThatFits(in: .horizontal) {
            segmented(labels)
            if let short { segmented(short) }
            Picker("", selection: $selection) {
                ForEach(labels.indices, id: \.self) { Text(labels[$0]).tag($0) }
            }
            .labelsHidden().controlSize(.small)
        }
    }

    @ViewBuilder private func segmented(_ names: [String]) -> some View {
        let p = Picker("", selection: $selection) {
            ForEach(names.indices, id: \.self) { Text(names[$0]).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small)
        if stretch { p } else { p.fixedSize() }
    }
}
