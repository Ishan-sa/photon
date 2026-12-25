import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// File ▸ Import ▸ Video Frames to Layers….

@MainActor @Observable final class VideoFramesModel {
    let clip: URL, info: VideoInfo, run = StackRun()
    var rangeOnly = false
    var start = 0.0 { didSet { if start != oldValue { if end < start { end = start }; show(start) } } }
    var end: Double { didSet { if end != oldValue { if start > end { start = end }; show(end) } } }
    var limited = false
    var every = 2
    var animation = true
    private(set) var picture: CGImage?
    private(set) var shown = 0.0
    @ObservationIgnored private let scrubber: VideoScrubber
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var drawing = false

    init(_ clip: URL) {
        self.clip = clip
        scrubber = VideoScrubber(clip, maxPixel: 640, exact: true)
        info = scrubber.info; end = info.duration
        show(0)
    }

    var options: VideoFramesToLayers {
        var o = VideoFramesToLayers()
        if rangeOnly { o.start = start; o.end = end }
        o.every = limited ? every : 1; o.makeAnimation = animation
        return o
    }
    var problem: String? {
        if let p = options.problem(info) { return p }
        let n = options.count(info)
        return n > VideoFramesToLayers.maxLayers ? "That is about \(n) layers, and there can be \(VideoFramesToLayers.maxLayers). Choose a range, or fewer of the frames." : nil
    }

    /// The frame at `t`, one at a time: while one is decoded only the newest wish waits.
    private func show(_ t: Double) {
        shown = t; wanted = t
        guard !drawing else { return }
        drawing = true
        let s = scrubber
        Task {
            while let t = wanted {
                wanted = nil
                if let p = await Task.detached(priority: .userInitiated, operation: { s.picture(at: t) }).value { picture = p }
            }
            drawing = false
        }
    }

    func start(close: @escaping () -> Void) {
        let o = options, clip = clip
        run.start(min(o.count(info), VideoFramesToLayers.maxLayers), named: nil, failed: "The frames couldn't be loaded.", close: close) { package, progress in
            let m = try o.run(clip, package: package, progress: progress)
            return m.opened
        }
    }
}

struct VideoFramesDialog: View {
    @Bindable var model: VideoFramesModel
    let close: () -> Void
    private(set) static weak var current: VideoFramesModel?

    /// Asks for a clip first.
    static func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowedContentTypes = [.movie, .video]
        p.directoryURL = DocumentSession.shared.active.flatMap { DocumentSession.shared.defaultDirectory(for: $0) } ?? DocumentSession.shared.library?.folder
        if p.runModal() == .OK, let u = p.url { present(u) }
    }

    static func present(_ clip: URL) {
        let m = VideoFramesModel(clip)
        if PSDialog.present({ close in VideoFramesDialog(model: m, close: close) }) { current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Video To Layers").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    GroupBox("Range To Import") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("", selection: $model.rangeOnly) { Text("From Beginning To End").tag(false); Text("Selected Range Only").tag(true) }.labelsHidden().pickerStyle(.radioGroup)
                            HStack {
                                Toggle("Limit To Every", isOn: $model.limited)
                                TextField("", value: $model.every, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 40).disabled(!model.limited)
                                Text("Frames")
                            }
                        }
                        .padding(4).frame(width: 230, alignment: .leading)
                    }
                    Toggle("Make Frame Animation", isOn: $model.animation)
                    Text(model.problem ?? about).font(.caption).foregroundStyle(model.problem == nil ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true).frame(width: 240, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        Color.black
                        if let p = model.picture { Image(decorative: p, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                    }
                    .frame(width: 320, height: 200)
                    Text(VideoInfo.clock(model.shown, frameRate: model.info.frameRate)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        slider("Start:", $model.start); slider("End:", $model.end)
                    }
                    .disabled(!model.rangeOnly)
                }
            }
            .disabled(model.run.done != nil)
            StackRunButtons(run: model.run, ready: model.problem == nil, ok: { model.start(close: close) }, cancel: close,
                            reset: { model.rangeOnly = false; model.start = 0; model.end = model.info.duration; model.limited = false; model.every = 2; model.animation = true })
        }
    }

    private func slider(_ title: String, _ v: Binding<Double>) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.trailing)
            Slider(value: v, in: 0...max(model.info.duration, 0.01)).frame(width: 200)
            Text(VideoInfo.clock(v.wrappedValue, frameRate: model.info.frameRate)).font(.caption).monospacedDigit().frame(width: 60, alignment: .leading)
        }
    }

    private var about: String {
        let n = model.options.count(model.info)
        return "\(model.clip.lastPathComponent): \(Int(model.info.size.width)) × \(Int(model.info.size.height)) px, \(model.info.frameRateLabel). About \(n) layer\(n == 1 ? "" : "s")."
            + (model.animation && n > VideoFramesToLayers.maxAnimation ? " An animation is made of \(VideoFramesToLayers.maxAnimation) frames or fewer." : "")
    }
}
