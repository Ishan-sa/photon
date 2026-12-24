import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Files from elsewhere (PSD, DNG, .lrsmcol, .photonmesh, .lcp, XMP, sidecars, documents): however
/// broken, they're refused or read as far as they go; they never crash Photon, hang it or take
/// all the memory. Each body runs in a process of its own, so a crash is a failure, not the end of the run.
@Suite(.serialized) struct HostileFileTests {
    // MARK: Known ways to break a reader

    @Test func psdLayerRectangles() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            for r in [PSDFile.Rect(top: Int(Int32.min), left: Int(Int32.min), bottom: Int(Int32.max), right: Int(Int32.max)),
                      PSDFile.Rect(top: 0, left: 0, bottom: 1, right: Int(Int32.max)), PSDFile.Rect(top: 0, left: 0, bottom: 200_000, right: 200_000)] {
                for code in [0, 1, 2, 3] as [UInt8] {
                    var f = PSDFile(width: 4, height: 4, depth: 8, colorMode: 3, channels: 3)
                    var l = PSDLayerRecord()
                    l.rect = r; l.name = "big"
                    l.channels = [0, 1, 2].map { PSDFile.Channel(id: $0, data: Data([0, code] + [UInt8](repeating: 0x78, count: 64))) }
                    f.layers = [l]
                    HostileFiles.psd(f.write())
                }
            }
        }
    }

    @Test func psdDescriptorsNestedWithoutEnd() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            var b = PSDBytes()
            b.u32(16); b.u32(0); b.u32(0); b.key("null"); b.u32(1); b.u32(0); b.key("a   ")
            for _ in 0..<200_000 { b.key("VlLs"); b.u32(1) }
            #expect(throws: (any Error).self) { _ = try PSDDescriptor.read(block: b.data) }
        }
    }

    @Test func psdPatternSizes() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            var p = PSDBytes()
            p.u32(1); p.u32(3); p.u16(1); p.u16(1); p.unicode("p"); p.u8(1); p.u8(65); p.u32(3); p.u32(0)
            p.u32(0); p.u32(0); p.u32(0xFFFF_FFFF); p.u32(0xFFFF_FFFF); p.u32(24); p.zeros(64)
            var b = PSDBytes(); b.u32(UInt32(p.data.count)); b.bytes(p.data)
            #expect(PSDEffects.readPatterns([PSDFile.Block(key: "Patt", data: b.data)]).isEmpty)
        }
    }

    @Test func psdMaskAndArtboardNumbers() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            // a mask section said to be longer than the file
            var r = PSDBytes()
            r.i32(0); r.i32(0); r.i32(1); r.i32(1); r.u16(0); r.key("8BIM"); r.key("norm"); r.u32(0)
            r.u32(8); r.u32(0x7FFF_FFFF); r.u32(0)
            var c = PSDCursor(r.data)
            #expect(throws: (any Error).self) { _ = try PSDLayerRecord.read(&c) }
            // artboards and backgrounds that aren't numbers a canvas can have
            for v in [Double.nan, .infinity, 1e300] {
                let rect = PSDDescriptor("classFloatRect", [("Top ", .double(-v)), ("Left", .double(-v)), ("Btom", .double(v)), ("Rght", .double(v))])
                let d = PSDDescriptor("artboard", [("artboardRect", .object(rect)), ("artboardBackgroundType", .double(v))])
                var rec = PSDLayerRecord()
                rec.blocks = [PSDFile.Block(key: "artb", data: d.blockData)]
                if let a = PSDArtboard.read(rec) { HostileFiles.render(HostileFiles.document(artboard: a)) }
            }
        }
    }

    @Test func smartCollectionFiles() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            for s in ["--[[ never closed", "s = { --[[", "[[", "s = [[", "s = { [", "s = {[[a", "s = { a = 1e999, b = -", "return", "=", "{", ""] {
                HostileFiles.smartCollection(s)
            }
            HostileFiles.smartCollection("s = " + String(repeating: "{", count: 200_000))
            HostileFiles.smartCollection("s = " + String(repeating: "{ value = ", count: 100_000))
        }
    }

    @Test func liquifyMeshThatUnpacksToGigabytes() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm(megabytes: 900)
            let zeros = try (Data(count: 512 << 20) as NSData).compressed(using: .zlib) as Data
            for size in ["\"cols\":4,\"rows\":4,\"width\":10,\"height\":10", "\"cols\":4,\"rows\":4,\"width\":-1e300,\"height\":0", "\"cols\":-5,\"rows\":99999999999"] {
                let j = "{\"format\":\"photon.liquify-mesh\",\"version\":1,\"mesh\":{\(size),\"offsets\":\"\(zeros.base64EncodedString())\",\"freeze\":\"\(zeros.base64EncodedString())\"}}"
                _ = try? LiquifyMeshFile.mesh(from: Data(j.utf8))
            }
        }
    }

    @Test func lensProfileNumbers() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            for v in ["1e300", "-1e300", "nan", "inf", ""] {
                let x = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="r"><rdf:Description xmlns:stCamera="s"><photoshop:CameraProfiles xmlns:photoshop="p"><rdf:Seq><rdf:li>
                <rdf:Description stCamera:Make="A" stCamera:ImageWidth="\(v)" stCamera:ImageLength="\(v)" stCamera:FocalLength="\(v)" stCamera:FocusDistance="\(v)" stCamera:ApertureValue="\(v)" stCamera:SensorFormatFactor="\(v)" stCamera:LensInfo="\(v)/1 \(v)/1 1/1 1/1">
                <stCamera:PerspectiveModel><rdf:Description stCamera:FocalLengthX="\(v)" stCamera:RadialDistortParam1="\(v)"/></stCamera:PerspectiveModel></rdf:Description></rdf:li></rdf:Seq></photoshop:CameraProfiles></rdf:Description></rdf:RDF></x:xmpmeta>
                """
                HostileFiles.lensProfile(Data(x.utf8))
            }
        }
    }

    @Test func dngHeaders() async {
        await #expect(processExitsWith: .success) {
            Watchdog.arm()
            let good = HostileFiles.dngSeed
            let t = LinearDNG.TIFF(good)!
            let raw = t.rawIFD()!
            // each number in the raw image's directory set to the worst values, one at a time
            for tag in raw.keys.sorted() {
                for bad in [0, 1, 0x7FFF_FFFF, 0xFFFF_FFFF] as [UInt32] {
                    for field in [4, 8] {                                       // the count, the value
                        var d = good
                        let entry = HostileFiles.entry(tag, value: t.value(t.ifd0, 330)!, in: good)
                        withUnsafeBytes(of: bad.littleEndian) { d.replaceSubrange((entry + field)..<(entry + field + 4), with: $0) }
                        HostileFiles.dng(d)
                    }
                }
            }
        }
    }

    // MARK: Fuzzing (seeded: PHOTON_FUZZ_SEED, PHOTON_FUZZ_ROUNDS)

    @Test func fuzzPSD() async { await #expect(processExitsWith: .success) { HostileFiles.fuzz("psd", HostileFiles.psdSeeds, HostileFiles.psd) } }
    @Test func fuzzDNG() async { await #expect(processExitsWith: .success) { HostileFiles.fuzz("dng", [HostileFiles.dngSeed], HostileFiles.dng) } }
    @Test func fuzzSmartCollections() async {
        await #expect(processExitsWith: .success) { HostileFiles.fuzz("lrsmcol", [HostileFiles.smartSeed]) { HostileFiles.smartCollection(String(decoding: $0, as: UTF8.self)) } }
    }
    @Test func fuzzMeshes() async {
        await #expect(processExitsWith: .success) { HostileFiles.fuzz("photonmesh", [try! LiquifyMeshFile.data(LiquifyMesh(width: 40, height: 30))]) { _ = try? LiquifyMeshFile.mesh(from: $0) } }
    }
    @Test func fuzzLensProfiles() async { await #expect(processExitsWith: .success) { HostileFiles.fuzz("lcp", [HostileFiles.lcpSeed], HostileFiles.lensProfile) } }
    @Test func fuzzXMP() async {
        await #expect(processExitsWith: .success) {
            HostileFiles.fuzz("xmp", [HostileFiles.xmpSeed]) { d in
                _ = LibraryMetadataXMP.parse(xmp: d)
                if let e = XMPDevelop.settings(xmp: d, isRAW: true) { HostileFiles.saves(e) }
            }
        }
    }
    @Test func fuzzSidecars() async { await #expect(processExitsWith: .success) { HostileFiles.fuzz("sidecar", [HostileFiles.sidecarSeed], HostileFiles.sidecar) } }
    @Test func fuzzDocuments() async { await #expect(processExitsWith: .success) { HostileFiles.fuzz("document", [HostileFiles.documentSeed], HostileFiles.photonDocument) } }
}

/// Ends the process when a reader takes too much memory or too long.
enum Watchdog {
    static func arm(megabytes: Int = 2500, seconds: Double = 300) {
        let start = Date()
        Thread.detachNewThread {
            while true {
                var info = task_vm_info_data_t()
                var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
                let ok = withUnsafeMutablePointer(to: &info) { p in
                    p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
                }
                if ok == KERN_SUCCESS, info.phys_footprint > UInt64(megabytes) << 20 { report("memory: \(info.phys_footprint >> 20) MB"); _exit(77) }
                if Date().timeIntervalSince(start) > seconds { report("time: over \(Int(seconds)) s"); _exit(78) }
                usleep(10_000)
            }
        }
    }
    /// To stderr, and to the file PHOTON_FUZZ_LOG names (what a test's own process prints isn't shown).
    static func report(_ s: String) {
        let line = Data("\(s) at \(HostileFiles.at)\n".utf8)
        FileHandle.standardError.write(line)
        guard let p = getenv("PHOTON_FUZZ_LOG").map({ String(cString: $0) }) else { return }
        let fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress!, line.count) }
        close(fd)
    }
}

enum HostileFiles {
    nonisolated(unsafe) static var at = ""

    // MARK: The readers, as the app uses them

    static func psd(_ d: Data) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = DocumentPackage(directory: dir)
        guard let r = try? PSDImport.read(data: d, into: p) else { return }
        saves(r.document)
        render(r.document, p)
    }

    /// What was read can be saved again (JSON has no "not a number" or infinity).
    static func saves<T: Encodable>(_ v: T) {
        do { _ = try JSONEncoder().encode(v) } catch { Watchdog.report("can't be saved: \(error)"); _exit(80) }
    }

    static func render(_ doc: PhotonDocument, _ p: DocumentPackage? = nil) {
        let r = DocumentRenderer(package: p ?? DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("none.photon")))
        let k = min(1, 64 / CGFloat(max(doc.canvas.width, doc.canvas.height)))
        _ = r.cgImage(r.render(doc, scale: k), colorSpace: doc.canvas.colorSpace)
    }

    static func document(artboard a: Artboard) -> PhotonDocument {
        var g = DocLayer(.group(GroupContent(children: [])), name: "A")
        g.artboard = a
        return PhotonDocument(canvas: DocCanvas(width: 20, height: 20), layers: [g])
    }

    static func dng(_ d: Data) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: u) }
        try! d.write(to: u)
        _ = LinearDNG.probe(u)
        _ = try? LinearDNG.read(u)
        _ = try? LinearDNG.read(u, maxDimension: 16)
    }

    static func smartCollection(_ s: String) { _ = try? LightroomSmartCollection.read(s) }

    static func lensProfile(_ d: Data) {
        guard let p = try? LensProfile.parse(d) else { return }
        _ = p.models(focalLength: 35, fNumber: 4, focusDistance: nil)
        _ = p.models(focalLength: nil, fNumber: nil, focusDistance: 2)
        _ = p.frameAspect; _ = p.focalLengths
    }

    static let source: SourceImage = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).png")
        TestImages.write(TestImages.cgImage(32, 24) { x, y in (UInt8(x * 7), UInt8(y * 9), 40) }, to: u)
        defer { try? FileManager.default.removeItem(at: u) }
        return try! SourceImage(url: u, isRAW: false)
    }()

    static func sidecar(_ d: Data) {
        guard let e = try? JSONDecoder().decode(EditSettings.self, from: d) else { return }
        saves(e)
        let s = Pipeline.outputSize(source, e)
        _ = e.workingSize(source.size)
        guard s.width * s.height < 1e8 else { return }
        let img = Pipeline.render(source, e, maxDimension: 32)
        guard !img.extent.isInfinite, img.extent.width < 4096, img.extent.height < 4096 else { return }
        _ = TestImages.ctx.createCGImage(img, from: img.extent)
    }

    static func photonDocument(_ d: Data) {
        guard let doc = try? JSONDecoder().decode(PhotonDocument.self, from: d) else { return }
        saves(doc)
        render(doc)
    }

    // MARK: Seeds

    static let psdSeeds: [Data] = {
        [(8, false), (16, false), (8, true), (16, true)].map { bits, large in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).photon")
            defer { try? FileManager.default.removeItem(at: dir) }
            let p = DocumentPackage(directory: dir)
            let doc = sampleDocument(p, bits: bits)
            return try! PSDExport.data(doc, renderer: DocumentRenderer(package: p), large: large).0
        }
    }()

    static func sampleDocument(_ p: DocumentPackage, bits: Int) -> PhotonDocument {
        let canvas = DocCanvas(width: 24, height: 18, bitDepth: bits)
        let id = try! p.addAsset(image: TestImages.cgImage(12, 8) { x, y in (UInt8(x * 20), UInt8(y * 30), 90) }, format: canvas.pixelFormat)
        var px = DocLayer(.paint(PaintContent(width: 12, height: 8, transform: .centred(in: canvas), bitmapAssetID: id)), name: "Pixels é")
        px.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try! p.addMask(TestImages.cgImage(24, 18) { x, _ in x > 9 ? (255, 255, 255) : (40, 40, 40) })))]))
        px.styles = StylePreset.builtIn.first { !$0.styles.isEmpty }?.styles ?? []
        px.blend = .multiply
        var layers = [px]
        for k in Adjustment.Kind.allCases where k != .retouch { layers.append(DocLayer(.adjustment(k.defaultAdjustment), name: k.label)) }
        layers.append(DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.4, 0.6)))), name: "Fill"))
        layers.append(DocLayer(.shape(ShapeContent(path: CustomShapes.builtIns[0].path, fill: FillContent(.solid(.white)), transform: .centred(in: canvas))), name: "Shape"))
        var g = DocLayer(.group(GroupContent(children: [DocLayer(.fill(FillContent(.solid(.black))), name: "In board")])), name: "Board")
        g.artboard = Artboard(rect: CGRect(x: 2, y: 2, width: 12, height: 10))
        layers.append(g)
        var run = TextRun("Ag\nx"); run.size = 6
        var text = TextContent(runs: [run], transform: .centred(in: canvas))
        text.boxWidth = 20; text.boxHeight = 12; text.warp = LayerWarp(style: .arc)
        layers.append(DocLayer(.text(text), name: "Text"))
        let dabs = PaintStroke(stroke: BrushStroke(points: [CurvePoint(0.1, 0.1), CurvePoint(0.8, 0.7)], size: 0.2), color: .white)
        let grad = PaintGradient(gradient: GradientFill(), from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.9, y: 0.8))
        var painted = PaintContent(width: 24, height: 18, transform: LayerTransform(x: 12, y: 9, scaleX: 0.8, scaleY: 0.7, rotation: 12, distortion: [1, 0, 0, 2, 0, 0, 1, 1]))
        painted.items = [.stroke(dabs), .gradient(grad)]
        var fx = DocLayer(.paint(painted), name: "Painted")
        fx.filters = [SmartFilter(.gaussianBlur), SmartFilter(.motionBlur), SmartFilter(.unsharpMask)]
        fx.vectorMask = VectorMask(path: CustomShapes.builtIns[1].path)
        fx.styles = StylePreset.builtIn.last?.styles ?? []
        layers.append(fx)
        var doc = PhotonDocument(canvas: canvas, layers: layers)
        doc.slices = [DocSlice(rect: CGRect(x: 1, y: 1, width: 9, height: 9), name: "s")]
        return doc
    }

    static let dngSeed: Data = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: u) }
        var px = [Float16](repeating: 0.5, count: 40 * 30 * 4)
        for i in 0..<200 { px[i * 4 + 3] = 0 }                     // some transparency: the mask's directory too
        try! LinearDNG.write(rgba: px.withUnsafeBytes { Data($0) }, width: 40, height: 30, to: u, info: .init(), exif: .init(), preview: nil)
        return try! Data(contentsOf: u)
    }()

    /// Where `tag`'s 12-byte entry is in the raw image's directory (the first SubIFD).
    static func entry(_ tag: UInt16, value sub: UInt64, in d: Data) -> Int {
        let t = LinearDNG.TIFF(d)!
        let at = Int(sub), n = Int(t.u16(at))
        return (0..<n).map { at + 2 + $0 * 12 }.first { t.u16($0) == tag }!
    }

    static let smartSeed = Data(LightroomSmartCollection.write(name: "A “b”", rules: try! SmartRuleSyntax.parse(
        "rating >= 4; label is red; keywords contains \"beach sea\"; capture inLast 2 weeks; any(camera contains sony; lens contains 35mm); iso range 100..400"), id: UUID()).utf8)

    static let lcpSeed = Data("""
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile"><photoshop:CameraProfiles><rdf:Seq>
    <rdf:li><rdf:Description stCamera:Make="Sony" stCamera:Model="ILCE-7M4" stCamera:Lens="FE 35mm" stCamera:LensInfo="35/1 35/1 18/10 18/10" stCamera:ImageWidth="7008" stCamera:ImageLength="4672" stCamera:FocalLength="35" stCamera:FocusDistance="2" stCamera:ApertureValue="4" stCamera:SensorFormatFactor="1.0">
    <stCamera:AlternateLensNames><rdf:Bag><rdf:li>FE 35 mm F1.8</rdf:li></rdf:Bag></stCamera:AlternateLensNames>
    <stCamera:PerspectiveModel><rdf:Description stCamera:FocalLengthX="0.97" stCamera:FocalLengthY="0.97" stCamera:ImageXCenter="0.5" stCamera:RadialDistortParam1="-0.04"><stCamera:VignetteModel stCamera:VignetteModelParam1="-0.5"/><stCamera:ChromaticRedGreenModel stCamera:ScaleFactor="1.001"/><stCamera:ChromaticBlueGreenModel stCamera:ScaleFactor="0.999"/></rdf:Description></stCamera:PerspectiveModel>
    </rdf:Description></rdf:li></rdf:Seq></photoshop:CameraProfiles></rdf:Description></rdf:RDF></x:xmpmeta>
    """.utf8)

    static let xmpSeed = Data("""
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:Rating="4" xmp:Label="Red" crs:WhiteBalance="Custom" crs:Temperature="5400" crs:Tint="+9" crs:Exposure2012="+1.20" crs:HasCrop="True" crs:CropLeft="0.1" crs:CropTop="0.1" crs:CropRight="0.9" crs:CropBottom="0.9" crs:CropAngle="0" crs:GrainAmount="20">
    <dc:subject><rdf:Bag><rdf:li>beach</rdf:li></rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>
    """.utf8)

    static let sidecarSeed: Data = {
        var e = EditSettings()
        e.light.exposure = 0.5; e.light.texture = 20; e.light.clarity = 10; e.light.dehaze = 15; e.transform.vertical = 12; e.transform.rotate = 2
        e.detail.sharpenAmount = 40; e.detail.noiseLuminance = 20; e.effects.vignetteAmount = -20; e.effects.grainAmount = 15
        e.crop.x = 0.1; e.crop.y = 0.1; e.crop.w = 0.7; e.crop.h = 0.7
        e.guides = [Guide(x1: 1, y1: 2, x2: 3, y2: 20), Guide(x1: 20, y1: 2, x2: 22, y2: 20)]
        for k in Adjustment.Kind.allCases {
            var l = Layer(k.defaultAdjustment)
            l.mask = Mask(base: 0, items: [MaskItem(.add, .stroke(BrushStroke(points: [CurvePoint(0.2, 0.2), CurvePoint(0.6, 0.6)], size: 0.2)))])
            e.layers.append(l)
        }
        return try! JSONEncoder().encode(e)
    }()

    static let documentSeed: Data = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-hostile-\(UUID().uuidString).photon")
        defer { try? FileManager.default.removeItem(at: dir) }
        return try! DocumentPackage.encode(sampleDocument(DocumentPackage(directory: dir), bits: 8))
    }()

    // MARK: Mutations

    struct RNG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func fuzz(_ name: String, _ seeds: [Data], _ body: (Data) -> Void) {
        let env = ProcessInfo.processInfo.environment
        let seed = env["PHOTON_FUZZ_SEED"].flatMap(UInt64.init) ?? 1, rounds = env["PHOTON_FUZZ_ROUNDS"].flatMap(Int.init) ?? 150
        Watchdog.arm()
        for s in [SIGILL, SIGTRAP, SIGSEGV, SIGBUS, SIGABRT] { signal(s) { Watchdog.report("crash \($0)\n" + Thread.callStackSymbols.filter { $0.contains("PhotonCore") }.prefix(8).joined(separator: "\n") + "\n"); _exit($0) } }
        if let f = env["PHOTON_FUZZ_FILE"], let d = try? Data(contentsOf: URL(fileURLWithPath: f)) { at = f; body(d); return }     // one kept input again
        let start = env["PHOTON_FUZZ_FROM"].flatMap(Int.init) ?? 0
        for round in start..<(start + rounds) {
            var g = RNG(s: seed &* 1_000_003 &+ UInt64(round))
            let d = mutate(seeds[round % seeds.count], &g)
            at = "\(name) seed \(seed) round \(round)"
            if let keep = env["PHOTON_FUZZ_KEEP"] { try? d.write(to: URL(fileURLWithPath: keep)) }
            // processor time, not the clock: on a busy Mac the clock says how busy it is (the
            // watchdog's own limit catches a reader that waits for ever)
            let t = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            autoreleasepool { body(d) }
            let used = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - t) / 1e9
            if used > 10 { Watchdog.report("slow: \(Int(used)) s"); _exit(79) }
        }
    }

    static let extremes = ["1e308", "-1e308", "9223372036854775807", "-9223372036854775808", "0", "-1", "1e-308", "2147483648", "null", "\"\"", "[]", "{}", "true", "4000000000"]

    static func mutate(_ seed: Data, _ g: inout RNG) -> Data {
        var d = seed
        let text = seed.first == UInt8(ascii: "{") || seed.first == UInt8(ascii: "<") || seed.first == UInt8(ascii: "s")
        for _ in 0..<Int.random(in: 1...4, using: &g) {
            guard !d.isEmpty else { return d }
            let at = Int.random(in: 0..<d.count, using: &g)
            switch Int.random(in: 0..<(text ? 8 : 6), using: &g) {
            case 0: d = Data(d.prefix(at))                                                     // cut short
            case 1: d[at] ^= 1 << UInt8.random(in: 0..<8, using: &g)                           // a bit flipped
            case 2: d[at] = UInt8.random(in: 0...255, using: &g)
            case 3:                                                                            // a number made extreme
                let v = [0, 1, 0xFF, 0x7FFF, 0x8000, 0xFFFF, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0xFFFF_FFFE].randomElement(using: &g)! as UInt32
                let n = min([2, 4].randomElement(using: &g)!, d.count - at)
                let b = withUnsafeBytes(of: Bool.random(using: &g) ? v.bigEndian : v.littleEndian) { Array($0) }
                d.replaceSubrange(at..<(at + n), with: b.prefix(n))
            case 4: let n = min(Int.random(in: 1...64, using: &g), d.count - at); d.removeSubrange(at..<(at + n))
            case 5: let n = min(Int.random(in: 1...64, using: &g), d.count - at); d.insert(contentsOf: Data(d[at..<(at + n)]), at: at)
            default:                                                                           // a written number made extreme
                var i = at
                while i < d.count, !(d[i] >= 48 && d[i] <= 57) { i += 1 }
                var j = i
                while j < d.count, (d[j] >= 48 && d[j] <= 57) || d[j] == 46 { j += 1 }
                if i < j { d.replaceSubrange(i..<j, with: Data(extremes.randomElement(using: &g)!.utf8)) }
            }
        }
        return d
    }
}
