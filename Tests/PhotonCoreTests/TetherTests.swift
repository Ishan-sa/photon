import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Pictures made for these tests: a JPEG, and a TIFF called .ARW for the RAW beside it.
enum TetherShots {
    static func picture(_ name: String, shade: UInt8 = 120, w: Int = 64, h: Int = 48) -> Data { FakeCamera.picture(name, shade: shade, width: w, height: h) }

    static func folder() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-tether-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") && !$0.hasSuffix(Sidecar.suffix) }.sorted()
    }
}

@MainActor @Suite(.serialized) struct TetherTests {
    private let root = TetherShots.folder()

    private func options(_ pattern: String = "{name}", start: Int = 1, shots: Bool = false) -> ArrivalOptions {
        var o = ArrivalOptions(destination: root, session: "Studio")
        o.naming = FileNameTemplate(pattern, start: start)
        o.segmentByShots = shots
        if shots { o.shot = "Front" }
        return o
    }
    private var session: URL { root.appendingPathComponent("Studio") }

    private func started(_ camera: FakeCamera, _ o: ArrivalOptions, _ recipe: ArrivalRecipe = ArrivalRecipe()) async -> TetherSession {
        let s = TetherSession(camera: camera, options: o, recipe: recipe)
        s.retryDelay = 0.01
        s.start()
        await s.settle()
        return s
    }

