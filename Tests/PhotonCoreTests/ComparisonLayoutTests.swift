import CoreGraphics
import Testing
@testable import PhotonCore

struct SurveyGridTests {
    @Test func emptyAndSingle() {
        #expect(SurveyGrid.fit(count: 0, in: CGSize(width: 800, height: 600)).columns == 0)
        let one = SurveyGrid.fit(count: 1, in: CGSize(width: 800, height: 600), spacing: 8)
        #expect(one.columns == 1 && one.rows == 1)
        #expect(one.cell == CGSize(width: 800, height: 600))
    }

    @Test func wideAreaPutsTwoSideBySide() {
        let g = SurveyGrid.fit(count: 2, in: CGSize(width: 1400, height: 600), aspect: 1.5)
        #expect(g.columns == 2 && g.rows == 1)
    }

    @Test func tallAreaStacks() {
        let g = SurveyGrid.fit(count: 2, in: CGSize(width: 500, height: 1200), aspect: 1.5)
        #expect(g.columns == 1 && g.rows == 2)
    }

    @Test func fourLandscapePhotosMakeTwoByTwo() {
        let g = SurveyGrid.fit(count: 4, in: CGSize(width: 1200, height: 800), aspect: 1.5)
        #expect(g.columns == 2 && g.rows == 2)
    }

    @Test func fiveInAWideAreaUseThreeColumns() {
        let g = SurveyGrid.fit(count: 5, in: CGSize(width: 1500, height: 700), aspect: 1.5)
        #expect(g.columns == 3 && g.rows == 2)
        #expect(g.rowRanges(count: 5) == [0..<3, 3..<5])
    }

    @Test func cellsFitTheArea() {
        for n in 1...20 {
            let size = CGSize(width: 1100, height: 720)
            let g = SurveyGrid.fit(count: n, in: size, spacing: 10, caption: 20)
            #expect(g.columns * g.rows >= n)
            #expect(CGFloat(g.columns) * g.cell.width + CGFloat(g.columns - 1) * 10 <= size.width + 0.01)
            #expect(CGFloat(g.rows) * g.cell.height + CGFloat(g.rows - 1) * 10 <= size.height + 0.01)
            // no empty row
            #expect((g.rows - 1) * g.columns < n)
        }
    }
}

struct CompareCycleTests {
    let items = ["a", "b", "c", "d", "e"]

    @Test func poolIsOtherSelectedPhotosOrEverything() {
        #expect(CompareCycle.pool(items: items, selection: ["a", "c", "e"], select: "a") == ["c", "e"])
        #expect(CompareCycle.pool(items: items, selection: ["a"], select: "a") == ["b", "c", "d", "e"])
    }

    @Test func defaultCandidateFollowsTheSelect() {
        #expect(CompareCycle.defaultCandidate(items: items, selection: ["c"], select: "c") == "d")
        #expect(CompareCycle.defaultCandidate(items: items, selection: ["e"], select: "e") == "a")
        #expect(CompareCycle.defaultCandidate(items: items, selection: ["b", "d", "e"], select: "d") == "e")
        #expect(CompareCycle.defaultCandidate(items: ["a"], selection: ["a"], select: "a") == nil)
    }

    @Test func stepWrapsRoundThePool() {
        #expect(CompareCycle.step("b", by: 1, items: items, selection: ["a"], select: "a") == "c")
        #expect(CompareCycle.step("e", by: 1, items: items, selection: ["a"], select: "a") == "b")
        #expect(CompareCycle.step("b", by: -1, items: items, selection: ["a"], select: "a") == "e")
        #expect(CompareCycle.step("c", by: 1, items: items, selection: ["a", "c", "e"], select: "a") == "e")
    }

    @Test func stepFromOutsideThePoolContinuesFromItsPlace() {
        // the candidate just became the select: carry on from where it sits in the filmstrip
        #expect(CompareCycle.step("c", by: 1, items: items, selection: ["c"], select: "c") == "d")
        #expect(CompareCycle.step("c", by: -1, items: items, selection: ["c"], select: "c") == "b")
    }
}
