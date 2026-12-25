import AppKit
import PhotonCore
import SwiftUI

// The Timeline panel with a video timeline: the playback buttons and the ruler, a row per layer (its
// keyframes open under it) and per sound, and zoom at the bottom. Dragging a bar moves it, dragging an
// end trims it; one drag is one History step, and nothing in the document changes until it ends.

struct VideoTimelineView: View {
    @Bindable var doc: DocumentModel
    /// 0 = the whole timeline fits, 1 = frame by frame.
    @State private var zoom = 0.0
    @State private var scrolled = 0.0
    @State private var width = 600.0
    @State private var open: Set<UUID> = []
    @State private var drag: Drag?
    private var player: TimelinePlayer { .shared }

    static let names = 216.0, row = 24.0, sub = 18.0, ruler = 24.0, edge = 9.0, space = "video-timeline"

    // (`edge`: room before the beginning, for a keyframe there)

    /// What's being dragged, and how far, in seconds.
    struct Drag: Equatable {
        enum Part: Equatable { case move, start, end, key(VideoTimeline.Property, Double) }
        var id: UUID, part: Part, by: Double
    }

    init(doc: DocumentModel, open: Set<UUID> = []) { self.doc = doc; _open = State(initialValue: open) }

    struct Row: Identifiable { let layer: DocLayer, depth: Int, track: VideoTimeline.Track; var id: UUID { layer.id } }
    static func rows(_ d: PhotonDocument) -> [Row] {
        guard let v = d.video else { return [] }
        let tracks = Dictionary(v.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func walk(_ ls: [DocLayer], _ depth: Int) -> [Row] {
            ls.reversed().flatMap { l in (tracks[l.id].map { [Row(layer: l, depth: depth, track: $0)] } ?? []) + walk(l.children, depth + 1) }
        }
        return walk(d.layers, 0)
    }

    var body: some View {
        if let v = doc.document.video {
            let rows = Self.rows(doc.document), scale = self.scale(v)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    controls(v).frame(width: Self.names)
                    Rectangle().fill(PSLook.line).frame(width: 1)
                    TimelineRuler(doc: doc, v: v, scale: scale, scrolled: scrolled)
                        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
                }
                .frame(height: Self.ruler).background(PSLook.bar)
                Rectangle().fill(PSLook.line).frame(height: 1)
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ForEach(rows) { r in name(r, v); if open.contains(r.id) { ForEach(properties(r.layer), id: \.self) { stopwatch(r, $0, v) } } }
                            ForEach(v.audio) { audioName($0) }
                        }
                        .frame(width: Self.names)
                        Rectangle().fill(PSLook.line).frame(width: 1)
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(rows) { r in bar(r, v, scale); if open.contains(r.id) { ForEach(properties(r.layer), id: \.self) { keys(r, $0, v, scale) } } }
                                ForEach(v.audio) { audioBar($0, v, scale) }
                            }
                            .frame(width: max(width, v.duration * scale + 40) - Self.edge, alignment: .leading)
                            .overlay(alignment: .topLeading) { PlayheadLine(doc: doc, scale: scale) }
                            .coordinateSpace(.named(Self.space))
                            .padding(.leading, Self.edge)
                        }
                        .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { scrolled = $1 }
                    }
                }
                Rectangle().fill(PSLook.line).frame(height: 1)
                footer(v)
            }
            .onDisappear { if player.isPlaying(doc) { player.stop() } }
        }
    }

    /// Points a second.
    private func scale(_ v: VideoTimeline) -> Double {
        let fit = max(1, (width - 40) / max(v.duration, v.frame)), most = max(fit, 12 * v.frameRate)
        return fit * pow(most / fit, zoom)
    }
    private func properties(_ l: DocLayer) -> [VideoTimeline.Property] {
        (l.content.transform != nil && !l.isBackground ? [.transform] : []) + [.opacity, .style]
    }

    // MARK: Buttons

    private func controls(_ v: VideoTimeline) -> some View {
        let playing = player.isPlaying(doc)
        return HStack(spacing: 5) {
            tool("backward.end.fill", "Go to first frame") { doc.movePlayhead(0) }
            tool("backward.frame.fill", "Go to previous frame") { doc.stepPlayhead(-1) }
            tool(playing ? "stop.fill" : "play.fill", playing ? "Stop" : "Play") { player.toggle(doc) }
            tool("forward.frame.fill", "Go to next frame") { doc.stepPlayhead(1) }
            tool(player.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", player.muted ? "Audio playback is muted" : "Mute audio playback") { player.muted.toggle() }
            tool("repeat", "Loop Playback", on: player.loops) { player.loops.toggle() }
            Divider().frame(height: 12)
            tool("scissors", "Split at Playhead", off: doc.activeLayerID == nil) { doc.splitAtPlayhead() }
            tool("square.lefthalf.filled", "Select a transition: Fade", off: doc.activeLayerID == nil) { if let id = doc.activeLayerID { FadeDialog.present(doc, id) } }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
    }

    private func tool(_ icon: String, _ help: String, on: Bool = false, off: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 10)).foregroundStyle(on ? PSLook.accent : .primary).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(help).disabled(off).opacity(off ? 0.4 : 1)
    }

    private func footer(_ v: VideoTimeline) -> some View {
        HStack(spacing: 10) {
            PlayheadTime(doc: doc)
            Text("(\(TimelineRateDialog.label(v.frameRate)) fps)").foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: $zoom, in: 0...1).controlSize(.mini).frame(width: 130).help("Zoom of the timeline").accessibilityLabel("Zoom")
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            Divider().frame(height: 12)
            Button("Render Video…") { RenderVideoDialog.present(doc) }.buttonStyle(.borderless)
        }
        .font(.system(size: 10)).padding(.horizontal, 10).frame(height: 24).background(PSLook.bar)
    }

    // MARK: Names

    private func name(_ r: Row, _ v: VideoTimeline) -> some View {
        let on = doc.selectedLayerIDs.contains(r.id), clip = doc.document.clip(of: r.track)
        return HStack(spacing: 4) {
            Button { if open.contains(r.id) { open.remove(r.id) } else { open.insert(r.id) } } label: {
                Image(systemName: open.contains(r.id) ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 18).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Keyframes of \(r.layer.name)")
            Image(systemName: r.layer.isGroup ? "folder" : clip != nil ? "film" : "photo").font(.system(size: 9)).foregroundStyle(.secondary)
            Text(r.layer.name).lineLimit(1).opacity(r.layer.visible ? 1 : 0.45)
            Spacer(minLength: 0)
            if let clip, clip.hasSound {
                Button { ClipAudioDialog.present(doc, r.id) } label: { Image(systemName: clip.mute ? "speaker.slash" : "speaker.wave.1").font(.system(size: 9)) }.buttonStyle(.plain).help("Audio")
            }
        }
        .font(.system(size: 11)).padding(.leading, 4 + 10 * Double(r.depth)).padding(.trailing, 8)
        .frame(height: Self.row).background(on ? PSLook.accent.opacity(0.55) : PSLook.card)
        .overlay(alignment: .bottom) { Rectangle().fill(PSLook.line).frame(height: 0.5) }
        .contentShape(Rectangle()).onTapGesture { doc.selectedLayerIDs = [r.id] }
    }

    private func stopwatch(_ r: Row, _ p: VideoTimeline.Property, _ v: VideoTimeline) -> some View {
        let times = r.track.times(p), here = times.contains { abs($0 - v.time) < v.frame / 2 }
        return HStack(spacing: 3) {
            tool("stopwatch", times.isEmpty ? "Enable keyframe animation" : "Disable keyframe animation", on: !times.isEmpty) { doc.toggleStopwatch(r.id, p) }
            Text(p.label).font(.system(size: 10))
            Spacer(minLength: 0)
            if !times.isEmpty {
                tool("arrowtriangle.left.fill", "Go to previous keyframe") { doc.goToKeyframe(r.id, p, next: false) }
                tool(here ? "diamond.fill" : "diamond", here ? "Remove keyframe at playhead" : "Add keyframe at playhead") { doc.toggleKeyframe(r.id, p) }
                tool("arrowtriangle.right.fill", "Go to next keyframe") { doc.goToKeyframe(r.id, p, next: true) }
            }
        }
        .padding(.leading, 26 + 10 * Double(r.depth)).padding(.trailing, 8).frame(height: Self.sub).background(PSLook.dock)
    }

    private func audioName(_ a: VideoTimeline.Audio) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "music.note").font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 14)
            Text(a.name).lineLimit(1)
            Spacer(minLength: 0)
            Button { ClipAudioDialog.present(doc, a.id) } label: { Image(systemName: a.mute ? "speaker.slash" : "speaker.wave.1").font(.system(size: 9)) }.buttonStyle(.plain).help("Audio")
        }
        .font(.system(size: 11)).padding(.leading, 4).padding(.trailing, 8).frame(height: Self.row).background(PSLook.card)
        .overlay(alignment: .bottom) { Rectangle().fill(PSLook.line).frame(height: 0.5) }
    }

    // MARK: Bars

    /// Where a bar is while it's dragged: as it will be after the drag, limits and all.
    private func dragged(_ d: Drag) -> PhotonDocument? {
        var x = doc.document
        do { try Self.finish(d, &x) } catch { return nil }
        return x
    }
    static func finish(_ g: Drag, _ d: inout PhotonDocument) throws {
        guard let v = d.video else { return }
        if let k = v[g.id] {
            switch g.part {
            case .move: try d.moveBar(g.id, to: max(0, k.start + g.by))
            case .start: try d.trimBar(g.id, start: k.start + g.by)
            case .end: try d.trimBar(g.id, end: k.end + g.by)
            case .key(let p, let t): try d.editKeyframe(g.id, p, at: t, to: max(0, t + g.by))
            }
        } else if let a = v.audio.first(where: { $0.id == g.id }) {
            switch g.part {
            case .move: try d.moveAudio(g.id, to: max(0, a.start + g.by))
            case .start: try d.trimAudio(g.id, start: a.start + g.by)
            case .end: try d.trimAudio(g.id, end: a.end + g.by)
            case .key: break
            }
        }
    }

    private func dragging(_ id: UUID, _ start: Double, _ end: Double, _ scale: Double) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { g in
                let grip = min(7, (end - start) * scale / 4), x = g.startLocation.x
                let part = drag?.id == id ? drag!.part : x < start * scale + grip ? .start : x > end * scale - grip ? .end : .move
                drag = Drag(id: id, part: part, by: g.translation.width / scale)
            }
            .onEnded { _ in commit() }
    }
    private func commit() {
        guard let g = drag else { return }
        drag = nil
        let label = switch g.part { case .move: "Move Clip"; case .start, .end: "Trim Clip"; case .key: "Move Keyframe" }
        doc.videoStep(label) { try Self.finish(g, &$0) }
    }

    private func bar(_ r: Row, _ v: VideoTimeline, _ scale: Double) -> some View {
        let k = drag?.id == r.id ? dragged(drag!)?.video?[r.id] ?? r.track : r.track
        let live = doc.document.clip(of: r.track) != nil
        return lane(Self.row) {
            strip(live ? Color(red: 0.25, green: 0.42, blue: 0.62) : Color(red: 0.42, green: 0.36, blue: 0.62), r.layer.name, k.start, k.end, k.fadeIn, k.fadeOut, scale, on: doc.selectedLayerIDs.contains(r.id))
                .opacity(r.layer.visible ? 1 : 0.5)
                .onTapGesture { doc.selectedLayerIDs = [r.id] }
                .gesture(dragging(r.id, r.track.start, r.track.end, scale))
                .contextMenu {
                    Button("Split at Playhead") { doc.selectedLayerIDs = [r.id]; doc.splitAtPlayhead() }.disabled(r.layer.isGroup || !k.covers(v.time))
                    Button("Trim Start at Playhead") { doc.selectedLayerIDs = [r.id]; doc.trimAtPlayhead(start: true) }.disabled(!k.covers(v.time))
                    Button("Trim End at Playhead") { doc.selectedLayerIDs = [r.id]; doc.trimAtPlayhead(start: false) }.disabled(!k.covers(v.time))
                    Divider()
                    Button("Fade…") { FadeDialog.present(doc, r.id) }
                    if live, r.track.media?.hasSound == true { Button("Audio…") { ClipAudioDialog.present(doc, r.id) } }
                }
                .offset(x: k.start * scale)
        }
    }

    private func audioBar(_ a: VideoTimeline.Audio, _ v: VideoTimeline, _ scale: Double) -> some View {
        let k = drag?.id == a.id ? dragged(drag!)?.video?.audio.first { $0.id == a.id } ?? a : a
        return lane(Self.row) {
            strip(Color(red: 0.24, green: 0.50, blue: 0.36), a.name, k.start, k.end, k.fadeIn, k.fadeOut, scale, on: false)
                .opacity(a.mute ? 0.5 : 1)
                .gesture(dragging(a.id, a.start, a.end, scale))
                .contextMenu {
                    Button("Audio…") { ClipAudioDialog.present(doc, a.id) }
                    Button("Fade…") { FadeDialog.present(doc, a.id) }
                    Divider()
                    Button("Delete Audio Clip") { doc.deleteAudio(a.id) }
                }
                .offset(x: k.start * scale)
        }
    }

    private func lane(_ height: Double, @ViewBuilder _ content: () -> some View) -> some View {
        ZStack(alignment: .topLeading) { Color.clear; content() }
            .frame(height: height).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(PSLook.line).frame(height: 0.5) }
    }

    private func strip(_ color: Color, _ title: String, _ start: Double, _ end: Double, _ fadeIn: Double, _ fadeOut: Double, _ scale: Double, on: Bool) -> some View {
        let w = max(3, (end - start) * scale), h = Self.row - 5
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3).fill(color)
            // the fades: what is left out is dark
            Path { p in
                if fadeIn > 0 { p.addLines([.zero, CGPoint(x: fadeIn * scale, y: 0), CGPoint(x: 0, y: h)]); p.closeSubpath() }
                if fadeOut > 0 { p.addLines([CGPoint(x: w, y: 0), CGPoint(x: w - fadeOut * scale, y: 0), CGPoint(x: w, y: h)]); p.closeSubpath() }
            }.fill(.black.opacity(0.45))
            if w > 30 { Text(title).font(.system(size: 10)).lineLimit(1).padding(.horizontal, 7) }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(on ? Color.white : .black.opacity(0.5), lineWidth: on ? 1.5 : 1))
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    // MARK: Keyframes

    private func keys(_ r: Row, _ p: VideoTimeline.Property, _ v: VideoTimeline, _ scale: Double) -> some View {
        lane(Self.sub) {
            ForEach(r.track.times(p), id: \.self) { t in
                let held = r.track.holds(p, at: t), mine = drag?.id == r.id && drag?.part == .key(p, t)
                let at = mine ? v.snap(max(0, t + drag!.by)) : t
                ZStack {
                    if held { Rectangle().fill(.yellow).frame(width: 8, height: 8) } else { Rectangle().fill(.yellow).frame(width: 8, height: 8).rotationEffect(.degrees(45)) }
                }
                .overlay { if abs(t - v.time) < v.frame / 2 { Circle().stroke(.white, lineWidth: 1).frame(width: 14, height: 14) } }
                .frame(width: 14, height: Self.sub).contentShape(Rectangle())
                .onTapGesture { doc.selectedLayerIDs = [r.id]; doc.movePlayhead(t) }
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                    .onChanged { g in drag = Drag(id: r.id, part: .key(p, t), by: g.translation.width / scale) }
                    .onEnded { _ in commit() })
                .contextMenu {
                    Button("Delete Keyframe") { doc.videoStep("Delete Keyframe") { try $0.editKeyframe(r.id, p, at: t) } }
                    Divider()
                    Picker("Interpolation", selection: Binding(get: { held }, set: { h in doc.videoStep("Keyframe Interpolation") { try $0.editKeyframe(r.id, p, at: t, hold: h) } })) {
                        Text("Linear Interpolation").tag(false)
                        Text("Hold Interpolation").tag(true)
                    }.pickerStyle(.inline)
                }
                .help("\(p.label), \(v.timecode(t))").accessibilityLabel("\(p.label) keyframe at \(v.timecode(t))")
                .offset(x: at * scale - 7)
            }
        }
        .background(PSLook.dock)
    }
}

