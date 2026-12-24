import AppKit
import PhotonCore
import SwiftUI

// Owner: blend modes agent. The Brush and Pencil's Mode (Photoshop's options bar): how a stroke
// mixes with the pixels already on the layer. A blend mode, Behind (only where the layer is
// transparent) or Clear (takes pixels away, like the Eraser). ⇧⌥ letters and ⇧+ / ⇧− set it while
// one of these tools is active, as in Photoshop; with any other tool they set the layers' mode.

enum BrushMode: Hashable {
    case blend(PhotonCore.BlendMode)
    case behind
    case clear

    static let normal = BrushMode.blend(.normal)
    /// The tools that have a Mode.
    static let tools: Set<PSTool> = [.brush, .pencil]

    /// Photoshop's brush Mode menu: Normal, Dissolve, Behind, Clear, then the layer modes' groups.
    static let menu: [[BrushMode]] = [[.blend(.normal), .blend(.dissolve), .behind, .clear]]
        + PhotonCore.BlendMode.menuGroups.dropFirst().map { $0.map { BrushMode.blend($0) } }

    var label: String {
        switch self {
        case .blend(let m): m.label
        case .behind: "Behind"
        case .clear: "Clear"
        }
    }

    /// The stroke's blend mode (Normal for Behind and Clear).
    var blend: PhotonCore.BlendMode { if case .blend(let m) = self { m } else { .normal } }

    /// The same as Edit ▸ Fill and Stroke take it.
    var fill: FillMode {
        switch self {
        case .blend(let m): .blend(m)
        case .behind: .behind
        case .clear: .clear
        }
    }

    /// ⇧+ / ⇧−: the next/previous mode in the menu's order, wrapping round.
    func step(_ by: Int) -> BrushMode {
        let all = Self.menu.flatMap { $0 }
        let i = all.firstIndex(of: self) ?? 0
        return all[((i + by) % all.count + all.count) % all.count]
    }

    /// Behind and Clear change transparency, so a layer with Lock Transparent Pixels paints them as Normal.
    var worksWithLockedTransparency: Bool { if case .blend = self { true } else { false } }

    /// The Mode a stroke by `tool` paints in (Normal for tools without one).
    @MainActor static func current(for tool: PSTool) -> BrushMode {
        tools.contains(tool) ? PaintSettings.shared.brushMode : .normal
    }
}

/// A Mode pop-up's items: the brush's, and Edit ▸ Fill and Stroke's.
struct BrushModeItems: View {
    var transparencyLocked = false
    var body: some View {
        ForEach(Array(BrushMode.menu.enumerated()), id: \.offset) { i, g in
            if i > 0 { Divider() }
            ForEach(g, id: \.self) { m in
                Text(m.label).tag(m).disabled(transparencyLocked && !m.worksWithLockedTransparency)
            }
        }
    }
}

/// The options bar's Mode pop-up.
struct BrushModePicker: View {
    @Bindable var settings: PaintSettings
    /// Lock Transparent Pixels on the target layer: Behind and Clear are unavailable (Photoshop greys them).
    var transparencyLocked = false

    var body: some View {
        HStack(spacing: 4) {
            Text("Mode:").foregroundStyle(.secondary).fixedSize()
            Picker("", selection: $settings.brushMode) { BrushModeItems(transparencyLocked: transparencyLocked) }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
            .help("How the brush mixes with the layer's pixels (⇧⌥ letters, ⇧+ / ⇧−)")
        }
    }
}
