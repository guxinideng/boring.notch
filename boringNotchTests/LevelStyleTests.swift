import Defaults
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class LevelStyleTests: XCTestCase {
    func testOnlyVolumeAndBrightnessUseTheNewArt() {
        XCTAssertEqual(LevelKind(.volume), .volume)
        XCTAssertEqual(LevelKind(.brightness), .brightness)
        XCTAssertEqual(LevelKind(.backlight), .brightness)
        XCTAssertNil(LevelKind(.mic))
        XCTAssertNil(LevelKind(.music))
    }

    func testValueGlidesAndEachChangeGivesAKick() {
        let motion = LevelMotion()
        var date = Date(timeIntervalSinceReferenceDate: 0)
        func run(_ value: Double, _ seconds: Double, reduceMotion: Bool = false) {
            for _ in 0..<Int(seconds * 60) {
                date += 1.0 / 60
                motion.step(to: date, value: value, reduceMotion: reduceMotion)
            }
        }
        run(0.5, 0.05)
        XCTAssertEqual(motion.shown, 0.5)
        run(0.5, 2)
        XCTAssertEqual(motion.kick, 0, accuracy: 0.01)
        run(0.75, 0.05)
        XCTAssertGreaterThan(motion.kick, 0.7)
        XCTAssertTrue((0.5..<0.75).contains(motion.shown))
        run(0.75, 1)
        XCTAssertEqual(motion.shown, 0.75, accuracy: 0.001)
        run(3, 1, reduceMotion: true)
        XCTAssertEqual(motion.shown, 1, accuracy: 0.001)
        XCTAssertEqual(motion.kick, 0, accuracy: 0.01)
    }

    func testEveryStyleWidensTheNotch() {
        for style in LevelStyle.allCases {
            XCTAssertGreaterThanOrEqual(style.size(notchWidth: 185).width, 185 + 76, style.name)
        }
    }

    func testRimStaysInsideTheNotch() {
        let size = CGSize(width: 211, height: 39.5)
        let bounds = LevelPainter.rimPath(in: size, corners: (6, 14)).boundingRect
        XCTAssertEqual(bounds.minX, 9.5, accuracy: 0.01)
        XCTAssertEqual(bounds.maxX, size.width - 9.5, accuracy: 0.01)
        XCTAssertEqual(bounds.maxY, size.height - 3.5, accuracy: 0.01)
        XCTAssertGreaterThan(bounds.minY, 0)
    }
}
