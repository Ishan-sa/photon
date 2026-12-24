import AppKit
import PhotonCore
import SwiftUI

// Owner: painting agent. Settings the painting tools share (beyond the session's brush size,
// hardness, opacity and flow), where a paint tool lands, and the tools' options bars.

/// Painting tool settings, app-wide like Photoshop's tool presets.
@MainActor @Observable final class PaintSettings {
    static let shared = PaintSettings()

    /// Brush/Pencil/Eraser: dab spacing, % of the diameter.
    var spacing: Double = 10
    /// Smoothing (lazy mouse), %: the brush trails the pointer on a string this long.
    var smoothing: Double = 10
    /// Pen pressure controls the size (needs a tablet; a mouse is full pressure).
    var pressureSize = false
    /// Pen pressure controls the opacity (the options-bar button next to Opacity).
    var pressureOpacity = false
    /// Pen pressure controls the flow (Brush Settings ▸ Transfer ▸ Flow Jitter: Pen Pressure).
    var pressureFlow = false
    /// The Eraser's Mode: Brush, Pencil or Block.
    var eraserMode: PaintOps.EraserMode = .brush
    /// The Eraser paints the History Brush source back instead of erasing (⌥ while erasing does it too).
    var eraseToHistory = false

    /// What pen pressure controls on a stroke now.
    var pressure: PenPressure {
        var p: PenPressure = []
        if pressureSize { p.insert(.size) }
        if pressureOpacity { p.insert(.opacity) }
        if pressureFlow { p.insert(.flow) }
        return p
    }
    /// Brush/Pencil: the stroke's blend mode against the layer's pixels (BrushModes.swift).
    var brushMode: BrushMode = .normal
    var gradientMode: BrushMode = .normal
    var bucketMode: BrushMode = .normal
    /// The Mode of a tool that has one (`BrushMode.tools`).
    subscript(mode tool: PSTool) -> BrushMode {
        get { tool == .gradient ? gradientMode : tool == .paintBucket ? bucketMode : brushMode }
        set {
            switch tool {
            case .gradient: if newValue != .clear { gradientMode = newValue }
            case .paintBucket: bucketMode = newValue
            default: brushMode = newValue
            }
        }
    }

    /// The Gradient tool's gradient (GradientPicker.swift).
    var gradient: GradientChoice = .foregroundToBackground
    /// The options bar's Transparency: off, the gradient's own opacities are left out.
    var gradientTransparency = true
    var gradientStyle: GradientStyle = .linear
    var gradientReverse = false
    var gradientOpacity: Double = 100      // %

    var bucketOpacity: Double = 100        // %
    var bucketTolerance: Double = 32       // 0…255
    var bucketContiguous = true
    var bucketAntiAlias = true
    /// Dodge and Burn's Range (on an alpha channel).
    var toneRange = DodgeBurn.Range.midtones
    var bucketSampleAll = false

    /// Colours picked in the Color Picker, the Color panel and the Swatches panel, newest first
    /// (the picker's swatches row and the Swatches panel's recent colours). Kept between launches.
    var recentColors: [RGB] = (try? Data(contentsOf: PaintSettings.recentFile)).flatMap { try? JSONDecoder().decode([RGB].self, from: $0) } ?? []
    private static var recentFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Recent Colors.json") }

    func remember(_ c: RGB) {
        recentColors.removeAll { $0 == c }
        recentColors.insert(c, at: 0)
        if recentColors.count > 14 { recentColors.removeLast(recentColors.count - 14) }
        try? FileManager.default.createDirectory(at: Self.recentFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(recentColors) { try? d.write(to: Self.recentFile, options: .atomic) }
    }

    var bucketOptions: PaintBucket.Options {
        PaintBucket.Options(tolerance: Int(bucketTolerance.rounded()), contiguous: bucketContiguous, antiAlias: bucketAntiAlias,
                            sampleAll: bucketSampleAll)
    }
}

/// Where Brush, Pencil, Eraser, Gradient or Paint Bucket would act, by Photoshop's rules.
enum PaintTarget: Equatable {
    /// Quick Mask is on: the tools paint the selection.
    case quickMask
    /// The targeted layer mask (or an adjustment/fill layer's mask): the mask painter.
    case mask
    /// The paint layer's pixels.
    case pixels(UUID)
    /// Eraser on an image layer: non-destructive erase strokes (the mask painter does them).
    case imageErase
    /// Paint a new layer made above this one, without asking (the Background, an empty document).
    case newLayer(above: UUID?)
    /// A smart object, text or shape layer: ask whether to paint a new layer above it instead.
    case ask(UUID)
    /// The selected alpha channels (Channels/).
    case alpha([UUID])
    /// Can't paint; the reason, as Photoshop words it.
    case refuse(String)