    @Test func aFrameArrivesInTheSessionFolder() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options("{folder}-{seq:3}", start: 7))
        #expect(s.state == .ready)
        try await s.takePicture()
        await s.settle()
        #expect(TetherShots.names(session) == ["Studio-007.JPG"])
        #expect(s.arrived.count == 1 && s.problems.isEmpty)
        #expect(cam.card.count == 1, "the camera keeps its own")
        let hidden = try FileManager.default.contentsOfDirectory(atPath: session.path).filter { $0.hasPrefix(".") }
        await s.end()
        #expect(hidden.count <= 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.path).filter { $0.hasPrefix(".") }.isEmpty, "nothing temporary is left behind")
    }

    @Test func whatWasOnTheCardAlreadyStaysThere() async throws {
        let cam = FakeCamera()
        cam.put("DSC00001.JPG", TetherShots.picture("a.jpg"))
        let s = await started(cam, options())
        #expect(s.leftOnCard == 1)
        #expect(TetherShots.names(session).isEmpty)
        cam.press([("DSC00002.JPG", TetherShots.picture("b.jpg"))])
        await s.settle()
        #expect(TetherShots.names(session) == ["DSC00002.JPG"])
    }

    @Test func aRawAndItsJPEGAreOneFrame() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options("Shoot-{seq:2}"))
        cam.press([("DSC00001.JPG", TetherShots.picture("a.jpg")), ("DSC00001.ARW", TetherShots.picture("a.arw"))])
        cam.press([("DSC00002.ARW", TetherShots.picture("b.arw")), ("DSC00002.JPG", TetherShots.picture("b.jpg"))])
        await s.settle()
        #expect(TetherShots.names(session) == ["Shoot-01.ARW", "Shoot-01.JPG", "Shoot-02.ARW", "Shoot-02.JPG"])
        let items = try PhotoScanner.scan(session, separateJPEGs: false)
        #expect(items.count == 2 && items.allSatisfy { $0.companion != nil })
        #expect(s.frames == 2)
    }

    @Test func aNameSentTwiceNeverReplacesTheFirst() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        let first = TetherShots.picture("a.jpg", shade: 40), second = TetherShots.picture("a.jpg", shade: 220)
        cam.press([("DSC00001.JPG", first)])
        await s.settle()
        cam.press([("DSC00001.JPG", second)])
        await s.settle()
        #expect(TetherShots.names(session) == ["DSC00001-2.JPG", "DSC00001.JPG"])
        #expect(try Data(contentsOf: session.appendingPathComponent("DSC00001.JPG")) == first)
        #expect(try Data(contentsOf: session.appendingPathComponent("DSC00001-2.JPG")) == second)
    }

    @Test func theSequenceGoesPastFilesAlreadyThere() async throws {
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: session.appendingPathComponent("Studio-001.tif"))
        let cam = FakeCamera()
        let s = await started(cam, options("{folder}-{seq:3}"))
        try await s.takePicture()
        await s.settle()
        #expect(TetherShots.names(session) == ["Studio-001.tif", "Studio-002.JPG"])
        #expect(try Data(contentsOf: session.appendingPathComponent("Studio-001.tif")) == Data("mine".utf8))
    }

    @Test func aCablePulledMidwayLosesNothingAndSaysSo() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        let a = TetherShots.picture("a.jpg", shade: 30, w: 400, h: 300), b = TetherShots.picture("b.jpg", shade: 90)
        cam.pullCable(afterBytes: 500)
        cam.press([("DSC00001.JPG", a), ("DSC00002.JPG", b)])
        await s.settle()
        #expect(s.state == .lost)
        #expect(TetherShots.names(session).filter { $0.hasSuffix(".JPG") }.isEmpty, "half a file is never put among the photos")
        #expect(s.missing.map(\.name) == ["DSC00001.JPG", "DSC00002.JPG"])
        #expect(s.missingWords?.contains("DSC00001.JPG") == true && s.missingWords?.contains("DSC00002.JPG") == true)
        // a frame taken while the cable was out
        cam.put("DSC00003.JPG", TetherShots.picture("c.jpg", shade: 200))
        s.reconnect(cam.replugged())
        await s.settle()
        #expect(s.state == .ready && s.missing.isEmpty && s.missingWords == nil)
        #expect(TetherShots.names(session) == ["DSC00001.JPG", "DSC00002.JPG", "DSC00003.JPG"])
        #expect(try Data(contentsOf: session.appendingPathComponent("DSC00001.JPG")) == a)
    }

    @Test func anotherCardAfterThePullIsNotCopiedWhole() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        cam.press([("DSC00009.JPG", TetherShots.picture("a.jpg"))])
        await s.settle()
        cam.pullCable()
        await s.settle()
        let other = cam.replugged(emptyCard: true)
        other.put("OLD00001.JPG", TetherShots.picture("o.jpg"), date: Date(timeIntervalSinceNow: -86400 * 30))
        s.reconnect(other)
        await s.settle()
        #expect(TetherShots.names(session) == ["DSC00009.JPG"])
        #expect(s.leftOnCard == 1)
    }

    @Test func aPartThatNeverCameWholeIsKeptAside() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        cam.pullCable(afterBytes: 500)
        cam.press([("DSC00001.JPG", TetherShots.picture("a.jpg", w: 400, h: 300))])
        await s.settle()
        let summary = await s.end()
        #expect(summary.missing == ["DSC00001.JPG"])
        #expect(TetherShots.names(session) == [ArrivalDesk.asideName])
        #expect(TetherShots.names(session.appendingPathComponent(ArrivalDesk.asideName)) == ["DSC00001.JPG"])
    }

    @Test func aDamagedFileIsAskedForAgainThenKeptAside() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        cam.press([("DSC00001.JPG", Data(repeating: 7, count: 4000))])
        await s.settle()
        #expect(cam.downloads == 2)
        #expect(s.problems.count == 1 && s.problems[0].words.contains("DSC00001.JPG"))
        #expect(TetherShots.names(session.appendingPathComponent(ArrivalDesk.asideName)) == ["DSC00001.JPG"])
        cam.press([("DSC00002.JPG", TetherShots.picture("b.jpg"))])
        await s.settle()
        #expect(TetherShots.names(session).contains("DSC00002.JPG"), "the next frame comes as usual")
    }

    @Test func aGarbledTransferIsPutRightByAskingAgain() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        cam.garbleNext = 1
        let a = TetherShots.picture("a.jpg")
        cam.press([("DSC00001.JPG", a)])
        await s.settle()
        #expect(s.problems.isEmpty)
        #expect(try Data(contentsOf: session.appendingPathComponent("DSC00001.JPG")) == a)
    }

    @Test func shotsGetTheirOwnFolders() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options("{name}", shots: true))
        try await s.takePicture(); await s.settle()
        s.newShot("Side / back")
        try await s.takePicture(); await s.settle()
        #expect(TetherShots.names(session.appendingPathComponent("Front")).count == 1)
        #expect(TetherShots.names(session).count == 2)
        #expect(TetherShots.names(session).allSatisfy { !$0.contains("/") })
    }

    @Test func marksAndLookAreOnThePhotoWhenItLands() async throws {
        let cam = FakeCamera()
        var r = ArrivalRecipe()
        r.keywords = ["studio", "autumn"]
        r.texts = PhotoTexts(creator: "Sample Name", copyright: "© Sample")
        r.develop = Preset.builtIns.first { $0.name == "Punchy" }
        let s = await started(cam, options(), r)
        var seen: LibraryMetadata?
        s.onArrived = { if $0.isNewFrame { seen = Sidecar.metadata(for: $0.url) } }
        cam.press([("DSC00001.ARW", TetherShots.picture("a.arw")), ("DSC00001.JPG", TetherShots.picture("a.jpg"))])
        await s.settle()
        let raw = session.appendingPathComponent("DSC00001.ARW")
        #expect(seen != nil)
        #expect(Sidecar.metadata(for: raw)?.keywords == ["studio", "autumn"])
        #expect(Sidecar.metadata(for: raw)?.texts.copyright == "© Sample")
        #expect(Sidecar.peek(for: raw) == r.develop!.apply(to: EditSettings()).fitting(raw))
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: session.appendingPathComponent("DSC00001.JPG")).path), "the pair's marks are the RAW's")
    }

    @Test func aRatingGivenToTheJPEGGoesToItsRaw() async throws {
        let cam = FakeCamera()
        let s = await started(cam, options())
        cam.press([("DSC00001.JPG", TetherShots.picture("a.jpg"))]); await s.settle()
        let jpg = session.appendingPathComponent("DSC00001.JPG"), raw = session.appendingPathComponent("DSC00001.ARW")
        try Sidecar.saveMetadata(LibraryMetadata(rating: 4), for: jpg)
        cam.press([("DSC00001.ARW", TetherShots.picture("a.arw"))]); await s.settle()
        #expect(Sidecar.metadata(for: raw)?.rating == 4)
    }

    @Test func aCameraThatCantBeTriggeredSaysSo() async throws {
        let cam = FakeCamera(canTrigger: false)
        let s = await started(cam, options())
        #expect(!s.canTrigger)
        await #expect(throws: TetherFailure.self) { try await s.takePicture() }
        cam.press([("DSC00001.JPG", TetherShots.picture("a.jpg"))]); await s.settle()
        #expect(TetherShots.names(session) == ["DSC00001.JPG"], "its own shutter still brings the photo")
    }

    @Test func settingsAreOnlyWhatTheCameraSays() async throws {
        let cam = FakeCamera()
        cam.settings = TetherSettings(shutter: "1/125", iso: "400")
        let s = await started(cam, options())
        #expect(s.settings.shutter == "1/125" && s.settings.aperture == nil && s.settings.whiteBalance == nil)
        cam.change(TetherSettings(shutter: "1/60", aperture: "f/8", iso: "400"))
        #expect(s.settings.aperture == "f/8")
    }

    @Test func wholeFilesLeftByACrashAreFiledNextTime() async throws {
        let dir = session.appendingPathComponent(ArrivalDesk.stagingPrefix + "999999-X", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = TetherShots.picture("a.jpg")
        try a.write(to: dir.appendingPathComponent("\(a.count)_DSC00005.JPG"))
        try a.prefix(300).write(to: dir.appendingPathComponent("\(a.count)_DSC00006.JPG"))
        let s = await started(FakeCamera(), options())
        #expect(TetherShots.names(session) == ["DSC00005.JPG", ArrivalDesk.asideName])
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(s.arrived.count == 1 && s.problems.count == 1)
    }

    @Test func theRealBrowserIsRefusedInATest() {
        #expect(TetherHardware.refusal != nil)
        let source = TetherHardware.source()
        #expect(throws: TetherFailure.self) { try source.start() }
        #expect(source.cameras.isEmpty)
    }
}

