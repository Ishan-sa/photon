import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's video timeline: bars, keyframes, fades, clips, sound, and the movie made of them.
@Suite(.serialized) struct VideoTimelineTests {
    static let red = RGB(1, 0, 0), blue = RGB(0, 0, 1)

    static func square(_ c: RGB, _ name: String, x: Double = 20) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 24, height: 24)), fill: FillContent(.solid(c)), transform: LayerTransform(x: x, y: 45))), name: name)
    }

    /// 160 × 90, blue behind a red square.
    static func document(_ dir: URL) throws -> (PhotonDocument, DocumentPackage, UUID) {
        let p = DocumentPackage(directory: dir.appendingPathComponent("t.photon"))
        let sq = square(red, "Square")
        let d = PhotonDocument(canvas: DocCanvas(width: 160, height: 90), layers: [DocLayer(.fill(FillContent(.solid(blue))), name: "Sky"), sq])
        try p.write(d)
        return (d, p, sq.id)
    }

    static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("photon-vt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func clip(_ dir: URL, seconds: Double = 2, sound: Bool = false) throws -> URL {
        let u = dir.appendingPathComponent("clip.mov")
        var o = VideoSynth.Options(); o.seconds = seconds; o.sound = sound
        try VideoSynth.write(to: u, o)
        return u
    }

    static func pixel(_ d: PhotonDocument, _ p: DocumentPackage, _ x: Int, _ y: Int, _ r: DocumentRenderer? = nil) -> (Double, Double, Double) {
        let r = r ?? DocumentRenderer(package: p)
        return pixel(r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB)!, x, y)
    }
    static func pixel(_ cg: CGImage, _ x: Int, _ y: Int) -> (Double, Double, Double) {
        var b = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let c = CGContext(data: &b, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let i = (y * cg.width + x) * 4
        return (Double(b[i]) / 255, Double(b[i + 1]) / 255, Double(b[i + 2]) / 255)
    }
    static func isRed(_ p: (Double, Double, Double)) -> Bool { p.0 > 0.8 && p.2 < 0.25 }
    static func isBlue(_ p: (Double, Double, Double)) -> Bool { p.2 > 0.8 && p.0 < 0.25 }

    // MARK: Bars and keyframes

    @Test func aLayerShowsWithinItsBarOnly() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        #expect(d.video?.duration == 5 && d.video?.frameCount == 150 && d.video?.tracks.count == 2)
        try d.trimBar(sq, start: 1, end: 2)
        for (t, red) in [(0.0, false), (0.97, false), (1.0, true), (1.96, true), (2.0, false)] {
            d.setTime(t)
            #expect(Self.isRed(Self.pixel(d, p, 20, 45)) == red, "at \(t)")
            #expect(d.layer(sq)?.visible == true, "the eye stays on")
        }
        try d.moveBar(sq, to: 3)
        #expect(d.video?[sq]?.start == 3 && d.video?[sq]?.end == 4)
    }

    @Test func keyframesGoEvenlyOrHold() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        try d.setStopwatch(sq, .transform, true)
        try d.setStopwatch(sq, .opacity, true)
        d.setTime(2)
        let old = d
        d.update(sq) { $0.content.transform?.x = 120; $0.opacity = 0.5 }                 // an edit at the playhead
        d.followComps(from: old)
        #expect(d.video?[sq]?.transform.map(\.time) == [0, 2] && d.video?[sq]?.opacity.map(\.value) == [1, 0.5])
        d.setTime(1)
        #expect(abs((d.layer(sq)?.content.transform?.x ?? 0) - 70) < 1e-6 && abs((d.layer(sq)?.opacity ?? 0) - 0.75) < 1e-6)
        #expect(Self.pixel(d, p, 70, 45).0 > 0.6 && Self.isBlue(Self.pixel(d, p, 20, 45)))
        d.setTime(4)
        #expect(d.layer(sq)?.content.transform?.x == 120, "after the last keyframe it stays")
        try d.editKeyframe(sq, .transform, at: 0, hold: true)
        d.setTime(1.9)
        #expect(d.layer(sq)?.content.transform?.x == 20)
        // the bar takes its keyframes along
        try d.moveBar(sq, to: 1)
        #expect(d.video?[sq]?.transform.map(\.time) == [1, 3])
        try d.editKeyframe(sq, .transform, at: 3, to: 2)
        #expect(d.video?[sq]?.transform.map(\.time) == [1, 2])
        try d.editKeyframe(sq, .transform, at: 2)
        #expect(d.video?[sq]?.transform.count == 1)
        try d.setStopwatch(sq, .transform, false)
        #expect(d.video?[sq]?.animates(.transform) == false)
        #expect(throws: VideoTimelineError.noKeyframe) { var x = d; try x.editKeyframe(sq, .style, at: 0) }
    }

    @Test func withoutAStopwatchAnEditIsForTheWholeTimeline() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, _, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        d.setTime(2)
        let old = d
        d.update(sq) { $0.content.transform?.x = 120 }
        d.layers.append(Self.square(Self.blue, "New"))
        d.followComps(from: old)
        d.setTime(0)
        #expect(d.layer(sq)?.content.transform?.x == 120)
        #expect(d.video?[d.layers[2].id].map { [$0.start, $0.end] } == [0, 5], "a new layer gets a bar")
        let before = d
        d.layers.removeLast()
        d.followComps(from: before)
        #expect(d.video?.tracks.count == 2)
    }

    @Test func aFadeGoesFromNothingToAll() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        try d.trimBar(sq, end: 2)
        try d.setFade(sq, in: 1, out: 0.5)
        d.setTime(0); #expect(Self.isBlue(Self.pixel(d, p, 20, 45)))
        d.setTime(1); #expect(Self.isRed(Self.pixel(d, p, 20, 45)))
        #expect(d.video?[sq]?.fade(at: 0.5) == 0.5 && d.video?[sq]?.fade(at: 1.75) == 0.5 && d.layer(sq)?.opacity == 1)
        try d.setFade(sq, in: 1.8)
        #expect(abs((d.video?[sq]?.fadeOut ?? 0) - 0.2) < 1e-9, "the two never overlap")
    }

    @Test func splitAtThePlayhead() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        d.setTime(2)
        let new = try d.splitAtPlayhead(sq)
        #expect(d.video?[sq]?.end == 2 && d.video?[new]?.start == 2 && d.video?[new]?.end == 5 && d.video?.tracks.count == 3)
        for t in [1.9, 2, 2.1] { d.setTime(t); #expect(Self.isRed(Self.pixel(d, p, 20, 45))) }
        d.setTime(0)
        #expect(throws: VideoTimelineError.self) { var x = d; try x.splitAtPlayhead(new) }
    }

    @Test func canvasChangesGoIntoTheKeyframes() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, _, sq) = try Self.document(dir)
        try d.createVideoTimeline()
        try d.setStopwatch(sq, .transform, true)
        d.setTime(1)
        let old = d
        d.update(sq) { $0.content.transform?.x = 100 }
        d.followComps(from: old)
        let half = DocumentOps.resizeImage(d, width: 80, height: 45)
        #expect(half.video?[sq]?.transform.map(\.value.x) == [10, 50])
        #expect(half.layer(sq)?.content.transform?.x == 50)
        let cut = DocumentOps.crop(d, to: CGRect(x: 10, y: 0, width: 100, height: 90))
        #expect(cut.video?[sq]?.transform.map(\.value.x) == [10, 90])
    }

    // MARK: Saving

    @Test func everythingIsSaved() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try p.write(d)
        #expect(try !String(contentsOf: p.directory.appendingPathComponent("document.json"), encoding: .utf8).contains("\"video\""), "nothing is written without one")
        try d.createVideoTimeline()
        var k = d.video!.tracks[1]
        k.start = 0.5; k.end = 4; k.fadeIn = 0.25; k.fadeOut = 0.75
        k.transform = [.init(1, LayerTransform(x: 1, y: 2), hold: true)]; k.opacity = [.init(2, 0.5)]; k.style = [.init(3, [.colorOverlay(StyleColorOverlay())])]
        k.media = .init(asset: "a.mov", poster: "b.png", length: 9, hasSound: true)
        k.media?.sourceStart = 1; k.media?.volume = 0.3; k.media?.mute = true
        d.video!.tracks[1] = k
        var s = VideoTimeline.Audio(name: "Song", asset: "c.m4a", start: 1, length: 7)
        s.end = 3; s.sourceStart = 2; s.volume = 0.4; s.mute = true; s.fadeIn = 0.1; s.fadeOut = 0.2
        d.video!.audio = [s]
        d.video!.frameRate = 25; d.video!.time = 2; d.video!.workStart = 1; d.video!.workEnd = 3
        try p.write(d)
        #expect(try p.read().video == d.video)
        #expect(d.video!.tracks[1].id == sq && d.referencedFiles.isSuperset(of: ["a.mov", "c.m4a"]))
        // every field differs from what a missing one is read as
        for part in [Mirror(reflecting: k), Mirror(reflecting: s), Mirror(reflecting: d.video!), Mirror(reflecting: k.media!)] {
            #expect(part.children.allSatisfy { "\($0.value)" != "0.0" && "\($0.value)" != "nil" })
        }
    }

    @Test func damagedNumbersAreBroughtIntoRange() throws {
        let j = #"{"tracks":[{"id":"\#(UUID().uuidString)","start":-4,"end":1e300,"opacity":[{"time":2,"value":1},{"time":1,"value":0.5},{"bad":1}]},{"start":1}],"frameRate":0,"time":-1}"#
        let v = try JSONDecoder().decode(VideoTimeline.self, from: Data(j.utf8))
        #expect(v.tracks.count == 1 && v.tracks[0].start == 0 && v.tracks[0].end == VideoTimeline.longest && v.tracks[0].opacity.map(\.time) == [1, 2] && v.frameRate == 1 && v.time == 0)
    }

    // MARK: Clips

    @Test func aVideoLayerShowsTheFrameUnderThePlayhead() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, _) = try Self.document(dir)
        let id = try d.addVideoLayer(Self.clip(dir), into: p)
        #expect(d.video?.duration == 2 && d.video?[id]?.media?.length == 2)
        let r = DocumentRenderer(package: p)
        func number(_ t: Double) -> Int? { d.setTime(t); return VideoSynth.number(of: r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB)!) }
        #expect(number(0) == 0 && number(0.5) == 15 && number(1) == 30 && number(59.0 / 30) == 59)
        #expect(number(0.2) == 6, "back again")
        // trimmed at the front: it goes on from there
        try d.trimBar(id, start: 0.5)
        #expect(d.video?[id]?.media?.sourceStart == 0.5 && number(0.5) == 15)
        try d.moveBar(id, to: 0)
        #expect(number(0) == 15)
        try d.trimBar(id, end: 9)
        #expect(d.video?[id]?.end == 1.5, "no longer than the clip")
        // a copy of the layer is a clip too
        let old = d
        let copy = DocumentLayerOps.duplicate([id], in: &d)[0]
        d.followComps(from: old)
        #expect(d.video?[copy]?.media == d.video?[id]?.media && d.video?[copy]?.media != nil)
        #expect(d.referencedFiles.contains(d.video![id]!.media!.asset))
    }

    @Test func playingReadsTheClipOnce() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = try Self.clip(dir), r = VideoLayerReader()
        for n in 0..<60 { #expect(r.frame(u, at: Double(n) / 30) != nil) }
        #expect(r.seeks == 1)
        _ = r.frame(u, at: 0)
        #expect(r.seeks == 2)
    }

    // MARK: The movie

    @Test func theMovieIsWhatTheTimelineShows() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        try d.createVideoTimeline(seconds: 1)
        try d.setStopwatch(sq, .transform, true)
        d.setTime(0.5)
        let old = d
        d.update(sq) { $0.content.transform?.x = 120 }
        d.followComps(from: old)
        for f in [VideoExportOptions.Format.h264, .hevc] {
            let out = dir.appendingPathComponent("\(f.rawValue).mp4")
            var o = RenderVideoOptions(); o.format = f; o.quality = .max
            let made = try VideoTimelineExporter.write(d, package: p, o, to: out)
            #expect(made.frames == 30 && made.size == CGSize(width: 160, height: 90) && abs(made.duration - 1) < 1e-6)
            let i = VideoInfo.read(out)
            #expect(abs(i.duration - 1) < 0.04 && abs(i.frameRate - 30) < 0.1 && i.size == CGSize(width: 160, height: 90), "\(f): \(i.duration) \(i.frameRate)")
            func at(_ t: Double) throws -> CGImage { let c = try VideoFrames.frame(out, at: t); return VideoExporter.context.createCGImage(c, from: c.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)! }
            let first = try at(0), last = try at(0.9)
            #expect(Self.isRed(Self.pixel(first, 20, 45)) && Self.isBlue(Self.pixel(first, 120, 45)), "\(f): \(Self.pixel(first, 20, 45))")
            #expect(Self.isBlue(Self.pixel(last, 20, 45)) && Self.isRed(Self.pixel(last, 120, 45)))
        }
    }

    @Test func rangeSizeAndFrameRate() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, _) = try Self.document(dir)
        try d.createVideoTimeline(seconds: 2)
        d.video!.workStart = 0.5; d.video!.workEnd = 1.5
        var o = RenderVideoOptions(); o.workArea = true; o.width = 81; o.frameRate = 10
        #expect(o.target(d).size == CGSize(width: 82, height: 46) || o.target(d).size == CGSize(width: 80, height: 46))
        let out = dir.appendingPathComponent("w.mp4")
        #expect(try VideoTimelineExporter.write(d, package: p, o, to: out).frames == 10)
        d.canvas.width = 6000; d.canvas.height = 4000
        #expect(RenderVideoOptions().problem(d)?.contains("HEVC") == true)
        var h = RenderVideoOptions(); h.format = .hevc
        #expect(h.problem(d) == nil)
        #expect(throws: (any Error).self) { try VideoTimelineExporter.write(d, package: p, to: dir.appendingPathComponent("no.mp4")) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("no.mp4").path))
    }

    /// The loudness (RMS, 0…1) of a file's sound between two times.
    static func loudness(_ u: URL, _ from: Double, _ to: Double) throws -> Double {
        let a = VideoAsset(u)
        guard let t = a.audio else { return 0 }
        let r = try AVAssetReader(asset: a.asset)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        r.add(o)
        r.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48_000), end: CMTime(seconds: to, preferredTimescale: 48_000))
        r.startReading()
        var sum = 0.0, n = 0
        while let s = o.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            var v = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(b) / 2)
            _ = v.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for x in v { sum += pow(Double(x) / 32768, 2); n += 1 }
        }
        return n == 0 ? 0 : (sum / Double(n)).squareRoot()
    }

    @Test func theSoundIsMixedWithItsVolumeAndFades() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, _) = try Self.document(dir)
        let clip = try Self.clip(dir, sound: true)
        let id = try d.addVideoLayer(clip, into: p)
        try d.trimBar(id, end: 1)
        let a = try d.addAudio(clip, start: 1.5, into: p)
        #expect(d.video?.audio[0].id == a && d.video?.duration == 3.5)
        d.video!.audio[0].volume = 0.5; d.video!.audio[0].fadeOut = 1
        let out = dir.appendingPathComponent("s.mp4")
        _ = try VideoTimelineExporter.write(d, package: p, to: out)
        let full = try Self.loudness(clip, 0.2, 0.8)
        #expect(full > 0.02)
        let one = try Self.loudness(out, 0.2, 0.8), gap = try Self.loudness(out, 1.15, 1.4), two = try Self.loudness(out, 1.7, 2.3), end = try Self.loudness(out, 3.3, 3.45)
        #expect(abs(one / full - 1) < 0.1 && gap < full * 0.05 && abs(two / full - 0.5) < 0.05 && end < full * 0.12, "\(full): \(one) \(gap) \(two) \(end)")
        // mute, hidden layers and Render without sound
        d.video!.audio[0].mute = true
        d.update(id) { $0.visible = false }
        #expect(try TimelineSound(d, package: p) == nil)
    }

    // MARK: Frames and video

    @Test func aFrameAnimationBecomesAVideoAndBack() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        d.createFrameAnimation()
        d.animation!.frames[0].delay = 0.5
        try d.newFrames()
        var old = d
        d.update(sq) { $0.content.transform?.x = 120 }
        d.followComps(from: old)
        try d.newFrames()
        old = d
        d.update(sq) { $0.visible = false }
        d.followComps(from: old)
        let frames = d
        #expect(try d.convertToVideoTimeline().isEmpty)
        #expect(d.animation == nil && d.video?.duration == 1.5)
        for (t, x) in [(0.2, 20), (0.7, 120)] { d.setTime(t); #expect(Self.isRed(Self.pixel(d, p, x, 45)), "at \(t)") }
        d.setTime(1.2)
        #expect(Self.isBlue(Self.pixel(d, p, 120, 45)) && Self.isBlue(Self.pixel(d, p, 20, 45)))
        try d.convertToFrameAnimation()
        #expect(d.video == nil && d.animation?.frames.map(\.delay) == [0.5, 0.5, 0.5])
        #expect(Self.isRed(Self.pixel(d.showing(frame: d.animation!.frames[1].id), p, 120, 45)))
        // a frame animation can be rendered as it is
        #expect(try VideoTimelineExporter.write(frames, package: p, to: dir.appendingPathComponent("f.mp4")).frames == 45)
    }

    // MARK: Other ways out

    @Test func aPSDAndABakeHaveTheMomentOfThePlayhead() throws {
        let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var (d, p, sq) = try Self.document(dir)
        let id = try d.addVideoLayer(Self.clip(dir), into: p)
        try d.trimBar(sq, end: 0.5)
        try d.setFade(id, in: 1)
        d.setTime(1)
        let r = DocumentRenderer(package: p)
        let (data, report) = try PSDExport.data(d, renderer: r)
        #expect(report.notes.contains { $0.contains("video timeline") })
        let q = DocumentPackage(directory: dir.appendingPathComponent("psd.photon"))
        let psd = dir.appendingPathComponent("x.psd"); try data.write(to: psd)
        let back = try PSDImport.read(psd, into: q).document
        let r2 = DocumentRenderer(package: q)
        #expect(VideoSynth.number(of: r2.cgImage(r2.render(back, scale: 1), colorSpace: .sRGB)!) == 30)
        #expect(back.layers.first { $0.name == "Square" }?.visible == false)
        // rasterized half way through its fade: the pixels are whole, the fade is still the bar's
        d.setTime(0.5)
        #expect(d.composed().layer(id)?.opacity == 0.5)
        let h = d.holding([d.layer(id)!.ownPixels(filters: true)])
        #expect(VideoSynth.number(of: r.cgImage(r.render(h, scale: 1), colorSpace: .sRGB)!) == 15 && h.composed().layers[0].opacity == 1)
    }
}
