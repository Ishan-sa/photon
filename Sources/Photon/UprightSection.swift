import PhotonCore
import SwiftUI

/// The top of the Transform panel, as Lightroom's: Upright's buttons (Off, Auto, Guided; Level, Vertical,
/// Full) with the Guided Upright tool beside them, and Update when the lens corrections changed since.
struct UprightControls: View {
    @Bindable var model: LibraryModel

    private static let rows: [[UprightMode]] = [[.off, .auto, .guided], [.level, .vertical, .full]]

    var body: some View {
        let e = model.edit, mode = e.transform.upright.mode
        let busy = model.currentID.map(model.uprightBusy.contains) ?? false
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Upright").font(.callout)
                if busy { ProgressView().controlSize(.mini) }
                Spacer()
                Button("Update") { model.updateUpright() }
                    .controlSize(.small).disabled(busy || !Upright.needsUpdate(e))
                    .help("Find the photo's lines again, after its lens corrections changed")
            }
            HStack(alignment: .center, spacing: 6) {
                Button { model.mode = model.mode == .guides ? .normal : .guides } label: {
                    Image(systemName: "grid").font(.system(size: 16)).frame(width: 26, height: 40)
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.mode == .guides ? Color.accentColor : Color.secondary)
                .help("Guided Upright tool: draw two to four guides along edges that should be straight (⇧T)")
                VStack(spacing: 4) {
                    ForEach(Self.rows, id: \.self) { row in
                        HStack(spacing: 4) {
                            ForEach(row, id: \.self) { m in button(m, on: m == mode) }
                        }
                    }
                }
            }
            if e.transform.upright.noLines {
                Label("No strong lines found, so nothing was changed. Guided works with guides you draw.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if model.mode == .guides {
                Text(e.guides.count < 2 ? "Draw two to four guides along edges that should be straight: walls, door frames, a counter."
                                        : "Drag a guide's ends to refine it. Click a guide and press ⌫ to remove it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func button(_ m: UprightMode, on: Bool) -> some View {
        Button { model.setUpright(m, keepingCrop: NSEvent.modifierFlags.contains(.option)) } label: {
            Text(m.label).font(.system(size: 11, weight: on ? .semibold : .regular)).frame(maxWidth: .infinity).padding(.vertical, 3)
                .background(on ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help(m))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func help(_ m: UprightMode) -> String {
        let keep = " The crop and the sliders start over; ⌥-click keeps them."
        return switch m {
        case .off: "No Upright correction." + keep
        case .auto: "Verticals upright, the photo level, and a wall that nearly faces the camera squared up, in balance." + keep
        case .guided: "Straighten along guides you draw on the photo (⇧T)."
        case .level: "Only turns the photo level." + keep
        case .vertical: "Level, with door frames, windows and walls upright." + keep
        case .full: "Level, verticals upright and the wall ahead square to the camera." + keep
        }
    }
}
