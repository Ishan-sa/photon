import CoreGraphics
import Testing
@testable import PhotonCore

/// Where the Grid's and the filmstrip's cells go (the recycling collection view lays out only the
/// cells in view with it).
struct LibraryGridGeometryTests {
    private func grid(_ cell: CGFloat = 180, count: Int, width: CGFloat = 910, height: CGFloat = 769) -> LibraryGridGeometry {
        var g = LibraryGridGeometry(itemSize: CGSize(width: cell, height: cell), spacing: 6, inset: (10, 10, 10, 10), horizontal: false)
        g.layout(count: count, viewport: CGSize(width: width, height: height))
        return g
    }

    @Test func gridColumnsFitAndRowsAreCentred() {
        // 910 wide, 10 each side: 890 for cells of 180 + 6 → 4 columns (4×186 − 6 = 738), 76 left over each side
        let g = grid(count: 10)
        #expect(g.columns == 4)
        #expect(g.frame(0) == CGRect(x: 86, y: 10, width: 180, height: 180))
        #expect(g.frame(3).maxX == CGFloat(910 - 86))
        #expect(g.frame(4) == CGRect(x: 86, y: 196, width: 180, height: 180))
        // three rows; the content is at least the viewport
        #expect(g.contentSize == CGSize(width: 910, height: 769))
        let tall = grid(count: 5000)
        #expect(tall.contentSize.height == CGFloat(10 + 1250 * 186 - 6 + 10))
    }

    @Test func aNarrowViewKeepsOneColumn() {
        let g = grid(400, count: 3, width: 300)
        #expect(g.columns == 1)
        #expect(g.frame(2).minY == CGFloat(10 + 2 * 406))
    }

    @Test func cellsInAnAreaAreFoundWithoutTheRest() {
        let g = grid(count: 5000)
        // rows 100…103 (each 186 high): whole rows of 4
        let r = g.indices(in: CGRect(x: 0, y: 10 + 100 * 186, width: 910, height: 3 * 186 + 1))
        #expect(r == 400..<416)
        for i in r { #expect(g.frame(i).intersects(CGRect(x: 0, y: 10 + 100 * 186, width: 910, height: 3 * 186 + 1))) }
        #expect(!g.frame(r.lowerBound - 1).intersects(CGRect(x: 0, y: 10 + 100 * 186, width: 910, height: 3 * 186 + 1)))
        #expect(g.indices(in: CGRect(x: 0, y: -500, width: 910, height: 100)) == 0..<0)
        #expect(g.indices(in: CGRect(x: 0, y: 1e7, width: 910, height: 100)) == 0..<0)
        #expect(grid(count: 0).indices(in: CGRect(x: 0, y: 0, width: 910, height: 769)) == 0..<0)
    }

    @Test func theFilmstripIsOneRowCentredInItsHeight() {
        var g = LibraryGridGeometry(itemSize: CGSize(width: 124, height: 99), spacing: 6, inset: (8, 10, 8, 10), horizontal: true)
        g.layout(count: 5000, viewport: CGSize(width: 910, height: 116))
        #expect(g.frame(0) == CGRect(x: 10, y: 8.5, width: 124, height: 99))
        #expect(g.frame(2999).minX == CGFloat(10 + 2999 * 130))
        #expect(g.contentSize == CGSize(width: 10 + 5000 * 130 - 6 + 10, height: 116))
        #expect(g.indices(in: CGRect(x: 130 * 1000, y: 0, width: 910, height: 116)) == 999..<1007)
        // a few photos: the strip is still the viewport's width
        g.layout(count: 3, viewport: CGSize(width: 910, height: 116))
        #expect(g.contentSize.width == 910)
    }

    @Test func dropSpotsWorkOnTheGeometrysFrames() {
        // the insertion bar's maths (LibraryDropSpot) on the cells in view
        let g = grid(count: 12)
        let cells = Dictionary(uniqueKeysWithValues: g.indices(in: CGRect(x: 0, y: 0, width: 910, height: 769)).map { ($0, g.frame($0)) })
        let s = LibraryDropSpot.at(CGPoint(x: g.frame(5).maxX - 10, y: g.frame(5).midY), cells: cells, count: 12)
        #expect(s == LibraryDropSpot(cell: 5, after: true))
        #expect(LibraryDropSpot.at(CGPoint(x: 400, y: 760), cells: cells, count: 12) == LibraryDropSpot(cell: 11, after: true))
    }
}
