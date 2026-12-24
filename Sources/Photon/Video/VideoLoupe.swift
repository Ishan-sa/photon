import AppKit
import PhotonCore
import SwiftUI

/// The Loupe with a clip in it: the picture, and Lightroom's playback bar under it (play, frame
/// steps, scrub bar, time, volume, the frame menu, and the gear that opens the frames to trim along).
struct VideoLoupe: View {
    @Bindable var model: LibraryModel
    let item: PhotoItem
    @AppStorage(LoupeBackground.key) private var loupeBackground = LoupeBackground.darkGray.rawValue
    @State private var hovering = false

    private var session: VideoSession { .shared }

    var body: some View {
        let _ = model.followLive()
        let back = LoupeBackground(rawValue: loupeBackground) ?? .darkGray
        Group {
            if model.module == .develop { notInDevelop }
            else if let why = problem { message("film", "“\(item.master.lastPathComponent)” can’t be played", why) }
            else {
                VStack(spacing: 0) {
                    ZStack {
                        VideoScreenView(screen: session.screen, settings: shown, background: back.rgb, model: model)
                        if session.isLoading { ProgressView().controlSize(.large) }
                        if !session.isPlaying, !session.isLoading, hovering {
                            Image(systemName: "play.fill").font(.system(size: 30)).foregroundStyle(.white)
                                .padding(22).background(.black.opacity(0.45), in: Circle()).allowsHitTesting(false)
                        }
                        if model.showOriginal {
                            VStack { HStack { Text("Before").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white); Spacer() }; Spacer() }.padding(12)
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .onTapGesture { session.toggle() }
                    .overlay { InfoOverlayView(model: model) }
                    VideoBar(model: model, session: session).lightsOut(model.fullPreview ? 0 : model.lightsOut.coverOpacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(back.color)
        .onChange(of: Key(id: item.id, develop: model.module == .develop), initial: true) { _, k in
            if k.develop { session.close() } else { session.open(item, model) }
        }
        .onChange(of: model.edit.clip.poster) { model.reloadPoster() }
        .onDisappear { session.close() }
    }

    private struct Key: Equatable { let id: URL, develop: Bool }

    private var problem: String? {
        guard session.id == item.id, !session.isLoading else { return nil }
        return session.info.problem
    }

    /// Before and after, and a preset under the pointer, as for a photo.
    private var shown: EditSettings {
        if model.showOriginal { return EditSettings() }
        return model.hoverPreview?.settings ?? model.edit
    }

    private var notInDevelop: some View {
        VStack(spacing: 12) {
            message("film", "Video is not supported in Develop.", "Quick Develop in the Library has the settings that apply to video, and settings can be pasted or synced onto a clip from a photo.")
            Button("Open in the Library") { model.goToLoupe() }
        }
    }

    private func message(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.title3)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .padding(20)
    }
}

/// The playback bar.
struct VideoBar: View {
    @Bindable var model: LibraryModel
    @Bindable var session: VideoSession

    var body: some View {
        VStack(spacing: 6) {
            if session.showsFrames { VideoTrimBar(model: model, session: session) }
            HStack(spacing: 10) {
                button("backward.frame.fill", "Previous frame") { session.step(-1) }
                button(session.isPlaying ? "pause.fill" : "play.fill", session.isPlaying ? "Pause (Space)" : "Play (Space)", size: 17) { session.toggle() }
                button("forward.frame.fill", "Next frame") { session.step(1) }
                VideoScrubBar(session: session, range: model.edit.clip.range(duration: session.info.duration), poster: model.edit.clip.posterTime(duration: session.info.duration))
                VideoTime(session: session, range: model.edit.clip.range(duration: session.info.duration))
                if session.info.audio != nil {
                    button(session.muted || session.volume <= 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", session.muted ? "Turn the sound on" : "Mute") { session.muted.toggle() }
                    Slider(value: $session.volume, in: 0...1).controlSize(.mini).frame(width: 64).help("Volume").accessibilityLabel("Volume")
                }
                Menu {
                    Button("Capture Frame") { session.capture() }
                    Button("Set Poster Frame") { session.setPoster() }
                } label: { Image(systemName: "photo.badge.plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(session.isCapturing)
                    .help("Capture Frame saves this frame as a JPEG beside the clip. Set Poster Frame makes it the clip’s thumbnail.")
                    .accessibilityLabel("Frame")
                button("gearshape.fill", session.showsFrames ? "Hide the frames" : "Trim the clip: shows its frames, with a handle at each end", on: session.showsFrames) { session.showsFrames.toggle() }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(white: 0.11))
        .disabled(!session.info.isPlayable)
    }

    private func button(_ symbol: String, _ help: String, size: CGFloat = 12, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(on ? Color.accentColor : .white.opacity(0.85)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

/// "0:03.12 / 0:07.24": reads the time itself, so the rest of the bar isn't made again for each frame.
private struct VideoTime: View {
    let session: VideoSession
    let range: ClosedRange<Double>
    var body: some View {
        let f = session.info.frameRate
        Text("\(VideoInfo.clock(max(0, session.time - range.lowerBound), frameRate: f)) / \(VideoInfo.clock(range.upperBound - range.lowerBound))")
            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.85)).fixedSize()
            .help("Minutes, seconds and frames of what’s kept of the clip")
    }
}

/// The scrub bar, over what the trim keeps, with a mark at the poster frame.
private struct VideoScrubBar: View {
    let session: VideoSession
    let range: ClosedRange<Double>
    let poster: Double

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width - 12), long = max(range.upperBound - range.lowerBound, 0.001)
            let x = { (t: Double) in 6 + CGFloat(min(max((t - range.lowerBound) / long, 0), 1)) * w }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: 4).padding(.horizontal, 6)
                Capsule().fill(Color.white.opacity(0.5)).frame(width: max(0, x(session.time) - 6), height: 4).offset(x: 6)
                if range.contains(poster) { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 2, height: 9).offset(x: x(poster) - 1).help("Poster frame") }
                Circle().fill(.white).frame(width: 12, height: 12).offset(x: x(session.time) - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in session.scrub(to: range.lowerBound + Double((v.location.x - 6) / w) * long) })
        }
        .frame(height: 22)
        .accessibilityElement().accessibilityLabel("Time").accessibilityValue(VideoInfo.clock(session.time))
        .accessibilityAdjustableAction { session.step($0 == .increment ? 1 : -1) }
    }
}

/// The gear's strip: the whole clip's frames, a handle at each end of what's kept, and the frame on show.
private struct VideoTrimBar: View {
    @Bindable var model: LibraryModel
    let session: VideoSession
    @State private var dragging: End?
    private enum End { case start, end, place }

    var body: some View {
        let d = max(session.info.duration, 0.001), r = model.edit.clip.range(duration: session.info.duration)
        GeometryReader { geo in
            let w = max(1, geo.size.width - 20)
            let x = { (t: Double) in 10 + CGFloat(min(max(t / d, 0), 1)) * w }
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<VideoSession.stripCount, id: \.self) { i in
                        ZStack { Color(white: 0.2); if let p = session.strip[i] { Image(decorative: p, scale: 1).resizable().aspectRatio(contentMode: .fill) } }
                            .frame(width: w / CGFloat(VideoSession.stripCount), height: 40).clipped()
                    }
                }
                .offset(x: 10)
                Color.black.opacity(0.65).frame(width: max(0, x(r.lowerBound) - 10), height: 40).offset(x: 10)
                Color.black.opacity(0.65).frame(width: max(0, 10 + w - x(r.upperBound)), height: 40).offset(x: x(r.upperBound))
                Rectangle().strokeBorder(Color.white.opacity(0.85), lineWidth: 2).frame(width: max(0, x(r.upperBound) - x(r.lowerBound)), height: 40).offset(x: x(r.lowerBound))
                VideoPlace(session: session, x: x)
                handle(trailing: false).offset(x: x(r.lowerBound) - 10)
                handle(trailing: true).offset(x: x(r.upperBound))
            }
            .frame(width: geo.size.width, height: 40, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let t = Double((v.location.x - 10) / w) * d
                if dragging == nil {
                    let at = v.startLocation.x
                    let start = abs(at - (x(r.lowerBound) - 4)), end = abs(at - (x(r.upperBound) + 4))
                    dragging = min(start, end) > 9 ? .place : start <= end ? .start : .end
                    if dragging != .place { session.beginTrim() }
                }
                switch dragging {
                case .start: session.trim(start: t)
                case .end: session.trim(end: t)
                default: session.scrub(to: t)
                }
            }.onEnded { _ in if dragging != .place { session.endTrim() }; dragging = nil })
        }
        .frame(height: 40)
        .overlay(alignment: .topTrailing) {
            if model.edit.clip.isTrimmed {
                Button("Reset Trim") { model.change(label: "Reset Trim") { $0.setTrim(start: nil, end: nil, duration: session.info.duration) } }
                    .controlSize(.mini).padding(4).padding(.trailing, 14)
            }
        }
    }

    private func handle(trailing: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: trailing ? 0 : 4, bottomLeadingRadius: trailing ? 0 : 4, bottomTrailingRadius: trailing ? 4 : 0, topTrailingRadius: trailing ? 4 : 0)
            .fill(Color.white.opacity(0.9)).frame(width: 10, height: 40)
            .overlay(Rectangle().fill(Color.black.opacity(0.5)).frame(width: 1.5, height: 16))
            .help(trailing ? "Drag to where the clip ends" : "Drag to where the clip begins")
    }
}

private struct VideoPlace: View {
    let session: VideoSession
    let x: (Double) -> CGFloat
    var body: some View { Rectangle().fill(.white).frame(width: 1.5, height: 40).offset(x: x(session.time) - 0.75).allowsHitTesting(false) }
}