    @MainActor static func resolve(_ tool: PSTool, doc: DocumentModel) -> PaintTarget {
        if doc.quickMask { return .quickMask }
        if doc.targetsAlpha { return .alpha(doc.channels.alphas) }
        if doc.mixesChannels { return .refuse(DocumentModel.mixedChannels) }
        let name = tool.shortName
        guard let l = doc.activeLayer else { return doc.document.layers.isEmpty ? .newLayer(above: nil) : .refuse("Select a layer first.") }
        if l.locks.all { return .refuse("Could not use the \(name) because the layer “\(l.name)” is locked.") }
        if doc.targetsFilterMask { return .mask }                  // smart filters: the targeted filter mask
        if doc.targetsMask, l.mask != nil { return .mask }
        if !l.visible, !l.isBackground { return .refuse("Could not use the \(name) because the target layer is hidden.") }
        if l.isBackground {
            if case .paint = l.content { return l.locks.canPaint ? .pixels(l.id) : .newLayer(above: l.id) }
            return l.isPlainBackground ? .pixels(l.id) : .newLayer(above: l.id)
        }
        switch l.content {
        case .paint where l.isGenerative: return .ask(l.id)           // its pixels are the variations'
        case .paint:
            return l.locks.canPaint ? .pixels(l.id) : .refuse("Could not use the \(name) because the layer “\(l.name)” has its pixels locked.")
        case .adjustment, .fill: return .mask
        case .group: return .refuse("Could not use the \(name) because the target layer is a group.")
        case .image:
            guard tool == .eraser, doc.partialColors == nil else { return .ask(l.id) }        // erasing one channel is painting it
            // its non-destructive erasing would make pixels transparent
            return l.locks.transparency ? .refuse("Could not use the eraser because the layer “\(l.name)” has its transparent pixels locked.") : .imageErase
        case .text, .shape: return .ask(l.id)
        }
    }

    /// One line for the options bar.
    @MainActor static func hint(_ tool: PSTool, doc: DocumentModel?) -> String {
        guard let doc else { return "" }
        let n = (doc.activeLayer.map { "“\($0.name)”" } ?? "") + (doc.partialColors.map { " (\($0.label(in: doc.document.canvas.colorSpace)) only)" } ?? "")
        switch resolve(tool, doc: doc) {
        case .alpha(let ids):
            let c = ids.map { doc.channelName(.alpha($0)) }.joined(separator: ", ")
            let kind = ids.allSatisfy { id in doc.document.spots.contains { $0.id == id } } ? "spot" : "alpha"
            return tool == .eraser ? "\(kind.capitalized) channel \(c): paints the background colour" : "Painting the \(kind) channel \(c)"
        case .quickMask: return "Quick Mask: painting the selection"
        case .mask: return doc.targetsFilterMask ? "Painting \(n)'s filter mask" : "Painting \(n)'s mask"
        case .pixels:
            if doc.activeLayer?.isBackground == true { return tool == .eraser ? "The Background: the Eraser paints the background colour" : "Painting \(n)" }
            guard doc.activeLayer?.locks.transparency == true else { return "Painting \(n)" }
            return tool == .eraser ? "Transparent pixels locked: the Eraser paints the background colour on \(n)"
                                   : "Painting \(n) (transparent pixels locked)"
        case .imageErase: return "Erasing \(n) (non-destructive)"
        case .newLayer: return tool == .eraser ? "The Background: paints the background colour on a new layer" : "Paints a new layer above \(n)"
        case .ask: return "\(n) isn't pixels: paint a new layer above it"
        case .refuse(let why): return why
        }
    }
}

extension PSTool {
    /// Photoshop's word for the tool in its alerts ("Could not use the brush…").
    var shortName: String {
        switch self {
        case .brush: "brush"
        case .pencil: "pencil"
        case .eraser: "eraser"
        case .backgroundEraser: "background eraser"
        case .magicEraser: "magic eraser"
        case .gradient: "gradient"
        case .paintBucket: "paint bucket"
        default: label.lowercased()
        }
    }
}

// MARK: - Options bars

@MainActor enum PaintOptions {
    private static var done = false

