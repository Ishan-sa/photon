import PhotonCore
import SwiftUI

/// The left tool bar. The keys are Lightroom Classic's (Lightroom/LRKeys.swift): R crop, ⇧T Guided
/// Upright, Q Remove, K brush, M / ⇧M gradients, W white balance; the rest have no key there.
enum Tool: String, CaseIterable, Identifiable {
    case hand, zoom, rotateView, crop, guides, remove, heal, clone, brush, eraser, gradient, radial, eyedropper

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hand: "Hand"
        case .zoom: "Zoom"
        case .rotateView: "Rotate View"
        case .crop: "Crop"
        case .guides: "Upright Guides"
        case .remove: "Remove"
        case .heal: "Healing Brush"
        case .clone: "Clone Stamp"
        case .brush: "Mask Brush"
        case .eraser: "Mask Eraser"
        case .gradient: "Linear Gradient Mask"
        case .radial: "Radial Gradient Mask"
        case .eyedropper: "Eyedropper"
        }
    }

    /// Lightroom Classic's key for the tool ("" when it has none).
    var key: String {
        switch self {
        case .hand, .zoom, .rotateView, .heal, .clone, .eraser: ""
        case .crop: "R"
        case .guides: "⇧T"
        case .remove: "Q"
        case .brush: "K"
        case .gradient: "M"
        case .radial: "⇧M"
        case .eyedropper: "W"
        }
    }

    var symbol: String {
        switch self {
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        case .rotateView: "rotate.right"
        case .crop: "crop"
        case .guides: "perspective"
        case .remove: "wand.and.rays"
        case .heal: "bandage"
        case .clone: "seal"
        case .brush: "paintbrush.pointed"
        case .eraser: "eraser"
        case .gradient: "square.bottomhalf.filled"
        case .radial: "circle.dashed.inset.filled"
        case .eyedropper: "eyedropper"
        }
    }

    /// One line for the hover card.
    var blurb: String {
        switch self {
        case .hand: "Drag to move around the photo. Hold Space with any tool to do the same."
        case .zoom: "Click to zoom in, ⌥-click to zoom out, drag left or right to zoom smoothly."
        case .rotateView: "Drag to turn the canvas for easier painting. Shift snaps to 15°. Your photo isn't rotated."
        case .crop: "Drag the corners or edges to crop. Return applies, Esc leaves."
        case .guides: "Draw two to four lines along edges that should be straight: the photo follows."
        case .remove: "Paint over something to make it disappear. Uses the engine picked in the options bar."
        case .heal: "Paint over spots and blemishes. Blends in texture from nearby, or from where you ⌥-click."
        case .clone: "⌥-click a source, then paint to copy it exactly."
        case .brush: "Paint where the selected layer shows. Hold ⌥ to erase."
        case .eraser: "Paint to hide the selected layer again."
        case .gradient: "Drag to fade the selected layer in a straight line."
        case .radial: "Drag out an ellipse to fade the layer around a spot. ⌥ for a free ellipse."
        case .eyedropper: "Click a neutral grey for white balance, or a colour to build a mask."
        }
    }

    /// Tools that draw on the selected layer's mask.
    var paintsMask: Bool { [.brush, .eraser, .gradient, .radial].contains(self) }

    /// Tools that paint Retouch strokes.
    var retouches: Bool { self == .heal || self == .clone }

    static let groups: [[Tool]] = [[.hand, .zoom, .rotateView], [.crop, .guides], [.remove, .heal, .clone], [.brush, .eraser, .gradient, .radial], [.eyedropper]]
}

