import AVFoundation
import CoreImage
import Foundation

// Slideshow ▸ Export Video Slideshow…: the show as it plays (its fades, Pan and Zoom, title screens
// and music), once through, as an H.264 movie.

extension SlideshowRenderer {
    /// Where on the photo Pan and Zoom holds still, slide by slide (fractions, from the top left), and
    /// whether the photo grows: every other one shrinks instead.
    public static func motion(_ turn: Int) -> (anchor: CGPoint, grows: Bool) {
        ([CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.7, y: 0.6), CGPoint(x: 0.6, y: 0.3), CGPoint(x: 0.4, y: 0.7)][turn % 4], turn % 2 == 0)
    }

    /// How long a photo moves: while it shows and through the fades at both ends.
    public static func moving(_ s: Slideshow) -> Double { s.slideLength + 2 * s.crossfade }
}

extension SlideshowExport {
    /// Seconds from one slide to the next: the fade to it, then its length.
    static func step(_ s: Slideshow) -> Double { s.slideLength + s.crossfade }

    /// How long the video of `count` photos is.
    public static func videoLength(_ s: Slideshow, photos count: Int) -> Double { step(s) * Double(count + (s.intro.on ? 1 : 0) + (s.ending.on ? 1 : 0)) }

    /// An .mp4 with the music in it (from its start again when the show is longer, faded out at the end).
    /// Nothing is left behind when it's cancelled or can't be made.
    public static func video(_ show: Slideshow, _ photos: [SlidePhoto], size: CGSize, frameRate: Double = 30, to url: URL,
                             cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> Made {
        try SafeFiles.checkOutput(url, madeFrom: photos.map(\.item.master))
        // H.264 keeps colour for squares of four pixels
        let size = CGSize(width: (size.width / 2).rounded() * 2, height: (size.height / 2).rounded() * 2)
        guard sides.contains(size.width), sides.contains(size.height), max(size.width, size.height) <= 4096, min(size.width, size.height) <= 2304 else {
            throw ModuleProblem("A video's slide is \(Int(sides.lowerBound)) px at least and 4096 × 2304 at most.")
        }
        guard (1...60).contains(frameRate) else { throw ModuleProblem("A video has 1…60 frames a second.") }
        guard !photos.isEmpty else { throw ModuleProblem("There are no photos to show.") }

        // how long it is has to be known at the start, so photos that can't be read are found first
        var failed: [Failed] = [], order: [Int] = []
        for i in show.order(photos.count) {
            if cancelled() { throw CancellationError() }
            do { _ = try autoreleasepool { try photos[i].finished() }; order.append(i) } catch { failed.append(.init(photo: photos[i].item.id, why: error.localizedDescription)) }
        }
        guard !order.isEmpty else { throw ModuleProblem("None of the photos could be read. \(failed[0].photo.lastPathComponent): \(failed[0].why)") }
        let r = try SlideshowRenderer(show, size: size), first = show.intro.on ? 1 : 0, slides = first + order.count + (show.ending.on ? 1 : 0)
        func slide(_ n: Int) throws -> Slide {
            if n < first { return try r.title(show.intro) }
            guard n - first < order.count else { return try r.title(show.ending) }
            return try autoreleasepool { try r.slide(photos[order[n - first]], number: show.random ? n - first + 1 : order[n - first] + 1, of: photos.count) }
        }
        let length = videoLength(show, photos: order.count), count = max(1, Int((length * frameRate - 0.001).rounded(.up)))
        let sound = try show.music.map { try music(URL(fileURLWithPath: $0), length: Double(count) / frameRate) }
        let bits = min(max(Double(size.width * size.height) * frameRate * 0.18, 400_000), 120e6)

        /// What a frame shows; one that's the same as the last isn't drawn again.
        struct Look: Equatable { var slide: Int, fade: Double, zoom: CGFloat, before: CGFloat }
        var ready: [Int: Layers] = [:], last: Look?
        let step = step(show), moving = SlideshowRenderer.moving(show), bounds = CGRect(origin: .zero, size: size)
        func layers(_ n: Int) throws -> Layers {
            if let l = ready[n] { return l }
            let l = Layers(try slide(n), size)
            ready = ready.filter { $0.key == n - 1 }
            ready[n] = l
            return l
        }
        /// Pan and Zoom's size of slide `n`'s photo, `t` seconds after the slide came.
        func zoom(_ n: Int, _ l: Layers, _ t: Double) -> CGFloat {
            guard r.zoom > 1, l.photo != nil else { return 1 }
            let p = min(max(t / moving, 0), 1)
            return 1 + (r.zoom - 1) * (SlideshowRenderer.motion(n + 1).grows ? p : 1 - p)
        }
        do {
            try FileHygiene.makeDirectory(url.deletingLastPathComponent())
            try SafeFiles.replacing(url) { out in
                _ = try MovieWriter.write(.init(size: size, frameRate: frameRate, bitRate: bits, frames: count), sound: sound, to: out, progress: progress, cancelled: cancelled) { i, made in
                    let t = Double(i) / frameRate, n = min(Int(t / step + 1e-9), slides - 1), into = t - Double(n) * step
                    let fade = n > 0 && show.crossfade > 0 ? min(max(into / show.crossfade, 0), 1) : 1
                    let old = fade < 1 ? try layers(n - 1) : nil, now = try layers(n)
                    let look = Look(slide: n, fade: fade, zoom: zoom(n, now, into), before: old.map { zoom(n - 1, $0, into + step) } ?? 1)
                    guard look != last else { return false }
                    last = look
                    var img = now.image(zoom: look.zoom, turn: n + 1)
                    if let old {
                        img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: fade)])
                            .composited(over: old.image(zoom: look.before, turn: n))
                    }
                    // mixed as the screen mixes them, in sRGB's numbers
                    VideoExporter.context.render(DocKernels.decode(img.cropped(to: bounds)), to: made, bounds: bounds, colorSpace: MovieWriter.color.space)
                    return true
                }
            }
        } catch VideoError.cancelled { throw CancellationError() }
        return Made(url: url, slides: slides, failed: failed)
    }

    /// A slide's layers for Core Image, as plain numbers.
    private struct Layers {
        let under: CIImage, photo: CIImage?, over: CIImage?
        /// From the bottom left.
        let cell: CGRect

        init(_ s: Slide, _ size: CGSize) {
            under = LayerRaster.encoded(s.under); photo = s.photo.map(LayerRaster.encoded); over = s.over.map(LayerRaster.encoded)
            cell = CGRect(x: s.cell.minX, y: size.height - s.cell.maxY, width: s.cell.width, height: s.cell.height)
        }

        func image(zoom: CGFloat, turn: Int) -> CIImage {
            var out = under
            if let photo {
                let a = SlideshowRenderer.motion(turn).anchor, w = cell.width * zoom, h = cell.height * zoom
                let x = cell.minX + a.x * (cell.width - w), y = cell.minY + (1 - a.y) * (cell.height - h)
                out = photo.clampedToExtent().transformed(by: CGAffineTransform(scaleX: w / photo.extent.width, y: h / photo.extent.height).concatenating(.init(translationX: x, y: y)))
                    .cropped(to: cell).composited(over: out)
            }
            return over?.composited(over: out) ?? out
        }
    }

    /// The song over `length` seconds, again and again when it's shorter, its last second and a half fading.
    static func music(_ url: URL, length: Double) throws -> MovieWriter.Sound {
        let song = VideoAsset(url), name = url.lastPathComponent
        guard let from = song.audio else { throw ModuleProblem("The music, \(name), can't be read.") }
        let all = AVMutableComposition(), range = from.timeRange
        guard range.duration.seconds > 0.1, let to = all.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ModuleProblem("The music, \(name), has no sound in it.")
        }
        let end = CMTime(seconds: length, preferredTimescale: 48_000)
        var at = CMTime.zero                                    // (an empty track's own end isn't a time yet)
        while at < end {
            let piece = min(range.duration, end - at)
            try to.insertTimeRange(CMTimeRange(start: range.start, duration: piece), of: from, at: at)
            at = at + piece
        }
        let mix = AVMutableAudioMix(), q = AVMutableAudioMixInputParameters(track: to), out = min(1.5, length / 2)
        q.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: CMTime(seconds: length - out, preferredTimescale: 48_000), end: end))
        mix.inputParameters = [q]
        return .init(asset: all, mix: mix)
    }
}
