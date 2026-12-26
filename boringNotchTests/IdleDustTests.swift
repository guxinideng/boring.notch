import AppKit
import CoreLocation
import XCTest
@testable import boringNotch

@MainActor
final class IdleDustTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func shape(hour: Int, idleMinutes: Double = 0, eventIn minutes: Double? = nil, hovering: Bool = false) -> IdleShape {
        let now = Date(timeIntervalSince1970: Double(hour) * 3600)
        return IdleShape.resolve(
            now: now, nextEvent: minutes.map { now.addingTimeInterval($0 * 60) },
            lastActive: now.addingTimeInterval(-idleMinutes * 60), isHovering: hovering, calendar: utc)
    }

    // MARK: 该是什么样子

    func testMoonAppearsAtNight() {
        XCTAssertEqual([5, 6, 12, 21, 22, 23, 0].map { shape(hour: $0) }, [.moon, .orb, .orb, .orb, .moon, .moon, .moon])
    }

    func testTucksAwayWhenUnusedUnlessHovering() {
        XCTAssertEqual(shape(hour: 12, idleMinutes: 9.9), .orb)
        XCTAssertEqual(shape(hour: 12, idleMinutes: 10), .tucked)
        XCTAssertEqual(shape(hour: 23, idleMinutes: 60), .tucked)
        XCTAssertEqual(shape(hour: 12, idleMinutes: 60, hovering: true), .orb)
    }

    func testCountdownWinsWithinAnHour() {
        XCTAssertEqual(shape(hour: 12, eventIn: 61), .orb)
        XCTAssertEqual(shape(hour: 12, eventIn: 60), .countdown(minutes: 60))
        XCTAssertEqual(shape(hour: 23, idleMinutes: 90, eventIn: 24.2), .countdown(minutes: 25))
        XCTAssertEqual(shape(hour: 12, eventIn: 0), .orb)
        XCTAssertEqual(shape(hour: 12, eventIn: -5), .orb)
    }

    // MARK: 天气

    private let day = Date(timeIntervalSince1970: 6 * 3600)..<Date(timeIntervalSince1970: 18 * 3600)

    private func shape(code: Int, temperature: Double, hour: Double, fetchedHoursAgo: Double = 0, idleMinutes: Double = 0, eventIn: Double? = nil) -> IdleShape {
        let now = Date(timeIntervalSince1970: hour * 3600)
        let report = WeatherReport(
            fetchedAt: now.addingTimeInterval(-fetchedHoursAgo * 3600), temperature: temperature, code: code, daylight: [day])
        return IdleShape.resolve(
            now: now, nextEvent: eventIn.map { now.addingTimeInterval($0 * 60) },
            lastActive: now.addingTimeInterval(-idleMinutes * 60), isHovering: false, weather: report, calendar: utc)
    }

    /// 和时钟小组件的归类一致。
    func testDaytimeFollowsTheWeather() {
        let expected: [(Sky, [Int])] = [
            (.sunny, [0, 1]), (.cloudy, [2, 3]), (.fog, [45, 48]), (.rain, [51, 57, 61, 67, 80, 82]),
            (.snow, [71, 77, 85, 86]), (.storm, [95, 96, 99]),
        ]
        for (sky, codes) in expected {
            for code in codes { XCTAssertEqual(shape(code: code, temperature: 20, hour: 12), .sky(sky), "\(code)") }
        }
        XCTAssertEqual(shape(code: 0, temperature: 29.9, hour: 12), .sky(.sunny))
        XCTAssertEqual([0, 3, 61].map { shape(code: $0, temperature: 30, hour: 12) }, [.sky(.hot), .sky(.hot), .sky(.rain)])
    }

    func testMoonFollowsSunsetWhenTheWeatherIsKnown() {
        XCTAssertEqual([5.9, 6, 17.9, 18, 21].map { shape(code: 0, temperature: 20, hour: $0) },
                       [.moon, .sky(.sunny), .sky(.sunny), .moon, .moon])
    }

    func testOldWeatherIsForgottenAndOthersStillComeFirst() {
        XCTAssertEqual(shape(code: 0, temperature: 20, hour: 12, fetchedHoursAgo: 2.9), .sky(.sunny))
        XCTAssertEqual(shape(code: 0, temperature: 20, hour: 12, fetchedHoursAgo: 3), .orb)
        XCTAssertEqual(shape(code: 0, temperature: 20, hour: 12, idleMinutes: 10), .tucked)
        XCTAssertEqual(shape(code: 0, temperature: 20, hour: 12, eventIn: 25), .countdown(minutes: 25))
    }

    func testReadsTheForecastAndBlursTheLocation() throws {
        let json = #"{"current":{"time":1,"temperature_2m":31.5,"weather_code":2}}"#
        let place = CLLocationCoordinate2D(latitude: 39.9, longitude: 116.4)
        let report = try WeatherReport(data: Data(json.utf8), fetchedAt: day.lowerBound, at: place)
        XCTAssertEqual(report.temperature, 31.5)
        XCTAssertEqual(report.code, 2)
        XCTAssertEqual(report.daylight.count, 4)
        XCTAssertThrowsError(try WeatherReport(data: Data("{}".utf8), fetchedAt: Date(), at: place))
        let url = try XCTUnwrap(WeatherReport.url(for: .init(latitude: 12.345678, longitude: -98.765432))).absoluteString
        XCTAssertTrue(url.contains("latitude=12.35&longitude=-98.77&"), url)
    }

    // MARK: 日出日落

    /// 天气接口给的 2026-12-25 北京日出日落，按太阳完全在地平线下算，所以我们的白天两头各短四五分钟。
    func testDaylightMatchesTheSystemsDefinition() throws {
        let noon = Date(timeIntervalSince1970: 1_798_172_000)
        let days = SunTimes.daylight(around: noon, at: .init(latitude: 39.9, longitude: 116.4))
        let today = try XCTUnwrap(days.first { $0.contains(noon) })
        let later = today.lowerBound.timeIntervalSince1970 - SunTimes.margin - 1_798_155_250
        let earlier = 1_798_188_892 - (today.upperBound.timeIntervalSince1970 - SunTimes.margin)
        XCTAssertTrue((240...360).contains(later), "\(later)")
        XCTAssertTrue((240...360).contains(earlier), "\(earlier)")
        XCTAssertTrue(SunTimes.daylight(around: noon, at: .init(latitude: 80, longitude: 0)).isEmpty)
    }

    func testSystemAppearanceSwitchesOncePerSunriseAndSunset() async {
        var calls: [Bool] = [], saved: [Bool?] = [], works = true
        let follower = SystemAppearanceFollower(last: true, save: { saved.append($0) }) { calls.append($0); return works }
        // 白天一直是白天，用户手动改成深色也不管。
        for _ in 0..<3 { await follower.follow(isDaylight: true)?.value }
        XCTAssertEqual(calls, [])
        for _ in 0..<3 { await follower.follow(isDaylight: false)?.value }
        XCTAssertEqual(calls, [true])
        XCTAssertEqual(saved, [false])
        // 切不成就试三次，不一直试。
        works = false
        for _ in 0..<6 { await follower.follow(isDaylight: true)?.value }
        XCTAssertEqual(calls, [true, false, false, false])
        XCTAssertEqual(saved, [false])
    }

    // MARK: 应用图标

    func testEveryWeatherHasItsOwnIcon() throws {
        let kinds = Sky.allCases.map { DustField.Kind.sky($0) } + [.moon]
        let icons = try kinds.map { try XCTUnwrap(WeatherIcon.png(for: $0)) }
        XCTAssertEqual(Set(icons).count, 8)
        XCTAssertTrue(icons.allSatisfy { NSImage(data: $0)?.size.width == 1024 })
    }

    // MARK: 细尘

    private let layout = DustLayout(
        cover: CGRect(x: 395, y: 10, width: 44, height: 44), idle: CGPoint(x: 862, y: 32), visible: 380...900, unit: 1)

    func testEveryShapeStaysInsideTheNotch() {
        for kind: DustField.Kind in [.orb, .moon, .countdown(fraction: 0.4)] + Sky.allCases.map { .sky($0) } {
            var field = DustField()
            field.settle(as: kind, at: 0)
            for time in stride(from: Float(0), to: 20, by: 0.5) {
                for look in field.looks(at: time, layout: layout) {
                    XCTAssertTrue((838...886).contains(look.x) && (8...56).contains(look.y), "\(kind) \(look)")
                }
            }
        }
    }

    func testStartingPlaybackTurnsTheShapeIntoTheWave() {
        var layout = layout
        layout.wave = CGRect(x: 844, y: 20, width: 36, height: 24)
        var field = DustField()
        field.settle(as: .moon, at: 0)
        _ = field.looks(at: 0, layout: layout)
        field.move(to: .wave, at: 1)
        for time in stride(from: Float(1), through: 2.1, by: 0.1) {
            // 一直留在右边，不会飞到刘海另一侧。
            XCTAssertTrue(field.looks(at: time, layout: layout).allSatisfy { (820...890).contains($0.x) })
        }
        let formed = field.looks(at: 2.1, layout: layout)
        XCTAssertTrue(formed.allSatisfy { (844...880).contains($0.x) && (16...46).contains($0.y) })
        XCTAssertTrue(field.looks(at: 1 + DustField.duration, layout: layout).allSatisfy { $0.opacity < 0.05 })
    }

    func testTuckingEndsInvisibleBehindTheNotch() {
        var field = DustField()
        field.settle(as: .orb, at: 0)
        _ = field.looks(at: 0, layout: layout)
        field.move(to: .tucked, at: 1)
        XCTAssertTrue(field.isMoving(at: 1.5))
        let looks = field.looks(at: 1 + DustField.duration, layout: layout)
        XCTAssertFalse(field.isMoving(at: 1 + DustField.duration))
        XCTAssertTrue(looks.allSatisfy { $0.opacity == 0 && $0.x < 862 - 74 })
    }

    func testCanvasNeverPaintsOutsideTheNotch() throws {
        var canvas = DustCanvas(width: 100, height: 30)
        for x in stride(from: Float(-5), to: 105, by: 0.7) {
            for y in stride(from: Float(-5), to: 35, by: 0.9) {
                canvas.add(x: x, y: y, size: 2, color: SIMD4(repeating: 255), visible: 20...80)
            }
        }
        for y in 0..<30 {
            for x in 0..<100 where x < 20 || x > 80 {
                XCTAssertEqual(canvas.pixels[(y * 100 + x) * 4 + 3], 0)
            }
        }
        XCTAssertEqual(canvas.pixels[(10 * 100 + 50) * 4 + 3], 255)
    }

    // MARK: 换封面

    private func cover(_ value: UInt8) -> CoverPixels {
        CoverPixels(width: 8, height: 8, pixels: (0..<256).map { $0 % 4 == 3 ? 255 : value })
    }

    private func picture(_ morph: CoverMorph, at time: Float) -> [String] {
        var result: [String] = []
        morph.forEach(at: time) { x, y, color in result.append("\(x),\(y),\(color.x)") }
        return result
    }

    private func still(_ value: Int) -> [String] {
        (0..<64).map { "\(Float($0 % 8)),\(Float($0 / 8)),\(Float(value))" }
    }

    func testMorphStartsAsTheOldCoverAndEndsAsTheNewOne() {
        let morph = CoverMorph(from: cover(10), to: cover(200), at: 5, unit: 1)
        XCTAssertEqual(picture(morph, at: 5), still(10))
        XCTAssertNotEqual(picture(morph, at: 5.4), still(10))
        XCTAssertFalse(morph.isFinished(at: 5.7))
        XCTAssertTrue(morph.isFinished(at: 5 + CoverMorph.duration))
        XCTAssertEqual(picture(morph, at: 5 + CoverMorph.duration), still(200))
    }

    func testRapidSkipsGoStraightToTheLatestWithoutAJump() {
        var morph = CoverMorph(from: cover(10), to: cover(100), at: 0, unit: 1)
        var before: [SIMD3<Float>] = [], after: [SIMD3<Float>] = []
        morph.forEach(at: 0.4) { before.append(SIMD3($0, $1, $2.x)) }
        morph.redirect(to: cover(250), at: 0.4)
        morph.forEach(at: 0.4) { after.append(SIMD3($0, $1, $2.x)) }
        XCTAssertEqual(before.count, after.count)
        for (old, new) in zip(before, after) {
            let gap = old - new
            XCTAssertLessThan(max(abs(gap.x), abs(gap.y), abs(gap.z)), 0.01)
        }
        XCTAssertEqual(picture(morph, at: 0.4 + CoverMorph.duration), still(250))
    }

    // MARK: 换歌时封面晚到

    /// 在全屏里才开始放，切回来时封面也要聚出来，不能直接蹦出来。
    func testCoverGathersAfterFullscreenEvenWithoutAnOldPicture() {
        let stage = DustStage()
        stage.show(.hidden(.fullscreen))
        stage.show(.cover)
        XCTAssertEqual(stage.hidesCover, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        // 旧图已经拼好时直接接上，不再来一遍。
        let gathered = DustStage()
        gathered.show(.hidden(.gathering))
        gathered.show(.cover)
        XCTAssertFalse(gathered.hidesCover)
    }

    func testKeepsTheOldCoverWhileTheNewOneLoads() async throws {
        let manager = MusicManager()
        manager.destroy()
        func state(_ title: String, _ color: NSColor?) throws -> PlaybackState {
            let image = color.map { color in NSImage(size: NSSize(width: 8, height: 8), flipped: false) { color.setFill(); $0.fill(); return true } }
            return PlaybackState(bundleIdentifier: "com.apple.Music", isPlaying: true, title: title, lastUpdated: Date(), artwork: image?.tiffRepresentation)
        }
        manager.updateFromPlaybackState(try state("一", .red))
        try await Task.sleep(for: .seconds(0.4))
        let first = manager.albumArt
        XCTAssertFalse(manager.usingAppIconForArtwork)
        manager.updateFromPlaybackState(try state("二", nil))
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertTrue(manager.albumArt === first)
        manager.updateFromPlaybackState(try state("二", .blue))
        try await Task.sleep(for: .seconds(1.3))
        XCTAssertFalse(manager.albumArt === first)
        XCTAssertFalse(manager.usingAppIconForArtwork)
    }
}
