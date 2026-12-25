import AppKit
import PhotonCore
import SwiftUI

/// OK and Cancel, as the panel's small dialogs have them.
private struct OKCancel: View {
    let close: () -> Void
    var reset: () -> Void = {}
    let ok: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            Button("OK") { ok(); close() }.keyboardShortcut(.defaultAction).frame(width: 90)
            PSCancelButton(cancel: close, reset: reset).frame(width: 90)
        }
    }
}

/// Set Frame Delay (a frame's delay ▸ Other…).
struct FrameDelay: View {
    static func label(_ s: Double) -> String { s == 0 ? "0 sec." : "\(s.formatted(.number.precision(.fractionLength(0...2)))) sec." }
    static func present(_ doc: DocumentModel, start: Double) { PSDialog.present { close in FrameDelay(doc: doc, start: start, seconds: start, close: close) } }

    let doc: DocumentModel
    let start: Double
    @State var seconds: Double
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Set Frame Delay").font(.headline)
                HStack { Text("Set Delay:"); TextField("", value: $seconds, format: .number.precision(.fractionLength(0...2))).frame(width: 70); Text("seconds") }
            }
            OKCancel(close: close, reset: { seconds = start }) { doc.setFrameDelay(seconds) }
        }
    }
}

/// Set Loop Count (Looping ▸ Other…).
struct LoopCount: View {
    static func present(_ doc: DocumentModel) {
        guard let n = doc.document.animation?.loops else { return }
        PSDialog.present { close in LoopCount(doc: doc, start: max(1, n), times: max(1, n), close: close) }
    }
    let doc: DocumentModel
    let start: Int
    @State var times: Int
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Set Loop Count").font(.headline)
                HStack { Text("Play:"); TextField("", value: $times, format: .number.grouping(.never)).frame(width: 70); Text("times") }
            }
            OKCancel(close: close, reset: { times = start }) { doc.setLooping(max(1, times)) }
        }
    }
}

struct TweenDialog: View {
    /// The settings of the last one, as Photoshop keeps them.
    static var last = TweenOptions()
    static func present(_ doc: DocumentModel) {
        guard let a = doc.document.animation, let first = a.tweenChoices(doc.pickedFrames).first else { NSSound.beep(); return }
        FramePlayer.shared.stop()
        var o = last
        o.with = first; o.layers = nil
        PSDialog.present { close in TweenDialog(doc: doc, choices: a.tweenChoices(doc.pickedFrames), start: o, o: o, close: close) }
    }

    let doc: DocumentModel
    let choices: [TweenOptions.With]
    let start: TweenOptions
    @State var o: TweenOptions
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tween").font(.headline)
                HStack {
                    Text("Tween With:")
                    Picker("", selection: $o.with) { ForEach(choices, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 150).disabled(choices.count < 2)
                }
                HStack { Text("Frames to Add:"); TextField("", value: $o.count, format: .number.grouping(.never)).frame(width: 56); Stepper("", value: $o.count, in: 1...999).labelsHidden() }
                    .disabled(replaces)
                GroupBox("Layers") {
                    Picker("", selection: Binding(get: { o.layers == nil }, set: { o.layers = $0 ? nil : Set(doc.selectedLayerIDs) })) {
                        Text("All Layers").tag(true)
                        Text("Selected Layers").tag(false)
                    }
                    .pickerStyle(.radioGroup).labelsHidden().frame(width: 220, alignment: .leading).padding(4)
                }
                GroupBox("Parameters") {
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle("Position", isOn: $o.position)
                        Toggle("Opacity", isOn: $o.opacity)
                        Toggle("Effects", isOn: $o.effects)
                    }
                    .frame(width: 220, alignment: .leading).padding(4)
                }
            }
            OKCancel(close: close, reset: { o = start }) {
                Self.last = o
                doc.tweenFrames(o)
            }
        }
    }

    /// Three or more selected: the ones between are made again, so there's no number to choose.
    private var replaces: Bool { o.with == .selection && doc.pickedFrames.count > 2 }
}

struct OptimizeAnimationDialog: View {
    static func present(_ doc: DocumentModel) {
        guard let a = doc.document.animation else { return }
        PSDialog.present { close in OptimizeAnimationDialog(doc: doc, box: a.boundingBox, redundant: a.redundantPixels, close: close) }
    }
    let doc: DocumentModel
    @State var box: Bool
    @State var redundant: Bool
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Optimize Animation").font(.headline)
                Toggle("Bounding Box", isOn: $box)
                Toggle("Redundant Pixel Removal", isOn: $redundant)
                Text("Both make the file smaller; the animation looks the same.").font(.caption).foregroundStyle(.secondary)
            }
            OKCancel(close: close, reset: { box = true; redundant = true }) {
                doc.frameStep("Optimize Animation") { $0.animation?.boundingBox = box; $0.animation?.redundantPixels = redundant }
            }
        }
    }
}

struct PasteFramesDialog: View {
    static func present(_ doc: DocumentModel) {
        guard !TimelineUI.shared.copied.isEmpty, doc.document.animation != nil else { NSSound.beep(); return }
        PSDialog.present { close in PasteFramesDialog(doc: doc, close: close) }
    }
    let doc: DocumentModel
    @State private var how = PhotonDocument.FramePaste.replace
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste Frames").font(.headline)
                Picker("", selection: $how) { ForEach(PhotonDocument.FramePaste.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.radioGroup).labelsHidden()
            }
            OKCancel(close: close, reset: { how = .replace }) { doc.pasteFrames(how) }
        }
    }
}

/// Match Layer Across Frames: the selected layers in every frame as they are in this one.
struct MatchLayersDialog: View {
    static func present(_ doc: DocumentModel) {
        guard !doc.selectedLayerIDs.isEmpty, doc.document.animation != nil else { NSSound.beep(); return }
        PSDialog.present { close in MatchLayersDialog(doc: doc, close: close) }
    }
    let doc: DocumentModel
    @State private var position = true
    @State private var visibility = true
    @State private var appearance = true
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Match Layer").font(.headline)
                Toggle("Match Position", isOn: $position)
                Toggle("Match Visibility", isOn: $visibility)
                Toggle("Match Appearance (Layer Style)", isOn: $appearance)
            }
            OKCancel(close: close, reset: { position = true; visibility = true; appearance = true }) {
                var p: LayerComp.Parts = []
                if position { p.insert(.position) }
                if visibility { p.insert(.visibility) }
                if appearance { p.insert(.appearance) }
                doc.matchLayers(p)
            }
        }
    }
}
