import AppKit
import PhotonCore
import SwiftUI

/// What the Grid and filmstrip know of the clips in the library: read off the main thread along with their thumbnails.
@MainActor @Observable final class VideoLibrary {
    static let shared = VideoLibrary()
    /// By file: what it says of itself, and its trim as it was saved when its thumbnail was made.
    private(set) var clips: [URL: (info: VideoInfo, saved: VideoEdits)] = [:]
    @ObservationIgnored private var found: [(URL, VideoInfo, VideoEdits)] = []

    /// Several clips' thumbnails finish close together: the cells hear of them at once.
    private func note(_ url: URL, _ i: VideoInfo, _ e: VideoEdits) {
        found.append((url, i, e))
        guard found.count == 1 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            var all = clips
            for (u, i, e) in found { all[u] = (i, e) }
            found = []
            clips = all
        }
    }

    /// A clip's own picture for its thumbnail; its badge hears of its length. Off the main thread.
    nonisolated static func thumbnail(_ url: URL) -> CGImage? {
        let s = VideoScrubber(url, maxPixel: 320, exact: true), saved = Sidecar.peek(for: url)?.clip ?? VideoEdits()
        let info = s.info
        Task { @MainActor in shared.note(url, info, saved) }
        return s.picture(at: saved.poster ?? saved.trimStart ?? 0)
    }

    /// "12 Photos", "3 Videos", "12 Photos and 3 Videos".
    static func count(_ list: [PhotoItem]) -> String {
        count(of: list.count, videos: list.filter(\.isVideo).count, "Photo", "Video")
    }
    /// "2 photos and 1 video", of exported files.
    static func count(files: [String]) -> String {
        count(of: files.count, videos: files.filter { PhotoScanner.isVideo(URL(fileURLWithPath: $0)) }.count, "photo", "video")
    }
    private static func count(of n: Int, videos v: Int, _ photo: String, _ video: String) -> String {
        let p = n - v, photos = "\(p) \(photo)\(p == 1 ? "" : "s")", videos = "\(v) \(video)\(v == 1 ? "" : "s")"
        return v == 0 ? photos : p == 0 ? videos : photos + " and " + videos
    }
}

/// The length of a clip on its thumbnail: of what's kept of it, once it's trimmed.
struct VideoBadge: View {
    let model: LibraryModel
    let item: PhotoItem

    var body: some View {
        if let c = VideoLibrary.shared.clips[item.master] {
            let i = c.info, r = (model.settingsIfRead(item.id)?.clip ?? c.saved).range(duration: i.duration), long = r.upperBound - r.lowerBound
            HStack(spacing: 3) {
                if i.isPlayable { Text(VideoInfo.clock(long)) } else { Image(systemName: "exclamationmark.triangle.fill"); Text("Can’t be read") }
            }
            .font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 4).padding(.vertical, 1.5)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
            .help(i.problem ?? (long < i.duration - 0.05 ? "Trimmed from \(VideoInfo.clock(i.duration))" : "Video, \(i.sizeLabel)"))
        }
    }
}

/// A clip's thumbnail in the Grid: moving the pointer along it runs through the clip. The picture
/// on show is the only one there is; the latest place asked for is the next one made.
struct VideoThumbScrub: View {
    let model: LibraryModel
    let item: PhotoItem
    @State private var picture: CGImage?
    @State private var place: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Color.clear
                if let p = picture, let place {
                    Image(decorative: p, scale: 1).resizable()
                    Rectangle().fill(.white).frame(width: 1.5, height: geo.size.height).offset(x: geo.size.width * place).shadow(radius: 1)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase, geo.size.width > 1 {
                    move(min(max(p.x / geo.size.width, 0), 1))
                } else { leave() }
            }
        }
        .onChange(of: item.id) { leave() }
        .onDisappear { leave() }
    }

    private func move(_ x: Double) {
        guard VideoLibrary.shared.clips[item.master]?.info.isPlayable == true else { return }
        place = x
        let id = item.id
        VideoHover.shared.ask(item, model.settings(for: item.id), at: x) { cg in if item.id == id, place != nil { picture = cg } }
    }
    private func leave() {
        guard place != nil || picture != nil else { return }
        place = nil; picture = nil
        VideoHover.shared.stop()
    }
}

