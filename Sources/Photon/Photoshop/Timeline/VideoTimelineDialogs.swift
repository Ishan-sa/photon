import AppKit
import PhotonCore
import SwiftUI

/// OK and Cancel for the video timeline's dialogs.
private struct Buttons: View {
    let close: () -> Void
    let reset: () -> Void
    let ok: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            Button("OK") { ok(); close() }.keyboardShortcut(.defaultAction).frame(width: 90)
            PSCancelButton(cancel: close, reset: reset).frame(width: 90)
        }
    }
}

/// Set Timeline Frame Rate….
struct TimelineRateDialog: View {
    static let rates = [10, 12, 15, 23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
    static func label(_ r: Double) -> String { r.formatted(.number.precision(.fractionLength(0...3))) }
    static func present(_ doc: DocumentModel) {
        guard let r = doc.document.video?.frameRate else { return }
        PSDialog.present { close in TimelineRateDialog(doc: doc, start: r, rate: r, close: close) }
    }
    let doc: DocumentModel
    let start: Double
    @State var rate: Double
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Timeline Frame Rate").font(.headline)
                HStack {
                    Text("Frame Rate:")
                    TextField("", value: $rate, format: .number.precision(.fractionLength(0...3))).frame(width: 64)
                    Text("fps")
                    Menu("") { ForEach(Self.rates, id: \.self) { r in Button(Self.label(r)) { rate = r } } }.menuStyle(.borderlessButton).frame(width: 18)
                }
                Text("Bars and keyframes go to the nearest frame.").font(.caption).foregroundStyle(.secondary)
            }
            Buttons(close: close, reset: { rate = start }) { if rate != start { doc.videoStep("Timeline Frame Rate") { try $0.setFrameRate(rate) } } }
        }
    }
}

/// The Fade transition at either end of a layer's bar, or of a sound.
struct FadeDialog: View {
    static func present(_ doc: DocumentModel, _ id: UUID) {
        guard let v = doc.document.video else { return }
        if let k = v[id] { PSDialog.present { close in FadeDialog(doc: doc, id: id, sound: false, most: k.end - k.start, was: (k.fadeIn, k.fadeOut), i: k.fadeIn, o: k.fadeOut, close: close) } }
        else if let a = v.audio.first(where: { $0.id == id }) { PSDialog.present { close in FadeDialog(doc: doc, id: id, sound: true, most: a.end - a.start, was: (a.fadeIn, a.fadeOut), i: a.fadeIn, o: a.fadeOut, close: close) } }
    }
    let doc: DocumentModel
    let id: UUID
    let sound: Bool
    let most: Double
    let was: (Double, Double)
    @State var i: Double
    @State var o: Double
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Fade").font(.headline)
                Grid(alignment: .leading, verticalSpacing: 8) {
                    GridRow { Text("Fade In:"); TextField("", value: $i, format: .number.precision(.fractionLength(0...2))).frame(width: 60); Text("seconds") }
                    GridRow { Text("Fade Out:"); TextField("", value: $o, format: .number.precision(.fractionLength(0...2))).frame(width: 60); Text("seconds") }
                }
                Text(sound ? "0 is no fade." : "0 is no fade. Let two layers overlap to fade from one to the other.").font(.caption).foregroundStyle(.secondary).frame(width: 220, alignment: .leading)
            }
            Buttons(close: close, reset: { (i, o) = was }) {
                let a = min(max(0, i), most), b = min(max(0, o), most - a)
                doc.videoStep("Fade") { if sound { try $0.setAudioFade(id, in: a, out: b) } else { try $0.setFade(id, in: a, out: b) } }
            }
        }
    }
}

/// A video layer's or audio track's Volume and Mute Audio.
struct ClipAudioDialog: View {
    static func present(_ doc: DocumentModel, _ id: UUID) {
        guard let v = doc.document.video else { return }
        let now: (Double, Bool)
        if let m = v[id].flatMap(doc.document.clip(of:)) { now = (m.volume, m.mute) } else if let a = v.audio.first(where: { $0.id == id }) { now = (a.volume, a.mute) } else { return }
        PSDialog.present { close in ClipAudioDialog(doc: doc, id: id, was: now, volume: now.0 * 100, mute: now.1, close: close) }
    }
    let doc: DocumentModel
    let id: UUID
    let was: (Double, Bool)
    @State var volume: Double
    @State var mute: Bool
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Audio").font(.headline)
                HStack { Text("Volume:"); Slider(value: $volume, in: 0...100).frame(width: 130); Text("\(Int(volume.rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing) }.disabled(mute)
                Toggle("Mute Audio", isOn: $mute)
            }
            Buttons(close: close, reset: { volume = was.0 * 100; mute = was.1 }) {
                let v = (volume.rounded() / 100), mute = mute
                doc.videoStep("Audio") { d in
                    if let i = d.video?.tracks.firstIndex(where: { $0.id == id }) { d.video!.tracks[i].media?.volume = v; d.video!.tracks[i].media?.mute = mute }
                    else if let i = d.video?.audio.firstIndex(where: { $0.id == id }) { d.video!.audio[i].volume = v; d.video!.audio[i].mute = mute }
                }
            }
        }
    }
}

