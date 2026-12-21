import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Where a Grid / filmstrip drag drops (the insertion bar) and the User Order it makes.
struct LibraryDropSpotTests {
    /// 7 photos in a grid of 3 columns: 100×120 cells, 6 apart, from 10,10.
    func grid(_ count: Int = 7, columns: Int = 3) -> [Int: CGRect] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { i in
            (i, CGRect(x: 10 + CGFloat(i % columns) * 106, y: 10 + CGFloat(i / columns) * 126, width: 100, height: 120))
        })
    }
    let ids = ["a", "b", "c", "d", "e", "f", "g"].map { URL(fileURLWithPath: "/private/tmp/shoot/\($0).jpg") }
    func names(_ u: [URL]) -> [String] { u.map { $0.deletingPathExtension().lastPathComponent } }

    @Test func aCellsHalvesAreBeforeAndAfterIt() {
        let g = grid()
        // cell 4 (row 2, middle): 116…216 × 136…256
        #expect(LibraryDropSpot.at(CGPoint(x: 130, y: 190), cells: g, count: 7) == LibraryDropSpot(cell: 4, after: false))
        #expect(LibraryDropSpot.at(CGPoint(x: 200, y: 190), cells: g, count: 7) == LibraryDropSpot(cell: 4, after: true))
        #expect(LibraryDropSpot(cell: 4, after: false).gap == 4)
        #expect(LibraryDropSpot(cell: 4, after: true).gap == 5)
    }

    @Test func pastTheLastCellOfARowIsAfterIt() {
        let g = grid()
        // right of cell 2 (row 1's last): 222…322; the pointer at 400
        #expect(LibraryDropSpot.at(CGPoint(x: 400, y: 50), cells: g, count: 7) == LibraryDropSpot(cell: 2, after: true))
        // left of the first cell of row 2
        #expect(LibraryDropSpot.at(CGPoint(x: 2, y: 190), cells: g, count: 7) == LibraryDropSpot(cell: 3, after: false))
        // in the gap between two rows: the nearer row
        #expect(LibraryDropSpot.at(CGPoint(x: 30, y: 132), cells: g, count: 7) == LibraryDropSpot(cell: 0, after: false))
        #expect(LibraryDropSpot.at(CGPoint(x: 30, y: 135), cells: g, count: 7) == LibraryDropSpot(cell: 3, after: false))
        // between two cells of a row: the nearer cell's side
        #expect(LibraryDropSpot.at(CGPoint(x: 111, y: 50), cells: g, count: 7) == LibraryDropSpot(cell: 0, after: true))
        #expect(LibraryDropSpot.at(CGPoint(x: 114, y: 50), cells: g, count: 7) == LibraryDropSpot(cell: 1, after: false))
    }

    @Test func theEndOfTheGrid() {
        let g = grid()
        // the last row has only cell 6; right of it, and anywhere below the grid
        #expect(LibraryDropSpot.at(CGPoint(x: 300, y: 300), cells: g, count: 7) == LibraryDropSpot(cell: 6, after: true))
        #expect(LibraryDropSpot.at(CGPoint(x: 20, y: 600), cells: g, count: 7) == LibraryDropSpot(cell: 6, after: true))
        #expect(LibraryDropSpot(cell: 6, after: true).gap == 7)
        // above the first row: the first row
        #expect(LibraryDropSpot.at(CGPoint(x: 20, y: -40), cells: g, count: 7) == LibraryDropSpot(cell: 0, after: false))
    }

    /// A lazy grid lays out only the rows on screen: below them isn't the end unless the last row is there.
    @Test func belowLaidOutRowsThatArentTheLastIsTheNearestRow() {
        let g = grid().filter { $0.key < 3 }
        #expect(LibraryDropSpot.at(CGPoint(x: 20, y: 600), cells: g, count: 7) == LibraryDropSpot(cell: 0, after: false))
        #expect(LibraryDropSpot.at(CGPoint(x: 20, y: 600), cells: [:], count: 7) == nil)
    }

    @Test func theFilmstripIsOneRow() {
        let strip = Dictionary(uniqueKeysWithValues: (0..<5).map { i in (i, CGRect(x: 10 + CGFloat(i) * 92, y: 8, width: 86, height: 70)) })
        #expect(LibraryDropSpot.at(CGPoint(x: 15, y: 40), cells: strip, count: 5, wraps: false) == LibraryDropSpot(cell: 0, after: false))
        #expect(LibraryDropSpot.at(CGPoint(x: 120, y: 40), cells: strip, count: 5, wraps: false) == LibraryDropSpot(cell: 1, after: false))
        #expect(LibraryDropSpot.at(CGPoint(x: 170, y: 40), cells: strip, count: 5, wraps: false) == LibraryDropSpot(cell: 1, after: true))
        #expect(LibraryDropSpot.at(CGPoint(x: 900, y: 40), cells: strip, count: 5, wraps: false) == LibraryDropSpot(cell: 4, after: true))
        // above or below the strip's thumbnails is still that row
        #expect(LibraryDropSpot.at(CGPoint(x: 120, y: 100), cells: strip, count: 5, wraps: false) == LibraryDropSpot(cell: 1, after: false))
    }

    @Test func theBarSitsInTheMiddleOfTheGap() {
        let g = grid()
        // between cells 0 (…110) and 1 (116…): x 113, from either side
        let a = LibraryDropSpot(cell: 0, after: true).bar(cells: g, spacing: 6, width: 2)
        let b = LibraryDropSpot(cell: 1, after: false).bar(cells: g, spacing: 6, width: 2)
        #expect(a == CGRect(x: 112, y: 10, width: 2, height: 120))
        #expect(a == b)
        // after the last cell of the row: right of it
        #expect(LibraryDropSpot(cell: 2, after: true).bar(cells: g, spacing: 6, width: 2)?.midX == 325)
        #expect(LibraryDropSpot(cell: 9, after: true).bar(cells: g, spacing: 6) == nil)
    }

    @Test func droppingAfterOrBeforeACell() {
        // a after c
        #expect(names(LibraryDropSpot.order(dropping: [ids[0]], at: 3, in: ids)) == ["b", "c", "a", "d", "e", "f", "g"])
        // e before b
        #expect(names(LibraryDropSpot.order(dropping: [ids[4]], at: 1, in: ids)) == ["a", "e", "b", "c", "d", "f", "g"])
        // b to the end, and to the start
        #expect(names(LibraryDropSpot.order(dropping: [ids[1]], at: 7, in: ids)) == ["a", "c", "d", "e", "f", "g", "b"])
        #expect(names(LibraryDropSpot.order(dropping: [ids[1]], at: 0, in: ids)) == ["b", "a", "c", "d", "e", "f", "g"])
    }

    @Test func selectedPhotosMoveTogetherInTheirOrder() {
        // b, d and f (dragged in any order) after e
        let moving = [ids[5], ids[1], ids[3]]
        #expect(names(LibraryDropSpot.order(dropping: moving, at: 5, in: ids)) == ["a", "c", "e", "b", "d", "f", "g"])
        // before a
        #expect(names(LibraryDropSpot.order(dropping: moving, at: 0, in: ids)) == ["b", "d", "f", "a", "c", "e", "g"])
        // into a gap beside a dragged photo: before the next photo that isn't moving
        #expect(LibraryDropSpot.target(gap: 3, shown: ids, moving: moving) == ids[4])
        #expect(names(LibraryDropSpot.order(dropping: moving, at: 3, in: ids)) == ["a", "c", "b", "d", "f", "e", "g"])
        // after the last photo, which is moving
        #expect(LibraryDropSpot.target(gap: 6, shown: ids, moving: [ids[6]]) == nil)
    }

    @Test func aPhotoDroppedBesideItselfStaysPut() {
        #expect(names(LibraryDropSpot.order(dropping: [ids[2]], at: 2, in: ids)) == names(ids))
        #expect(names(LibraryDropSpot.order(dropping: [ids[2]], at: 3, in: ids)) == names(ids))
    }
}
