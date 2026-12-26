import AppKit
import XCTest
@testable import boringNotch

@MainActor
final class NotchDustTests: XCTestCase {
    /// 100×20 的图：左右各一个亮块，中间和其余部分是黑的。
    private func makeSnapshot() -> DustSnapshot {
        var pixels = [UInt8](repeating: 0, count: 100 * 20 * 4)
        for y in 0..<20 {
            for x in 0..<100 {
                let offset = (y * 100 + x) * 4
                pixels[offset + 3] = 255
                if (5..<10).contains(y), (10..<20).contains(x) || (80..<90).contains(x) {
                    pixels[offset] = 200
                }
            }
        }
        return DustSnapshot(width: 100, height: 20, scale: 2, colorSpace: CGColorSpaceCreateDeviceRGB(), pixels: pixels)
    }

    private func bytes(of image: CGImage) -> [UInt8] {
        var copy = DustSnapshot(width: image.width, height: image.height, scale: 2, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                pixels: [UInt8](repeating: 0, count: image.width * image.height * 4))
        copy.draw { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        return copy.pixels
    }

    func testOnlyVisiblePixelsBecomeDust() {
        XCTAssertEqual(makeSnapshot().particles().count, 100)
    }

    func testDustDriftsAwayFromTheNotch() {
        for particle in makeSnapshot().particles() {
            XCTAssertEqual(particle.driftX < 0, particle.x < 50)
        }
    }

    func testStartsExactlyInPlaceAndEndsGone() throws {
        let snapshot = makeSnapshot()
        let particles = snapshot.particles()
        for particle in particles {
            let start = particle.state(at: 0)
            XCTAssertEqual(start.x, particle.x)
            XCTAssertEqual(start.y, particle.y)
            XCTAssertEqual(start.opacity, 1)
            XCTAssertEqual(particle.state(at: 1).opacity, 0, accuracy: 0.001)
        }
        let first = bytes(of: try XCTUnwrap(snapshot.render(particles, progress: 0)))
        for offset in stride(from: 0, to: first.count, by: 4) {
            XCTAssertEqual(first[offset], snapshot.pixels[offset])
        }
        let last = bytes(of: try XCTUnwrap(snapshot.render(particles, progress: 1)))
        XCTAssertFalse(last.contains { $0 > 0 })
    }

    func testGatheringComesFromTheNotchAndEndsInPlace() throws {
        let snapshot = makeSnapshot()
        let particles = snapshot.particles()
        for particle in particles {
            XCTAssertEqual(particle.arrival(at: 1).opacity, 0)
            XCTAssertEqual(particle.arrivalX > 0, particle.x < 50)
            // 全程不越过内容的外缘太多，也就不会飘到菜单栏上。
            for progress in stride(from: Float(1), through: 0, by: -0.05) {
                let outward = (particle.arrival(at: progress).x - particle.x) * (particle.x < 50 ? -1 : 1)
                XCTAssertLessThan(outward, 12)
            }
            let end = particle.arrival(at: 0)
            XCTAssertEqual(end.x, particle.x, accuracy: 0.001)
            XCTAssertEqual(end.y, particle.y, accuracy: 0.001)
            XCTAssertEqual(end.opacity, 1)
        }
    }

    func testOuterEdgeLeavesFirst() {
        let left = makeSnapshot().particles().filter { $0.x < 50 }
        func average(_ column: Float) -> Float {
            let starts = left.filter { $0.x == column }.map(\.start)
            return starts.reduce(0, +) / Float(starts.count)
        }
        XCTAssertTrue(left.filter { $0.x == 10 }.allSatisfy { $0.start <= 0.16 })
        XCTAssertGreaterThan(average(19), 0.07)
    }

    func testNothingToDissolveWithoutAWindow() {
        let dust = NotchDust()
        XCTAssertFalse(dust.dissolve())
        XCTAssertFalse(dust.gather {})
    }
}
