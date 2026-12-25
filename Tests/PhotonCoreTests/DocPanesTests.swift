import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Window ▸ Arrange: the panes, their tabs and places.
struct DocPanesTests {
    private static func made(_ n: Int) -> (DocPanes, [UUID]) {
        var p = DocPanes()
        let w = (0..<n).map { _ in UUID() }
        for x in w { p.add(x, beside: nil) }
        return (p, w)
    }

    @Test(arguments: DocPanes.Arrangement.allCases) func everyArrangementHoldsEveryWindow(_ a: DocPanes.Arrangement) {
        for n in 1...9 {
            var (p, w) = Self.made(n)
            let before = p
            p.arrange(a, active: w[n / 2])
            guard n >= a.needs else { #expect(p == before); continue }
            #expect(Set(p.windows) == Set(w) && p.windows.count == n && p.panes.allSatisfy { $0.front != nil })
            #expect(p.pane(of: w[n / 2])?.front == w[n / 2], "the active one shows")
            if a == .tabs { #expect(p.windows == w && !p.isTiled) }
            // whole points, inside the area, never one over another
            let f = Array(p.frames(in: CGSize(width: 1001, height: 703)).values)
            #expect(f.count == p.panes.count)
            for (i, r) in f.enumerated() {
                #expect(r.minX >= 0 && r.minY >= 0 && r.maxX <= 1001 && r.maxY <= 703 && r.width > 50 && r == r.integral)
                for s in f[(i + 1)...] { #expect(!r.intersects(s)) }
            }
            #expect(f.map(\.maxX).max() == 1001 && f.map(\.maxY).max() == 703)
        }
    }

    @Test func theShapesAreWhatTheirNamesSay() {
        func shape(_ a: DocPanes.Arrangement, _ n: Int) -> [Int] { var (p, w) = Self.made(n); p.arrange(a, active: w[0]); return p.columns.map(\.panes.count) }
        #expect(shape(.tileVertical, 4) == [1, 1, 1, 1] && shape(.tileHorizontal, 4) == [4])
        #expect(shape(.twoVertical, 5) == [1, 1] && shape(.twoHorizontal, 2) == [2] && shape(.threeStacked, 3) == [1, 2])
        #expect(shape(.four, 4) == [2, 2] && shape(.six, 7) == [2, 2, 2])
        #expect(shape(.tile, 2) == [1, 1] && shape(.tile, 5) == [1, 2, 2] && shape(.tile, 9) == [3, 3, 3])
    }

    @Test func windowsComeGoAndMove() {
        var (p, w) = Self.made(4)
        #expect(p.panes[0].front == w[3])
        p.arrange(.twoVertical, active: w[0])                                     // [0] | [1 2 3]
        #expect(p.panes.map(\.tabs) == [[w[0]], [w[1], w[2], w[3]]])
        p.show(w[2])
        let n = UUID()
        p.add(n, beside: w[0])
        #expect(p.panes[0].tabs == [w[0], n] && p.panes[0].front == n)
        p.remove(w[2])
        #expect(p.panes[1].tabs == [w[1], w[3]] && p.panes[1].front == w[3])
        p.move(w[1], to: p.panes[0].id, before: w[0])
        #expect(p.panes[0].tabs == [w[1], w[0], n] && p.panes[0].front == w[1])
        p.move(w[3], to: p.panes[0].id)                                            // the right pane is empty: gone
        #expect(!p.isTiled && p.windows == [w[1], w[0], n, w[3]])
        for x in p.windows { p.remove(x) }
        #expect(p.panes.count == 1 && p.windows.isEmpty)
    }

    @Test func windowsFloatAndComeBack() {
        var d = DocWindows()
        let w = (0..<4).map { _ in UUID() }
        for x in w { d.add(x, beside: nil) }
        d.arrange(.twoVertical, active: w[0])
        let g = d.float(w[2])
        #expect(g != nil && d.group(of: w[2]) == g && d.main.windows == [w[0], w[1], w[3]] && d.windows == [w[0], w[1], w[3], w[2]])
        #expect(d.float(w[2]) == g && d.floating.count == 1)                                 // alone in its window already
        let n = UUID()
        d.add(n, beside: w[2])
        #expect(d[g].windows == [w[2], n] && d.shown == [w[0], w[1], n])
        d.show(w[2])
        #expect(d.pane(of: n)?.front == w[2])
        d.move(w[2], to: d.main.panes[0].id, before: w[0])
        #expect(d.main.panes[0].tabs == [w[2], w[0]] && d[g].windows == [n])
        d.move(n, to: d.main.panes[1].id)
        #expect(d.floating.isEmpty && d.main.windows.count == 5)
        d.floatAll()
        #expect(d.floating.count == 5 && d.main.windows.isEmpty && d.main.panes.count == 1)
        d.move(w[1], to: d.main.panes[0].id)                                                  // into the empty main window
        #expect(d.main.windows == [w[1]] && d.floating.count == 4)
        d.arrange(.tabs, active: w[3])
        #expect(d.floating.isEmpty && Set(d.main.windows) == Set(w + [n]) && d.main.panes.count == 1 && d.main.panes[0].front == w[3])
        for x in d.windows { d.float(x); d.remove(x) }
        #expect(d == { var e = DocWindows(); e[nil] = d.main; return e }() && d.windows.isEmpty)
    }

    @Test func placesForFloatingWindows() {
        let area = CGRect(x: 40, y: 30, width: 1000, height: 700)
        for n in 1...9 {
            let t = DocWindows.places(n, cascade: false, in: area), c = DocWindows.places(n, cascade: true, in: area)
            #expect(t.count == n && c.count == n && (t + c).allSatisfy { area.contains($0) && $0.width > 100 })
            for i in t.indices { for j in t.indices where j > i { #expect(!t[i].intersects(t[j])) } }
            if n > 1 { #expect(c[1].minX > c[0].minX && c[1].minY > c[0].minY) }
        }
    }

    @Test func dividersShareTheRoom() {
        var (p, w) = Self.made(3)
        p.arrange(.threeStacked, active: w[0])
        let size = CGSize(width: 1005, height: 605), all = p.dividers(in: size), start = p
        #expect(all.map(\.divider) == [.init(column: 0), .init(column: 1, row: 0)])
        #expect(all[0].frame == CGRect(x: 500, y: 0, width: 5, height: 605) && all[1].frame == CGRect(x: 505, y: 300, width: 500, height: 5))
        p.drag(.init(column: 0), by: 100, from: start, in: size)
        #expect(p.frames(in: size)[p.panes[0].id]?.width == 600)
        p.drag(.init(column: 0), by: -9000, from: start, in: size)
        #expect(p.frames(in: size)[p.panes[0].id]?.width == 120)
        p.drag(.init(column: 1, row: 0), by: 50, from: start, in: size)
        #expect(p.frames(in: size)[p.panes[1].id]?.height == 350 && p.frames(in: size)[p.panes[0].id]?.width == 500)
        p.drag(.init(column: 1, row: 5), by: 50, from: start, in: size)               // no such bar
        #expect(p.frames(in: size)[p.panes[1].id]?.height == 350)
    }
}
