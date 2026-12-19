import CoreGraphics
import Testing
@testable import PhotonCore

@Suite struct NavigatorTests {
    @Test func presetsAndTheirZoom() {
        let img = CGSize(width: 800, height: 1200), view = CGSize(width: 910, height: 768)
        #expect(NavigatorZoom.fit.zoom(image: img, view: view, backing: 2) == nil)
        #expect(NavigatorZoom.ratio(1, 1).zoom(image: img, view: view, backing: 2) == 1)
        #expect(NavigatorZoom.ratio(1, 4).zoom(image: img, view: view, backing: 2) == 0.25)
        // FILL: the photo covers the view (the wider side wins)
        let fill = NavigatorZoom.fill.zoom(image: img, view: view, backing: 2)!
        #expect(abs(fill - 910.0 / 800 * 2) < 1e-9)
        #expect(NavigatorZoom("3:1") == .ratio(3, 1) && NavigatorZoom("fit") == .fit && NavigatorZoom("0:1") == nil)
        #expect(NavigatorZoom.menu.first?.description == "1:4" && NavigatorZoom.menu.last?.description == "11:1")
        #expect(NavigatorZoom.matching(nil, image: img, view: view, backing: 2, custom: .ratio(3, 1)) == .fit)
        #expect(NavigatorZoom.matching(3.0, image: img, view: view, backing: 2, custom: .ratio(3, 1)) == .ratio(3, 1))
        #expect(NavigatorZoom.matching(fill, image: img, view: view, backing: 2, custom: .ratio(3, 1)) == .fill)
        #expect(NavigatorZoom.matching(1.7, image: img, view: view, backing: 2, custom: .ratio(3, 1)) == nil)
    }

    @Test func theFrameIsWhatTheViewShows() {
        let r = NavigatorFrame.visible(corners: [CGPoint(x: 200, y: -50), CGPoint(x: 600, y: -50), CGPoint(x: 200, y: 300), CGPoint(x: 600, y: 300)],
                                       image: CGSize(width: 800, height: 600))
        #expect(r == CGRect(x: 0.25, y: 0, width: 0.5, height: 0.5))
    }
}