struct ToolBar: View {
    @Bindable var model: LibraryModel
    @State private var hovered: Tool?
    @State private var shown: Tool?
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(Tool.groups.enumerated()), id: \.offset) { i, group in
                if i > 0 { Divider().frame(width: 24).padding(.vertical, 4) }
                ForEach(group) { t in
                    Button { model.tool = t } label: {
                        Image(systemName: t.symbol)
                            .font(.system(size: 15))
                            .frame(width: 32, height: 30)
                            .background(model.tool == t ? Color.accentColor.opacity(0.85) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(model.tool == t ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.label)
                    .accessibilityHint(t.blurb)
                    .onHover { inside in hover(t, inside) }
                    .overlay(alignment: .leading) {
                        if shown == t { ToolCard(tool: t).offset(x: 42).fixedSize().allowsHitTesting(false).transition(.opacity) }
                    }
                    .zIndex(shown == t ? 1 : 0)
                }
            }
            Divider().frame(width: 24).padding(.vertical, 4)
            PaintSwatch(model: model)
            Spacer()
        }
        .padding(.vertical, 10)
        .frame(width: 44)
        .background(Color(white: 0.13))
        .disabled(model.source == nil)
    }

    /// Photoshop-style: the card appears after a short rest, then follows the pointer from tool to tool at once.
    private func hover(_ t: Tool, _ inside: Bool) {
        hoverTask?.cancel()
        if inside {
            hovered = t
            if shown != nil { shown = t; return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled, hovered == t { withAnimation(.easeOut(duration: 0.12)) { shown = t } }
            }
        } else if hovered == t {
            hovered = nil
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled, hovered == nil { withAnimation(.easeOut(duration: 0.1)) { shown = nil } }
            }
        }
    }
}

/// The hover card next to a tool: name, shortcut and what it does.
struct ToolCard: View {
    let tool: Tool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(tool.label).font(.system(size: 12, weight: .semibold))
                Text(tool.key).font(.system(size: 10, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
            }
            Text(tool.blurb).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
    }
}

/// Photoshop's foreground/background colour chips for masks: white reveals, black hides.
struct PaintSwatch: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2).fill(model.paintReveals ? Color.black : .white)
                .frame(width: 16, height: 16).overlay(RoundedRectangle(cornerRadius: 2).stroke(.gray, lineWidth: 1))
                .offset(x: 9, y: 9)
            RoundedRectangle(cornerRadius: 2).fill(model.paintReveals ? Color.white : .black)
                .frame(width: 16, height: 16).overlay(RoundedRectangle(cornerRadius: 2).stroke(.gray, lineWidth: 1))
        }
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
        .onTapGesture { model.paintReveals.toggle() }
        .help("Mask paint: \(model.paintReveals ? "white reveals the layer" : "black hides the layer"). Hold ⌥ while painting to erase.")
    }
}

/// The tool's settings above the canvas, like Photoshop's options bar.
struct OptionsBar: View {
    @Bindable var model: LibraryModel

    var body: some View {
        // In a narrow photo column the options keep their size and run off the edge (clipped)
        // instead of squeezing their labels onto two lines.
        ViewThatFits(in: .horizontal) {
            bar
            bar.fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: 34)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(Color(white: 0.14))
        .disabled(model.panelsDisabled || model.isOnVideo)
    }

