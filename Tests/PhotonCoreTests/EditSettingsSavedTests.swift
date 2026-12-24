import Foundation
import Testing
@testable import PhotonCore

/// EditSettings lists by hand what it saves, so a photo that doesn't use a new feature is written as
/// before. A field missing from that list would be lost without a word: this compares it with the fields there are.
@Test func everySettingIsSaved() throws {
    var s = EditSettings()
    s.video = VideoEdits(trimStart: 1)
    let fields = Set(Mirror(reflecting: s).children.compactMap(\.label))
    let encoder = JSONEncoder()
    encoder.userInfo[EditSettings.writesAll] = true
    let saved = Set(try #require(try JSONSerialization.jsonObject(with: encoder.encode(s)) as? [String: Any]).keys)
    #expect(fields == saved, "not saved: \(fields.subtracting(saved).sorted()); saved but no field: \(saved.subtracting(fields).sorted())")
}

/// The parts left out while they're untouched are written the moment they're used, and come back.
@Test func lensBlurAndHDRAreSavedOnceUsed() throws {
    func keys(_ s: EditSettings) throws -> Set<String> {
        Set(try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any]).keys)
    }
    #expect(try keys(EditSettings()).isDisjoint(with: ["lensBlur", "hdr"]))
    var s = EditSettings()
    s.lensBlur.active = true
    s.hdr.enabled = true
    #expect(try keys(s).isSuperset(of: ["lensBlur", "hdr"]))
    #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(s)) == s)
}
