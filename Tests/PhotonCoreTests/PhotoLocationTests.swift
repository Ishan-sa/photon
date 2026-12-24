import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// GPS positions: read from EXIF and XMP, set over the photo's own in the sidecar, in Lightroom's
/// `.xmp`, and in exports. The places are public landmarks.
@Suite struct PhotoLocationTests {
    static let eiffel = GPSLocation(latitude: 48.858370, longitude: 2.294481, altitude: 35, direction: 120)!
    static let opera = GPSLocation(latitude: -33.856784, longitude: 151.215297)!
    static let liberty = GPSLocation(latitude: 40.689249, longitude: -74.044500)!

    static func props(_ u: URL) -> [CFString: Any] {
        CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }

    /// A small JPEG with this position and some of what a camera writes about it.
    @discardableResult static func photo(_ dir: URL, _ l: GPSLocation?, _ name: String = "a.jpg", extra: [CFString: Any] = [:]) -> URL {
        let u = dir.appendingPathComponent(name), d = NSMutableData()
        let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
        var p: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:06:01 12:00:00"],
                                  kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Exampleville"]]
        if let l { p[kCGImagePropertyGPSDictionary] = l.properties.merging(extra) { $1 } }
        CGImageDestinationAddImage(dest, TestImages.cgImage(24, 16) { x, y in (UInt8(x * 10), UInt8(y * 15), 90) }, p as CFDictionary)
        CGImageDestinationFinalize(dest)
        try! (d as Data).write(to: u)
        return u
    }

    // MARK: Text

    @Test func text() {
        #expect(GPSLocation(latitude: 49.301111, longitude: -123.143333)?.text == "49°18'4\" N 123°8'36\" W")
        #expect(GPSLocation(latitude: 10.99999999, longitude: 0)?.text == "11°0'0\" N 0°0'0\" E")          // never 60"
        #expect(Self.liberty.decimalText == "40.689249, -74.044500")
        #expect(Self.eiffel.altitudeText == "35.0 m" && Self.eiffel.directionText == "South East (120°)")
        #expect(GPSLocation(latitude: 0, longitude: 0, direction: 359.8)?.directionText == "North (0°)")
    }

    @Test func readsCoordinatesAsPeopleTypeThem() {
        func near(_ s: String, _ lat: Double, _ lon: Double) -> Bool {
            guard let l = GPSLocation(text: s) else { return false }
            return abs(l.latitude - lat) < 1e-4 && abs(l.longitude - lon) < 1e-4
        }
        #expect(near("40.689249, -74.0445", 40.689249, -74.0445))
        #expect(near(" 40.689249 -74.0445 ", 40.689249, -74.0445))
        #expect(near("40.689249 N, 74.0445 W", 40.689249, -74.0445))
        #expect(near("N 40.689249 W 74.0445", 40.689249, -74.0445))
        #expect(near("40.689249° N 74.0445° W", 40.689249, -74.0445))
        #expect(near("74.0445W 40.689249N", 40.689249, -74.0445))                    // either way round
        #expect(near("49°18'4\" N 123°8'36\" W", 49.301111, -123.143333))
        #expect(near("49°18′4″N, 123°8′36″W", 49.301111, -123.143333))
        #expect(near("49 18 4 -123 8 36", 49.301111, -123.143333))
        #expect(near("33°51.407'S 151°12.918'E", -33.856783, 151.2153))
        for l in [Self.eiffel, Self.opera, Self.liberty] {
            #expect(near(l.text, l.latitude, l.longitude) || GPSLocation(text: l.text)!.distance(to: l) < 25)
            #expect(GPSLocation(text: l.decimalText)?.isSame(as: GPSLocation(latitude: l.latitude, longitude: l.longitude)!) == true)
        }
        for bad in ["", "Eiffel Tower", "48.8", "91, 0", "0, 181", "1 2 3", "49 61 0 N 1 0 0 E", "1,2,3,4,5,6,7", "nan, 2", "N S", "40 N 41 N", "1..2, 3", "-, -"] {
            #expect(GPSLocation(text: bad) == nil, "\(bad)")
        }
    }