    /// Registers the painting tools' options bars (once).
    static func install() {
        guard !done else { return }
        done = true
        for t in [PSTool.brush, .pencil, .eraser] {
            PSOptionsBar.register(t) { s, d in AnyView(BrushOptionsBar(session: s, doc: d, settings: .shared)) }
        }
        EraserOptions.install()                                    // Background and Magic Eraser
        PSOptionsBar.register(.gradient) { s, d in AnyView(GradientOptionsBar(session: s, doc: d, settings: .shared)) }
        PSOptionsBar.register(.paintBucket) { s, d in AnyView(BucketOptionsBar(session: s, doc: d, settings: .shared)) }
    }
}

/// A colour chip that opens the Color Picker.
struct PSColorChip: View {
    @Bindable var session: DocumentSession
    var foreground = true

    var body: some View {
        let c = foreground ? session.foreground : session.background
        Button { session.sheet = .colorPicker(foreground: foreground) } label: {
            Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
                .frame(width: 18, height: 18)
                .overlay(Rectangle().stroke(Color.white.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(foreground ? "Foreground colour: click for the Color Picker" : "Background colour: click for the Color Picker")
    }
}

private struct BarDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
}

private struct BarHint: View {
    let text: String
    var body: some View { Text(text).foregroundStyle(.secondary).lineLimit(1) }
}

struct BrushOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable var settings: PaintSettings

    var body: some View {
        let t = session.tool
        let em: PaintOps.EraserMode? = t == .eraser ? settings.eraserMode : nil
        let block = em == .block, pencil = t == .pencil || em == .pencil
        PSColorChip(session: session, foreground: t != .eraser || isBackground)
        if t == .eraser { EraserModePicker(settings: settings) }
        if !block {
            BrushPresetButton(session: session)
            PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp("⌃⌥-drag on the canvas"))
            if !pencil {
                PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: psBrushHardnessHelp)
            }
        }
        BarDivider()
        if BrushMode.tools.contains(t) { BrushModePicker(settings: settings, transparencyLocked: transparencyLocked) }
        if !block {
            PSValueField(title: "Opacity", value: $session.brushOpacity, range: 1...100, unit: "%", help: "1…0 set it; type two digits for an exact value")
            PressureButton(isOn: $settings.pressureOpacity, help: "Always use pressure for opacity (a pen tablet; a mouse paints at full opacity)")
            if !pencil { PSValueField(title: "Flow", value: $session.brushFlow, range: 1...100, unit: "%", help: "⇧1…⇧0 set it"); AirbrushButton() }
        }
        PSValueField(title: "Smoothing", value: $settings.smoothing, range: 0...100, unit: "%", help: "The brush trails the pointer for steadier lines")
        if !block {
            PSValueField(title: "Spacing", value: $settings.spacing, range: 1...1000, unit: "%", help: "Distance between brush dabs, % of the size")
            PressureButton(isOn: $settings.pressureSize, help: "Always use pressure for size (a pen tablet)")
        }
        if t == .eraser {
            Toggle("Erase to History", isOn: $settings.eraseToHistory).toggleStyle(.checkbox).controlSize(.small)
                .help("Paints the History Brush source back instead of erasing (or hold ⌥ while erasing)")
        }
        BarDivider()
        BarHint(text: PaintTarget.hint(t, doc: doc) + "  ·  ⇧-click: straight line" + (t == .eraser ? "  ·  ⌥: erase to history" : "  ·  ⌥: eyedropper"))
    }

    private var isBackground: Bool { doc?.activeLayer?.isBackground == true }
    private var transparencyLocked: Bool { doc?.activeLayer?.locks.transparency == true }
}

/// Photoshop's pressure buttons (the pen-on-a-circle icons in the options bar).
struct PressureButton: View {
    @Binding var isOn: Bool
    let help: String
    var body: some View {
        Toggle(isOn: $isOn) { Image(systemName: "hand.draw") }
            .toggleStyle(.button).controlSize(.small)
            .help(help)
    }
}

