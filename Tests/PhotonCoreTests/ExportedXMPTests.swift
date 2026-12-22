import Foundation
import Testing
@testable import PhotonCore

/// A JPEG exported from Lightroom carries the settings it was made with, marked as applied already.
@Suite struct ExportedXMPTests {
    private func xmp(_ more: String) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.50" crs:Contrast2012="+21" crs:HasSettings="True" \(more)/></rdf:RDF></x:xmpmeta>
        """.utf8)
    }

    @Test func settingsAlreadyInThePixelsArentAppliedAgain() {
        #expect(XMPDevelop.settings(xmp: xmp(#"crs:AlreadyApplied="True""#), isRAW: false) == nil)
        #expect(XMPDevelop.settings(xmp: xmp(#"crs:AlreadyApplied="False""#), isRAW: false)?.light.exposure == 0.5)
        #expect(XMPDevelop.settings(xmp: xmp(""), isRAW: false)?.light.contrast == 21)
    }
}