    private var bar: some View {
        HStack(spacing: 14) {
            Image(systemName: model.tool.symbol).foregroundStyle(.secondary)
            Text(model.isIntersecting ? "\(model.tool.label): Intersect" : model.tool.label).font(.callout.weight(.medium))
            Divider().frame(height: 16)
            switch model.tool {
            case .brush, .eraser:
                compactSlider("Size", value: $model.brushSize, range: 2...1500, format: "%.0f px")
                compactSlider("Hardness", value: $model.brushHardness, range: 0...100, format: "%.0f%%")
                compactSlider("Flow", value: $model.brushFlow, range: 1...100, format: "%.0f%%")
                compactSlider("Opacity", value: $model.brushOpacity, range: 1...100, format: "%.0f%%")
                paintNote
            case .remove:
                compactSlider("Size", value: $model.brushSize, range: 2...1500, format: "%.0f px")
                Picker("", selection: $model.removeEngineID) {
                    ForEach(model.engines, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().controlSize(.small).frame(width: 190)
                if model.currentEngine?.acceptsPrompt == true {
                    TextField("Prompt (blank = remove)", text: $model.removePrompt).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 200)
                }
                Toggle("Visualize Spots", isOn: Binding(get: { model.cleanup.visualize }, set: { model.cleanup.visualize = $0 })).toggleStyle(.checkbox).controlSize(.small)
                    .help("Visualize Spots (A): the photo as outlines, so dust stands out")
                if model.cleanup.visualize {
                    Slider(value: Binding(get: { model.cleanup.threshold }, set: { model.cleanup.threshold = $0 }), in: 0...100).controlSize(.small).frame(width: 90)
                        .accessibilityLabel("Visualize Spots threshold")
                }
                Toggle("Apply on release", isOn: $model.removeOnRelease).toggleStyle(.checkbox).controlSize(.small)
                if !model.removeOnRelease || !model.removeStrokes.isEmpty {
                    Button("Remove") { model.applyRemove() }.controlSize(.small).disabled(model.removeStrokes.isEmpty || model.removing)
                }
            case .heal, .clone:
                compactSlider("Size", value: $model.brushSize, range: 2...1500, format: "%.0f px")
                compactSlider("Hardness", value: $model.brushHardness, range: 0...100, format: "%.0f%%")
                compactSlider("Opacity", value: $model.brushOpacity, range: 1...100, format: "%.0f%%")
                Toggle("Aligned", isOn: $model.cloneAligned).toggleStyle(.checkbox).controlSize(.small)
                    .help("Keep the same source offset for every stroke (Photoshop's Aligned)")
                Text(model.cloneSource == nil
                     ? (model.tool == .heal ? "⌥-click a source, or just paint: it picks one" : "⌥-click where to copy from")
                     : "Source set. ⌥-click to change")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            case .gradient, .radial:
                if model.tool == .radial { compactSlider("Feather", value: $model.radialFeather, range: 0...100, format: "%.0f%%") }
                paintNote
            case .crop:
                Text("Drag the corners or the box. Return applies, Esc leaves.").font(.caption).foregroundStyle(.secondary)
            case .guides:
                Text("Drag along two to four edges that should be straight: the photo follows.").font(.caption).foregroundStyle(.secondary)
            case .eyedropper:
                Text(model.selectedLayer?.mask != nil || model.selectedLayer != nil
                     ? "Click to pick a colour range for the selected layer's mask."
                     : "Click something that should be neutral grey to set white balance.")
                    .font(.caption).foregroundStyle(.secondary)
            case .hand, .zoom, .rotateView:
                ZoomReadout(model: model)
                Button("Fit Screen") { model.fitOnScreen() }.controlSize(.small).help("⌘0")
                Button("100%") { model.actualPixels() }.controlSize(.small).help("⌘1")
                if model.tool == .rotateView || model.viewRotation != 0 {
                    Divider().frame(height: 16)
                    Text("Rotated \(model.viewRotationDegrees)°").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Reset View") { model.resetViewRotation() }.controlSize(.small).disabled(model.viewRotation == 0)
                }
                Text(model.tool == .rotateView ? "Drag to turn the canvas. Shift snaps to 15°."
                     : model.tool == .zoom ? "Click in, ⌥-click out, drag to scrub." : "Drag to move. Space works with any tool.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if model.maskingActive {
                // Lightroom's Show Pins popup (H hides them all)
                Picker("Show Pins", selection: $model.pinVisibility) {
                    ForEach(PinVisibility.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu).controlSize(.small).fixedSize()
                .help("When mask pins show: Auto (pointer over the photo), Always, Selected (the selected mask's) or Never. H hides them.")
            }
            Toggle("Mask Overlay (O)", isOn: $model.showMaskOverlay)
                .toggleStyle(.checkbox).controlSize(.small)
                .disabled(model.selectedLayer?.mask == nil)
        }
        .padding(.horizontal, 12)
    }

    private var paintNote: some View {
        Text(model.selectedLayer == nil
             ? "Paints a new Light & Color layer."
             : model.isIntersecting ? "Intersecting \(model.selectedLayer!.name): only what you \(model.tool == .brush || model.tool == .eraser ? "paint" : "drag") stays"
             : (model.effectivePaintReveals ? "Revealing \(model.selectedLayer!.name)" : "Hiding \(model.selectedLayer!.name)"))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func compactSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Slider(value: value, in: range).controlSize(.mini).frame(width: 80)
            Text(String(format: format, value.wrappedValue)).font(.caption.monospacedDigit()).frame(width: 52, alignment: .leading)
        }
    }
}

/// The zoom in the options bar: its own view, as it changes with each photo's size (the bar
/// round it doesn't).
private struct ZoomReadout: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Text(String(format: model.effectiveZoom >= 1 ? "%.0f%%" : "%.1f%%", model.effectiveZoom * 100))
            .font(.caption.monospacedDigit()).frame(width: 46, alignment: .leading)
    }
}