@Suite struct TetherPTPTests {
    private func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8)] }
    private func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * UInt32($0)) & 255) } }

    @Test func aCommandIsAContainer() {
        let d = PTP.command(PTP.getDevicePropValue, 0x500D)
        #expect([UInt8](d) == u32(16) + u16(1) + u16(0x1015) + u32(0) + u32(0x500D))
    }

    @Test func whichPropertiesTheCameraHas() {
        var d: [UInt8] = u16(100) + u32(6) + u16(100) + [2, 65, 0, 0, 0] + u16(0)
        d += u32(2) + u16(0x1001) + u16(0x1015)         // operations
        d += u32(1) + u16(0x4006)                       // events
        d += u32(3) + u16(0x5007) + u16(0x500D) + u16(0xD200)
        #expect(PTP.deviceInfo(Data(d))?.properties == [0x5007, 0x500D, 0xD200])
        #expect(PTP.deviceInfo(Data(d))?.operations == [0x1001, 0x1015])
        #expect(PTP.deviceInfo(Data(d.prefix(20))) == nil)
        #expect(PTP.deviceInfo(Data()) == nil)
    }

    @Test func whatTheValuesSay() {
        #expect(PTP.words(0x5007, Data(u16(280))) == "f/2.8")
        #expect(PTP.words(0x5007, Data(u16(1100))) == "f/11")
        #expect(PTP.words(0x500D, Data(u32(80))) == "1/125")
        #expect(PTP.words(0x500D, Data(u32(5000))) == "0.5 s")
        #expect(PTP.words(0x500D, Data(u32(20000))) == "2 s")
        #expect(PTP.words(0x500D, Data(u32(1))) == nil, "too coarse to tell 1/8000 from 1/6400")
        #expect(PTP.words(0x500F, Data(u16(400))) == "400")
        #expect(PTP.words(0x500F, Data(u16(0xFFFF))) == "Auto")
        #expect(PTP.words(0x5005, Data(u16(4))) == "Daylight")
        #expect(PTP.words(0x5005, Data(u16(0x8011))) == nil, "a maker's own value isn't guessed at")
        #expect(PTP.words(0x5007, Data([1])) == nil)
    }

    @Test func theAnswerIsFoundWhicheverWayRoundItComes() {
        let ok = Data(u32(12) + u16(3) + u16(0x2001) + u32(9)), no = Data(u32(12) + u16(3) + u16(0x2002) + u32(9))
        let value = Data(u16(280)), packed = Data(u32(14) + u16(2) + u16(0x1015) + u32(9) + u16(280))
        #expect(PTP.answer(value, ok) == value)
        #expect(PTP.answer(ok, value) == value)
        #expect(PTP.answer(packed, ok) == value)
        #expect(PTP.answer(value, no) == nil)
    }
}

