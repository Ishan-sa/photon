import AppKit
import PhotonCore
import SwiftUI

/// Window ▸ Clone Source: the five sources, how the one in use is moved, scaled, turned and flipped, and Show Overlay.
struct CloneSourcePanel: View {
    let session: DocumentSession
    @Bindable private var st = CloneSources.shared

    init(session: DocumentSession) { self.session = session }

    private func bind(_ get: @escaping () -> Double, _ set: @escaping (Double) -> Void) -> Binding<Double> { Binding(get: get, set: set) }

    var body: some View {
        PanelSection(title: "Clone Source") {
            VStack(alignment: .leading, spacing: 9) {
                sources
                Text(named).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Divider()
                placement.disabled(st.slot.point == nil).opacity(st.slot.point == nil ? 0.5 : 1)
                Divider()
                overlay
            }
            .font(.caption)
        }
    }

    private var named: String {
        guard st.slot.point != nil else { return "⌥-click with the Clone Stamp or Healing Brush" }
        return st.document(st.slot) == nil ? "Its document is closed" : st.slot.name
    }

    private var sources: some View {
        HStack(spacing: 4) {
            ForEach(st.slots.indices, id: \.self) { i in
                Button { st.current = i } label: {
                    Image(systemName: st.slots[i].point == nil ? "seal" : "seal.fill")
                        .frame(width: 30, height: 22)
                        .background(st.current == i ? Color.accentColor.opacity(0.35) : Color(white: 0.13), in: RoundedRectangle(cornerRadius: 3))
                        .suiteSpot("Clone source \(i + 1)")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(st.slots[i].point == nil ? "Clone source \(i + 1): not set" : st.slots[i].name)
                .accessibilityLabel("Clone source \(i + 1)")
            }
            Spacer(minLength: 0)
            if st.reading { ProgressView().controlSize(.mini) }
        }
    }

    private var placement: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .trailing, spacing: 5) {
                Text("Offset").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                PSNumberField(title: "X", value: bind({ Double(st.slot.offset?.x ?? 0) }, { st.setOffset(x: $0) }), range: -30000...30000, unit: "px",
                              help: "How far right of the source the copy goes")
                PSNumberField(title: "Y", value: bind({ Double(st.slot.offset?.y ?? 0) }, { st.setOffset(y: $0) }), range: -30000...30000, unit: "px",
                              help: "How far below the source the copy goes")
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    PSNumberField(title: "W", value: bind({ abs(st.slot.turn.scaleX) * 100 }, { st.scale(w: $0) }), range: 1...1000, unit: "%")
                    PresetPanelButton(icon: st.slot.turn.scaleX < 0 ? "arrow.left.and.right.righttriangle.left.righttriangle.right.fill" : "arrow.left.and.right.righttriangle.left.righttriangle.right",
                                      help: "Flip horizontal") { st.slot.turn.scaleX.negate() }
                    PresetPanelButton(icon: st.linked ? "link" : "link.badge.plus", help: "Maintain aspect ratio") { st.linked.toggle() }
                        .foregroundStyle(st.linked ? Color.accentColor : Color.secondary)
                }
                HStack(spacing: 4) {
                    PSNumberField(title: "H", value: bind({ abs(st.slot.turn.scaleY) * 100 }, { st.scale(h: $0) }), range: 1...1000, unit: "%")
                    PresetPanelButton(icon: st.slot.turn.scaleY < 0 ? "arrow.up.and.down.righttriangle.up.righttriangle.down.fill" : "arrow.up.and.down.righttriangle.up.righttriangle.down",
                                      help: "Flip vertical") { st.slot.turn.scaleY.negate() }
                }
                HStack(spacing: 4) {
                    PSNumberField(title: "∠", value: bind({ st.slot.turn.angle }, { st.rotate(to: $0) }), range: -360...360, unit: "°", help: "Rotate the clone source")
                    PresetPanelButton(icon: "arrow.counterclockwise", help: "Reset transform", off: st.slot.turn.isPlain) { st.slot.turn = CloneTurn() }
                }
            }
            .fixedSize()
        }
    }

    private var overlay: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Show Overlay", isOn: $st.showsOverlay)
                Spacer(minLength: 0)
                Toggle("Clipped", isOn: $st.clipped).help("Only inside the brush")
            }
            HStack {
                PSNumberField(title: "Opacity", value: bind({ st.opacity * 100 }, { st.opacity = $0 / 100 }), range: 0...100, unit: "%")
                Spacer(minLength: 0)
                Toggle("Auto-Hide", isOn: $st.autoHide).help("Hidden while you paint")
            }
            HStack {
                Picker("", selection: $st.blend) { ForEach(CloneOverlay.Blend.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().controlSize(.small).fixedSize()
                Spacer(minLength: 0)
                Toggle("Invert", isOn: $st.invert)
            }
        }
        .toggleStyle(.checkbox).controlSize(.small)
    }
}