/// The Eraser's Mode pop-up: Brush, Pencil or Block.
struct EraserModePicker: View {
    @Bindable var settings: PaintSettings
    var body: some View {
        HStack(spacing: 4) {
            Text("Mode:").foregroundStyle(.secondary).fixedSize()
            Picker("", selection: $settings.eraserMode) {
                ForEach(PaintOps.EraserMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().controlSize(.small).frame(width: 78)
            .help("Brush: soft or hard round; Pencil: hard-edged; Block: a fixed-size square, no opacity or flow")
        }
    }
}

struct GradientOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable var settings: PaintSettings

    var body: some View {
        ToolGradientPicker(session: session, doc: doc, settings: settings)
        BarDivider()
        HStack(spacing: 2) {
            ForEach(GradientStyle.allCases, id: \.self) { s in
                Button { set(s) } label: {
                    GradientStyleIcon(style: s)
                        .frame(width: 22, height: 18)
                        .background(settings.gradientStyle == s ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help(s.label + " Gradient")
            }
        }
        Toggle("Reverse", isOn: $settings.gradientReverse).toggleStyle(.checkbox).controlSize(.small)
        Toggle("Transparency", isOn: $settings.gradientTransparency).toggleStyle(.checkbox).controlSize(.small)
            .help("Use the gradient's own transparency")
        BrushModePicker(settings: settings, tool: .gradient, transparencyLocked: doc?.fillsTransparency == false)
        PSValueField(title: "Opacity", value: $settings.gradientOpacity, range: 1...100, unit: "%")
        BarDivider()
        BarHint(text: PaintTarget.hint(.gradient, doc: doc) + "  ·  ⇧ keeps it at 45°")
    }

    private func set(_ s: GradientStyle) {
        settings.gradientStyle = s
        // the mask painter knows linear and radial
        doc?.maskToolState.gradientStyle = s == .radial ? .radial : .linear
    }
}

extension GradientStyle {
    var label: String {
        switch self {
        case .linear: "Linear"
        case .radial: "Radial"
        case .angle: "Angle"
        case .reflected: "Reflected"
        case .diamond: "Diamond"
        }
    }
}

/// Photoshop's little gradient-style squares.
struct GradientStyleIcon: View {
    let style: GradientStyle
    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 2)
            let g = Gradient(colors: [.black, .white])
            let c = CGPoint(x: r.midX, y: r.midY)
            let shading: GraphicsContext.Shading = switch style {
            case .linear: .linearGradient(g, startPoint: CGPoint(x: r.minX, y: c.y), endPoint: CGPoint(x: r.maxX, y: c.y))
            case .radial: .radialGradient(g, center: c, startRadius: 0, endRadius: r.width / 2)
            case .angle: .conicGradient(g, center: c)
            case .reflected: .linearGradient(Gradient(colors: [.white, .black, .white]), startPoint: CGPoint(x: r.minX, y: c.y), endPoint: CGPoint(x: r.maxX, y: c.y))
            case .diamond: .radialGradient(g, center: c, startRadius: 0, endRadius: r.width / 2)
            }
            var path = Path(r)
            if style == .diamond {
                path = Path { p in
                    p.move(to: CGPoint(x: c.x, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: c.y))
                    p.addLine(to: CGPoint(x: c.x, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: c.y)); p.closeSubpath()
                }
                ctx.fill(Path(r), with: .color(.white))
            }
            ctx.fill(path, with: shading)
        }
    }
}

struct BucketOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable var settings: PaintSettings

    var body: some View {
        BucketSourcePicker(session: session)                       // patterns agent: Foreground or Pattern
        BarDivider()
        BrushModePicker(settings: settings, tool: .paintBucket, transparencyLocked: doc?.fillsTransparency == false)
        PSValueField(title: "Opacity", value: $settings.bucketOpacity, range: 1...100, unit: "%")
        PSValueField(title: "Tolerance", value: $settings.bucketTolerance, range: 0...255, unit: "")
        Toggle("Anti-alias", isOn: $settings.bucketAntiAlias).toggleStyle(.checkbox).controlSize(.small)
        Toggle("Contiguous", isOn: $settings.bucketContiguous).toggleStyle(.checkbox).controlSize(.small)
        Toggle("All Layers", isOn: $settings.bucketSampleAll).toggleStyle(.checkbox).controlSize(.small)
            .help("Sample the merged picture instead of the active layer alone")
        BarDivider()
        BarHint(text: PaintTarget.hint(.paintBucket, doc: doc) + "  ·  ⌥: eyedropper")
    }
}
