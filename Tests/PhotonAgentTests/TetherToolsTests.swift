import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// tether, watch and metadata-presets, with made-up cameras.
@Suite(.serialized) @MainActor struct TetherToolsTests {
    private func with(_ s: FakeCameraSource, person: Bool = true, _ body: () async throws -> Void) async throws {
        let was = (TetherTools.makeSource, TetherTools.isPerson)
        TetherTools.makeSource = { s }; TetherTools.isPerson = { person }
        defer { (TetherTools.makeSource, TetherTools.isPerson) = was }
        try await body()
    }
    private func files(_ f: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }

    @Test func onlyAPersonStartsTheRealBrowser() async throws {
        _ = Sandbox.dir()
        // nobody at a terminal: refused before a camera source is even made
        let was = (TetherTools.makeSource, TetherTools.isPerson)
        defer { (TetherTools.makeSource, TetherTools.isPerson) = was }
        var made = false
        TetherTools.makeSource = { made = true; return FakeCameraSource() }
        TetherTools.isPerson = { false }
        for action in ["cameras", "capture", "receive"] {
            do { _ = try await Sandbox.call("photon_tether", ["action": .string(action), "to": "/nowhere"]); Issue.record("\(action) ran") }
            catch { #expect(error.localizedDescription.contains("photon-cli tether \(action)"), "\(error.localizedDescription)") }
        }
        #expect(!made)
        // and a test can't reach the hardware either way
        #expect(throws: TetherFailure.self) { try TetherHardware.source().start() }
    }

    @Test func listsCamerasWithWhatTheyCanDo() async throws {
        _ = Sandbox.dir()
        let a = FakeCamera(id: "a", name: "Camera A", settings: TetherSettings(shutter: "1/60", iso: "400"))
        a.put("DSC1.JPG", FakeCamera.picture("a.jpg"))
        try await with(FakeCameraSource([a, FakeCamera(id: "b", name: "Camera B", canTrigger: false)])) {
            let r = try await Sandbox.call("photon_tether", ["action": "cameras", "wait": 1])
            let c = try #require(r["cameras"]?.array)
            #expect(c.map { $0["name"]?.string } == ["Camera A", "Camera B"])
            #expect(c.map { $0["canTrigger"]?.bool } == [true, false])
            #expect(c[0]["settings"]?["ISO"]?.string == "400" && c[1]["settings"] == nil)
            #expect(r["note"]?.string?.contains("photon-cli watch") == true)
        }
        try await with(FakeCameraSource()) {
            let r = try await Sandbox.call("photon_tether", ["action": "cameras", "wait": 0.1])
            #expect(r["cameras"]?.array?.isEmpty == true && r["note"]?.string?.contains("PC Remote") == true)
        }
    }

    @Test func capturesIntoTheSessionWithItsNamesAndLook() async throws {
        let d = Sandbox.dir(), cam = FakeCamera()
        cam.put("DSC00001.JPG", FakeCamera.picture("a.jpg"))
        try await with(FakeCameraSource([cam])) {
            let r = try await Sandbox.call("photon_tether", ["action": "capture", "to": .string(d.path), "session": "S", "shot": "One", "count": 2, "interval": 0,
                                                             "naming": "{folder}-{seq:2}", "start": 5, "keywords": "a, b", "preset": "Punchy", "wait": 1])
            #expect(files(d.appendingPathComponent("S/One")).filter { $0.hasSuffix(".JPG") } == ["S-05.JPG", "S-06.JPG"])
            #expect(r["photos"]?.array?.count == 2 && r["missing"]?.array?.isEmpty == true && r["leftOnCard"]?.number == 1)
            let e = try #require(Sidecar.peek(for: d.appendingPathComponent("S/One/S-05.JPG")))
            #expect(Sidecar.metadata(for: d.appendingPathComponent("S/One/S-05.JPG"))?.keywords == ["a", "b"])
            #expect(e.light == Preset.builtIns.first { $0.name == "Punchy" }!.apply(to: EditSettings()).light)
            #expect(cam.card.count == 3)           // nothing taken off it
        }
        // one that macOS can't trigger says so, and what to do instead
        try await with(FakeCameraSource([FakeCamera(canTrigger: false)])) {
            do { _ = try await Sandbox.call("photon_tether", ["action": "capture", "to": .string(d.path), "wait": 1]); Issue.record("captured") }
            catch { #expect(error.localizedDescription.contains("tether receive"), "\(error.localizedDescription)") }
        }
    }

    @Test func aCableLostWhileCapturingNamesWhatIsMissing() async throws {
        let d = Sandbox.dir(), cam = FakeCamera()
        cam.pullCable(afterBytes: 200)
        try await with(FakeCameraSource([cam])) {
            let r = try await Sandbox.call("photon_tether", ["action": "capture", "to": .string(d.path), "session": "S", "wait": 1])
            #expect(r["photos"]?.array?.isEmpty == true && r["missing"]?.array?.count == 1)
            // the piece that came is put aside, never among the photos
            #expect(files(d.appendingPathComponent("S")) == [ArrivalDesk.asideName])
        }
    }

    @Test func receivesWhatTheCamerasButtonTakes() async throws {
        let d = Sandbox.dir(), cam = FakeCamera(canTrigger: false)
        try await with(FakeCameraSource([cam])) {
            // the person is told when to begin: before that a picture counts as one already on the card
            var said: [String] = []
            let was = TetherTools.say
            TetherTools.say = { said.append($0); if said.count == 1 { cam.press([("DSC7.JPG", FakeCamera.picture("a.jpg"))]) } }
            defer { TetherTools.say = was; #expect(said.first?.contains("is ready") == true && said.last?.hasPrefix("DSC7.JPG →") == true) }
            let r = try await Sandbox.call("photon_tether", ["action": "receive", "to": .string(d.path), "seconds": 1.2, "wait": 1])
            #expect(files(d) == ["DSC7.JPG"] && r["photos"]?.array?.count == 1)
        }
    }

    @Test func theWrongCameraOrFolderIsRefused() async throws {
        let d = Sandbox.dir()
        try await with(FakeCameraSource([FakeCamera(id: "a", name: "Camera A"), FakeCamera(id: "b", name: "Camera B")])) {
            for (args, word) in [(["action": "capture", "to": .string(d.path), "wait": 0.3], "Camera B"),                    // which of the two?
                                 (["action": "capture", "to": .string(d.path), "camera": "Camera C", "wait": 0.3], "Camera C"),
                                 (["action": "capture"], "to"), (["action": "shoot"], "cameras"),
                                 (["action": "capture", "to": .string(d.path), "metadata_preset": "None Such"], "None Such")] as [([String: JSON], String)] {
                do { _ = try await Sandbox.call("photon_tether", .object(args)); Issue.record("\(args) ran") }
                catch { #expect(error.localizedDescription.contains(word), "\(error.localizedDescription)") }
            }
        }
    }

    @Test func watchesAFolderForAWhile() async throws {
        let hot = Sandbox.dir(), to = Sandbox.dir()
        Task.detached { try? await Task.sleep(for: .milliseconds(300)); try? FakeCamera.picture("a.jpg").write(to: hot.appendingPathComponent("IE1.jpg")) }
        let r = try await Sandbox.call("photon_watch_folder", ["folder": .string(hot.path), "to": .string(to.path), "session": "In", "seconds": 4, "keywords": "k"])
        #expect(files(hot).isEmpty && files(to.appendingPathComponent("In")).contains("IE1.jpg"))
        #expect(r["photos"]?.array?.count == 1 && r["photos"]?.array?.first?["original"]?.string == "IE1.jpg")
    }

    @Test func aFolderWithPhotosInItIsLeftUnlessAsked() async throws {
        let hot = Sandbox.dir(), to = Sandbox.dir()
        Sandbox.photo(hot, "old.jpg")
        do { _ = try await Sandbox.call("photon_watch_folder", ["folder": .string(hot.path), "to": .string(to.path), "seconds": 1]); Issue.record("ran") }
        catch { #expect(error.localizedDescription.contains("existing"), "\(error.localizedDescription)") }
        #expect(files(hot) == ["old.jpg"])
        let r = try await Sandbox.call("photon_watch_folder", ["folder": .string(hot.path), "to": .string(to.path), "seconds": 4, "existing": true])
        #expect(files(hot).isEmpty && files(to) == ["old.jpg"] && r["photos"]?.array?.count == 1)
        do { _ = try await Sandbox.call("photon_watch_folder", ["folder": .string(to.path), "to": .string(to.path), "seconds": 1, "existing": true]); Issue.record("ran") } catch {}
        #expect(files(to) == ["old.jpg"])
    }

    @Test func metadataPresets() async throws {
        _ = Sandbox.dir()
        _ = try await Sandbox.call("photon_metadata_presets", ["save": "Work", "creator": "Sample Name", "copyright": "© Sample", "keywords": "x, y"])
        var r = try await Sandbox.call("photon_metadata_presets", ["save": "Work", "title": "T"])       // the rest stays
        let p = try #require(r["presets"]?.array?.first { $0["name"]?.string == "Work" })
        #expect(p["title"]?.string == "T" && p["creator"]?.string == "Sample Name" && p["keywords"]?.array?.count == 2)
        r = try await Sandbox.call("photon_metadata_presets", ["delete": "Work"])
        #expect(r["presets"]?.array?.contains { $0["name"]?.string == "Work" } == false)
        await #expect(throws: (any Error).self) { try await Sandbox.call("photon_metadata_presets", ["delete": "Work"]) }
    }

    @Test func theCommandLineSpellsThem() throws {
        let (t, a) = try CLI.parse(["tether", "capture", "--to", "/x", "--metadata-preset", "Work", "--count", "3"])
        #expect(t.name == "photon_tether" && a["action"]?.string == "capture" && a["metadata_preset"]?.string == "Work" && a["count"]?.number == 3)
        let (w, b) = try CLI.parse(["watch", "/hot", "--to", "/x", "--seconds", "60", "--existing"])
        #expect(w.name == "photon_watch_folder" && b["folder"]?.string == "/hot" && b["existing"]?.bool == true)
    }
}