/// Makes the hover's pictures, one at a time, of one clip: the nearest quick one while the pointer moves, the
/// very frame once it rests.
@MainActor final class VideoHover {
    static let shared = VideoHover()
    private let queue = DispatchQueue(label: "photon.video.hover", qos: .userInitiated)
    private var scrubber: (url: URL, it: VideoScrubber)?
    private var next: (item: PhotoItem, e: EditSettings, x: Double, done: (CGImage) -> Void, exact: Bool)?
    private var busy = false
    /// The pointer left while a picture was being made: the clip is let go when it's done.
    private var stopped = false
    /// The harness's count of pictures made.
    private(set) var made = 0
    /// How long the pointer is still before the very frame is made: a sweep has only quick ones.
    static let rest: Duration = .milliseconds(80)
    private var resting: Task<Void, Never>?

    func ask(_ item: PhotoItem, _ e: EditSettings, at x: Double, _ done: @escaping (CGImage) -> Void) {
        resting?.cancel(); resting = nil
        next = (item, e, x, done, false)
        stopped = false
        if !busy { work() }
    }
    func stop() { resting?.cancel(); resting = nil; next = nil; scrubber = nil; stopped = true }

    /// The very frame, once nothing else has been asked for a moment.
    private func whenItRests(_ n: (item: PhotoItem, e: EditSettings, x: Double, done: (CGImage) -> Void, exact: Bool)) {
        resting = Task {
            try? await Task.sleep(for: Self.rest)
            guard !Task.isCancelled, !stopped, next == nil else { return }
            next = (n.item, n.e, n.x, n.done, true)
            if !busy { work() }
        }
    }

    private func work() {
        guard let n = next else { return }
        next = nil
        busy = true
        let url = n.item.master, open = scrubber?.url == url ? scrubber?.it : nil
        queue.async {
            let s = open ?? VideoScrubber(url, maxPixel: Int(DevelopedThumbnail.edge))
            s.exact = n.exact
            let r = n.e.clip.range(duration: s.info.duration)
            let cg = autoreleasepool { s.picture(at: r.lowerBound + (r.upperBound - r.lowerBound) * n.x, n.e) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    guard !self.stopped else { return }
                    self.scrubber = (url, s)
                    if let cg {
                        self.made += 1
                        n.done(cg)
                        if self.next == nil, !n.exact { self.whenItRests(n) }
                    }
                    self.work()
                }
            }
        }
    }
}

extension LibraryModel {
    /// The current photo is a clip: what only photos can do is dimmed.
    var isOnVideo: Bool { current?.isVideo == true }

    /// Every selected photo (or the current one) is a clip.
    var isOnlyVideo: Bool {
        selection.isEmpty ? isOnVideo : selection.allSatisfy { PhotoScanner.isVideo(VirtualCopy.master(of: $0)) }
    }

    /// Something only photos can do, asked of a clip: says so.
    func refuseVideo(_ what: String) -> Bool {
        guard isOnVideo else { return false }
        catalog.showToast("\(what) isn’t available for video", seconds: 2.5)
        return true
    }

    /// A change on a clip keeps to what video has, and says what it left out.
    func fittingVideo(_ e: EditSettings) -> EditSettings {
        noteVideo([e])
        return e.forVideo
    }

    /// Says which of these settings were left out on clips.
    func noteVideo(_ list: [EditSettings]) {
        var names: [String] = []
        for e in list { for n in e.notForVideo where !names.contains(n) { names.append(n) } }
        if let note = EditSettings.videoNote(names) { catalog.showToast(note, seconds: 3) }
    }
}