/// Reads the player by itself, so playing redraws the line and not every row.
private struct PlayheadLine: View {
    let doc: DocumentModel
    let scale: Double
    var body: some View { Rectangle().fill(Color.red).frame(width: 1).offset(x: doc.playhead * scale).allowsHitTesting(false) }
}

private struct PlayheadTime: View {
    let doc: DocumentModel
    var body: some View { Text(doc.document.video?.timecode(doc.playhead) ?? "").monospacedDigit().accessibilityLabel("Current time") }
}

/// The ruler: seconds and frames, the work area, and the playhead's handle. Click or drag moves the playhead.
private struct TimelineRuler: View {
    let doc: DocumentModel
    let v: VideoTimeline
    let scale: Double
    let scrolled: Double

    /// The marks with numbers, seconds apart: as close as numbers have room.
    static func step(_ v: VideoTimeline, _ scale: Double) -> Double {
        let f = v.frame
        return ([f, 2 * f, 5 * f, 10 * f] + [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]).first { $0 * scale >= 54 } ?? 1800
    }

    var body: some View {
        Canvas { g, size in
            let x = { (t: Double) in t * scale - scrolled + VideoTimelineView.edge }, area = v.workArea, s = Self.step(v, scale)
            g.fill(Path(CGRect(x: x(area.lowerBound), y: size.height - 4, width: (area.upperBound - area.lowerBound) * scale, height: 4)), with: .color(PSLook.accent.opacity(0.8)))
            var n = max(0, (scrolled / scale / s).rounded(.down))
            while x(n * s) < size.width {
                let t = n * s
                g.fill(Path(CGRect(x: x(t), y: size.height - 10, width: 1, height: 6)), with: .color(.gray))
                for i in 1..<5 where s * scale / 5 >= 5 { g.fill(Path(CGRect(x: x(t + s * Double(i) / 5), y: size.height - 7, width: 1, height: 3)), with: .color(.gray.opacity(0.6))) }
                let whole = abs(t - t.rounded()) < 0.0005
                let per = max(1, Int(v.frameRate.rounded())), frames = Int((t * v.frameRate).rounded()) % per
                let text = whole ? (t >= 60 ? String(format: "%d:%02d", Int(t.rounded()) / 60, Int(t.rounded()) % 60) : String(format: "%02ds", Int(t.rounded()))) : String(format: "%02df", frames)
                g.draw(Text(text).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: x(t) + 3, y: 7), anchor: .leading)
                n += 1
            }
            let p = x(doc.playhead)
            g.fill(Path { q in q.addLines([CGPoint(x: p - 5, y: 0), CGPoint(x: p + 5, y: 0), CGPoint(x: p + 5, y: 7), CGPoint(x: p, y: 13), CGPoint(x: p - 5, y: 7)]); q.closeSubpath() }, with: .color(.red))
            g.fill(Path(CGRect(x: p - 0.5, y: 0, width: 1, height: size.height)), with: .color(.red))
        }
        .clipped().contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in doc.movePlayhead(max(0, (g.location.x + scrolled - VideoTimelineView.edge) / scale)) })
        .accessibilityLabel("Timeline ruler")
    }
}

