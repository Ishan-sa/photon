import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

@Suite struct SlideshowTests {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("slideshow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func photo(_ name: String, _ w: Int, _ h: Int, _ c: CIColor = .red) throws -> SlidePhoto {
        let u = dir.appendingPathComponent(name)
        try CIContext().writePNGRepresentation(of: CIImage(color: c).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return SlidePhoto(PhotoItem(master: u), EditSettings())
    }

    /// 0…255, from the top left.
    func pixel(_ cg: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var b = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return b.prefix(3).map(Int.init)
    }

    /// How loud a movie's sound is between two times: the root mean square of its 16-bit samples.
    func loudness(_ url: URL, _ r: Range<Double>) throws -> Double {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: try #require(VideoAsset(url).audio.flatMap { t in asset.tracks(withMediaType: .audio).first { $0.trackID == t.trackID } }),
                                           outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        reader.timeRange = CMTimeRange(start: CMTime(seconds: r.lowerBound, preferredTimescale: 48_000), end: CMTime(seconds: r.upperBound, preferredTimescale: 48_000))
        reader.add(out)
        guard reader.startReading() else { throw try #require(reader.error) }
        var sum = 0.0, n = 0.0
        while let s = out.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            var d = Data(count: CMBlockBufferGetDataLength(b))
            _ = d.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            d.withUnsafeBytes { for v in $0.bindMemory(to: Int16.self) { sum += Double(v) * Double(v); n += 1 } }
        }
        return n > 0 ? (sum / n).squareRoot() : 0
    }

    func plain() -> Slideshow {
        var s = Slideshow()
        s.stroke = false; s.castShadow = false; s.background = .init(0, 0, 1)
        return s
    }

    @Test func aPhotoFitsInsideTheMargins() throws {
        let r = try SlideshowRenderer(plain(), size: CGSize(width: 960, height: 540))
        let s = try r.slide(photo("wide.png", 400, 100))
        #expect(abs(s.cell.width - 864) <= 1 && abs(s.cell.height - 216) <= 1)
        #expect(abs(s.cell.midX - 480) <= 1 && abs(s.cell.midY - 270) <= 1 && s.cell.minX >= 48)
        let cg = try #require(r.flat(s))
        #expect(cg.width == 960 && cg.height == 540)
        let mid = pixel(cg, 480, 270), out = pixel(cg, 10, 10)
        #expect(mid[0] > 240 && mid[2] < 15, "\(mid)")
        #expect(out[2] > 240 && out[0] < 15, "\(out)")
    }

    @Test func zoomToFillCoversTheFrame() throws {
        var s = plain(); s.zoomToFill = true
        s.marginLeft = 0; s.marginRight = 0; s.marginTop = 0; s.marginBottom = 0
        let r = try SlideshowRenderer(s, size: CGSize(width: 320, height: 180)), slide = try r.slide(photo("tall.png", 90, 300))
        #expect(slide.cell == CGRect(x: 0, y: 0, width: 320, height: 180))
        let cg = try #require(r.flat(slide))
        for (x, y) in [(1, 1), (318, 1), (1, 178), (318, 178)] { #expect(pixel(cg, x, y)[0] > 240) }
    }

    @Test func panAndZoomHasPixelsToSpare() throws {
        var s = plain(); s.panZoom = 100
        let r = try SlideshowRenderer(s, size: CGSize(width: 960, height: 540)), slide = try r.slide(photo("big.png", 1600, 900))
        #expect(r.zoom == 1.25 && abs(Double(slide.photo!.width) - slide.cell.width * 1.25) <= 1)
    }

    @Test func borderStarsAndText() throws {
        var s = plain()
        s.stroke = true; s.strokeWidth = 20; s.strokeColor = .init(0, 1, 0)
        s.caption = .custom; s.customText = "HELLO"; s.captionAnchor = .top; s.ratingStars = true
        let p = try photo("rated.png", 400, 400)
        let r = try SlideshowRenderer(s, size: CGSize(width: 960, height: 540)), cg = try #require(r.flat(r.slide(p)))
        #expect(pixel(cg, 480, 51)[1] > 240)
        // the caption is at the top and nowhere at the bottom
        func bright(_ ys: Range<Int>) -> Bool { ys.contains { y in stride(from: 430, to: 530, by: 1).contains { pixel(cg, $0, y).allSatisfy { $0 > 200 } } } }
        #expect(bright(12..<34) && !bright(500..<535))
        #expect(r.caption(p.item, number: 2, of: 5) == "HELLO")
        s.caption = .sequence
        #expect(try SlideshowRenderer(s, size: r.size).caption(p.item, number: 2, of: 5) == "2 / 5")
    }

    @Test func longTextStaysOnTheSlide() throws {
        let r = try SlideshowRenderer(plain(), size: CGSize(width: 320, height: 180))
        var t = Slideshow.TitleScreen(); t.on = true; t.text = String(repeating: "A very long title ", count: 40)
        #expect(try r.title(t).under.width == 320)
    }

    @Test func changesByName() throws {
        let s = try Slideshow().merging(["zoomToFill": true, "caption": "date", "intro": ["on": true, "text": "Hi"], "music": "/a.mp3"])
        #expect(s.zoomToFill && s.caption == .date && s.intro.text == "Hi" && s.intro.size == 72 && s.music == "/a.mp3")
        #expect(try s.merging(["music": NSNull()]).music == nil)
        for bad: [String: Any] in [["nope": 1], ["intro": ["nope": 1]], ["caption": "sideways"], ["slideLength": "long"], ["slideLength": 0], ["marginTop": -4], ["zoomToFill": NSNull()]] {
            #expect(throws: (any Error).self, "\(bad)") { try Slideshow().merging(bad) }
        }
        // written by a newer or an older Photon
        #expect(Slideshow.read(Data(#"{"crossfade": 2, "hologram": true}"#.utf8))?.crossfade == 2)
        #expect(Slideshow.read(try JSONEncoder().encode(s)) == s)
    }

    @Test func orderAndMusic() {
        var s = Slideshow()
        #expect(s.order(4) == [0, 1, 2, 3])
        s.random = true
        #expect(s.order(50, seed: 7).sorted() == Array(0..<50) && s.order(50, seed: 7) != Array(0..<50) && s.order(50, seed: 7) == s.order(50, seed: 7))
        s.crossfade = 1
        #expect(s.fitted(to: 100, slides: 20) == 4 && s.fitted(to: 1, slides: 20) == 0.5)
    }

    @Test func templates() throws {
        let store = SlideshowTemplateStore(folder: dir.appendingPathComponent("t"))
        #expect(store.list().isEmpty && Slideshow.builtIns.count == 5 && Slideshow.builtIns.allSatisfy { $0.settings.problem == nil })
        var s = Slideshow(); s.panZoom = 30
        try store.save("Mine", s)
        s.panZoom = 60
        try store.save("mine", s)
        #expect(store.list().count == 1 && store.named("MINE")?.settings.panZoom == 60)
        #expect(throws: (any Error).self) { try store.save("Default", s) }
        #expect(throws: (any Error).self) { try store.save("  ", s) }
        #expect(throws: (any Error).self) { try store.delete("Default") }
        #expect(throws: (any Error).self) { try store.delete("Nobody's") }
    }

    @Test func exports() throws {
        var s = plain(); s.intro.on = true; s.intro.text = "Hello"
        let bad = dir.appendingPathComponent("broken.jpg")
        try Data("not a photo".utf8).write(to: bad)
        let photos = [try photo("a.png", 60, 40), SlidePhoto(PhotoItem(master: bad), EditSettings()), try photo("b.png", 40, 60)], z = CGSize(width: 320, height: 180)
        let pdf = try SlideshowExport.pdf(s, photos, size: z, to: dir.appendingPathComponent("out/s.pdf"))
        let doc = try #require(CGPDFDocument(pdf.url as CFURL))
        #expect(doc.numberOfPages == 3 && pdf.slides == 3 && pdf.failed.map(\.photo.lastPathComponent) == ["broken.jpg"])
        #expect(doc.page(at: 1)?.getBoxRect(.mediaBox).size == z)
        let folder = dir.appendingPathComponent("out/show"), one = try SlideshowExport.jpegs(s, photos, size: z, to: folder), two = try SlideshowExport.jpegs(s, photos, size: z, to: folder)
        #expect(one.url.lastPathComponent == "show" && two.url.lastPathComponent == "show 2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: one.url.path).sorted() == ["show-001.jpg", "show-002.jpg", "show-003.jpg"])
        // never over a photo in it; nothing left by one that's cancelled or can't be made
        #expect(throws: (any Error).self) { try SlideshowExport.pdf(s, photos, size: z, to: photos[0].item.master) }
        #expect(throws: (any Error).self) { try SlideshowExport.jpegs(s, [], size: z, to: folder) }
        #expect(throws: (any Error).self) { try SlideshowExport.jpegs(s, [photos[1]], size: z, to: dir.appendingPathComponent("out/none")) }
        #expect(throws: CancellationError.self) { try SlideshowExport.jpegs(s, photos, size: z, to: dir.appendingPathComponent("out/none"), cancelled: { true }) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("out").path).sorted() == ["s.pdf", "show", "show 2"])
    }

    /// The video is the show as it plays: each slide in its time, fades between them, the music as long as it.
    @Test func video() throws {
        var s = plain(); s.slideLength = 1; s.crossfade = 0.5
        s.marginLeft = 0; s.marginRight = 0; s.marginTop = 0; s.marginBottom = 0
        s.intro.on = true; s.intro.color = .init(0, 1, 0)
        let song = dir.appendingPathComponent("song.mov")                                        // 1 s, so it has to go round
        var o = VideoSynth.Options(); o.seconds = 1; o.sound = true
        try VideoSynth.write(to: song, o)
        s.music = song.path
        let bad = dir.appendingPathComponent("broken.jpg")
        try Data("not a photo".utf8).write(to: bad)
        let photos = [try photo("r.png", 320, 180), SlidePhoto(PhotoItem(master: bad), EditSettings()), try photo("w.png", 320, 180, .white)]
        let url = dir.appendingPathComponent("out/show.mp4"), z = CGSize(width: 320, height: 180)
        var told = 0.0
        let made = try SlideshowExport.video(s, photos, size: z, to: url) { told = $0 }
        #expect(made.slides == 3 && made.failed.map(\.photo.lastPathComponent) == ["broken.jpg"] && told == 1)
        let clip = VideoAsset(url)
        #expect(clip.info.size == z && abs(clip.info.duration - 4.5) < 0.05 && abs(clip.info.frameRate - 30) < 0.1)
        let track = try #require(clip.audio)
        #expect(abs(track.timeRange.duration.seconds - 4.5) < 0.1)
        // the song is heard once more after its end, and has faded out by the show's
        let first = try loudness(url, 0.2..<0.8), again = try loudness(url, 2.2..<2.8), last = try loudness(url, 4.42..<4.5)
        #expect(first > 300 && abs(again - first) < first * 0.2 && last < first * 0.2, "\(first) \(again) \(last)")
        func at(_ t: Double) throws -> [Int] { pixel(try #require(CIContext().createCGImage(VideoFrames.frame(clip, at: t), from: CGRect(origin: .zero, size: z))), 160, 90) }
        func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 8 } }
        // 1.7 s is two fifths of the way from the green title to red, in sRGB's numbers
        let green = try at(0.2), half = try at(1.701), red = try at(2.5), white = try at(4.2)
        #expect(near(green, [0, 255, 0]), "\(green)")
        #expect(near(half, [102, 153, 0]), "\(half)")
        #expect(near(red, [255, 0, 0]), "\(red)")
        #expect(near(white, [255, 255, 255]), "\(white)")
        // nothing is left of one that's cancelled or can't be made
        #expect(throws: CancellationError.self) { try SlideshowExport.video(s, photos, size: z, to: dir.appendingPathComponent("out/no.mp4"), cancelled: { true }) }
        s.music = bad.path
        #expect(throws: (any Error).self) { try SlideshowExport.video(s, photos, size: z, to: dir.appendingPathComponent("out/no.mp4")) }
        #expect(throws: (any Error).self) { try SlideshowExport.video(plain(), photos, size: CGSize(width: 5000, height: 2000), to: dir.appendingPathComponent("out/no.mp4")) }
        #expect(throws: (any Error).self) { try SlideshowExport.video(plain(), photos, size: z, to: photos[0].item.master) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("out").path) == ["show.mp4"])
    }

    /// Pan and Zoom goes on through both fades: no jump where one slide becomes the one before.
    @Test func panAndZoomMovesInTheVideo() throws {
        var s = plain(); s.slideLength = 1; s.crossfade = 0; s.panZoom = 100
        s.marginLeft = 0; s.marginRight = 0; s.marginTop = 0; s.marginBottom = 0
        // white, its left quarter black: the edge between them moves as the photo grows
        let u = dir.appendingPathComponent("edge.png"), all = CGRect(x: 0, y: 0, width: 640, height: 360)
        let img = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 360)).composited(over: CIImage(color: .white).cropped(to: all))
        try CIContext().writePNGRepresentation(of: img, to: u, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let p = SlidePhoto(PhotoItem(master: u), EditSettings()), url = dir.appendingPathComponent("move.mp4"), z = CGSize(width: 640, height: 360)
        _ = try SlideshowExport.video(s, [p, p], size: z, to: url)
        let clip = VideoAsset(url)
        func edge(_ t: Double) throws -> Int {
            let cg = try #require(CIContext().createCGImage(VideoFrames.frame(clip, at: t), from: CGRect(origin: .zero, size: z)))
            return (0..<640).first { pixel(cg, $0, 180)[0] > 128 } ?? 640
        }
        // the first shrinks from 1.25 about 0.7, the second grows to it about 0.6
        let e = try [0.0, 0.501, 0.901, 1.001, 1.901].map(edge), want = [88, 124, 153, 160, 110]
        #expect(zip(e, want).allSatisfy { abs($0 - $1) <= 3 }, "\(e)")
    }
}
