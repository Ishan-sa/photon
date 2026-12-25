import PhotonCore
import SwiftUI

/// HDR Toning's method and its controls, for Image ▸ Adjustments ▸ HDR Toning and Merge to HDR Pro alike.
struct HDRToningOptions: View {
    @Binding var toning: HDRToning
    @Binding var showCurve: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Method:").frame(width: 78, alignment: .trailing)
                Picker("", selection: $toning.method) {
                    ForEach([HDRToning.Method.localAdaptation, .equalizeHistogram, .exposureAndGamma, .highlightCompression], id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 220)
            }
            switch toning.method {
            case .highlightCompression, .equalizeHistogram: Text("This method has no options.").foregroundStyle(.secondary).padding(.leading, 86)
            case .exposureAndGamma:
                row("Exposure", \.exposure, -20...20, 2); row("Gamma", \.gamma, 0.1...10, 2, reset: 1, curved: true)
            case .localAdaptation: local
            }
        }
    }

    @ViewBuilder private var local: some View {
        GroupBox("Edge Glow") {
            VStack(spacing: 6) {
                row("Radius", \.radius, 1...500, 0, reset: 35, unit: "px", curved: true); row("Strength", \.strength, 0.1...4, 2, reset: 0.52)
                Toggle("Smooth Edges", isOn: $toning.smoothEdges).toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 86)
            }.padding(4)
        }
        GroupBox("Tone and Detail") {
            VStack(spacing: 6) {
                row("Gamma", \.gamma, 0.1...10, 2, reset: 1, curved: true); row("Exposure", \.exposure, -20...20, 2); row("Detail", \.detail, -30...300, 0, reset: 30, unit: "%")
            }.padding(4)
        }
        GroupBox("Advanced") {
            VStack(spacing: 6) {
                row("Shadow", \.shadow, -100...100, 0, unit: "%"); row("Highlight", \.highlight, -100...100, 0, unit: "%")
                row("Vibrance", \.vibrance, -100...100, 0, reset: 20, unit: "%"); row("Saturation", \.saturation, -100...100, 0, reset: 20, unit: "%")
            }.padding(4)
        }
        DisclosureGroup("Toning Curve", isExpanded: $showCurve) {
            CurveEditor(gesture: EditGesture(begin: {}, end: {}), points: $toning.curve).frame(width: 220, height: 220).frame(maxWidth: .infinity)
        }
    }

    private func row(_ t: String, _ k: WritableKeyPath<HDRToning, Double>, _ r: ClosedRange<Double>, _ d: Int, reset: Double = 0, unit: String = "", curved: Bool = false) -> some View {
        AdjustRow(title: t, value: Binding(get: { toning[keyPath: k] }, set: { toning[keyPath: k] = $0 }), range: r, unit: unit, decimals: d, reset: reset, curved: curved)
    }
}

/// Preset: the ones that come with Photon and the saved ones; Custom once a slider is moved.
struct HDRToningPresetRow: View {
    @Binding var toning: HDRToning
    @State private var presets = HDRToningPresetStore().all()
    /// The new preset's name while it's being given one.
    @State private var naming: String?
    @State private var problem: String?

    private var current: HDRToningPreset? { presets.first { $0.toning == toning } }
    private var isSaved: Bool { current.map { c in !HDRToningPreset.builtIn.contains { $0.id == c.id } } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Preset:").frame(width: 78, alignment: .trailing)
                if naming != nil {
                    TextField("Name", text: Binding(get: { naming ?? "" }, set: { naming = $0 })).frame(width: 150).onSubmit(save)
                    Button("Save", action: save).disabled((naming ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { naming = nil; problem = nil }
                } else {
                    Menu {
                        ForEach(presets) { p in Button(p.name) { toning = p.toning } }
                        Divider()
                        Button("Save Preset…") { naming = "" }
                        Button("Delete Current Preset") { delete() }.disabled(!isSaved)
                    } label: { Text(current?.name ?? "Custom").frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(width: 220, alignment: .leading)
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange).padding(.leading, 86) }
        }
    }

    private func save() {
        do {
            try HDRToningPresetStore().save(HDRToningPreset(name: naming ?? "", toning: toning))
            naming = nil; problem = nil
        } catch { problem = error.localizedDescription }
        presets = HDRToningPresetStore().all()
    }
    private func delete() {
        guard let c = current else { return }
        do { try HDRToningPresetStore().delete(c.name); problem = nil } catch { problem = error.localizedDescription }
        presets = HDRToningPresetStore().all()
    }
}
