import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photon's own plug-ins: what a source may say, what a folder may hold, and what a document does with and without one.
@Suite struct PlugInTests {
    let temp: URL
    let library: PlugInLibrary
    init() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-plugins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        library = PlugInLibrary(support: temp.appendingPathComponent("support", isDirectory: true))
    }

    static let good = """
    float grey(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    float4 filter() {
        float4 c = pixel(0, 0);
        return float4(mix(c.rgb, float3(grey(c.rgb)), amount / 100), c.a);
    }
    """
    static func amount(_ d: Double = 100) -> PlugInParameter { PlugInParameter("amount", "Amount", 0, 100, d, unit: "%") }

    func source(_ s: String, _ p: [PlugInParameter] = [amount()]) throws -> PlugInSource { try PlugInSource(s, settings: p.map(\.param)) }
    func refusal(_ s: String, _ p: [PlugInParameter] = [amount()]) -> String? {
        do { _ = try source(s, p); return nil } catch { return error.localizedDescription }
    }

    /// A plug-in's folder, made in the test's own.
    func make(_ id: String = "com.example.grey", version: String = "1.0", name: String = "Grey", source: String = good, _ p: [PlugInParameter] = [amount()], reach: Double = 0, more: [String: Any] = [:]) throws -> URL {
        let u = temp.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var o: [String: Any] = ["format": 1, "identifier": id, "name": name, "version": version, "kind": "filter", "file": "f.metal", "reach": reach,
                                "parameters": try JSONSerialization.jsonObject(with: JSONEncoder().encode(p))]
        o.merge(more) { $1 }
        try JSONSerialization.data(withJSONObject: o).write(to: u.appendingPathComponent("plugin.json"))
        try Data(source.utf8).write(to: u.appendingPathComponent("f.metal"))
        return u
    }

    // MARK: The language

    @Test func aSourceIsCheckedBeforeAnythingCompilesIt() throws {
        #expect(refusal(Self.good) == nil)
        #expect(try source(Self.good).samples == 1)
        func body(_ s: String) -> String { "float4 filter() { float4 c = pixel(0, 0); \(s) return c; }" }
        for (s, say) in [
            (body("while (true) { }"), "while"), (body("do { } while (1 < 2);"), "do"), (body("goto a;"), "goto"),
            (body("device float* p = 0;"), "device"), (body("float* p = 0;"), ""), (body("float a[4];"), "arrays"), (body("c.r = &c;"), "pointers"),
            (body("c = as_type<float4>(c);"), "as_type"), (body("c = reinterpret_cast<float4>(c);"), "reinterpret_cast"),
            (body("c = photonSource.sample(c.xy);"), "photonSource"), (body("c = metal::sin(c);"), "metal"), (body("threadgroup_barrier(1);"), "threadgroup_barrier"),
            ("#include \"/etc/hosts\"\n" + Self.good, "includes"), ("#define pixel x\n" + Self.good, "macros"),
            ("float a = 1;" + Self.good, "only functions"), ("struct A { float b; };" + Self.good, "struct"), ("constant float a = 1;" + Self.good, "constant"),
            ("float f(float x) { return f(x); }" + Self.good, "no function"), ("float f(float x) { return g(x); } float g(float x) { return f(x); }" + Self.good, "no function"),
            ("float4 f(float x) { return pixel(x, 0); }" + Self.good, "only for filter"), ("float f(float x) { return amount; }" + Self.good, "only for filter"),
            (body("for (int i = 0; i < 9; i++) { i = 0; }"), "changed inside"), (body("for (int i = 0; i < 9; i++) { --i; }"), "changed inside"),
            (body("for (int i = 0; i < 9; i--) { }"), "never ends"), (body("for (int i = 0; i < 9; i += 0) { }"), "never ends"),
            (body("for (int i = 0; i < 100000; i++) { }"), "goes round"), (body("for (float i = 0; i < 9; i++) { }"), "a loop is written"),
            (body("int n = 3; for (int i = 0; i < n; i++) { }"), "a loop is written"), (body("for (;;) { }"), ""),
            (body("for (int i = 0; i < 64; i++) { for (int j = 0; j < 64; j++) { c += pixel(i, j); } }"), "pixels for each"),
            (body("for (int i = 0; i < 1000; i++) { for (int j = 0; j < 1000; j++) { c.r += 0.1; } }"), "too much work"),
            (body("float amount = 1;"), "a setting"), (body("float sin = 1;"), "can't be used as a name"), (body("float x;"), "needs a value"),
            (body("break;"), "only for loops"), (body("c = wobble;"), "isn't known"), (body("c = float4(\"a\");"), "text"),
            ("float4 filter(float x) { return pixel(0, 0); }", "written"), ("float4 other() { return float4(0); }", "no “float4 filter()”"),
            ("float4 filter() { return pixel(0, 0);", "}"), ("float4 filter() { return pixel(0, 0; }", ""), ("/* never", "never ends"), ("", "no “float4 filter()”"),
            ("float4 filter() { return pixel(0, 0).foo; }", "after “.”"), (body("c.r = 1é;"), ""), (String(repeating: "/", count: 40_000), "KB"),
        ] {
            let r = refusal(s)
            #expect(r != nil && (say.isEmpty || r!.contains(say)), "\(s.prefix(80)) → \(r ?? "accepted")")
        }
        // a name made in one function isn't known in the next, and the cost of a call is the called function's
        #expect(refusal("float f(float x) { float y = x; return y; } float g(float x) { return y; }" + Self.good)?.contains("isn't known") == true)
        let deep = "float a(float x) { float y = x; for (int i = 0; i < 1000; i++) { y += x; } return y; } float b(float x) { float y = x; for (int i = 0; i < 1000; i++) { y += a(x); } return y; }"
        #expect(refusal(deep + body("c.r = b(1);"))?.contains("too much work") == true)
    }

    @Test func whatTheCheckPassesIsWhatMetalRuns() throws {
        // every function, type and sign the language lists is one Metal knows by that name
        let one = PlugInSource.functions.sorted().map { f -> String in
            switch f {
            case "min", "max", "step", "fmod", "atan2", "pow", "powr": "x += \(f)(0.5, 0.25);"
            case "dot", "distance": "x += \(f)(v, v);"
            case "cross", "reflect": "v += \(f)(v, v);"
            case "normalize": "v += \(f)(v);"
            case "length": "x += \(f)(v);"
            case "clamp", "mix", "smoothstep": "x += \(f)(0.0, 1.0, 0.5);"
            case "select": "x += select(0.0, 1.0, x > 0.5);"
            case "any", "all": "x += \(f)(v > 0.5) ? 0.1 : 0.2;"
            default: "x += \(f)(0.5);"
            }
        }.joined(separator: "\n")
        let types = PlugInSource.types.filter { !$0.contains("x") }.sorted().enumerated().map { "\($1) t\($0) = \($1)(1); x += t\($0)\($1.last!.isNumber ? ".x" : "") ? 0.1 : 0.0;" }.joined(separator: "\n")
        let s = "float4 filter() { float x = 0f; float3 v = float3(.5, 1e-1, 2.0f); \(one)\n \(types)\n float3x3 m = float3x3(v, v, v); v = m * v; int q = 7 % 4; q = (q << 2 | 1) ^ 3; q = ~q; if (q > 0 && x != 2 || !(x < 1)) x -= 1; else { x *= 2; } for (int i = 8; i >= 2; i -= 2) { if (i == 4) continue; x += noise(i, q); } return float4(x, v.xy, 1); }"
        let u = try make(source: s)
        #expect(throws: Never.self) { try PlugInLibrary.check(u) }
        // names of the wrong kind get past the check and are refused by the compiler, with the file's own line
        let bad = try make("com.example.bad", source: "// a comment\nfloat4 filter() {\n    float3 v = float3(1, 2);\n    return float4(v, 1);\n}")
        do { _ = try PlugInLibrary.check(bad); Issue.record("compiled") } catch { #expect(error.localizedDescription.contains("f.metal, line 3"), "\(error.localizedDescription)") }
    }

    // MARK: The folder

    @Test func aManifestIsCheckedFieldByField() throws {
        for (more, say) in [
            (["format": 2], "format 2"), (["identifier": "../../evil"], "identifier"), (["identifier": "Com.Example"], "identifier"), (["identifier": "a..b"], "identifier"), (["identifier": NSNull()], "identifier"),
            (["name": "a\nb"], "name"), (["name": "\u{202E}abc"], "name"), (["name": ""], "name"), (["version": "one"], "version"), (["kind": "program"], "kind"),
            (["file": "../f.metal"], "path"), (["file": "/etc/hosts"], "path"), (["file": "a/f.metal"], "path"), (["file": ".hidden.metal"], "path"), (["file": "f.dylib"], ".metal"), (["file": "g.metal"], "no g.metal"),
            (["reach": 5000], "reach"), (["parameters": Array(repeating: ["key": "a"], count: 25)], "at most"), (["parameters": [["key": "a"], ["key": "a"]]], "same key"),
            (["parameters": [["key": "pixel"]]], "another meaning"), (["parameters": [["key": "opacity"]]], "another meaning"), (["parameters": [["key": "A b"]]], "small letters"),
            (["parameters": [["key": "a", "min": 5, "max": 1]]], "min below"), (["parameters": [["key": "a", "default": 500]]], "default between"), (["parameters": [["key": "a", "choices": ["x"]]]], "2 to 32"),
        ] as [([String: Any], String)] {
            let u = try make(more: more)
            do { _ = try library.install(from: u); Issue.record("installed with \(more)") } catch { #expect(error.localizedDescription.contains(say), "\(more) → \(error.localizedDescription)") }
        }
        #expect(library.installed().isEmpty && !FileManager.default.fileExists(atPath: library.folder.path))
        #expect(try #require(PlugInVersion("1.10")) > #require(PlugInVersion("1.9")) && PlugInVersion("1.0") == PlugInVersion("1"))
    }

    @Test func aLinkOrAPipeInTheFolderIsRefused() throws {
        let fm = FileManager.default
        let secret = temp.appendingPathComponent("secret.metal")
        try Data(Self.good.utf8).write(to: secret)
        let linked = try make()
        try fm.removeItem(at: linked.appendingPathComponent("f.metal"))
        try fm.createSymbolicLink(at: linked.appendingPathComponent("f.metal"), withDestinationURL: secret)
        #expect(throws: PlugInError("“f.metal” is a link. A plug-in's files have to be in its own folder.")) { try library.install(from: linked) }
        let pipe = try make()
        try fm.removeItem(at: pipe.appendingPathComponent("f.metal"))
        #expect(mkfifo(pipe.appendingPathComponent("f.metal").path, 0o600) == 0)
        #expect(throws: PlugInError("“f.metal” isn't an ordinary file.")) { try library.install(from: pipe) }
        let big = try make(source: String(repeating: " ", count: 40_000) + Self.good)
        #expect(throws: PlugInError.self) { try library.install(from: big) }
        // an installed plug-in's folder that is a link is listed as broken, and removing it leaves what it led to
        try fm.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let outside = try make("com.example.out")
        try fm.createSymbolicLink(at: library.folder.appendingPathComponent("com.example.out"), withDestinationURL: outside)
        #expect(library.find("com.example.out")?.problem?.contains("link") == true)
        #expect(throws: PlugInError.self) { try library.enable("com.example.out") }
        try library.remove("com.example.out")
        #expect(library.installed().isEmpty && fm.fileExists(atPath: outside.appendingPathComponent("plugin.json").path))
    }

    @Test func installingTurnsNothingOnAndCopiesOnlyWhatIsNamed() throws {
        let u = try make()
        try Data("x".utf8).write(to: u.appendingPathComponent("extra.sh")); try Data("MIT".utf8).write(to: u.appendingPathComponent("LICENSE"))
        let o = try library.install(from: u)
        #expect(!o.plugIn.enabled && o.replaced == nil && library.usable.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: o.plugIn.folder.path).sorted() == ["LICENSE", "f.metal", "plugin.json"])
        let use = PlugInUse(try #require(o.plugIn.manifest))
        #expect(library.status(use) == .off)
        #expect(try library.enable("Grey").enabled && library.status(use) == .ready && library.usable.map(\.name) == ["Grey"])
        // another program reading the same folder sees it on; the same files again leave it on
        #expect(PlugInLibrary(support: temp.appendingPathComponent("support")).status(use) == .ready)
        #expect(try library.install(from: u).plugIn.enabled)
        // changed files are other files: off until turned on again
        let f = o.plugIn.folder.appendingPathComponent("f.metal")
        try Data(Self.good.replacingOccurrences(of: "0.3", with: "0.31").utf8).write(to: f)
        library.refresh()
        #expect(library.status(use) == .off && library.find("com.example.grey")?.changed == true)
        // an update is off until it's turned on; an older one isn't put over it unasked
        let two = try library.install(from: make(version: "2.0"))
        #expect(two.replaced == "1.0" && !two.plugIn.enabled && library.status(use) == .otherVersion("2.0"))
        #expect(throws: PlugInError.self) { try library.install(from: make(version: "1.5")) }
        #expect(try library.install(from: make(version: "1.5"), allowOlder: true).replaced == "2.0")
        try library.enable("com.example.grey"); try library.disable("com.example.grey")
        #expect(library.usable.isEmpty)
        try library.remove("com.example.grey")
        #expect(library.status(use) == .missing && library.installed().isEmpty)
        #expect(throws: PlugInError.self) { try library.remove("com.example.grey") }
    }

    @Test func aBrokenOneIsSaidAndCantBeTurnedOn() throws {
        try library.install(from: make(source: "float4 filter() { float3 v = float3(1, 2); return float4(v, 1); }"))
        #expect(throws: PlugInError.self) { try library.enable("Grey") }
        #expect(library.find("com.example.grey")?.enabled == false)
        try FileManager.default.createDirectory(at: library.folder.appendingPathComponent("rubbish"), withIntermediateDirectories: true)
        library.refresh()
        #expect(library.find("rubbish")?.problem?.contains("plugin.json") == true)
        try Data("{".utf8).write(to: library.stateFile)
        library.refresh()
        #expect(library.installed().count == 2 && library.usable.isEmpty)
    }

    // MARK: Pictures

    /// `w` × `h` with a colour for each pixel, straight 8-bit RGBA.
    func layer(_ p: DocumentPackage, _ w: Int = 40, _ h: Int = 30, at: CGPoint? = nil, _ color: (Int, Int) -> [UInt8] = { x, y in [UInt8(x * 6), UInt8(y * 8), 40, 255] }) throws -> DocLayer {
        var b = [UInt8](); for y in 0..<h { for x in 0..<w { b += color(x, y) } }
        let cg = try #require(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: .init(rawValue: CGImageAlphaInfo.last.rawValue),
                                      provider: CGDataProvider(data: Data(b) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let id = try p.addAsset(image: cg, format: DocPixelFormat(space: .sRGB, bits: 8))
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: w, pixelHeight: h, transform: LayerTransform(x: at.map { Double($0.x) } ?? Double(w) / 2, y: at.map { Double($0.y) } ?? Double(h) / 2))), name: "L")
    }

    func pixels(_ d: PhotonDocument, _ p: DocumentPackage, scale: CGFloat = 1) -> (x: (Int, Int) -> [Int], w: Int, h: Int) {
        let r = DocumentRenderer(package: p), cg = r.cgImage(r.render(d, scale: scale), colorSpace: .sRGB)!, b = [UInt8](cg.dataProvider!.data! as Data), row = cg.bytesPerRow
        return ({ x, y in (0..<4).map { Int(b[y * row + x * 4 + $0]) } }, cg.width, cg.height)
    }

    func document(_ w: Int = 40, _ h: Int = 30) throws -> (PhotonDocument, DocumentPackage) {
        let p = DocumentPackage(directory: temp.appendingPathComponent("\(UUID().uuidString).photon")), d = PhotonDocument(canvas: DocCanvas(width: w, height: h))
        try p.write(d)
        return (d, p)
    }

    @Test func aFilterReadsItsPixelsPlacesAndSettings() throws {
        try PlugInLibrary.$override.withValue(library) {
            var (d, p) = try document()
            let l = try layer(p)
            func run(_ id: String, _ body: String, _ params: [PlugInParameter] = [], reach: Double = 0, _ values: [String: Double] = [:], scale: CGFloat = 1) throws -> (Int, Int) -> [Int] {
                try library.install(from: make(id, name: id, source: "float4 filter() { \(body) }", params, reach: reach)); try library.enable(id)
                var f = l; f.filters = [SmartFilter(plugIn: try #require(library.find(id)?.manifest), values)]
                d.layers = [f]
                return pixels(d, p, scale: scale).x
            }
            func near(_ a: [Int], _ b: [Int], _ by: Int = 1) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= by } }
            // nothing changes nothing, to the last pixel in the corner
            let same = try run("a.same", "return pixel(0, 0);")
            #expect([(0, 0), (39, 29), (20, 11)].allSatisfy { same($0.0, $0.1) == [$0.0 * 6, $0.1 * 8, 40, 255] })
            // to the right is +x and down is +y; past `reach` it looks no further
            let moved = try run("a.moved", "return pixel(3, 2);", reach: 4)
            #expect(near(moved(10, 10), [78, 96, 40, 255]), "\(moved(10, 10))")
            let short = try run("a.short", "return pixel(30, 0);", reach: 4)
            #expect(near(short(10, 10), [84, 80, 40, 255]), "\(short(10, 10))")
            // position and size in px of the layer from its top left
            let place = try run("a.place", "return float4(position / 255, size.x / 255, 1);")
            #expect(near(place(12, 7), [12, 7, 40, 255]), "\(place(12, 7))")
            // the settings: a number, a choice, a switch
            let ps = [PlugInParameter("level", "Level", 0, 255, 10), PlugInParameter("mode", "Mode", 0, 2, 0, choices: ["A", "B", "C"]), PlugInParameter("flag", "Flag", 0, 1, 0, toggle: true)]
            let set = try run("a.set", "return float4(level / 255, mode == 2 ? 1 : 0, flag ? 1 : 0, 1);", ps, ["level": 77, "mode": 2, "flag": 1])
            #expect(set(5, 5) == [77, 255, 255, 255], "\(set(5, 5))")
            // numbers that aren't colours can't leave it
            let wild = try run("a.wild", "return float4(0.0 / 0.0, 1e30, -5, 1);")
            #expect(wild(5, 5) == [0, 255, 0, 255], "\(wild(5, 5))")
            // at half size the same place looks as far, in the picture's own px
            let half = try run("a.half", "return pixel(10, 0);", reach: 10, scale: 0.5)
            #expect(near(half(5, 5), [(10 + 10) * 6 + 3, 84, 40, 255], 4), "\(half(5, 5))")
        }
    }

    @Test func transparencyStaysOutOfTheColours() throws {
        try PlugInLibrary.$override.withValue(library) {
            var (d, p) = try document()
            var l = try layer(p) { x, _ in x < 20 ? [200, 100, 50, 128] : [0, 0, 0, 0] }
            try library.install(from: make("a.b", source: "float4 filter() { float4 c = pixel(0, 0); return float4(c.rgb * 0.5, c.a); }", [])); try library.enable("a.b")
            l.filters = [SmartFilter(plugIn: try #require(library.find("a.b")?.manifest))]
            d.layers = [l]
            let x = pixels(d, p).x, c = x(10, 10)
            #expect(c[3] == 128 && abs(c[0] - 50) <= 1 && abs(c[1] - 25) <= 1, "\(c)")          // premultiplied: 200 / 2 at half
            #expect(x(30, 10) == [0, 0, 0, 0])
        }
    }

    @Test func aTableRunsWithAnAmount() throws {
        try PlugInLibrary.$override.withValue(library) {
            let u = temp.appendingPathComponent("lut", isDirectory: true)
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            // red and blue change places
            var cube = "LUT_3D_SIZE 2\n"; for b in 0...1 { for g in 0...1 { for r in 0...1 { cube += "\(b) \(g) \(r)\n" } } }
            try Data(cube.utf8).write(to: u.appendingPathComponent("swap.cube"))
            try Data(#"{"format":1,"identifier":"a.swap","name":"Swap","version":"1","kind":"lut","file":"swap.cube"}"#.utf8).write(to: u.appendingPathComponent("plugin.json"))
            try library.install(from: u); try library.enable("Swap")
            var (d, p) = try document()
            var l = try layer(p) { _, _ in [200, 100, 0, 255] }
            var f = SmartFilter(plugIn: try #require(library.find("a.swap")?.manifest))
            #expect(f.params.map(\.key) == ["amount"])
            l.filters = [f]; d.layers = [l]
            #expect(pixels(d, p).x(5, 5) == [0, 100, 200, 255])
            f["amount"] = 50; l.filters = [f]; d.layers = [l]
            #expect(pixels(d, p).x(5, 5) == [100, 100, 100, 255])
        }
    }

    // MARK: Documents

    @Test func theyWorkOnLightOnly() {
        for s in DocColorSpace.allCases + DocColorSpace.grays { #expect(PlugInLibrary.refusal(for: s) == nil, "\(s.label)") }
        for s in [DocColorSpace.workingCMYK, .lab] {
            #expect(PlugInLibrary.refusal(for: s)?.contains("RGB and Grayscale") == true, "\(s.label)")
            #expect(NeuralEngine.refusal([], in: s) as? NeuralError == .mode)
        }
    }

    @Test func aDocumentKeepsTheFilterAndItsLastPictureWithoutThePlugIn() throws {
        try PlugInLibrary.$override.withValue(library) {
            var (d, p) = try document(80, 60)
            var l = try layer(p, at: CGPoint(x: 30, y: 25))
            let folder = try make()
            try library.install(from: folder); try library.enable("Grey")
            l.filters = [SmartFilter(.solarize), SmartFilter(plugIn: try #require(library.find("com.example.grey")?.manifest), ["amount": 80])]
            l.filters[1].opacity = 0.5
            d.layers = [l]
            let ready = pixels(d, p)
            try p.write(d)
            DocumentRenderer(package: p).keepPlugInResults(of: d)
            let kept = try FileManager.default.contentsOfDirectory(atPath: PlugInResults.folder(p).path).sorted()
            #expect(kept.count == 2)

            // read back as it was, with the plug-in's name, version and settings
            let back = try p.read(), f = try #require(back.layers.first?.filters.last)
            #expect(back == d && f.label == "Grey" && f.plugIn?.version == "1.0" && f.value("amount") == 80 && f.summary == "Amount: 80 %".replacingOccurrences(of: " %", with: ""))

            try library.remove("Grey")
            #expect(f.plugInStatus == .missing && f.plugInNotice?.contains("com.example.grey 1.0") == true)
            func same(_ a: (x: (Int, Int) -> [Int], w: Int, h: Int), _ b: (x: (Int, Int) -> [Int], w: Int, h: Int), dx: Int = 0) -> Bool {
                (0..<a.h).allSatisfy { y in (0..<(a.w - dx)).allSatisfy { x in zip(a.x(x, y), b.x(x + dx, y)).allSatisfy { abs($0 - $1) <= 1 } } }
            }
            #expect(same(ready, pixels(back, p)))
            // its blending options and its eye still work, and it follows the layer
            var off = back; off.layers[0].filters[1].enabled = false
            #expect(!same(ready, pixels(off, p)))
            var moved = back
            if case .image(var c) = moved.layers[0].content { c.transform.x += 7; moved.layers[0].content = .image(c) }
            #expect(same(ready, pixels(moved, p), dx: 7))
            // saving without the plug-in leaves the picture alone, even with the filter taken out for a while
            var gone = back; gone.layers[0].filters = []
            for s in [back, moved, gone] { DocumentRenderer(package: p).keepPlugInResults(of: s) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: PlugInResults.folder(p).path).sorted() == kept)
            // Save As takes it along
            let q = try p.saveAs(to: temp.appendingPathComponent("copy.photon"), back)
            #expect(same(ready, pixels(back, q)))
            // without a kept picture the layer is unfiltered by it, and nothing fails
            try FileManager.default.removeItem(at: PlugInResults.folder(q))
            #expect(same(pixels(off, p), pixels(back, q)))

            // back again, turned off, then on
            try library.install(from: folder)
            #expect(f.plugInStatus == .off && same(ready, pixels(back, p)))
            try library.enable("Grey")
            #expect(f.plugInStatus == .ready && same(ready, pixels(back, q)))
            // another version: the look stays until the filter is updated
            try library.install(from: make(version: "2.0", source: "float4 filter() { return float4(strength / 100, 0, 0, 1); }", [PlugInParameter("strength", "Strength", 0, 100, 100), Self.amount(10)])); try library.enable("Grey")
            #expect(f.plugInStatus == .otherVersion("2.0") && same(ready, pixels(back, p)))
            let n = f.updated(to: try #require(library.find("com.example.grey")?.manifest))
            #expect(n.value("amount") == 80 && n.value("strength") == 100 && n.id == f.id && n.plugInStatus == .ready)
        }
    }

    @Test func aDamagedOrStrangePlugInInADocumentStillOpens() throws {
        func filter(_ plug: Any?) throws -> SmartFilter {
            var o: [String: Any] = ["kind": "plugIn", "values": ["amount": 1e300], "version": 2]
            o["plugIn"] = plug
            return try JSONDecoder().decode(SmartFilter.self, from: JSONSerialization.data(withJSONObject: o))
        }
        #expect(try filter(nil).plugIn == nil && filter(nil).label == "Plug-in" && filter(nil).plugInNotice != nil)
        #expect(try filter(["identifier": "../../x"]).plugIn == nil)
        let f = try filter(["identifier": "com.example.x", "name": "a\nb", "version": "?", "parameters": [["key": "amount", "min": 5, "max": 1], ["key": "ok", "min": 0, "max": 2, "default": 1], 7]])
        #expect(f.plugIn?.name == "com.example.x" && f.params.map(\.key) == ["ok"] && f.value("ok") == 1)
        // what was saved before there were plug-ins says nothing about them, and still doesn't
        let old = String(decoding: try JSONEncoder().encode(SmartFilter(.gaussianBlur)), as: UTF8.self)
        #expect(!old.contains("plugIn"))
        try PlugInLibrary.$override.withValue(library) {
            var (d, p) = try document()
            var l = try layer(p); l.filters = [f, try filter(nil)]; d.layers = [l]
            #expect(pixels(d, p).x(10, 10) == [60, 80, 40, 255])
        }
    }

    @Test func itWorksThroughASelectionAndOnAlphaChannels() throws {
        try PlugInLibrary.$override.withValue(library) {
            try library.install(from: make("a.inv", source: "float4 filter() { float4 c = pixel(0, 0); return float4(1 - c.rgb, c.a); }", [])); try library.enable("a.inv")
            let f = SmartFilter(plugIn: try #require(library.find("a.inv")?.manifest))
            var (d, p) = try document()
            var l = try layer(p) { _, _ in [200, 100, 0, 255] }
            l.filters = [f]
            l.filterMask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: try p.addMask(TestImages.cgImage(40, 30) { x, _ in x < 20 ? (255, 255, 255) : (0, 0, 0) })))]))
            d.layers = [l]
            let x = pixels(d, p).x
            #expect(x(5, 10) == [55, 155, 255, 255] && x(35, 10) == [200, 100, 0, 255], "\(x(5, 10)) \(x(35, 10))")
            #expect(DocumentChannels.canFilter(.plugIn))
        }
    }

    // MARK: Time

    @Test func aHeavyOneRunsInPiecesAndCanBeGivenUp() throws {
        let ext = CGRect(x: 0, y: 0, width: 1100, height: 700)
        let img = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6)).cropped(to: ext).composited(over: CIImage(color: .black)).cropped(to: ext)
        let marked = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 1000, y: 10, width: 20, height: 20)).composited(over: img)
        func px(_ i: CIImage, _ x: Int, _ y: Int) -> [UInt8] { var b = [UInt8](repeating: 0, count: 4); DocumentRenderer.context.render(i, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: nil); return b }
        let whole = try #require(PlugInEngine.pieces(marked, ext, seconds: 1e9))
        #expect(whole.extent == ext && [(5, 5), (1005, 15), (1005, 40), (600, 600), (1099, 699)].allSatisfy { px(whole, $0.0, $0.1) == px(marked, $0.0, $0.1) })
        // a clock that says every piece took a second
        var t = 0.0
        #expect(PlugInEngine.pieces(marked, ext, seconds: 3) { t += 1; return t } == nil && t < 7)
    }

    // MARK: Other programs' plug-ins

    @Test func otherProgramsPlugInsAreToldApartWithoutRunningThem() throws {
        func bundle(_ n: String, _ info: [String: Any]) throws -> URL {
            let u = temp.appendingPathComponent(n)
            try FileManager.default.createDirectory(at: u.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: u.appendingPathComponent("Contents/Info.plist"))
            return u
        }
        let ps = try bundle("Sharp.plugin", ["CFBundlePackageType": "8BFM", "CFBundleSignature": "8BIM", "CFBundleName": "Sharp", "CFBundleShortVersionString": "3.1"])
        let iu = try bundle("Unit.plugin", ["CFBundlePackageType": "BNDL", "CFBundleName": "Unit", "CFBundleExecutable": "Unit", "CIPlugInFilterList": ["UnitFilter": ["CIFilterAttributes": [:]]]])
        let win = temp.appendingPathComponent("Blur.8bf"); try Data("MZ\0\0".utf8).write(to: win)
        #expect(ForeignPlugIn.look(at: ps)?.kind == .photoshop && ForeignPlugIn.look(at: ps)?.version == "3.1")
        #expect(ForeignPlugIn.look(at: iu)?.kind == .imageUnit && ForeignPlugIn.look(at: win)?.kind == .windows)
        #expect(try ForeignPlugIn.look(at: make()) == nil && ForeignPlugIn.look(at: temp) == nil)
        for u in [ps, iu, win] { #expect(throws: PlugInError.self) { try library.install(from: u) } }
    }
}