    @Test func onlyPlacesOnTheGlobe() throws {
        #expect(GPSLocation(latitude: 90.1, longitude: 0) == nil && GPSLocation(latitude: 0, longitude: -180.5) == nil && GPSLocation(latitude: .nan, longitude: 0) == nil)
        let l = try #require(GPSLocation(latitude: 1, longitude: 2, altitude: .infinity, direction: -90))
        #expect(l.altitude == nil && l.direction == 270)
        #expect(abs(Self.eiffel.distance(to: Self.liberty) - 5_837_000) < 15_000)
        #expect(Self.eiffel.moved(latitude: 1, longitude: 2)?.altitude == 35)
    }

    // MARK: Files

    @Test func readsEXIF() throws {
        let d = TestImages.dir()
        for l in [Self.eiffel, Self.opera, Self.liberty] {
            let u = Self.photo(d, l)
            let r = try #require(PhotoLocation.inFiles(u))
            #expect(r.source == .photo && r.location.isSame(as: l), "\(r)")
            #expect(PhotoInfo.read(u).hasGPS && PhotoInfo.read(u).location?.isSame(as: l) == true)
        }
        let below = GPSLocation(latitude: 31.5, longitude: 35.5, altitude: -430)!
        #expect(PhotoLocation.inFiles(Self.photo(d, below))?.location.altitude == -430)
        #expect(PhotoLocation.inFiles(Self.photo(d, nil)) == nil && !PhotoInfo.read(Self.photo(d, nil)).hasGPS)
        // the camera had no fix
        let none = Self.photo(d, GPSLocation(latitude: 0, longitude: 0), "v.jpg", extra: [kCGImagePropertyGPSStatus: "V"])
        #expect(PhotoLocation.inFiles(none) == nil)
    }