@Suite struct FileWholenessTests {
    @Test func aCutFileIsNoticed() throws {
        let dir = TetherShots.folder()
        for name in ["a.jpg", "a.arw", "a.png"] {
            let d = TetherShots.picture(name, w: name == "a.arw" ? 120 : 300, h: name == "a.arw" ? 90 : 200), u        // (ImageIO asks more of a big .arw)
            = dir.appendingPathComponent(name)
            try d.write(to: u)
            #expect(FileWholeness.problem(u) == nil, "\(name)")
            try d.prefix(d.count * 2 / 3).write(to: u)
            #expect(FileWholeness.problem(u) != nil, "\(name) cut short")
        }
        let junk = dir.appendingPathComponent("b.jpg")
        try Data(repeating: 9, count: 900).write(to: junk)
        #expect(FileWholeness.problem(junk) != nil)
        try Data().write(to: junk)
        #expect(FileWholeness.problem(junk) != nil)
    }
}

@Suite struct MetadataPresetTests {
    @Test func theyAreKeptAndReplacedByName() throws {
        let store = MetadataPresetStore(file: TetherShots.folder().appendingPathComponent("Metadata Presets.json"))
        #expect(store.list().isEmpty)
        try store.save(MetadataPreset(name: "Mine", texts: PhotoTexts(copyright: "© A"), keywords: ["a"]))
        try store.save(MetadataPreset(name: "mine", texts: PhotoTexts(copyright: "© B")))
        try store.save(MetadataPreset(name: "Agency", texts: PhotoTexts(creator: "C")))
        #expect(store.list().map(\.name) == ["Agency", "mine"])
        #expect(store.named("MINE")?.texts.copyright == "© B")
        try store.delete("Mine")
        #expect(store.list().map(\.name) == ["Agency"])
        #expect(throws: MetadataPresetStore.Failure.self) { try store.delete("Mine") }
        #expect(throws: MetadataPresetStore.Failure.self) { try store.save(MetadataPreset(name: "  ")) }
    }

