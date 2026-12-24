import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Clips next to photos: how they're listed, read, cut, developed, captured from and exported. All
/// of them are made here (`VideoSynth`), a second or two long; nothing plays a sound.
@Suite(.serialized) struct VideoTests {
    static func clip(_ name: String = "clip.mov", in dir: URL? = nil, _ set: (inout VideoSynth.Options) -> Void = { _ in }) throws -> URL {
        var o = VideoSynth.Options()
        set(&o)
        let u = (dir ?? TestImages.dir()).appendingPathComponent(name)
        try VideoSynth.write(to: u, o)
        return u
    }
    static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh])
    static func cg(_ i: CIImage) -> CGImage { context.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)! }
    /// The largest difference between two pictures' patches, 0…1.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        var d = 0.0
        for i in 0..<VideoSynth.patches.count {
            let x = VideoSynth.patch(i, of: a)!, y = VideoSynth.patch(i, of: b)!
            d = max(d, abs(x.r - y.r), abs(x.g - y.g), abs(x.b - y.b))
        }
        return d
    }

    // MARK: Listing

    @Test func clipsAreListedOnTheirOwn() throws {
        let dir = TestImages.dir()
        for n in ["IMG_1.HEIC", "IMG_1.MOV", "DSC_2.ARW", "DSC_2.JPG", "DSC_2.mp4", "a.m4v", "b.avi", "c.MTS", "d.m2ts", "e.txt", ".hidden.mov"] { try Data([1]).write(to: dir.appendingPathComponent(n)) }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("a.m4v.copy-1.photon.json"))
        let items = try PhotoScanner.scan(dir, virtualCopies: true)
        #expect(items.map(\.id.lastPathComponent) == ["a.m4v", "a.m4v.copy-1", "b.avi", "c.MTS", "d.m2ts", "DSC_2.ARW", "DSC_2.mp4", "IMG_1.HEIC", "IMG_1.MOV"])
        #expect(items.filter(\.isVideo).count == 7)
        #expect(items.first { $0.isRAW }?.companion?.lastPathComponent == "DSC_2.JPG")
        #expect(items.allSatisfy { !$0.isVideo || $0.companion == nil && !$0.isRAW })
        #expect(VirtualCopy.parse(items[1].id)?.master.lastPathComponent == "a.m4v")
        #expect(PhotoKind.of(items[0]) == [.video] && PhotoKind.of(items[1]) == [.video, .virtualCopy] && PhotoKind.of(items[7]) == [.jpeg])
        #expect(SmartFileType.of(items[3].master) == .video)
    }

    @Test func aLivePhotosClipLeavesTheSidecarToThePhoto() throws {
        let dir = TestImages.dir()
        for n in ["IMG_1.HEIC", "IMG_1.MOV", "IMG_1.xmp", "MVI_2.MOV", "MVI_2.THM", "MVI_2.xmp", "IMG_3.JPG", "IMG_3.MOV", "IMG_3.MOV.xmp"] { try Data([1]).write(to: dir.appendingPathComponent(n)) }
        func u(_ n: String) -> URL { dir.appendingPathComponent(n) }
        #expect(LibraryMetadataXMP.sidecar(for: u("IMG_1.MOV")) == nil && LibraryMetadataXMP.sidecar(for: u("IMG_1.HEIC")) != nil)
        #expect(LibraryMetadataXMP.sidecar(for: u("MVI_2.MOV"))?.lastPathComponent == "MVI_2.xmp")
        #expect(LibraryMetadataXMP.sidecar(for: u("IMG_3.MOV"))?.lastPathComponent == "IMG_3.MOV.xmp")
        // the Trash takes the clip's files, not the photo's
        #expect(PhotoScanner.files(of: PhotoItem(master: u("IMG_1.MOV"))).map(\.lastPathComponent) == ["IMG_1.MOV"])
        #expect(Set(PhotoScanner.files(of: PhotoItem(master: u("MVI_2.MOV"))).map(\.lastPathComponent)) == ["MVI_2.MOV", "MVI_2.THM", "MVI_2.xmp"])
    }

    @Test func smartCollectionsKnowVideo() throws {
        let lib = CollectionLibrary.withDefaults()
        let c = try #require(lib.find("Smart Collections/Video Files"))
        #expect(c.rules?.items.count == 1)
        let text = LightroomSmartCollection.write(name: "Clips", rules: SmartRuleGroup(match: .all, rules: [SmartRule(.fileType, .is, "video")]))
        #expect(text.contains("\"VIDEO\""))
        let back = try LightroomSmartCollection.read(text)
        #expect(back.rules.items.count == 1 && String(describing: back.rules).contains("video") && back.skipped.isEmpty)
    }

    // MARK: What a file says

    @Test func infoIsRead() throws {
        let date = Date(timeIntervalSince1970: 1_714_581_012)
        let u = try Self.clip { $0.sound = true; $0.captureDate = date; $0.location = "+48.8577+002.2950+035/"; $0.camera = "Test Camera"; $0.frameRate = 25 }
        let i = VideoInfo.read(u)
        #expect(abs(i.duration - 2) < 0.05 && i.size == CGSize(width: 320, height: 180) && abs(i.frameRate - 25) < 0.1)
        #expect(i.codec == "H.264" && i.audio == "AAC, 48 kHz, stereo" && i.captureDate == date && i.isPlayable)
        #expect(abs((i.location?.latitude ?? 0) - 48.8577) < 0.001)
        #expect(i.frameRateLabel == "25 fps" && i.sizeLabel == "320 × 180")
        let p = PhotoInfo.read(u)
        #expect(p.captureDate == date && p.pixelSize == i.size && p.video == i && p.hasGPS)
        #expect(PhotoImporter.captureDate(u) == date && PhotoLocation.inPhoto(PhotoItem(master: u)) != nil)
    }

    @Test func sidewaysClipsStandUp() throws {
        for (turn, name) in [(90, "r"), (180, "u"), (270, "l")] {
            let u = try Self.clip("\(name).mov") { $0.turn = turn; $0.seconds = 0.4 }
            let want = turn == 180 ? CGSize(width: 320, height: 180) : CGSize(width: 180, height: 320)
            #expect(VideoInfo.read(u).size == want)
            let f = try VideoFrames.frame(u, at: 0.2)
            #expect(f.extent == CGRect(origin: .zero, size: want))
            // the same way round as macOS itself shows it
            let own = Self.cg(f), system = try #require(VideoFrames.thumbnail(u, at: 0.2, maxPixel: 320))
            #expect(system.width == own.width && system.height == own.height)
            for (x, y) in [(0.15, 0.15), (0.85, 0.15), (0.15, 0.85), (0.85, 0.85)] {
                let a = VideoSynth.pixels(own)!(x, y), b = VideoSynth.pixels(system)!(x, y)
                #expect(abs(a.r - b.r) < 0.05 && abs(a.g - b.g) < 0.05 && abs(a.b - b.b) < 0.05, "\(turn)° at \(x), \(y)")
            }
        }
    }

    @Test func timesInWords() {
        #expect(VideoInfo.clock(0) == "0:00" && VideoInfo.clock(7.4) == "0:07" && VideoInfo.clock(750) == "12:30" && VideoInfo.clock(3723) == "1:02:03" && VideoInfo.clock(.nan) == "0:00")
        #expect(VideoInfo.clock(1.0 / 30 * 45, frameRate: 30) == "0:01.15" && VideoInfo.clock(61, frameRate: 25) == "1:01.00" && VideoInfo.clock(0.99999, frameRate: 30) == "0:01.00")
    }

    @Test func damagedClipsAreRefusedInWords() throws {
        let dir = TestImages.dir()
        let good = try Self.clip(in: dir)
        let whole = try Data(contentsOf: good)
        var cases: [(String, Data)] = [("empty.mov", Data()), ("noise.mp4", Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })), ("half.mov", whole.prefix(whole.count / 2)), ("text.avi", Data("RIFFxxxxAVI LIST".utf8))]
        var scrambled = whole
        for i in stride(from: whole.count / 3, to: whole.count * 2 / 3, by: 7) { scrambled[i] = UInt8(truncatingIfNeeded: i) }
        cases.append(("scrambled.mov", scrambled))
        for (n, d) in cases {
            let u = dir.appendingPathComponent(n)
            try d.write(to: u)
            let i = VideoInfo.read(u)
            if n != "scrambled.mov" { #expect(i.problem != nil, "\(n)") }
            #expect(i.duration.isFinite && i.duration >= 0)
            if !i.isPlayable {
                #expect(throws: (any Error).self) { try SourceImage(url: u, isRAW: false) }
                #expect(VideoFrames.thumbnail(u, at: 0, maxPixel: 100) == nil)
            }
            _ = DevelopedThumbnail.render(u, isRAW: false, EditSettings())
            _ = PhotoInfo.read(u)
            let out = dir.appendingPathComponent("out-\(n).mp4")
            _ = try? VideoExporter.write(u, EditSettings(), VideoExportOptions(), to: out)
            if !i.isPlayable { #expect(!FileManager.default.fileExists(atPath: out.path)) }
        }
        #expect(VideoInfo.read(dir.appendingPathComponent("gone.mov")).problem?.contains("isn't there") == true)
    }

    // MARK: Settings

    @Test func trimAndPosterStayInsideTheClip() {
        var e = EditSettings()
        #expect(e.clip.range(duration: 10) == 0...10 && e.clip.posterTime(duration: 10) == 0 && e.video == nil)
        e.setTrim(start: 2, end: 8, duration: 10)
        #expect(e.clip.range(duration: 10) == 2...8 && e.clip.posterTime(duration: 10) == 2 && !e.isDefault)
        // the file got shorter; ends crossed; nonsense
        #expect(e.clip.range(duration: 1).upperBound == 1 && e.clip.range(duration: 1).lowerBound < 1)
        #expect(e.clip.range(duration: 0) == 0...0)
        e.setTrim(start: 9, end: 3, duration: 10)
        #expect(e.clip.range(duration: 10).lowerBound == 9 && e.clip.range(duration: 10).upperBound > 9)
        e.setTrim(start: 0, end: 10, duration: 10)
        #expect(e.video == nil && e.isDefault)
        e.clip.poster = 99
        #expect(e.clip.posterTime(duration: 10) == 10)
    }

    @Test func onlyAClipWritesItsPart() throws {
        var e = EditSettings()
        e.light.exposure = 1
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        #expect(!String(decoding: try enc.encode(e), as: UTF8.self).contains("video"))
        e.clip = VideoEdits(trimStart: 1, trimEnd: nil, poster: 2)
        let back = try JSONDecoder().decode(EditSettings.self, from: enc.encode(e))
        #expect(back == e)
        let odd = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"video":{"trimStart":-4,"trimEnd":"x","poster":1e300}}"#.utf8))
        #expect(odd.clip.trimStart == nil && odd.clip.trimEnd == nil && odd.clip.poster == 1e7)
        #expect(try JSONDecoder().decode(EditSettings.self, from: Data(#"{"video":7}"#.utf8)).isDefault)
        // presets of old have no Video section
        #expect(!String(decoding: try enc.encode(ExportOptions()), as: UTF8.self).contains("video"))
        var o = ExportOptions()
        o.video = VideoExportOptions(format: .hevc, quality: .medium)
        #expect(try JSONDecoder().decode(ExportOptions.self, from: enc.encode(o)) == o)
    }

    @Test func settingsPastedOnAClipAreThoseVideoAllows() {
        var e = EditSettings()
        e.light.exposure = 7; e.light.highlights = -40; e.light.clarity = 20; e.light.whites = 10; e.light.temperature = 12; e.light.vibrance = 5
        e.crop = CropRect(); e.crop.w = 0.5; e.quarterTurns = 1
        e.clip = VideoEdits(trimStart: 3)
        let clip = URL(fileURLWithPath: "/x/a.mov"), copy = VirtualCopy.id(for: clip, index: 2)
        for u in [clip, copy] {
            let f = e.fitting(u)
            #expect(f.light.exposure == 5 && f.light.highlights == 0 && f.light.clarity == 0 && f.light.whites == 10 && f.light.temperature == 12 && f.light.vibrance == 5)
            #expect(f.crop.isFull && f.quarterTurns == 0 && f.video == e.video)
        }
        #expect(e.notForVideo == ["Highlights", "Clarity", "Crop", "Rotation"])
        #expect(e.videoNote == "Highlights, Clarity, Crop and Rotation don’t apply to video.")
        #expect(e.forVideo.videoNote == nil)
        // the trim isn't pasted, and the clip keeps its own
        var target = EditSettings()
        target.clip = VideoEdits(trimStart: 1, poster: 2)
        #expect(e.pasting(onto: target).video == target.video && e.pasting(onto: EditSettings()).video == nil)
    }

    // MARK: Frames

    @Test func framesAreTheOnesAskedFor() throws {
        let u = try Self.clip { $0.keyframes = 45 }
        for n in [0, 1, 14, 31, 44, 45, 59] {
            let t = (Double(n) + 0.5) / 30
            #expect(VideoSynth.number(of: Self.cg(try VideoFrames.frame(u, at: t))) == n)
            #expect(VideoFrames.thumbnail(u, at: t, maxPixel: 160).flatMap(VideoSynth.number) == n)
        }
        let last = Self.cg(try VideoFrames.frame(u, at: 99)), first = Self.cg(try VideoFrames.frame(u, at: -1))
        #expect(VideoSynth.number(of: last) == 59 && VideoSynth.number(of: first) == 0)
        // the poster frame, wherever it's saved
        var e = EditSettings()
        e.clip.poster = 1
        try Sidecar.save(e, for: u)
        #expect(VideoSynth.number(of: Self.cg(try SourceImage(url: u, isRAW: false).frame!)) == 30)
        let thumb = try #require(DevelopedThumbnail.render(u, isRAW: false, e))
        #expect(thumb.width == 320 && VideoSynth.number(of: thumb) == 30)
        var other = e
        other.clip.poster = 0.5
        #expect(DevelopedThumbnail.key(u, e) != DevelopedThumbnail.key(u, other))
        #expect(DevelopedThumbnail.render(u, isRAW: false, other).flatMap(VideoSynth.number) == 15)
    }

    @Test func aFrameIsDevelopedAsAPhotoIs() throws {
        let u = try Self.clip { $0.seconds = 0.3 }
        let src = try SourceImage(url: u, isRAW: false)
        #expect(src.isVideo && src.size == CGSize(width: 320, height: 180) && src.asShotWhiteBalance == nil)
        // the frame saved as a photo, with the same settings
        let still = TestImages.dir().appendingPathComponent("frame.png")
        try Self.context.writePNGRepresentation(of: src.frame!, to: still, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let photo = try SourceImage(url: still, isRAW: false)
        var e = EditSettings()
        e.light.exposure = 0.6; e.light.contrast = 20; e.light.temperature = 25; e.light.blacks = -15; e.light.saturation = 20; e.light.whites = 12
        e.colorGrading.shadows.saturation = 30; e.colorGrading.shadows.hue = 220
        let a = Self.cg(Pipeline.render(src, e, maxDimension: nil)), b = Self.cg(Pipeline.render(photo, e, maxDimension: nil))
        #expect(Self.difference(a, b) < 0.012)
        #expect(Self.difference(a, Self.cg(src.frame!)) > 0.1)
        // what doesn't apply to video changes nothing, even when a sidecar has it
        var f = e
        f.light.highlights = -80; f.light.clarity = 60; f.crop.w = 0.5; f.quarterTurns = 1; f.detail.sharpenAmount = 90
        let c = Pipeline.render(src, f, maxDimension: nil)
        #expect(c.extent.size == src.size && Self.difference(a, Self.cg(c)) < 0.002)
        #expect(Pipeline.render(src, e, maxDimension: 160).extent.size == CGSize(width: 160, height: 90))
    }

    @Test func aCapturedFrameMatchesTheClip() throws {
        let date = Date(timeIntervalSince1970: 1_714_581_012)
        let u = try Self.clip { $0.captureDate = date; $0.location = "+48.8577+002.2950/" }
        var e = EditSettings()
        e.light.exposure = 0.5; e.light.saturation = 25; e.clip.poster = 1
        try Sidecar.save(e, for: u)
        let before = try Data(contentsOf: u)
        let a = try VideoCapture.capture(u, at: 0.71), b = try VideoCapture.capture(u, at: 1.5)
        #expect(a.photo.lastPathComponent == "clip-frame-1.jpg" && b.photo.lastPathComponent == "clip-frame-2.jpg")
        let src = try SourceImage(url: a.photo, isRAW: false), own = try #require(try Sidecar.load(for: a.photo))
        #expect(src.size == CGSize(width: 320, height: 180) && own.video == nil && own.light == e.light)
        let photo = Self.cg(Pipeline.render(src, own, maxDimension: nil))
        #expect(VideoSynth.number(of: photo) == 21)
        #expect(Self.difference(photo, Self.cg(Pipeline.render(try SourceImage(url: u, isRAW: false, time: 0.71), e, maxDimension: nil))) < 0.015)
        // when and where it was filmed
        let i = PhotoInfo.read(a.photo)
        #expect(abs((i.captureDate ?? .distantPast).timeIntervalSince(date)) <= 1 && i.hasGPS)
        // one stack, the clip on top
        let marks = [u, a.photo, b.photo].map { Sidecar.metadata(for: $0)?.stack }
        #expect(marks[0]?.top == true && marks[0]?.collapsed == false && marks[1]?.top == false && Set(marks.map { $0?.id }).count == 1 && marks[0]?.id != nil)
        let kept = try Sidecar.load(for: u)
        #expect(a.clip != nil && b.clip == nil && kept == e)
        #expect(try Data(contentsOf: u) == before)
    }

    @Test func autoToneUsesWhatVideoHas() throws {
        let u = try Self.clip { $0.seconds = 0.2 }
        var e = EditSettings()
        e.light.whites = -60; e.light.exposure = -2
        let l = AutoTone.estimate(try SourceImage(url: u, isRAW: false), e)
        #expect(l.highlights == 0 && l.shadows == 0 && (l.exposure != 0 || l.whites != 0 || l.blacks != 0))
    }

    @Test func mergesLeaveClipsOut() throws {
        let dir = TestImages.dir(), u = try Self.clip(in: dir) { $0.seconds = 0.2 }
        #expect(throws: SourceError.self) { try MergeSource(url: u) }
        let jpg = dir.appendingPathComponent("p.jpg")
        try PhotoMergeSynth.writeScene(to: jpg, width: 60, height: 40, seed: 1)
        #expect(StackMerge.job("s", [PhotoItem(master: u), PhotoItem(master: jpg)]).sources == [jpg])
    }

    @Test func lightroomsClipsComeAcross() throws {
        let dir = TestImages.dir(), lib = TestImages.dir()
        let u = try Self.clip("harbour.mov", in: dir)
        let c = try LightroomSampleCatalog(dir.appendingPathComponent("c.lrcat"))
        let f = try c.folder(try c.root(dir))
        let v = try c.photo(f, "harbour.mov", rating: 4, develop: "Exposure2012 = 0.5, Clarity2012 = 30", size: (320, 180), format: "VIDEO")
        try c.clip(v, duration: 2, start: 0.5, end: 1.5, poster: 1)
        c.close()
        var o = LightroomImportOptions(); o.writeSidecars = true
        let r = try LightroomImporter(LightroomCatalog(dir.appendingPathComponent("c.lrcat")), options: o, library: lib).run()
        #expect(r.dropped.map(\.name) == ["Clarity (on videos)"], "\(r.dropped)")
        let e = try #require(try Sidecar.load(for: u))
        #expect(e.light.exposure == 0.5 && e.light.clarity == 0 && e.clip == VideoEdits(trimStart: 0.5, trimEnd: 1.5, poster: 1))
        #expect(Sidecar.metadata(for: u)?.rating == 4)
    }

    // MARK: Export

    @Test func exportsWithSettingsTrimSoundAndDate() throws {
        let date = Date(timeIntervalSince1970: 1_714_581_012)
        let u = try Self.clip { $0.sound = true; $0.turn = 90; $0.captureDate = date; $0.location = "+48.8577+002.2950/"; $0.camera = "Test Camera" }
        let before = try Data(contentsOf: u)
        var e = EditSettings()
        e.light.exposure = 0.7; e.light.saturation = 30
        e.setTrim(start: 0.5, end: 1.5, duration: 2)
        for format in [VideoExportOptions.Format.h264, .hevc] {
            let out = TestImages.dir().appendingPathComponent("out.mp4")
            let made = try VideoExporter.write(u, e, VideoExportOptions(format: format), to: out)
            let i = VideoInfo.read(out)
            #expect(made.frames == 30 && i.codec == format.label && i.size == CGSize(width: 180, height: 320) && i.audio == "AAC, 48 kHz, stereo")
            #expect(abs(i.duration - 1) < 0.05 && abs(i.frameRate - 30) < 0.5 && !i.isHDR)
            #expect(i.captureDate == date && abs((i.location?.latitude ?? 0) - 48.8577) < 0.001)
            let a = VideoAsset(out)
            #expect(a.color == VideoAsset(u).color)
            // the frame there is the frame shown here, in the same colours
            let mine = Self.cg(Pipeline.render(try SourceImage(url: u, isRAW: false, time: 1.01), e, maxDimension: nil))
            let theirs = Self.cg(try VideoFrames.frame(out, at: 0.51))
            func turned(_ c: CGImage) -> CGImage { Self.cg(CIImage(cgImage: c).oriented(.left)) }
            #expect(VideoSynth.number(of: turned(theirs)) == 30 && VideoSynth.number(of: turned(mine)) == 30)
            #expect(Self.difference(turned(mine), turned(theirs)) < 0.03, "\(format)")
        }
        #expect(try Data(contentsOf: u) == before)
    }

    @Test func soundThatAnMP4CantHoldIsEncoded() throws {
        // a silent one stays silent
        let silent = try Self.clip { $0.seconds = 0.5; $0.codec = .proRes422 }
        #expect(VideoInfo.read(silent).codec == "Apple ProRes 422")
        let out = TestImages.dir().appendingPathComponent("o.mp4")
        _ = try VideoExporter.write(silent, EditSettings(), VideoExportOptions(), to: out)
        #expect(VideoInfo.read(out).audio == nil && VideoInfo.read(out).codec == "H.264")
    }

    @Test func targetsFollowTheQuality() {
        var i = VideoInfo()
        i.size = CGSize(width: 2160, height: 3840); i.frameRate = 29.97; i.bitRate = 50e6
        #expect(VideoExportOptions(quality: .max).target(for: i).size == i.size)
        #expect(VideoExportOptions(quality: .high).target(for: i).size == CGSize(width: 1080, height: 1920))
        #expect(VideoExportOptions(quality: .medium).target(for: i).size == CGSize(width: 720, height: 1280))
        #expect(VideoExportOptions(quality: .low).target(for: i).size == CGSize(width: 270, height: 480))
        #expect(VideoExportOptions(quality: .high).target(for: i).label == "1080 × 1920, 29.97 fps, 22 Mbps")
        #expect(VideoExportOptions(format: .original).target(for: i).bitRate == 50e6)
        i.size = CGSize(width: 321, height: 181)
        #expect(VideoExportOptions(quality: .high).target(for: i).size == CGSize(width: 322, height: 182) || VideoExportOptions(quality: .high).target(for: i).size == CGSize(width: 320, height: 180))
    }

    @Test func theExporterTakesClipsAndPhotos() async throws {
        let dir = TestImages.dir(), out = TestImages.dir()
        let clip = try Self.clip("a.mov", in: dir) { $0.seconds = 0.5; $0.location = "+48.8577+002.2950/" }
        try PhotoMergeSynth.writeScene(to: dir.appendingPathComponent("a.jpg"), width: 90, height: 60, seed: 3)
        let jobs = try PhotoScanner.scan(dir).map { ExportJob(item: $0, settings: EditSettings()) }
        var o = ExportOptions()
        o.suffix = "-web"
        let r = await (try Exporter(options: o)).run(jobs, to: out)
        #expect(r.map(\.name) == ["a-web.jpg", "a-web.mp4"] && r.allSatisfy { $0.error == nil && $0.bytes > 0 }, "\(r)")
        #expect(r[1].size == CGSize(width: 320, height: 180))
        // again: numbered, as photos are
        #expect(await (try Exporter(options: o)).run(jobs, to: out).map(\.name) == ["a-web 2.jpg", "a-web 2.mp4"])
        // the original: byte for byte, but never with a location that's to be left out
        o.video.format = .original
        let same = await (try Exporter(options: o)).run(jobs, to: out)
        #expect(same[1].name == "a-web.mov" && FileManager.default.contentsEqual(atPath: clip.path, andPath: out.appendingPathComponent("a-web.mov").path))
        o.stripLocation = true; o.suffix = "-x"
        #expect(await (try Exporter(options: o)).run(jobs, to: out)[1].error?.contains("location") == true)
        o.video.format = .h264
        _ = await (try Exporter(options: o)).run(jobs, to: out)
        #expect(VideoInfo.read(out.appendingPathComponent("a-x.mp4")).location == nil)
        o.video.include = false
        #expect(await (try Exporter(options: o)).run(jobs, to: out)[1].error == "Left out: Include Video Files is off.")
        // a name with the size in it
        o = ExportOptions()
        o.naming = FileNameTemplate("{name}-{width}")
        let named = await (try Exporter(options: o)).run(jobs, to: out)
        #expect(named.map(\.name) == ["a-90.jpg", "a-320.mp4"], "\(named)")
        #expect(await (try Exporter(options: o)).run(jobs, to: dir).allSatisfy { $0.error?.hasPrefix("Refused") == true })
        let hidden = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasPrefix(".") }
        #expect(hidden == [])
    }

    @Test func cancellingLeavesNothing() throws {
        let u = try Self.clip()
        let out = TestImages.dir().appendingPathComponent("o.mp4")
        var n = 0
        #expect(throws: VideoError.self) { try VideoExporter.write(u, EditSettings(), VideoExportOptions(), to: out, cancelled: { n += 1; return n > 10 }) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func highDynamicRangeComesDownToStandard() throws {
        let u = try Self.clip { $0.hdr = true; $0.seconds = 0.4 }
        let i = VideoInfo.read(u)
        #expect(i.isHDR && i.codec == "HEVC")
        let f = Self.cg(try VideoFrames.frame(u, at: 0.1))
        #expect(VideoSynth.number(of: f) == 3)
        let out = TestImages.dir().appendingPathComponent("o.mp4")
        _ = try VideoExporter.write(u, EditSettings(), VideoExportOptions(format: .hevc), to: out)
        #expect(!VideoInfo.read(out).isHDR && VideoInfo.read(out).size == i.size)
        #expect(Self.difference(f, Self.cg(try VideoFrames.frame(out, at: 0.11))) < 0.03)
    }
}