    static func xmp(_ gps: String, rating: String = "xmp:Rating=\"2\"") -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/"
          xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(rating) crs:Exposure2012="+0.50" \(gps)/></rdf:RDF></x:xmpmeta>
        """
    }

    @Test func readsLightroomsXMP() throws {
        let d = TestImages.dir(), raw = d.appendingPathComponent("IMG_1.ARW")
        try Data("not a real raw".utf8).write(to: raw)
        let file = d.appendingPathComponent("IMG_1.xmp")
        try Self.xmp(#"exif:GPSVersionID="2.2.0.0" exif:GPSLatitude="33,51.4070S" exif:GPSLongitude="151,12.9178E" exif:GPSAltitude="125/10" exif:GPSAltitudeRef="0" exif:GPSImgDirection="4500/100""#)
            .write(to: file, atomically: true, encoding: .utf8)
        let r = try #require(PhotoLocation.inFiles(raw))
        #expect(r.source == .xmp && r.location.distance(to: Self.opera) < 1 && r.location.altitude == 12.5 && r.location.direction == 45, "\(r)")
        #expect(PhotoInfo.read(raw).location == nil || PhotoInfo.read(raw).hasGPS)
        #expect(GPSLocation.xmpDegrees("40,41,21.3N", "N", "S").map { abs($0 - 40.68925) < 1e-5 } == true)
        for bad in ["", "N", "40,41", "x,41N", "40,41E", "-4,2N"] { #expect(GPSLocation.xmpDegrees(bad, "N", "S") == nil, "\(bad)") }
    }

    @Test func writesTheRAWsXMP() throws {
        let d = TestImages.dir(), raw = d.appendingPathComponent("IMG_1.ARW")
        try Data("not a real raw".utf8).write(to: raw)
        let before = try Data(contentsOf: raw)
        var m = LibraryMetadata(rating: 2, location: .set(Self.eiffel))
        #expect(try !LibraryMetadataXMP.write(m, toSidecarOf: raw))          // no .xmp: none is made
        let file = d.appendingPathComponent("IMG_1.xmp")
        func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }
        // one without the exif namespace, then attributes, then elements
        for start in [LibraryMetadataTests.lightroomXMP(rating: 2, label: nil),
                      Self.xmp(#"exif:GPSLatitude="33,51.4070S" exif:GPSLongitude="151,12.9178E" exif:GPSTimeStamp="2026-06-01T10:00:00Z""#),
                      Self.xmp("").replacingOccurrences(of: "/></rdf:RDF>", with: "><exif:GPSLatitude>33,51.4070S</exif:GPSLatitude><exif:GPSLongitude>151,12.9178E</exif:GPSLongitude></rdf:Description></rdf:RDF>")] {
            try start.write(to: file, atomically: true, encoding: .utf8)
            m.location = .set(Self.eiffel)
            #expect(try LibraryMetadataXMP.write(m, toSidecarOf: raw))
            let t = try text()
            #expect(PhotoLocation.inFiles(raw)?.location.isSame(as: Self.eiffel) == true, "\(t)")
            #expect(t.contains("48,51.502200N") && t.contains("2,17.668860E") && t.contains("crs:Exposure2012=\"+0.50\"") && !t.contains("GPSTimeStamp"))
            #expect(try !LibraryMetadataXMP.write(m, toSidecarOf: raw))      // nothing to change
            m.location = nil                                                 // nothing set here: what's there stays
            m.rating = 3
            #expect(try LibraryMetadataXMP.write(m, toSidecarOf: raw))
            #expect(try text().contains("48,51.502200N"))
            m.location = .removed; m.rating = 2
            #expect(try LibraryMetadataXMP.write(m, toSidecarOf: raw))
            #expect(PhotoLocation.inFiles(raw) == nil)
            let gone = try text()
            #expect(!gone.contains("exif:GPS") && gone.contains("crs:Exposure2012=\"+0.50\""))
        }
        #expect(try Data(contentsOf: raw) == before)
        // beside a JPEG it's never written
        let jpg = Self.photo(d, nil, "b.jpg")
        try Self.xmp("").write(to: d.appendingPathComponent("b.xmp"), atomically: true, encoding: .utf8)
        #expect(try !LibraryMetadataXMP.write(m, toSidecarOf: jpg))
    }

    // MARK: Sidecar

    @Test func keptInTheSidecar() throws {
        let d = TestImages.dir(), u = Self.photo(d, Self.opera), bytes = try Data(contentsOf: u)
        let item = PhotoItem(master: u), copy = item.virtualCopy(1)
        #expect(PhotoLocation.shown(item, own: Sidecar.metadata(for: u)?.location)?.source == .photo)
        try Sidecar.saveMetadata(LibraryMetadata(location: .set(Self.eiffel)), for: u)
        let r = try #require(PhotoLocation.shown(item, own: Sidecar.metadata(for: u)?.location))
        #expect(r.source == .photon && r.location == Self.eiffel)
        #expect(PhotoLocation.shown(copy, own: Sidecar.metadata(for: copy.id)?.location)?.location.isSame(as: Self.opera) == true)     // a copy has its own
        try Sidecar.saveMetadata(LibraryMetadata(rating: 1, location: .removed), for: u)
        #expect(Sidecar.metadata(for: u) == LibraryMetadata(rating: 1, location: .removed))
        #expect(PhotoLocation.shown(item, own: Sidecar.metadata(for: u)?.location) == nil)
        #expect(try Data(contentsOf: u) == bytes)
    }

    @Test func olderSidecarsStayAsTheyWere() throws {
        let old = try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating":3,"flag":"pick","label":"red"}"#.utf8))
        #expect(old == LibraryMetadata(rating: 3, flag: .pick, label: .red) && old.location == nil)
        #expect(!String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("location"))
        // one that can't be right is left out, the rest stays
        for bad in [#"{"latitude":200,"longitude":1}"#, #"{"latitude":1}"#, #""here""#, "{}", "null"] {
            let m = try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating":3,"location":\#(bad)}"#.utf8))
            #expect(m == LibraryMetadata(rating: 3), "\(bad)")
        }
    }

    @Test func changesAndTheirUndoTouchOnlyTheLocation() {
        let a = LibraryMetadata(rating: 2), b = LibraryMetadata(rating: 2, location: .set(Self.eiffel))
        #expect(LibraryMetadata(rating: 5).changed(from: a, to: b) == LibraryMetadata(rating: 5, location: .set(Self.eiffel)))
        #expect(LibraryMetadata(rating: 5, location: .set(Self.eiffel)).changed(from: b, to: a) == LibraryMetadata(rating: 5))
        #expect(!b.isEmpty && !LibraryMetadata(location: .removed).isEmpty)
    }

    @Test func smartCollectionsGoByTheLocationShown() {
        var info = PhotoInfo(fileName: "a.jpg")
        let u = URL(fileURLWithPath: "/x/a.jpg")
        func has(_ l: LocationOverride?, _ i: PhotoInfo) -> Bool {
            var f = SmartPhotoFacts(PhotoItem(master: u), metadata: LibraryMetadata(location: l))
            f.info = i
            return SmartRule(.hasGPS, .isTrue).matches(f)
        }
        #expect(!has(nil, info) && has(.set(Self.eiffel), info))
        info.location = Self.opera
        #expect(info.hasGPS && has(nil, info) && !has(.removed, info))
    }

    // MARK: Saved Locations

    @Test func savedLocations() throws {
        let store = SavedLocationStore(folder: TestImages.dir().appendingPathComponent("library"))
        #expect(store.load().locations.isEmpty && !store.privacy().hides(Self.eiffel))
        let tower = SavedLocation(name: "Tower", center: Self.eiffel, radius: 200, isPrivate: true)
        try store.update { $0.locations = [SavedLocation(name: "Harbour", center: Self.opera, radius: 5), tower] }
        let list = store.load()
        #expect(list.sorted.map(\.name) == ["Harbour", "Tower"] && list.locations[0].radius == 10 && list.named("tower") == tower)
        #expect(list.free("Tower") == "Tower 2" && list.free("Tower", besides: tower.id) == "Tower" && list.free(" ") == "Untitled")
        let near = Self.eiffel.moved(latitude: 48.8590, longitude: 2.2950)!, far = Self.eiffel.moved(latitude: 48.8650, longitude: 2.2950)!
        let p = store.privacy()
        #expect(tower.contains(near) && !tower.contains(far) && p.hides(near) && !p.hides(far) && !p.hides(Self.opera))
    }

    /// A list that can't all be read may have had a private place in it: nothing about where goes out.
    @Test func aDamagedListKeepsEveryLocationPrivate() throws {
        let store = SavedLocationStore(folder: TestImages.dir())
        try Data("{ not json".utf8).write(to: store.file)
        #expect(store.privacy().unreadable && store.privacy().hides(Self.opera))
        try Data(#"{"locations":[{"name":"A","latitude":1,"longitude":2,"radius":50},{"name":"B","latitude":"x"}]}"#.utf8).write(to: store.file)
        #expect(store.load().locations.map(\.name) == ["A"] && store.privacy().unreadable)
        try store.update { $0.locations.append(SavedLocation(name: "C", center: Self.opera)) }
        #expect(store.load().locations.count == 2 && !store.privacy().unreadable)
        #expect(FileManager.default.fileExists(atPath: store.file.path + ".bak"))      // the damaged one is kept
    }

    // MARK: Exports

    @Test func exportsCarryTheLocationShown() throws {
        let d = TestImages.dir(), out = d.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let u = Self.photo(d, Self.opera, extra: [kCGImagePropertyGPSDateStamp: "2026:06:01", kCGImagePropertyGPSSpeed: 3])
        let none = SavedLocationStore(folder: d.appendingPathComponent("lib"))
        func exported(_ own: LocationOverride?, _ o: ExportOptions = ExportOptions(), _ store: SavedLocationStore? = nil, format: ExportOptions.Format = .jpeg) throws -> (GPSLocation?, city: Bool, dict: [CFString: Any]?, bytes: String) {
            try Sidecar.saveMetadata(own.map { LibraryMetadata(rating: 1, label: .red, location: $0) }, for: u)
            var o = o; o.format = format
            let name = "e." + format.rawValue
            #expect(try Exporter(options: o, privacy: (store ?? none).privacy()).export(ExportJob(item: PhotoItem(master: u), settings: EditSettings()), name: name, to: out).error == nil)
            let f = out.appendingPathComponent(name), p = Self.props(f)
            return (GPSLocation(properties: p), (p[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCity] != nil,
                    p[kCGImagePropertyGPSDictionary] as? [CFString: Any], String(decoding: try Data(contentsOf: f), as: UTF8.self))
        }
        var o = ExportOptions(); o.metadata = .all; o.stripLocation = false
        let own = try exported(nil, o)
        #expect(own.0?.isSame(as: Self.opera) == true && own.dict?[kCGImagePropertyGPSDateStamp] != nil)              // as the camera wrote it
        for format in [ExportOptions.Format.jpeg, .tiff] {
            let set = try exported(.set(Self.eiffel), o, format: format)
            #expect(set.0?.isSame(as: Self.eiffel) == true && set.dict?[kCGImagePropertyGPSDateStamp] == nil && set.dict?[kCGImagePropertyGPSSpeed] == nil, "\(String(describing: set.dict))")
            let removed = try exported(.removed, o, format: format)
            #expect(removed.dict == nil && removed.city && !removed.bytes.contains("GPSLatitude"))
        }
        var strip = o; strip.stripLocation = true
        for l in [nil, LocationOverride.set(Self.eiffel)] {
            let s = try exported(l, strip)
            #expect(s.dict == nil && !s.city && !s.bytes.contains("GPSLatitude"))
        }
        for m in [ExportMetadata.copyrightOnly, .copyrightAndContact] {
            var c = o; c.metadata = m
            let r = try exported(.set(Self.eiffel), c)
            #expect(r.dict == nil && !r.bytes.contains("GPSLatitude"))
        }
        // private: by where the library shows the photo, not where the file says
        let store = SavedLocationStore(folder: d.appendingPathComponent("lib2"))
        try store.update { $0.locations = [SavedLocation(name: "Tower", center: Self.eiffel, radius: 100, isPrivate: true), SavedLocation(name: "Harbour", center: Self.opera)] }
        let hidden = try exported(.set(Self.eiffel), o, store)
        #expect(hidden.dict == nil && !hidden.city && !hidden.bytes.contains("GPSLatitude"))
        let shown = try exported(nil, o, store)
        #expect(shown.0?.isSame(as: Self.opera) == true && shown.city)
        try Data("x".utf8).write(to: store.file)
        #expect(try exported(nil, o, store).dict == nil)
    }

    /// A RAW's location from Lightroom's .xmp, or one set in Photon, is in the photos made from it.
    @Test func newPhotosKeepTheLocationShown() throws {
        let d = TestImages.dir(), u = Self.photo(d, Self.opera)
        func owner() -> DNGOwner { DNGOwner(photo: u, properties: Self.props(u)) }
        #expect(abs((owner().latitude ?? 0) - Self.opera.latitude) < 1e-4)
        try Sidecar.saveMetadata(LibraryMetadata(location: .set(Self.liberty)), for: u)
        #expect(owner().latitude == Self.liberty.latitude && owner().longitude == Self.liberty.longitude)
        try Sidecar.saveMetadata(LibraryMetadata(location: .removed), for: u)
        #expect(owner().latitude == nil && owner().longitude == nil)
        #expect(Enhance.metadata(original: LibraryMetadata(location: .removed), stack: false, stackID: "x").enhanced.location == .removed)
    }

    // MARK: Pins

    @Test func pinsGroupWhenZoomedOut() {
        let pts: [(id: Int, point: CGPoint)] = [(0, .init(x: 10, y: 10)), (1, .init(x: 14, y: 10)), (2, .init(x: 100, y: 10)), (3, .init(x: 10, y: 10))]
        let near = MapPins.group(pts, distance: 1)
        #expect(near.map(\.ids) == [[0, 3], [1], [2]] && near[0].point == CGPoint(x: 10, y: 10))
        let mid = MapPins.group(pts, distance: 20)
        #expect(mid.map(\.ids) == [[0, 1, 3], [2]] && abs(mid[0].point.x - 34.0 / 3) < 1e-9)
        #expect(MapPins.group(pts, distance: 1000).map(\.ids) == [[0, 1, 2, 3]])
        #expect(MapPins.group([(id: Int, point: CGPoint)](), distance: 5).isEmpty)
        #expect(MapPins.group([(id: 1, point: CGPoint(x: Double.nan, y: 0))], distance: 5).isEmpty)
        // every photo under one pin, and quickly
        let many = (0..<20_000).map { (id: $0, point: CGPoint(x: Double($0 * 7919 % 5000), y: Double($0 * 104_729 % 5000))) }
        let g = MapPins.group(many, distance: 40)
        #expect(g.reduce(0) { $0 + $1.ids.count } == 20_000 && Set(g.flatMap(\.ids)).count == 20_000)
    }
}
