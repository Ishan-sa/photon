import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct SortToolsTests {
    init() { _ = Sandbox.ready }

    @Test func userOrderAndSorts() async throws {
        let d = Sandbox.dir()
        for n in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] { Sandbox.photo(d, n) }
        try Sidecar.saveMetadata(LibraryMetadata(rating: 4), for: d.appendingPathComponent("c.jpg"))
        func names(_ o: ToolOutput) -> [String] { o.json["photos"]?.array?.compactMap(\.string) ?? [] }
        var out = try await Tools.call("photon_sort", ["folder": .string(d.path)])
        #expect(names(out) == ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        out = try await Tools.call("photon_sort", ["folder": .string(d.path), "move": "d.jpg", "before": "b.jpg"])
        #expect(names(out) == ["a.jpg", "d.jpg", "b.jpg", "c.jpg"] && out.json["sort"]?.string == "userOrder")
        // kept: the next call sees the same order
        out = try await Tools.call("photon_sort", ["folder": .string(d.path)])
        #expect(names(out) == ["a.jpg", "d.jpg", "b.jpg", "c.jpg"])
        out = try await Tools.call("photon_sort", ["folder": .string(d.path), "by": "rating", "descending": true])
        #expect(names(out).first == "c.jpg")
        out = try await Tools.call("photon_sort", ["folder": .string(d.path), "order": "c.jpg,b.jpg"])
        #expect(names(out) == ["c.jpg", "b.jpg", "d.jpg", "a.jpg"])      // the rest as they were shown (rating, Z–A)
        // the photo folder holds only the photos and c's sidecar
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: d.path)).isSubset(of: ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "c.jpg.photon.json"]))
        await #expect(throws: AgentError.self) { try await Tools.call("photon_sort", ["folder": .string(d.path), "by": "nope"]) }
    }

    @Test func movingKeepsTheMovedPhotosTogether() {
        let u = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/x/\($0).jpg") }
        #expect(LibrarySort.moving([u[3], u[1]], before: u[0], in: u).map(\.lastPathComponent) == ["b.jpg", "d.jpg", "a.jpg", "c.jpg", "e.jpg"])
        #expect(LibrarySort.moving([u[0]], before: nil, in: u).map(\.lastPathComponent) == ["b.jpg", "c.jpg", "d.jpg", "e.jpg", "a.jpg"])
    }
}
