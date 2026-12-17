import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

@Suite struct LightroomViewTests {
    @Test func infoLinesReadLikeLightroom() {
        #expect(PhotoInfo.shutter(1.0 / 250) == "1/250 sec")
        #expect(PhotoInfo.shutter(0.5) == "0.5 sec")
        #expect(PhotoInfo.shutter(2) == "2 sec")
        let i = PhotoInfo(fileName: "a.jpg", pixelSize: CGSize(width: 6000, height: 4000), exposureTime: 1.0 / 125,
                          fNumber: 4, iso: 200, focalLength: 35, lens: "RF35mm F1.8", camera: "Canon EOS R6")
        #expect(i.exposureLine == "1/125 sec at f/4.0, ISO 200")
        #expect(i.lensLine == "35 mm (RF35mm F1.8)")
        #expect(i.info1() == ["a.jpg", "6000 × 4000"])
        #expect(i.info1(croppedSize: CGSize(width: 3000, height: 2000)).last == "3000 × 2000")
        #expect(i.info2() == ["a.jpg", "1/125 sec at f/4.0, ISO 200", "35 mm (RF35mm F1.8)", "Canon EOS R6"])
        #expect(PhotoInfo(fileName: "b.png").info2() == ["b.png"])
        let d = PhotoInfo.exifDate("2024:05:01 18:30:12")
        #expect(d.map { Calendar.current.component(.hour, from: $0) } == 18)
    }

    @Test func infoIsReadFromAFile() throws {
        let url = TestImages.dir().appendingPathComponent("info.jpg")
        TestImages.write(TestImages.cgImage(64, 32) { _, _ in (120, 120, 120) }, to: url, type: .jpeg,
                         props: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifFNumber: 2.8]])
        let i = PhotoInfo.read(url)
        #expect(i.fileName == "info.jpg")
        #expect(i.pixelSize == CGSize(width: 64, height: 32))
        #expect(i.exposureLine == "1/250 sec at f/2.8")
    }

    @Test func cyclesWrap() {
        #expect(InfoOverlay.off.cycled == .info1 && InfoOverlay.info2.cycled == .off)
        #expect(LightsOut.on.cycled == .dim && LightsOut.dim.cycled == .off && LightsOut.off.cycled == .on)
        #expect(LightsOut.dim.coverOpacity == 0.8)
        #expect(ScreenMode.fullScreenHidePanels.cycled == .normal)
        #expect(CropGuide.goldenSpiral.cycled == .thirds)
    }

    @Test func cropGuidesStayInTheBoxAndTurn() {
        for g in CropGuide.allCases {
            for o in 0..<4 {
                for (a, b) in g.lines(orientation: o) {
                    for p in [a, b] { #expect(p.x >= -1e-9 && p.x <= 1 + 1e-9 && p.y >= -1e-9 && p.y <= 1 + 1e-9, "\(g)") }
                }
            }
        }
        #expect(CropGuide.thirds.lines().count == 4)
        let t0 = CropGuide.triangle.lines(orientation: 0).map { "\($0.0)\($0.1)" }
        let t1 = CropGuide.triangle.lines(orientation: 1).map { "\($0.0)\($0.1)" }
        #expect(t0 != t1)
        #expect(CropGuide.triangle.lines(orientation: 2).map { "\($0.0)\($0.1)" } == t0)     // two orientations
        #expect(CropGuide.thirds.orientations == 1)
    }

    @Test func swappingTheCropKeepsItsCentreAndTurnsIt() {
        let size = CGSize(width: 6000, height: 4000)
        let c = CropRect(x: 0.25, y: 0.25, w: 0.5, h: 0.3, ratio: .r3x2)      // 3000 × 1200 px
        let s = CropKeys.swapOrientation(c, imageSize: size)
        #expect(abs(s.w * size.width - 1200) < 0.5 && abs(s.h * size.height - 3000) < 0.5)
        #expect(abs((s.x + s.w / 2) - 0.5) < 1e-9 && abs((s.y + s.h / 2) - (0.25 + 0.15)) < 0.2)
        #expect(s.y >= 0 && s.y + s.h <= 1 + 1e-9)
        #expect(s.ratio == .r3x2)
        // a full-frame landscape crop turns into the biggest portrait that fits
        let full = CropKeys.swapOrientation(CropRect(), imageSize: size)
        #expect(abs(full.h - 1) < 1e-9)
        #expect(abs(full.w * size.width - 4000 * 4000 / 6000) < 0.5)
    }

    @Test func clippingPreviewLightsOnlyClippedChannels() {
        func render(_ c: CIColor, _ kind: ClippingPreview) -> [Float] {
            let img = CIImage(color: c).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2))
            let out = ClippingPreview.apply(img, kind)
            var px = [Float](repeating: 0, count: 4)
            CIContext(options: [.workingColorSpace: NSNull()]).render(out, toBitmap: &px, rowBytes: 16,
                                                                      bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return px
        }
        #expect(render(CIColor(red: 1, green: 0.5, blue: 0.2), .highlights) == [1, 0, 0, 1])
        #expect(render(CIColor(red: 0.5, green: 0.5, blue: 0.5), .highlights) == [0, 0, 0, 1])
        #expect(render(CIColor(red: 0, green: 0.5, blue: 0.5), .shadows) == [0, 1, 1, 1])
        #expect(render(CIColor(red: 0.5, green: 0.5, blue: 0.5), .shadows) == [1, 1, 1, 1])
    }

    @Test func basicSliderKeysCycleAndStep() {
        #expect(BasicSliderKeys.step(nil, by: 1) == \EditSettings.light.exposure)
        #expect(BasicSliderKeys.step(nil, by: -1) == \EditSettings.light.saturation)
        #expect(BasicSliderKeys.step(\EditSettings.light.saturation, by: 1) == \EditSettings.light.exposure)
        #expect(BasicSliderKeys.step(\EditSettings.light.exposure, by: 1) == \EditSettings.light.contrast)
        #expect(BasicSliderKeys.title(\EditSettings.light.whites) == "Whites")
        #expect(BasicSliderKeys.adjusted(0, key: \.light.exposure, up: true, large: false) == 0.1)
        #expect(BasicSliderKeys.adjusted(0, key: \.light.exposure, up: true, large: true) == 0.33)
        #expect(BasicSliderKeys.adjusted(4.95, key: \.light.exposure, up: true, large: true) == 5)
        #expect(BasicSliderKeys.adjusted(10, key: \.light.contrast, up: false, large: false) == 5)
        #expect(BasicSliderKeys.adjusted(-90, key: \.light.blacks, up: false, large: true) == -100)
    }
}
