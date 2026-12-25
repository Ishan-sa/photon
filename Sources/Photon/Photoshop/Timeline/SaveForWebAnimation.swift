import PhotonCore
import SwiftUI

// Save for Web's Animation section, for a document with frames: Looping Options, the frame the panes
// show with its buttons, and, for a PNG-24, whether all of them go in the file.

/// The document's frames drawn for the dialog, once per size and colour space.
@MainActor final class WebAnimationSource {
    private var key = ""
    private var task: Task<Result<WebAnimation?, Error>, Never>?

    func frames(_ doc: DocumentModel, loops: Int, percent: Double, resample: WebResample, convert: Bool) async -> Result<WebAnimation?, Error> {
        let k = "\(doc.revision) \(percent) \(resample.rawValue) \(convert)"
        if k != key || task == nil {
            task?.cancel()
            key = k
            let document = doc.document, renderer = doc.renderer
            task = Task.detached(priority: .userInitiated) {
                Result { try WebAnimation.of(document, renderer: renderer, colorSpace: convert ? .sRGB : document.canvas.colorSpace, percent: percent, resample: resample, progress: { _, _ in !Task.isCancelled }) }
            }
        }
        return await task!.value.map { a in var a = a; a?.loops = loops; return a }
    }
}

struct SaveForWebAnimation: View {
    @Bindable var model: SaveForWebModel
    @State private var other = false

    var body: some View {
        let n = model.frameCount
        VStack(alignment: .leading, spacing: 4) {
            Text("Animation").font(.system(size: 11, weight: .semibold))
            if model.current.format == .png24 { Toggle("Animated (all frames in the PNG)", isOn: Binding(get: { model.current.animated }, set: { model.current.animated = $0 })) }
            HStack {
                Text("Looping Options:")
                Picker("", selection: Binding(get: { other ? -1 : [0, 1].contains(model.loops) ? model.loops : -1 }, set: { v in
                    other = v < 0
                    model.loops = v < 0 ? max(2, model.loops) : v
                })) {
                    Text("Once").tag(1); Text("Forever").tag(0); Divider(); Text("Other…").tag(-1)
                }
                .labelsHidden().frame(width: 100)
                if other || model.loops > 1 { TextField("", value: Binding(get: { model.loops }, set: { model.loops = min(9999, max(1, $0)) }), format: .number.grouping(.never)).frame(width: 40); Text("times") }
            }
            .disabled(!model.writesAnimation)
            HStack(spacing: 6) {
                Text("\(model.frame + 1) of \(n)").monospacedDigit().frame(width: 60, alignment: .leading)
                step("backward.end.fill", "First Frame") { model.stopFrames(); model.frame = 0 }
                step("backward.frame.fill", "Previous Frame") { model.stopFrames(); model.frame = (model.frame + n - 1) % n }
                step(model.playingFrames ? "stop.fill" : "play.fill", model.playingFrames ? "Stop" : "Play") { model.playFrames() }
                step("forward.frame.fill", "Next Frame") { model.stopFrames(); model.frame = (model.frame + 1) % n }
                step("forward.end.fill", "Last Frame") { model.stopFrames(); model.frame = n - 1 }
            }
            .disabled(!model.writesAnimation)
        }
        .onDisappear { model.stopFrames() }
    }

    private func step(_ icon: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 10)).frame(width: 16, height: 16) }.buttonStyle(.borderless).help(help).accessibilityLabel(help)
    }
}

extension SaveForWebModel {
    var frameCount: Int { doc.document.animation?.frames.count ?? 1 }
    /// Whether what's saved with the settings on the right moves.
    var writesAnimation: Bool { frameCount > 1 && WebOptimize.animates(current) }

    func stopFrames() { frameTask?.cancel(); frameTask = nil; playingFrames = false }

    func playFrames() {
        if playingFrames { stopFrames(); return }
        guard let a = doc.document.animation, writesAnimation else { return }
        playingFrames = true
        if frame == a.frames.count - 1 { frame = 0 }
        frameTask = Task { [weak self] in
            var left = (self?.loops ?? 1) - 1
            while !Task.isCancelled, let self {
                try? await Task.sleep(for: .seconds(max(a.frames[self.frame].delay, 1.0 / 30)))
                guard !Task.isCancelled else { return }
                if self.frame + 1 == a.frames.count, self.loops > 0 { if left <= 0 { self.stopFrames(); return }; left -= 1 }
                self.frame = (self.frame + 1) % a.frames.count
            }
        }
    }
}