/// File ▸ Export ▸ Render Video…
@MainActor @Observable final class RenderVideoModel {
    static var last = RenderVideoOptions()
    var o: RenderVideoOptions
    private(set) var progress: Double?
    private(set) var message: String?
    private(set) var made: VideoExporter.Output?
    let doc: DocumentModel
    @ObservationIgnored private var stop = Stop()
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        var on: Bool { lock.withLock { v } }
        func set() { lock.withLock { v = true } }
    }

    init(_ doc: DocumentModel) {
        self.doc = doc
        o = Self.last
        o.width = nil; o.height = nil; o.frameRate = nil
        if o.workArea, doc.document.video == nil { o.workArea = false }
    }

    var canvas: DocCanvas { doc.document.canvas }
    var problem: String? { o.problem(doc.document) }

    /// Writes the movie; true when it's there.
    func render(to url: URL) async -> Bool {
        TimelinePlayer.shared.stop(); FramePlayer.shared.stop()
        let d = doc.document, pkg = doc.package, o = o, stop = Stop()
        self.stop = stop
        progress = 0; message = nil; made = nil
        let tell: @Sendable (Double) -> Void = { p in Task { @MainActor [weak self] in if self?.progress != nil { self?.progress = p } } }
        let r = await Task.detached(priority: .userInitiated) { () -> Result<VideoExporter.Output, Error> in
            Result {
                try SafeFiles.checkOutput(url, madeFrom: d.sourceFiles)
                var out: VideoExporter.Output!
                try SafeFiles.replacing(url) { out = try VideoTimelineExporter.write(d, package: pkg, o, to: $0, progress: tell, cancelled: { stop.on }) }
                return out
            }
        }.value
        progress = nil
        switch r {
        case .success(let v): made = v; Self.last = o; return true
        case .failure(let e): message = stop.on ? "Stopped. Nothing was saved." : e.localizedDescription; return false
        }
    }
    func cancel() { stop.set() }
}

struct RenderVideoDialog: View {
    static func present(_ doc: DocumentModel) {
        guard doc.document.video != nil || doc.document.animation != nil else { NSSound.beep(); return }
        let m = RenderVideoModel(doc)
        PSDialog.present { close in RenderVideoDialog(m: m, close: close) }
    }

    @Bindable var m: RenderVideoModel
    let close: () -> Void

    var body: some View {
        let c = m.canvas, t = m.o.target(m.doc.document)
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Render Video").font(.headline)
                Grid(alignment: .leading, verticalSpacing: 9) {
                    GridRow { Text("Format:"); Picker("", selection: $m.o.format) { Text("H.264").tag(VideoExportOptions.Format.h264); Text("HEVC").tag(VideoExportOptions.Format.hevc) }.labelsHidden().frame(width: 170) }
                    GridRow { Text("Quality:"); Picker("", selection: $m.o.quality) { ForEach(VideoExportOptions.Quality.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 170) }
                    GridRow {
                        Text("Size:")
                        HStack(spacing: 4) {
                            TextField("", value: Binding(get: { Int(t.size.width) }, set: { m.o.width = $0 == c.width ? nil : max(2, $0); m.o.height = nil }), format: .number.grouping(.never)).frame(width: 60)
                            Text("×")
                            TextField("", value: Binding(get: { Int(t.size.height) }, set: { m.o.height = $0 == c.height ? nil : max(2, $0); m.o.width = nil }), format: .number.grouping(.never)).frame(width: 60)
                            Text("px")
                        }
                    }
                    GridRow {
                        Text("Frame Rate:")
                        Picker("", selection: $m.o.frameRate) {
                            Text("Document Frame Rate (\(TimelineRateDialog.label(m.doc.document.video?.frameRate ?? 30)))").tag(Double?.none)
                            ForEach(TimelineRateDialog.rates, id: \.self) { Text(TimelineRateDialog.label($0)).tag(Double?.some($0)) }
                        }.labelsHidden().frame(width: 230)
                    }
                    if m.doc.document.video != nil {
                        GridRow(alignment: .top) {
                            Text("Range:")
                            Picker("", selection: $m.o.workArea) { Text("All Frames").tag(false); Text("Work Area").tag(true) }.pickerStyle(.radioGroup).labelsHidden()
                        }
                        GridRow { Text("Audio:"); Toggle("Include sound", isOn: $m.o.sound) }
                    }
                }
                .disabled(m.progress != nil)
                if let p = m.progress { ProgressView(value: p).frame(width: 320) }
                if let s = m.problem ?? m.message { Text(s).font(.caption).foregroundStyle(.orange).frame(width: 320, alignment: .leading) }
                else { Text("Transparent parts become white.").font(.caption).foregroundStyle(.secondary) }
            }
            VStack(spacing: 8) {
                Button("Render…", action: render).keyboardShortcut(.defaultAction).frame(width: 90).disabled(m.progress != nil || m.problem != nil)
                PSCancelButton(cancel: { if m.progress != nil { m.cancel() } else { close() } }, reset: { if m.progress == nil { m.o = RenderVideoOptions() } }).frame(width: 90)
            }
        }
    }

    private func render() {
        guard !QuietRun.on else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.mpeg4Movie]
        p.nameFieldStringValue = m.doc.title + ".mp4"
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: m.doc)
        guard p.runModal() == .OK, let url = p.url else { return }
        Task { if await m.render(to: url) { close() } }
    }
}