    @Test func onAPhotoAndOffAgain() {
        let p = MetadataPreset(name: "Studio", texts: PhotoTexts(creator: "A. Sample", copyright: "© Sample"), keywords: ["Places > Harbour", "boats"])
        var m = LibraryMetadata(); m.rating = 3; m.keywords = ["Boats", "dusk"]; m.texts = PhotoTexts(title: "Mine", copyright: "old")
        #expect(!p.isOn(m, texts: m.texts))
        var q = p; q.keywords = ["Harbour", "boats"]          // as the Keyword List gives them
        let on = LibraryEdit.metadataPreset(q).apply(to: m)
        #expect(on.texts == PhotoTexts(title: "Mine", creator: "A. Sample", copyright: "© Sample") && on.rating == 3)
        #expect(on.keywords == ["Boats", "dusk", "Harbour"], "\(on.keywords)")
        #expect(p.isOn(on, texts: on.texts) && q.isOn(on, texts: on.texts))
        #expect(!MetadataPreset(name: "Empty").isOn(on, texts: on.texts))
        // taken off: only what's still the preset's
        var later = on; later.texts.creator = "Someone else"
        let off = p.off(later)
        #expect(off.keywords == ["dusk"] && off.texts == PhotoTexts(title: "Mine", creator: "Someone else"))
    }

    @Test func applyDuringImport() throws {
        let d = TetherShots.folder()
        let photos = try ["a.jpg", "b.jpg", "c.jpg"].map { n in let u = d.appendingPathComponent(n); try TetherShots.picture(n).write(to: u); return u }
        var mine = EditSettings(); mine.light.contrast = 20
        try Sidecar.save(mine, for: photos[1])                 // edited before
        var had = LibraryMetadata(); had.rating = 4; had.keywords = ["dusk"]
        try Sidecar.saveMetadata(had, for: photos[2])          // only rated
        var look = EditSettings(); look.light.exposure = 0.5
        let preset = Preset(name: "Bright", from: look, groups: Set(PresetGroup.allCases))
        #expect(ArrivalRecipe().isEmpty && ArrivalRecipe().apply(to: photos).isEmpty && Sidecar.peek(for: photos[0]) == nil)
        let r = ArrivalRecipe(texts: PhotoTexts(creator: "A. Sample"), keywords: ["boats"], develop: preset)
        #expect(r.apply(to: photos).isEmpty)
        #expect(photos.map { Sidecar.metadata(for: $0)?.keywords ?? [] } == [["boats"], ["boats"], ["dusk", "boats"]])
        #expect(photos.allSatisfy { Sidecar.metadata(for: $0)?.texts.creator == "A. Sample" } && Sidecar.metadata(for: photos[2])?.rating == 4)
        #expect(photos.map { Sidecar.peek(for: $0)?.light.exposure } == [0.5, 0, 0.5] && Sidecar.peek(for: photos[1])?.light.contrast == 20)
        // one that can't be saved is named, and the others go on
        try Data("{".utf8).write(to: Sidecar.url(for: photos[0]))
        let failed = r.apply(to: photos)
        #expect(failed.map(\.photo) == [photos[0]] && Sidecar.metadata(for: photos[2])?.keywords == ["dusk", "boats"])
    }
}