/// The panel menu.
struct VideoTimelineMenu: View {
    @Bindable var doc: DocumentModel
    var body: some View {
        if let v = doc.document.video {
            let none = doc.activeLayerID == nil
            Menu {
                Menu("Go To") {
                    Button("Next Frame") { doc.stepPlayhead(1) }
                    Button("Previous Frame") { doc.stepPlayhead(-1) }
                    Button("First Frame") { doc.movePlayhead(0) }
                    Button("Last Frame") { doc.playheadToEnd() }
                }
                Menu("Move & Trim") {
                    Button("Move Layer In Point to Playhead") { doc.moveBarToPlayhead(end: false) }
                    Button("Move Layer End Point to Playhead") { doc.moveBarToPlayhead(end: true) }
                    Divider()
                    Button("Trim Start at Playhead") { doc.trimAtPlayhead(start: true) }
                    Button("Trim End at Playhead") { doc.trimAtPlayhead(start: false) }
                }.disabled(none)
                Button("Split at Playhead") { doc.splitAtPlayhead() }.disabled(none)
                Button("Fade…") { if let id = doc.activeLayerID { FadeDialog.present(doc, id) } }.disabled(none)
                Menu("Work Area") {
                    Button("Set Start of Work Area") { doc.setWorkArea(start: true) }
                    Button("Set End of Work Area") { doc.setWorkArea(start: false) }
                    Button("Whole Timeline") { doc.setWorkArea(start: nil) }.disabled(v.workStart == nil && v.workEnd == nil)
                }
                Divider()
                Button("Add Media…") { doc.chooseVideoLayer() }
                Button("Add Audio…") { doc.chooseAudio() }
                Divider()
                Button("Set Timeline Frame Rate…") { TimelineRateDialog.present(doc) }
                Toggle("Loop Playback", isOn: Binding(get: { TimelinePlayer.shared.loops }, set: { TimelinePlayer.shared.loops = $0 }))
                Divider()
                Button("Convert to Frame Animation") { doc.convertToFrameAnimation() }
                Button("Render Video…") { RenderVideoDialog.present(doc) }
                Button("Delete Timeline") { doc.deleteVideoTimeline() }
            } label: { Image(systemName: "line.3.horizontal") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("Timeline panel menu").accessibilityLabel("Timeline panel menu")
        }
    }
}
