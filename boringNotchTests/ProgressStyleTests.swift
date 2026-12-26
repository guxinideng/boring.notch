import Defaults
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class ProgressStyleTests: XCTestCase {
    private var input = ProgressInput(
        progress: 0.5, isPlaying: true, isDragging: false, tint: RGB(0.9, 0.5, 0.4), track: "一")
    private var date = Date(timeIntervalSinceReferenceDate: 1000)

    private func run(_ motion: ProgressMotion, _ seconds: Double, style: ProgressStyle = .star, reduceMotion: Bool = false) {
        for _ in 0..<Int((seconds * 60).rounded()) {
            date += 1.0 / 60
            motion.step(to: date, input: input, style: style, reduceMotion: reduceMotion)
        }
    }

    func testOpensAtTheCurrentPlaceWithoutATransition() {
        let motion = ProgressMotion()
        run(motion, 0.02)
        XCTAssertEqual(motion.shown, 0.5)
        XCTAssertEqual(motion.tint, input.tint)
        XCTAssertNil(motion.burst)
    }

    func testNewTrackBurstsThenStartsOverInTheNewColour() {
        let motion = ProgressMotion()
        run(motion, 0.1)
        (input.track, input.progress, input.tint) = ("二", 0, RGB(0.3, 0.6, 0.9))
        run(motion, 0.4)
        XCTAssertNotNil(motion.burst)
        XCTAssertEqual(motion.shown, 0.5, accuracy: 0.001, "散开时留在原地，不滑回起点")
        run(motion, 2)
        XCTAssertNil(motion.burst)
        XCTAssertEqual(motion.shown, 0, accuracy: 0.001)
        XCTAssertEqual(motion.size, 1)
        XCTAssertEqual(motion.tint.z, 0.9, accuracy: 0.01)
    }

    func testSkippingTracksQuicklyUsesTheShortTransition() {
        let motion = ProgressMotion()
        run(motion, 0.1)
        input.track = "二"
        run(motion, 2)
        (input.track, input.progress) = ("三", 0)
        run(motion, 0.1)
        XCTAssertNil(motion.burst)
        run(motion, 1)
        XCTAssertEqual(motion.shown, 0, accuracy: 0.001)
        XCTAssertEqual(motion.opacity, 1, accuracy: 0.01)
    }

    func testPausingAndReducedMotionSettleDown() {
        let motion = ProgressMotion()
        run(motion, 0.1)
        input.isPlaying = false
        run(motion, 3)
        XCTAssertEqual(motion.energy, 0, accuracy: 0.001)

        let calm = ProgressMotion()
        (input.isPlaying, input.isDragging) = (true, true)
        run(calm, 0.5, reduceMotion: true)
        input.track = "四"
        run(calm, 0.1, reduceMotion: true)
        XCTAssertEqual(calm.energy, 0)
        XCTAssertEqual(calm.loose, 0)
        XCTAssertNil(calm.burst)
    }

    func testMoonGrowsFromCrescentToFull() {
        let centre = CGPoint(x: 0, y: 0), left = CGPoint(x: -4, y: 0), right = CGPoint(x: 5.5, y: 0)
        let crescent = ProgressPainter.moonShape(phase: 0.12, radius: 6)
        XCTAssertTrue(crescent.contains(right))
        XCTAssertFalse(crescent.contains(centre))
        let full = ProgressPainter.moonShape(phase: 1, radius: 6)
        XCTAssertTrue(full.contains(left) && full.contains(centre) && full.contains(right))
    }

    func testReadableColourIsBrightEnoughAndKeepsItsHue() {
        XCTAssertGreaterThan(RGB.readable(.black).min(), 0.5)
        for color in [RGB(0.1, 0.1, 0.8), RGB(0.95, 0.5, 0.1), RGB(0.3, 0.05, 0.1)] {
            let shown = RGB.readable(NSColor(srgbRed: color.x, green: color.y, blue: color.z, alpha: 1))
            XCTAssertGreaterThan((shown * RGB(0.2126, 0.7152, 0.0722)).sum(), 0.49)
            XCTAssertEqual(VividColor.hue(shown), VividColor.hue(color), accuracy: 0.01)
        }
    }

    func testPicksTheStandoutColourInsteadOfAMuddyAverage() throws {
        let gray = [RGB](repeating: RGB(0.5, 0.5, 0.52), count: 70)
        let red = [RGB](repeating: RGB(0.85, 0.12, 0.15), count: 20), blue = [RGB](repeating: RGB(0.2, 0.3, 0.5), count: 10)
        let picked = try XCTUnwrap(VividColor.pick(from: gray + red + blue))
        XCTAssertEqual(picked.x, 0.85, accuracy: 0.01)
        XCTAssertLessThan(picked.y, 0.2)
        // 黑白封面、零星几个彩点，都不算有显眼的颜色。
        XCTAssertNil(VividColor.pick(from: gray))
        XCTAssertNil(VividColor.pick(from: gray + [RGB(1, 0, 0)]))
        // 深色封面挑出来的颜色也要够亮。
        XCTAssertEqual(try XCTUnwrap(VividColor.pick(from: Array(repeating: RGB(0.1, 0.12, 0.3), count: 50))).z, 0.5, accuracy: 0.01)
    }

    func testVideosKeepThePlainBarUntilChosenOtherwise() {
        XCTAssertEqual(Defaults.Keys.progressStyle.defaultValue, .star)
        XCTAssertEqual(Defaults.Keys.videoProgressStyle.defaultValue, .plain)
        XCTAssertTrue(ProgressStyle.allCases.contains(.plain))
    }
}
