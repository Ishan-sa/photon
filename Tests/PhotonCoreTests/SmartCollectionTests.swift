import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// Smart collection rules (every field and operator, dates, nesting), the collections library
/// (create, rename, delete, duplicate, target, persistence), the compact syntax and Lightroom's .lrsmcol.
struct SmartCollectionTests {
    // a fixed calendar and "now" so dates don't depend on the machine
    static let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    static func day(_ s: String, _ h: Int = 12) -> Date {
        let p = s.split(separator: "-").map { Int($0)! }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: h))!
    }
    let ctx = SmartContext(now: SmartCollectionTests.day("2026-12-21"), calendar: SmartCollectionTests.cal)

    func photo(_ name: String, folder: String = "/shoots/Dubai 2026", copy: Int? = nil, companion: String? = nil,
               _ m: LibraryMetadata = LibraryMetadata(), info: PhotoInfo? = nil) -> SmartPhotoFacts {
        let master = URL(fileURLWithPath: folder).appendingPathComponent(name)
        let item = PhotoItem(master: master, companion: companion.map { URL(fileURLWithPath: folder).appendingPathComponent($0) }, copyIndex: copy)
        var f = SmartPhotoFacts(item, metadata: m)
        f.info = info
        return f
    }

    func t(_ r: SmartRule, _ f: SmartPhotoFacts) -> Bool { r.matches(f, ctx) }

    // MARK: fields

    @Test func ratingOperators() {
        let three = photo("a.jpg", LibraryMetadata(rating: 3)), none = photo("b.jpg")
        #expect(t(SmartRule(.rating, .is, "3"), three) && !t(SmartRule(.rating, .is, "3"), none))
        #expect(t(SmartRule(.rating, .isNot, "3"), none) && !t(SmartRule(.rating, .isNot, "3"), three))
        #expect(t(SmartRule(.rating, .greaterThan, "2"), three) && !t(SmartRule(.rating, .greaterThan, "3"), three))
        #expect(t(SmartRule(.rating, .lessThan, "4"), three) && !t(SmartRule(.rating, .lessThan, "3"), three))
        #expect(t(SmartRule(.rating, .atLeast, "3"), three) && !t(SmartRule(.rating, .atLeast, "4"), three))
        #expect(t(SmartRule(.rating, .atMost, "3"), three) && t(SmartRule(.rating, .atMost, "0"), none))
        #expect(t(SmartRule(.rating, .inRange, "2", "4"), three) && t(SmartRule(.rating, .inRange, "4", "3"), three))
        #expect(!t(SmartRule(.rating, .inRange, "4", "5"), three))
        #expect(t(SmartRule(.rating, .is, "3 stars"), three))
    }

    @Test func flagLabelAndLabelText() {
        let pick = photo("a.jpg", LibraryMetadata(flag: .pick, label: .red)), rej = photo("b.jpg", LibraryMetadata(flag: .reject))
        let plain = photo("c.jpg")
        #expect(t(SmartRule(.pickFlag, .is, "flagged"), pick) && !t(SmartRule(.pickFlag, .is, "flagged"), rej))
        #expect(t(SmartRule(.pickFlag, .is, "rejected"), rej) && t(SmartRule(.pickFlag, .is, "unflagged"), plain))
        #expect(t(SmartRule(.pickFlag, .isNot, "rejected"), pick) && !t(SmartRule(.pickFlag, .isNot, "rejected"), rej))
        #expect(t(SmartRule(.labelColor, .is, "red"), pick) && t(SmartRule(.labelColor, .is, "none"), plain))
        #expect(t(SmartRule(.labelColor, .isNot, "red"), plain) && !t(SmartRule(.labelColor, .isNot, "red"), pick))
        #expect(t(SmartRule(.labelText, .contains, "re"), pick) && t(SmartRule(.labelText, .isEmpty), plain))
        #expect(t(SmartRule(.labelText, .isNotEmpty), pick) && !t(SmartRule(.labelText, .isNotEmpty), plain))
    }

    /// Lightroom: a photo with only Marina has Dubai and Places too, when Marina is inside them.
    @Test func keywordRulesMatchWhatAKeywordIsInside() {
        var list = KeywordList()
        _ = list.take("Places > Dubai > Marina Bay, Places > Pool, sunset")
        let ctx = SmartContext(keywords: KeywordChains(list))
        let child = photo("a.jpg", LibraryMetadata(keywords: ["marina bay"])), parent = photo("b.jpg", LibraryMetadata(keywords: ["Places"]))
        let other = photo("c.jpg", LibraryMetadata(keywords: ["Sunset", "only on photos"])), none = photo("d.jpg")
        let all = [child, parent, other, none]
        func k(_ op: SmartOperator, _ v: String, _ field: SmartField = .keywords) -> [String] {
            all.filter { SmartRule(field, op, v).matches($0, ctx) }.map { String($0.id.lastPathComponent.prefix(1)) }
        }
        #expect(k(.contains, "places") == ["a", "b"] && k(.contains, "dubai") == ["a"] && k(.contains, "PLÀC") == ["a", "b"])
        #expect(k(.contains, "pool") == [])                                          // beside it, not above it
        #expect(k(.containsAll, "places marina") == ["a"] && k(.containsWords, "dubai bay") == ["a"])
        #expect(k(.startsWith, "dub") == ["a"] && k(.endsWith, "aces") == ["a", "b"])
        #expect(k(.contains, "dubai", .anyText) == ["a", "b", "c", "d"])              // (the folder is "Dubai 2026")
        #expect(k(.contains, "places", .anyText) == ["a", "b"])
        #expect(k(.isEmpty, "") == ["d"] && k(.isNotEmpty, "") == ["a", "b", "c"])
        // "doesn't contain" is what's left, for any words
        for v in ["places", "dubai", "marina", "sunset places", "nothing", "photos"] {
            #expect(Set(k(.contains, v)).isDisjoint(with: k(.doesNotContain, v)) && k(.contains, v).count + k(.doesNotContain, v).count == all.count, "\(v)")
        }
        #expect(SmartRuleGroup(match: .none, rules: [SmartRule(.keywords, .contains, "Places")]).filter(all, ctx).count == 2)
        // a list with nothing nested changes nothing, nor does a context without one
        #expect(!SmartRule(.keywords, .contains, "places").matches(child) && KeywordChains(KeywordList([KeywordTag("x")])) == KeywordChains())
        // the Library Filter's text too
        let f = LibraryFilter(text: "places"), it = PhotoItem(master: child.master)
        #expect(f.matches(it, child.metadata, keywords: ctx.keywords) && !f.matches(it, child.metadata) && !f.matches(it, other.metadata, keywords: ctx.keywords))
    }

    /// 20,000 photos against a list of 3,000 nested keywords: counted in the background after every change.
    @Test func nestedKeywordRulesStayQuick() {
        var tags: [KeywordTag] = []
        for a in 0..<30 { tags.append(KeywordTag("group \(a)")); for b in 0..<100 { tags.append(KeywordTag("keyword \(a)-\(b)", parent: "group \(a)")) } }
        let list = KeywordList(tags)
        let photos = (0..<20_000).map { i in photo("\(i).jpg", LibraryMetadata(keywords: ["keyword \(i % 30)-\(i % 100)", "keyword \(i % 7)-3", "only here \(i % 50)"])) }
        let rules = SmartRuleGroup(rules: [SmartRule(.keywords, .contains, "group")]), not = SmartRuleGroup(rules: [SmartRule(.keywords, .doesNotContain, "group")])
        let t0 = Date(), chains = KeywordChains(list), t1 = Date()
        let flat = rules.filter(photos).count, t2 = Date()
        let ctx = SmartContext(keywords: chains)
        #expect(flat == 0 && rules.filter(photos, ctx).count == 20_000)
        let t3 = Date()
        #expect(not.filter(photos, ctx).isEmpty)
        print(String(format: "keyword rules, 20,000 photos: nesting %.0f ms, without it %.0f ms, with it %.0f ms", t1.timeIntervalSince(t0) * 1000, t2.timeIntervalSince(t1) * 1000, t3.timeIntervalSince(t2) * 1000))
        #expect(t3.timeIntervalSince(t0) < 20)
    }

    @Test func textOperatorsOnFileNamesAndKeywords() {
        let f = photo("DSC09305.ARW", companion: "DSC09305.JPG", LibraryMetadata(keywords: ["Sunset", "Jumeirah Beach", "café"]))
        func k(_ op: SmartOperator, _ v: String) -> Bool { t(SmartRule(.keywords, op, v), f) }
        #expect(k(.contains, "beach") && k(.contains, "nothing sun"))                 // any of the words
        #expect(!k(.contains, "nothing") && !k(.contains, ""))
        #expect(k(.containsAll, "beach sun") && !k(.containsAll, "beach moon"))      // all, as parts of words
        #expect(k(.containsWords, "jumeirah beach") && !k(.containsWords, "jumei"))  // whole words only
        #expect(k(.doesNotContain, "moon") && !k(.doesNotContain, "moon sun"))
        #expect(k(.startsWith, "jumeirah") && !k(.startsWith, "beach"))
        #expect(k(.endsWith, "beach") && !k(.endsWith, "jumeirah"))
        #expect(k(.contains, "CAFE"))                                                // case and accents don't count
        #expect(!k(.isEmpty, "") && k(.isNotEmpty, ""))
        #expect(t(SmartRule(.keywords, .isEmpty), photo("x.jpg")))
        // a RAW+JPEG pair answers to both names and extensions
        #expect(t(SmartRule(.fileName, .endsWith, ".jpg"), f) && t(SmartRule(.fileName, .startsWith, "dsc0"), f))
        #expect(t(SmartRule(.fileExtension, .contains, "arw"), f))
        #expect(t(SmartRule(.folder, .contains, "dubai"), f) && t(SmartRule(.folder, .containsWords, "2026"), f))
        #expect(!t(SmartRule(.folder, .containsWords, "202"), f))
    }

    @Test func fileTypeAndCopyName() {
        #expect(t(SmartRule(.fileType, .is, "raw"), photo("a.ARW")))
        #expect(t(SmartRule(.fileType, .is, "dng"), photo("a.dng")))
        #expect(t(SmartRule(.fileType, .is, "jpeg"), photo("a.JPG")))
        #expect(t(SmartRule(.fileType, .is, "heif"), photo("a.heic")))
        #expect(t(SmartRule(.fileType, .isNot, "raw"), photo("a.tif")))
        #expect(SmartFileType.of(URL(fileURLWithPath: "/a.png")) == .png && SmartFileType.of(URL(fileURLWithPath: "/a.psd")) == .psd)
        let copy = photo("a.jpg", copy: 2)
        #expect(t(SmartRule(.copyName, .contains, "copy 2"), copy) && t(SmartRule(.copyName, .isNotEmpty), copy))
        #expect(t(SmartRule(.copyName, .isEmpty), photo("a.jpg")))
    }

    @Test func cameraInfoAndSize() {
        let info = PhotoInfo(fileName: "a.ARW", pixelSize: CGSize(width: 6000, height: 4000), exposureTime: 1.0 / 250, fNumber: 2.8,
                             iso: 400, focalLength: 35, lens: "FE 35mm F1.8", camera: "ILCE-7M4")
        var withFlash = info; withFlash.flashFired = true; withFlash.hasGPS = true
        let f = photo("a.ARW", info: info), g = photo("b.ARW", info: withFlash), bare = photo("c.jpg")
        #expect(t(SmartRule(.camera, .contains, "7m4"), f) && t(SmartRule(.camera, .isEmpty), bare))
        #expect(t(SmartRule(.lens, .containsWords, "35mm"), f) && !t(SmartRule(.lens, .contains, "85"), f))
        #expect(t(SmartRule(.focalLength, .is, "35 mm"), f) && t(SmartRule(.focalLength, .inRange, "24", "70"), f))
        #expect(t(SmartRule(.shutterSpeed, .is, "1/250"), f) && t(SmartRule(.shutterSpeed, .lessThan, "1/60"), f))
        #expect(!t(SmartRule(.shutterSpeed, .greaterThan, "1/250"), f) && t(SmartRule(.shutterSpeed, .atLeast, "1/250 sec"), f))
        #expect(t(SmartRule(.aperture, .is, "f/2.8"), f) && t(SmartRule(.aperture, .atMost, "4"), f))
        #expect(t(SmartRule(.iso, .greaterThan, "200"), f) && !t(SmartRule(.iso, .greaterThan, "400"), f))
        #expect(!t(SmartRule(.iso, .is, "400"), bare) && t(SmartRule(.iso, .isNot, "400"), bare))   // no EXIF: only "is not"
        #expect(t(SmartRule(.flash, .is, "fired"), g) && !t(SmartRule(.flash, .is, "fired"), f) && t(SmartRule(.flash, .isNot, "fired"), f))
        #expect(t(SmartRule(.hasGPS, .isTrue), g) && t(SmartRule(.hasGPS, .isFalse), f))
        #expect(t(SmartRule(.width, .is, "6000"), f) && t(SmartRule(.height, .lessThan, "4001"), f))
        #expect(t(SmartRule(.longEdge, .atLeast, "6000 px"), f) && t(SmartRule(.shortEdge, .is, "4000"), f))
        #expect(t(SmartRule(.aspectRatio, .is, "landscape"), f) && !t(SmartRule(.aspectRatio, .is, "portrait"), f))
        var sq = info; sq.pixelSize = CGSize(width: 100, height: 100)
        #expect(t(SmartRule(.aspectRatio, .is, "square"), photo("s.jpg", info: sq)))
    }

    @Test func developFieldsCollectionsAnyTextAndStacks() {
        var f = photo("a.jpg", LibraryMetadata(keywords: ["holiday"], stack: PhotoStack(id: "s", top: true)), info: PhotoInfo(fileName: "a.jpg", camera: "X100V"))
        var s = EditSettings()
        s.light.exposure = 0.5
        s.crop.x = 0.1; s.crop.w = 0.8
        s.light.treatment.monochrome = true
        f.setDevelop(s)
        f.collections = ["Portfolio", "Best of 2026"]
        let plain = photo("b.jpg")
        #expect(t(SmartRule(.hasAdjustments, .isTrue), f) && t(SmartRule(.hasAdjustments, .isFalse), plain))
        #expect(t(SmartRule(.cropped, .isTrue), f) && !t(SmartRule(.cropped, .isTrue), plain))
        #expect(t(SmartRule(.treatment, .is, "blackAndWhite"), f) && t(SmartRule(.treatment, .is, "color"), plain))
        #expect(t(SmartRule(.collection, .contains, "portfolio"), f) && t(SmartRule(.collection, .containsAll, "best 2026"), f))
        #expect(t(SmartRule(.collection, .doesNotContain, "portfolio"), plain))
        #expect(t(SmartRule(.anyText, .contains, "x100v"), f) && t(SmartRule(.anyText, .contains, "holiday"), f))
        #expect(t(SmartRule(.anyText, .containsWords, "dubai"), f) && !t(SmartRule(.anyText, .contains, "zzz"), f))
        #expect(t(SmartRule(.stack, .is, "top"), f) && t(SmartRule(.stack, .is, "inStack"), f) && t(SmartRule(.stack, .is, "none"), plain))
        #expect(t(SmartRule(.stack, .isNot, "none"), f) && t(SmartRule(.stack, .isNot, "inStack"), plain) && !t(SmartRule(.stack, .isNot, "inStack"), f))
    }

    // MARK: dates

    @Test func dateOperators() {
        func d(_ s: String, _ h: Int = 12) -> Date { Self.day(s, h) }
        func at(_ date: Date?) -> SmartPhotoFacts { var f = photo("a.jpg", info: PhotoInfo(fileName: "a.jpg", captureDate: date)); f.editDate = date; return f }
        let may1 = at(d("2026-05-01", 18)), today = at(d("2026-12-21", 9)), none = at(nil)
        #expect(t(SmartRule(.captureDate, .is, "2026-05-01"), may1) && !t(SmartRule(.captureDate, .is, "2026-05-02"), may1))
        #expect(t(SmartRule(.captureDate, .isNot, "2026-05-02"), may1) && t(SmartRule(.captureDate, .isNot, "2026-05-02"), none))
        #expect(t(SmartRule(.captureDate, .isAfter, "2026-04-30"), may1) && !t(SmartRule(.captureDate, .isAfter, "2026-05-01"), may1))
        #expect(t(SmartRule(.captureDate, .isBefore, "2026-05-02"), may1) && !t(SmartRule(.captureDate, .isBefore, "2026-05-01"), may1))
        #expect(t(SmartRule(.captureDate, .inRange, "2026-05-01", "2026-05-01"), may1))      // the whole of both days
        #expect(t(SmartRule(.captureDate, .inRange, "2026-06-01", "2026-04-01"), may1))      // either order
        #expect(!t(SmartRule(.captureDate, .inRange, "2026-05-02", "2026-06-01"), may1))
        #expect(t(SmartRule(.captureDate, .isToday), today) && !t(SmartRule(.captureDate, .isToday), may1))
        #expect(t(SmartRule(.captureDate, .inLast, "1", unit: .months), at(d("2026-11-25"))))
        #expect(!t(SmartRule(.captureDate, .inLast, "1", unit: .months), at(d("2026-11-15"))))
        #expect(t(SmartRule(.captureDate, .inLast, "8", unit: .months), may1) && !t(SmartRule(.captureDate, .inLast, "7", unit: .months), may1))
        #expect(t(SmartRule(.captureDate, .inLast, "1", unit: .years), may1))
        #expect(t(SmartRule(.captureDate, .inLast, "2", unit: .weeks), at(d("2026-12-10"))))
        #expect(t(SmartRule(.captureDate, .inLast, "6", unit: .hours), today) && !t(SmartRule(.captureDate, .inLast, "2", unit: .hours), today))
        #expect(t(SmartRule(.captureDate, .notInLast, "30", unit: .days), may1) && !t(SmartRule(.captureDate, .notInLast, "30", unit: .days), today))
        #expect(!t(SmartRule(.captureDate, .inLast, "30", unit: .days), none) && !t(SmartRule(.captureDate, .notInLast, "30", unit: .days), none))
        #expect(!t(SmartRule(.captureDate, .inLast, "1", unit: .days), at(d("2026-12-25"))))   // the future isn't "in the last"
        #expect(t(SmartRule(.editDate, .inLast, "2", unit: .days), at(d("2026-12-20"))))
        #expect(SmartRule.parseDate("2026/05/01", calendar: Self.cal) == Self.cal.date(from: DateComponents(year: 2026, month: 5, day: 1)))
        #expect(SmartRule.parseDate("garbage") == nil)
        #expect(!t(SmartRule(.captureDate, .is, "garbage"), may1))
    }

    // MARK: groups

    @Test func matchAllAnyNoneAndNesting() {
        let a = photo("a.jpg", LibraryMetadata(rating: 5, label: .red)), b = photo("b.jpg", LibraryMetadata(rating: 5))
        let c = photo("c.jpg", LibraryMetadata(rating: 1, label: .red)), d = photo("d.jpg")
        let five = SmartRule(.rating, .is, "5"), red = SmartRule(.labelColor, .is, "red")
        func names(_ g: SmartRuleGroup) -> [String] { g.filter([a, b, c, d], ctx).map(\.master.lastPathComponent) }
        #expect(names(SmartRuleGroup(match: .all, rules: [five, red])) == ["a.jpg"])
        #expect(names(SmartRuleGroup(match: .any, rules: [five, red])) == ["a.jpg", "b.jpg", "c.jpg"])
        #expect(names(SmartRuleGroup(match: .none, rules: [five, red])) == ["d.jpg"])
        #expect(names(SmartRuleGroup()) == ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])          // no rules: everything
        // five stars and (red or none of: rating ≥ 1) — nested twice
        let nested = SmartRuleGroup(match: .all, [.rule(five), .group(SmartRuleGroup(match: .any, [
            .rule(red), .group(SmartRuleGroup(match: .none, rules: [SmartRule(.rating, .atLeast, "1")]))]))])
        #expect(names(nested) == ["a.jpg"])
        let anyOfNested = SmartRuleGroup(match: .any, [.group(SmartRuleGroup(match: .all, rules: [five, red])), .rule(SmartRule(.rating, .is, "0"))])
        #expect(names(anyOfNested) == ["a.jpg", "d.jpg"])
        #expect(nested.allRules.count == 3)
        #expect(nested.needs.isEmpty)
        #expect(SmartRuleGroup(rules: [SmartRule(.camera, .contains, "x")]).needs == .exif)
        #expect(SmartRuleGroup(rules: [SmartRule(.cropped, .isTrue)]).needs == .develop)
    }

    @Test func everyFieldHasOperatorsAndADefaultRuleItOffers() {
        for f in SmartField.allCases {
            #expect(!f.operators.isEmpty, "\(f)")
            #expect(f.operators.contains(f.defaultRule.op), "\(f)")
            if f.kind == .choice { #expect(!f.choices.isEmpty, "\(f)") }
            #expect(f.group == nil || SmartField.groups.contains(f.group!), "\(f)")
            // a default rule never crashes on an empty photo
            _ = f.defaultRule.matches(photo("x.jpg"), ctx)
        }
        #expect(SmartOperator.isEmpty.label(for: .keywords) == "are empty")
        #expect(SmartRule(.rating, .atLeast, "3").summary == "Rating is greater than or equal to 3")
        #expect(SmartRule(.captureDate, .inLast, "2", unit: .weeks).summary == "Capture Date is in the last 2 weeks")
    }

    // MARK: JSON, compact syntax, .lrsmcol

    @Test func rulesRoundTripThroughJSON() throws {
        let g = SmartRuleGroup(match: .any, [.rule(SmartRule(.rating, .inRange, "2", "4")),
                                             .group(SmartRuleGroup(match: .none, rules: [SmartRule(.captureDate, .inLast, "3", unit: .weeks), SmartRule(.cropped, .isTrue)]))])
        let data = try JSONEncoder().encode(g)
        #expect(try JSONDecoder().decode(SmartRuleGroup.self, from: data) == g)
        // a number value in JSON reads as text
        let hand = #"{"match":"all","rules":[{"field":"rating","operator":"atLeast","value":4}]}"#
        let r = try JSONDecoder().decode(SmartRuleGroup.self, from: Data(hand.utf8))
        #expect(r.allRules == [SmartRule(.rating, .atLeast, "4")])
    }

    @Test func compactSyntax() throws {
        let g = try SmartRuleSyntax.parse(#"rating >= 4; label is Red; keywords contains "beach sea"; capture inLast 2 weeks; any(camera contains sony; lens words 35mm); flag is pick; treatment is bw; cropped; edited today; rating range 2..4; capture range 2026-01-01 2026-02-01"#)
        let r = g.allRules
        #expect(r[0] == SmartRule(.rating, .atLeast, "4"))
        #expect(r[1] == SmartRule(.labelColor, .is, "red"))
        #expect(r[2] == SmartRule(.keywords, .contains, "beach sea"))
        #expect(r[3] == SmartRule(.captureDate, .inLast, "2", unit: .weeks))
        #expect(r[4] == SmartRule(.camera, .contains, "sony") && r[5] == SmartRule(.lens, .containsWords, "35mm"))
        if case .group(let inner) = g.items[4] { #expect(inner.match == .any) } else { Issue.record("not a group") }
        #expect(r[6] == SmartRule(.pickFlag, .is, "flagged") && r[7] == SmartRule(.treatment, .is, "blackAndWhite"))
        #expect(r[8] == SmartRule(.cropped, .isTrue) && r[9] == SmartRule(.editDate, .isToday))
        #expect(r[10] == SmartRule(.rating, .inRange, "2", "4") && r[11] == SmartRule(.captureDate, .inRange, "2026-01-01", "2026-02-01"))
        // printed and read back the same
        #expect(try SmartRuleSyntax.parse(SmartRuleSyntax.format(g)) == g)
        #expect(try SmartRuleSyntax.parse("capture > 2026-01-01").allRules == [SmartRule(.captureDate, .isAfter, "2026-01-01")])
        #expect(try SmartRuleSyntax.parse("edited inLast 3d").allRules == [SmartRule(.editDate, .inLast, "3", unit: .days)])
        #expect(throws: SmartFormatError.self) { try SmartRuleSyntax.parse("nosuchfield is 3") }
        #expect(throws: SmartFormatError.self) { try SmartRuleSyntax.parse("rating contains 3") }     // not a rating operator
        #expect(throws: SmartFormatError.self) { try SmartRuleSyntax.parse("label is teal") }
        #expect(throws: SmartFormatError.self) { try SmartRuleSyntax.parse("any(rating is 3") }
    }

    /// As Lightroom Classic exports it (Collections panel ▸ Export Smart Collection Settings…).
    static let lrsmcol = """
    s = {
    \tid = "F0D2C2F7-5B2B-4D5B-9D8E-5D2F2B0E1A11",
    \tinternalName = "Best Sony",
    \ttitle = "Best Sony",
    \ttype = "LibrarySmartCollection",
    \tvalue = {
    \t\t{
    \t\t\tcriteria = "rating",
    \t\t\toperation = ">=",
    \t\t\tvalue = 4,
    \t\t\tvalue2 = 0,
    \t\t},
    \t\t{
    \t\t\tcriteria = "camera",
    \t\t\toperation = "any",
    \t\t\tvalue = "sony",
    \t\t\tvalue2 = "",
    \t\t},
    \t\t{
    \t\t\tcriteria = "captureTime",
    \t\t\toperation = "inLast",
    \t\t\tvalue = 90,
    \t\t\t_units = "days",
    \t\t},
    \t\t{
    \t\t\t{
    \t\t\t\tcriteria = "pick",
    \t\t\t\toperation = "==",
    \t\t\t\tvalue = 1,
    \t\t\t},
    \t\t\t{
    \t\t\t\tcriteria = "labelColor",
    \t\t\t\toperation = "==",
    \t\t\t\tvalue = "red",
    \t\t\t},
    \t\t\tcombine = "union",
    \t\t},
    \t\t{
    \t\t\tcriteria = "sharedToMobile",   -- something Photon has no data for
    \t\t\toperation = "==",
    \t\t\tvalue = true,
    \t\t},
    \t\tcombine = "intersect",
    \t},
    \tversion = 0,
    }
    """

    @Test func readsLightroomsSmartCollectionSettings() throws {
        let i = try LightroomSmartCollection.read(Self.lrsmcol)
        #expect(i.name == "Best Sony")
        #expect(i.rules.match == .all)
        #expect(i.rules.items.count == 4)
        #expect(i.rules.allRules == [SmartRule(.rating, .atLeast, "4", "0"), SmartRule(.camera, .contains, "sony"),
                                     SmartRule(.captureDate, .inLast, "90", unit: .days),
                                     SmartRule(.pickFlag, .is, "flagged"), SmartRule(.labelColor, .is, "red")])
        if case .group(let g) = i.rules.items[3] { #expect(g.match == .any) } else { Issue.record("no group") }
        #expect(i.skipped == ["sharedToMobile == true"])
        // written back and read again: the same rules
        let out = LightroomSmartCollection.write(name: i.name, rules: i.rules)
        #expect(out.contains("type = \"LibrarySmartCollection\"") && out.contains("combine = \"union\""))
        let again = try LightroomSmartCollection.read(out)
        #expect(again.name == "Best Sony" && again.skipped.isEmpty)
        #expect(again.rules.allRules.map { SmartRule($0.field, $0.op, $0.value, $0.op == .inRange ? $0.value2 : "", unit: $0.unit) }
                == i.rules.allRules.map { SmartRule($0.field, $0.op, $0.value, $0.op == .inRange ? $0.value2 : "", unit: $0.unit) })
        #expect(throws: SmartFormatError.self) { try LightroomSmartCollection.read("s = { value = { ") }
    }

    @Test func everyRuleSurvivesLightroomsFormat() throws {
        // each field's every operator, written as .lrsmcol and read back
        var rules: [SmartRule] = []
        for f in SmartField.allCases {
            for op in f.operators {
                var r = f.defaultRule; r.op = op
                if f.kind == .text || f.kind == .multiText { r.value = "abc" }
                if f.kind == .date, op != .inLast, op != .notInLast { r.value = "2026-05-01"; r.value2 = op == .inRange ? "2026-06-01" : "" }
                if op == .inRange, f.kind != .date { r.value = "2"; r.value2 = "4" }
                if op.valueCount < 2 { r.value2 = "" }
                if op.valueCount == 0 { r.value = "" }
                rules.append(r)
            }
        }
        let g = SmartRuleGroup(match: .none, rules: rules)
        let back = try LightroomSmartCollection.read(LightroomSmartCollection.write(name: "All", rules: g))
        #expect(back.skipped.isEmpty)
        #expect(back.rules.match == .none)
        func norm(_ r: SmartRule) -> String {
            let v = SmartRule.parseNumber(r.value).map { String(format: "%.4f", $0) } ?? r.value
            return "\(r.field) \(r.op) \(r.op.valueCount > 0 ? v : "") \(r.op == .inRange ? r.value2 : "") \(r.op == .inLast || r.op == .notInLast ? r.unit.rawValue : "")"
        }
        #expect(back.rules.allRules.map(norm) == rules.map(norm))
    }

    // MARK: the library

    @Test func collectionsLibraryOperations() throws {
        var lib = CollectionLibrary()
        let a = URL(fileURLWithPath: "/tmp/shoot/a.jpg"), b = URL(fileURLWithPath: "/private/tmp/shoot/b.jpg")
        let travel = try lib.create("Travel", kind: .set)
        let dubai = try lib.create("Dubai", kind: .collection, in: travel, photos: [a, b, a])
        #expect(lib[dubai]?.photos.count == 2)
        #expect(lib.path(of: dubai) == "Travel/Dubai")
        #expect(lib.find("Travel/Dubai")?.id == dubai && lib.find("dubai")?.id == dubai && lib.find(String(dubai.uuidString.prefix(8)))?.id == dubai)
        #expect(throws: CollectionError.nameTaken("dubai")) { try lib.create("dubai", kind: .smart, in: travel) }
        #expect(throws: CollectionError.emptyName) { try lib.create("  ", kind: .collection) }
        #expect(throws: CollectionError.notASet("Dubai")) { try lib.create("X", kind: .collection, in: dubai) }
        _ = try lib.create("Dubai", kind: .collection)                     // the same name elsewhere is fine
        // /tmp and /private/tmp are the same photo
        #expect(try lib.add([URL(fileURLWithPath: "/private/tmp/shoot/a.jpg")], to: dubai) == 0)
        #expect(lib.collections(containing: URL(fileURLWithPath: "/private/tmp/shoot/b.jpg")).map(\.name) == ["Dubai"])
        #expect(lib.membership[CollectionLibrary.key(a)] == ["Dubai"])
        #expect(lib.catalogFolders == [CollectionLibrary.folderKey(URL(fileURLWithPath: "/tmp/shoot"))])
        #expect(try lib.remove([a], from: dubai) == 1)
        let smart = try lib.create("Five", kind: .smart, in: travel, rules: SmartRuleGroup(rules: [SmartRule(.rating, .is, "5")]))
        #expect(throws: CollectionError.self) { try lib.add([a], to: smart) }
        #expect(throws: CollectionError.self) { try lib.setTarget(smart) }
        try lib.setTarget(dubai)
        #expect(lib.targetCollection?.name == "Dubai")
        try lib.rename(dubai, to: "Dubai Marina")
        #expect(throws: CollectionError.nameTaken("Five")) { try lib.rename(dubai, to: "Five") }
        let copy = try lib.duplicate(travel)
        #expect(lib[copy]?.name == "Travel Copy" && lib.children(of: copy).map(\.name) == ["Dubai Marina", "Five"])
        #expect(lib.children(of: copy).first?.photos == lib[dubai]?.photos)
        let copy2 = try lib.duplicate(travel)
        #expect(lib[copy2]?.name == "Travel Copy 2")
        #expect(throws: CollectionError.loop) { try lib.move(travel, into: travel) }
        // deleting a set deletes what's in it, and the target goes back to the Quick Collection
        lib.delete(travel)
        #expect(lib[dubai] == nil && lib[smart] == nil && lib.target == nil)
        #expect(lib[copy] != nil)
    }

    @Test func panelRowsSortAndFilter() throws {
        var lib = CollectionLibrary.withDefaults()
        let set = try #require(lib.find("Smart Collections"))
        #expect(lib.children(of: set.id).map(\.name) == ["Colored Red", "Five Stars", "Past Month", "Recently Modified", "Video Files", "Without Keywords"])
        _ = try lib.create("Zebra", kind: .collection)
        _ = try lib.create("Alpha", kind: .smart)
        #expect(lib.children(of: nil).map(\.name) == ["Alpha", "Smart Collections", "Zebra"])
        lib.sortByKind = true
        #expect(lib.children(of: nil).map(\.name) == ["Smart Collections", "Alpha", "Zebra"])
        #expect(lib.rows().map(\.depth) == [0, 1, 1, 1, 1, 1, 1, 0, 0])
        #expect(lib.rows(expanded: []).count == 3)                               // the set closed
        let found = lib.rows(expanded: [], filter: "five")                       // its set shows with it
        #expect(found.map(\.collection.name) == ["Smart Collections", "Five Stars"])
    }

    @Test func storeRoundTripAndDefaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collections-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CollectionStore(folder: dir)
        // never saved: Lightroom's Smart Collections set
        let fresh = store.load()
        #expect(fresh.collections.filter { $0.kind == .smart }.map(\.name).sorted() == ["Colored Red", "Five Stars", "Past Month", "Recently Modified", "Video Files", "Without Keywords"])
        let id = try store.update { lib in try lib.create("Picks", kind: .collection, photos: [URL(fileURLWithPath: "/tmp/x/a.jpg")]) }
        try store.update { try $0.setTarget(id) }
        let back = store.load()
        #expect(back[id]?.photos == [CollectionLibrary.key(URL(fileURLWithPath: "/tmp/x/a.jpg"))] && back.target == id)
        #expect(back == { var l = fresh; l.collections = back.collections; l.target = id; l.catalogFolders = back.catalogFolders; return l }())
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(text.contains("\"version\" : 1"))
        // a newer or damaged entry doesn't lose the rest
        let damaged = text.replacingOccurrences(of: "\"kind\" : \"collection\"", with: "\"kind\" : \"hologram\"")
        try damaged.write(to: store.file, atomically: true, encoding: .utf8)
        #expect(store.load().collections.count == back.collections.count)
        #expect(CollectionStore.orderKey(id) == "collection:" + id.uuidString)
    }

    // MARK: reading photos from disk

    @Test func factsComeFromSidecarsXMPAndEXIF() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("smart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let a = jpeg(tmp, "a.jpg", captured: "2026:12:20 10:00:00"), b = jpeg(tmp, "b.jpg")
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5, keywords: ["beach"]), for: a)
        var s = EditSettings(); s.light.exposure = 1
        try Sidecar.save(s, for: b)
        var lib = CollectionLibrary()
        let picks = try lib.create("Picks", kind: .collection, photos: [b])
        lib.noteFolders([tmp])
        let items = SmartCatalog.items(inFolders: lib.catalogFolders)
        #expect(items.map(\.id.lastPathComponent) == ["a.jpg", "b.jpg"])
        let cache = SmartCatalog.FactsCache()
        let g = SmartRuleGroup(match: .any, rules: [SmartRule(.rating, .is, "5"), SmartRule(.hasAdjustments, .isTrue)])
        let facts = SmartCatalog.facts(items, needs: g.needs.union(.exif), membership: lib.membership, cache: cache)
        #expect(facts[0].metadata.rating == 5 && facts[0].info?.pixelSize == CGSize(width: 24, height: 16))
        #expect(facts[0].info?.captureDate != nil && facts[0].editDate != nil)
        #expect(facts[1].hasAdjustments && facts[1].collections == ["Picks"])
        #expect(g.filter(facts).count == 2)
        #expect(SmartRuleGroup(rules: [SmartRule(.collection, .contains, "picks")]).filter(facts).map(\.id.lastPathComponent) == ["b.jpg"])
        // read again from the cache, and again from disk after a change
        #expect(SmartCatalog.facts(items, needs: .exif, membership: [:], cache: cache)[0].metadata.rating == 5)
        Thread.sleep(forTimeInterval: 1.1)                       // a new modification time
        try Sidecar.saveMetadata(LibraryMetadata(rating: 2), for: a)
        #expect(SmartCatalog.facts(items, needs: [], membership: [:], cache: cache)[0].metadata.rating == 2)
        // a collection's photos as they are on disk, gone ones left out
        try lib.add([tmp.appendingPathComponent("gone.jpg"), a], to: picks)
        #expect(SmartCatalog.items(of: lib[picks]!).map(\.id.lastPathComponent) == ["b.jpg", "a.jpg"])
    }

    private func jpeg(_ folder: URL, _ name: String, captured: String? = nil) -> URL {
        let w = 24, h = 16
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                         provider: CGDataProvider(data: Data(repeating: 120, count: w * h * 4) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = folder.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [:]
        if let captured { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: captured] }
        CGImageDestinationAddImage(d, cg, props as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        return url
    }

    /// 5,000 photos with several rules: evaluating is quick enough for the main thread.
    @Test func evaluatingFiveThousandPhotosIsQuick() {
        let facts = (0..<5000).map { i in
            photo("IMG_\(i).jpg", LibraryMetadata(rating: i % 6, label: i % 7 == 0 ? .red : .none, keywords: i % 3 == 0 ? ["beach", "sunset"] : []),
                  info: PhotoInfo(fileName: "x", captureDate: Self.day("2026-12-01"), iso: 100 * (i % 32), camera: "ILCE-7M4"))
        }
        let g = SmartRuleGroup(match: .all, [.rule(SmartRule(.rating, .atLeast, "3")), .rule(SmartRule(.keywords, .contains, "beach")),
                                             .group(SmartRuleGroup(match: .any, rules: [SmartRule(.captureDate, .inLast, "1", unit: .months), SmartRule(.camera, .contains, "canon")]))])
        let t0 = Date()
        let n = g.filter(facts, ctx).count
        let ms = Date().timeIntervalSince(t0) * 1000
        #expect(n > 0)
        #expect(ms < 200, "took \(ms) ms")
    }
}
