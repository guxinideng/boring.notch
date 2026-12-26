import XCTest
@testable import boringNotch

@MainActor
final class ElasticScrollerTests: XCTestCase {
    private func scroller(content: CGFloat) -> ElasticScroller {
        let s = ElasticScroller()
        s.updateSizes(viewport: 140, content: content)
        return s
    }

    func testReversingAcrossRestNeverJumps() {
        let s = scroller(content: 80)
        var time = 1.0
        s.beginDrag(at: time)
        for delta in Array(repeating: CGFloat(4), count: 20) + Array(repeating: -4, count: 45) {
            let before = s.offset
            time += 1.0 / 60
            s.drag(by: delta, at: time)
            XCTAssertLessThanOrEqual(abs(s.offset - before), 4)
        }
        XCTAssertLessThan(s.offset, 0)
    }

    func testGrabbingDuringSpringContinuesFromCurrentPosition() {
        let s = scroller(content: 80)
        s.beginDrag(at: 1)
        for i in 1...20 { s.drag(by: 6, at: 1 + Double(i) / 60) }
        s.endDrag(at: 1.6)
        for _ in 0..<4 { s.advanceSpring(by: 1.0 / 60) }
        let middle = s.offset
        XCTAssertGreaterThan(middle, 1)
        s.beginDrag(at: 1.7)
        XCTAssertEqual(s.offset, middle)
        s.drag(by: -2, at: 1.71)
        XCTAssertLessThanOrEqual(abs(s.offset - middle), 2)
    }

    func testSpringReturnsToRestWithoutOscillating() {
        let s = scroller(content: 80)
        s.beginDrag(at: 1)
        for i in 1...20 { s.drag(by: 6, at: 1 + Double(i) / 60) }
        s.endDrag(at: 2)
        var previous = s.offset
        for _ in 0..<120 where s.isSpringing {
            s.advanceSpring(by: 1.0 / 60)
            XCTAssertLessThanOrEqual(s.offset, previous)
            XCTAssertGreaterThanOrEqual(s.offset, 0)
            previous = s.offset
        }
        XCTAssertEqual(s.offset, 0)
        XCTAssertFalse(s.isSpringing)
    }

    func testMomentumBouncesOffTheBottomAndSettlesThere() {
        let s = scroller(content: 300)
        s.beginDrag(at: 1)
        s.drag(by: -20, at: 1.016)
        s.endDrag(at: 1.02)
        for i in 1...40 { s.momentum(by: -12, at: 1.02 + Double(i) / 60) }
        var lowest = s.offset
        for _ in 0..<120 { s.advanceSpring(by: 1.0 / 60); lowest = min(lowest, s.offset) }
        XCTAssertLessThan(lowest, -161)
        XCTAssertEqual(s.offset, -160)
    }

    func testFocusAppliesWhicheverMeasurementArrivesFirst() {
        let s = ElasticScroller()
        s.focus(rowTop: 90, margin: 14)
        s.updateSizes(viewport: 140)
        XCTAssertEqual(s.offset, 0)
        s.updateSizes(content: 300)
        XCTAssertEqual(s.offset, -76)
        s.wheel(by: 20)
        s.focus(rowTop: 90, margin: 14)
        XCTAssertEqual(s.offset, -56, "用户动过之后不再自动定位")
    }

    func testPinnedRowReachesTheTopEvenWhenLittleFollows() {
        let clamped = ElasticScroller()
        clamped.updateSizes(viewport: 100, content: 200)
        clamped.focus(rowTop: 170, margin: 14)
        XCTAssertEqual(clamped.offset, -100)
        let pinned = ElasticScroller()
        pinned.updateSizes(viewport: 100, content: 200)
        pinned.focus(rowTop: 170, margin: 14, pins: true)
        XCTAssertEqual(pinned.offset, -156)
        // 往上翻得到，往下翻不过那一行。
        pinned.wheel(by: 500)
        XCTAssertEqual(pinned.offset, 0)
        pinned.wheel(by: -500)
        XCTAssertEqual(pinned.offset, -156)
    }
}
