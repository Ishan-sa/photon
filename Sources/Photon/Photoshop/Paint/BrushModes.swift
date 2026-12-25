import AppKit
import PhotonCore
import SwiftUI

// Owner: blend modes agent. The Brush and Pencil's Mode (Photoshop's options bar): how a stroke
// mixes with the pixels already on the layer. A blend mode, Behind (only where the layer is
// transparent) or Clear (takes pixels away, like the Eraser). ⇧⌥ letters and ⇧+ / ⇧− set it while
// one of these tools is active, as in Photoshop; with any other tool they set the layers' mode.
// The Gradient tool and the Paint Bucket have Modes of their own, with the same list (a gradient
// can't Clear).

enum BrushMode: Hashable {
    case blend(PhotonCore.BlendMode)
    case behind
    case clear

    static let normal = BrushMode.blend(.normal)
    /// The tools that have a Mode.
    static let tools: Set<PSTool> = [.brush, .pencil, .gradient, .paintBucket]

    /// Photoshop's brush Mode menu: Normal, Dissolve, Behind, Clear, then the layer modes' groups.
    static let menu: [[BrushMode]] = [[.blend(.normal), .blend(.dissolve), .behind, .clear]]
        + PhotonCore.BlendMode.menuGroups.dropFirst().map { $0.map { BrushMode.blend($0) } }

    /// The menu for a tool.
    static func menu(for tool: PSTool) -> [[BrushMode]] { tool == .gradient ? menu.map { $0.filter { $0 != .clear } } : menu }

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
    func step(_ by: Int, for tool: PSTool = .brush) -> BrushMode {
        let all = Self.menu(for: tool).flatMap { $0 }
        let i = all.firstIndex(of: self) ?? 0
        return all[((i + by) % all.count + all.count) % all.count]
    }

    /// `step`, past the modes the front document hasn't got.
    @MainActor func stepAvailable(_ by: Int, for tool: PSTool = .brush) -> BrushMode {
        var m = step(by, for: tool)
        for _ in 0..<BlendMode.allCases.count where !BlendMenu.has(m.blend) { m = m.step(by, for: tool) }
        return m
    }

    /// Behind and Clear change transparency, so a layer with Lock Transparent Pixels paints them as Normal.
    var worksWithLockedTransparency: Bool { if case .blend = self { true } else { false } }

    /// The Mode a stroke by `tool` paints in (Normal for tools without one, and when it is one the front document hasn't got).
    @MainActor static func current(for tool: PSTool) -> BrushMode {
        guard tools.contains(tool) else { return .normal }
        let m = PaintSettings.shared[mode: tool]
        return BlendMenu.has(m.blend) ? m : .normal
    }
}

/// A Mode pop-up's items: the brush's, and Edit ▸ Fill and Stroke's.
struct BrushModeItems: View {
    var transparencyLocked = false
    var tool = PSTool.brush
    var body: some View {
        ForEach(Array(BrushMode.menu(for: tool).enumerated()), id: \.offset) { i, g in
            if i > 0 { Divider() }
            ForEach(g, id: \.self) { m in
                Text(m.label).tag(m).disabled((transparencyLocked && !m.worksWithLockedTransparency) || !BlendMenu.has(m.blend))
            }
        }
    }
}

/// The options bar's Mode pop-up.
struct BrushModePicker: View {
    @Bindable var settings: PaintSettings
    var tool = PSTool.brush
    /// Lock Transparent Pixels on the target layer: Behind and Clear are unavailable (Photoshop greys them).
    var transparencyLocked = false

    var body: some View {
        HStack(spacing: 4) {
            Text("Mode:").foregroundStyle(.secondary).fixedSize()
            Picker("", selection: $settings[mode: tool]) { BrushModeItems(transparencyLocked: transparencyLocked, tool: tool) }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
            .help("How the paint mixes with the layer's pixels (⇧⌥ letters, ⇧+ / ⇧−)")
        }
    }
}
