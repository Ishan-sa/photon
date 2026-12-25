import AppKit
import PhotonCore
import SwiftUI

/// File ▸ New… (⌘N in Photoshop mode): name, preset, size, resolution, background, colour space.
struct NewDocumentSheet: View {
    @Bindable var session: DocumentSession
    @Environment(\.dismiss) private var dismiss

    @AppStorage("ps.newDoc.preset") private var presetName = "Instagram Portrait"
    @State private var name = ""
    @State private var width = 1080
    @State private var height = 1350
    @State private var ppi = 72.0
    @State private var background: DocumentBackground = .white
    @State private var color = Color(red: 0.9, green: 0.9, blue: 0.9)
    @State private var colorSpace: DocColorSpace = .sRGB
    /// Color Mode's bit depth (Photoshop's "8 bit", "16 bit" and "32 bit" beside Grayscale or RGB Color, which `colorSpace` tells).
    @State private var bitDepth = 8
    @State private var suggestedName = ""
    /// Photoshop's Artboards checkbox: the document is made as one artboard.
    @State private var artboards = false
    /// Everything as the dialog opened (⌥ Reset).
    @State private var opening: Opening?

    private struct Opening {
        var name: String, preset: String, width: Int, height: Int, ppi: Double
        var background: DocumentBackground, color: Color, colorSpace: DocColorSpace, bitDepth: Int = 8
    }

    static let custom = "Custom"
    static let photoSize = "Photo size"

    /// The current library photo's cropped output size, when there is one.
    private var photoSize: CGSize? {
        guard let lib = session.library, let src = lib.source, lib.current != nil else { return nil }
        let s = Pipeline.outputSize(src, lib.edit)
        return s.width >= 1 && s.height >= 1 ? s : nil
    }

    private var presetNames: [String] {
        (photoSize != nil ? [Self.photoSize] : []) + DocumentPreset.all.map(\.name) + [Self.custom]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Document").font(.title2.bold())
            Form {
                TextField("Name", text: $name, prompt: Text(suggestedName))
                Picker("Preset", selection: Binding(get: { presetNames.contains(presetName) ? presetName : Self.custom },
                                                    set: { applyPreset($0) })) {
                    ForEach(presetNames, id: \.self) { n in
                        if n == Self.custom { Divider() }
                        Text(label(n)).tag(n)
                    }
                }
                LabeledContent("Width") { pixels($width) }
                LabeledContent("Height") {
                    HStack {
                        pixels($height)
                        Button {
                            swap(&width, &height)
                            presetName = Self.custom
                        } label: { Image(systemName: "arrow.left.arrow.right") }
                            .buttonStyle(.borderless).help("Swap width and height")
                    }
                }
                Toggle("Artboards", isOn: $artboards)
                LabeledContent("Resolution") {
                    HStack {
                        TextField("", value: $ppi, format: .number.precision(.fractionLength(0...2))).frame(width: 80)
                            .onChange(of: ppi) { _, _ in if presetName != Self.photoSize { presetName = matchingPreset() } }
                        Text("pixels/inch").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Color Mode") {
                    HStack {
                        Picker("", selection: Binding(get: { colorSpace.workingSibling }, set: { colorSpace = $0; if $0.hasPlanes, bitDepth == 32 { bitDepth = 16 } })) {
                            ForEach([DocColorSpace.workingGray, .workingRGB, .workingCMYK, .lab], id: \.self) { Text($0.modeCommand).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Picker("", selection: $bitDepth) {
                            Text("8 bit").tag(8)
                            Text("16 bit").tag(16)
                            if !colorSpace.hasPlanes { Text("32 bit").tag(32) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                Picker("Background", selection: $background) {
                    ForEach(DocumentBackground.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if background == .color {
                    ColorPicker("Colour", selection: $color, supportsOpacity: false)
                }
                Picker("Colour space", selection: $colorSpace) {
                    ForEach(colorSpace.siblings, id: \.self) { Text($0.label).tag($0) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("\(width) × \(height) px").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                PSCancelButton(cancel: { dismiss() }, reset: reset)
                Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(width < 1 || height < 1)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            suggestedName = DocumentFileState.shared.peekUntitledName()
            applyPreset(presetNames.contains(presetName) ? presetName : (photoSize != nil ? Self.photoSize : DocumentPreset.all[1].name))
            if opening == nil {
                opening = Opening(name: name, preset: presetName, width: width, height: height, ppi: ppi,
                                  background: background, color: color, colorSpace: colorSpace, bitDepth: bitDepth)
            }
        }
    }

    private func reset() {
        guard let o = opening else { return }
        name = o.name; width = o.width; height = o.height; ppi = o.ppi
        background = o.background; color = o.color; colorSpace = o.colorSpace; bitDepth = o.bitDepth
        presetName = o.preset
        artboards = false
    }

    private func pixels(_ v: Binding<Int>) -> some View {
        HStack {
            TextField("", value: v, format: .number.grouping(.never)).frame(width: 80)
                .onChange(of: v.wrappedValue) { _, _ in presetName = matchingPreset() }
            Text("px").foregroundStyle(.secondary)
        }
    }

    private func label(_ n: String) -> String {
        if n == Self.photoSize, let s = photoSize { return "Photo size (\(Int(s.width)) × \(Int(s.height)))" }
        if let p = DocumentPreset.all.first(where: { $0.name == n }), !n.contains("×") { return "\(n) (\(p.width) × \(p.height))" }
        return n
    }

    private func applyPreset(_ n: String) {
        if n == Self.photoSize, let s = photoSize {
            width = Int(s.width); height = Int(s.height); ppi = 300
        } else if let p = DocumentPreset.all.first(where: { $0.name == n }) {
            width = p.width; height = p.height; ppi = p.ppi
        }
        presetName = n
    }

    /// The preset these numbers match (Custom when none).
    private func matchingPreset() -> String {
        if presetName == Self.photoSize, let s = photoSize, Int(s.width) == width, Int(s.height) == height { return Self.photoSize }
        return DocumentPreset.all.first { $0.width == width && $0.height == height && $0.ppi == ppi }?.name ?? Self.custom
    }

    private func create() {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        session.newDocument(width: max(1, min(width, 30_000)), height: max(1, min(height, 30_000)), ppi: max(1, ppi),
                            background: background, color: RGB(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)),
                            colorSpace: colorSpace, bitDepth: bitDepth, name: name.isEmpty ? nil : name, artboards: artboards)
        dismiss()
        session.sheet = nil
    }
}
