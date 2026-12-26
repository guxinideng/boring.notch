import XCTest
@testable import boringNotch

@MainActor
final class LyricsParsingTests: XCTestCase {
    func testTimestampsAreRemovedFromEmbeddedLyrics() {
        let lines = LyricsService.shared.parseLRC("[00:00.000] 作词 : 某人\n[00:12.34]第一句\n[01:05.500] 第二句")
        XCTAssertEqual(lines.map(\.text), ["作词 : 某人", "第一句", "第二句"])
        XCTAssertEqual(lines.map(\.time), [0, 12.34, 65.5])
        XCTAssertTrue(LyricsService.shared.parseLRC("没有时间标记的歌词").isEmpty)
    }

    func testAppleMusicCarriageReturnsAreSeparateLines() {
        for newline in ["\r", "\r\n", "\n"] {
            let lines = LyricsService.shared.parseLRC(["[00:01.00]一", "[00:02.00]二", "[00:03.00]三"].joined(separator: newline))
            XCTAssertEqual(lines.map(\.text), ["一", "二", "三"])
        }
    }

    func testLyricWindowFollowsPlayback() {
        let service = LyricsService.shared
        let saved = service.syncedLyrics
        defer { service.syncedLyrics = saved }
        service.syncedLyrics = [(5, "一"), (10, "二")]
        XCTAssertEqual(service.lyricWindow(at: 0), .init(current: "一", next: "二", startTime: 5))
        XCTAssertEqual(service.lyricWindow(at: 10), .init(current: "二", next: nil, startTime: 10))
        service.syncedLyrics = []
        XCTAssertNil(service.lyricWindow(at: 3))
    }

    func testProgressTimeFormat() {
        XCTAssertEqual(PlayerProgressBar.format(155.6), "2:35")
        XCTAssertEqual(PlayerProgressBar.format(3725), "1:02:05")
        XCTAssertEqual(PlayerProgressBar.format(.infinity), "--:--")
    }

    func testTraditionalLyricsBecomeSimplified() {
        XCTAssertEqual("看著妳的頭髮後來卻乾了".simplifiedChinese, "看着你的头发后来却干了")
        XCTAssertEqual("皇后、乾坤、著名、慰藉".simplifiedChinese, "皇后、乾坤、著名、慰藉")
        XCTAssertEqual("Letting Go".simplifiedChinese, "Letting Go")
        let chinese = LyricsService.shared.parseLRC("[00:01.00]愛到心痛\r[00:02.00]讓妳難過")
        XCTAssertEqual(chinese.map(\.text), ["爱到心痛", "让你难过"])
    }

    func testJapaneseSongsAreLeftAlone() {
        let lines = LyricsService.shared.parseLRC("[00:01.00]愛してる\n[00:02.00]永遠")
        XCTAssertEqual(lines.map(\.text), ["愛してる", "永遠"])
    }

    func testLyricsOfThePreviousTrackAreRejected() {
        XCTAssertTrue(LyricsService.isSameTitle("越来越不懂 ", "越来越不懂"))
        XCTAssertTrue(LyricsService.isSameTitle("Letting Go", "letting go"))
        XCTAssertFalse(LyricsService.isSameTitle("Letting Go", "越来越不懂"))
    }

    func testTitleComesFirstAndLyricsGetTheRest() {
        for (title, lyrics) in [(70.0, 200.0), (70, 900), (200, 600)] {
            let layout = HeaderLayout(total: 440, titleNeeds: title, lyricNeeds: lyrics)
            XCTAssertEqual(layout.titleWidth, title)
            XCTAssertEqual(layout.titleWidth + layout.lyricWidth + HeaderLayout.gap, 440)
        }
        // 歌手比歌名长，也留够。
        XCTAssertEqual(HeaderLayout(total: 440, titleNeeds: 34, artistNeeds: 90, lyricNeeds: 300).titleWidth, 90)
        let short = HeaderLayout(total: 440, titleNeeds: 70, lyricNeeds: 260)
        let long = HeaderLayout(total: 440, titleNeeds: 200, lyricNeeds: 260)
        XCTAssertGreaterThan(short.lyricFontSize, long.lyricFontSize)
    }

    func testVeryLongTitleTakesTwoLinesAtMostHalfWide() {
        let two = HeaderLayout(total: 440, titleNeeds: 260, lyricNeeds: 300)
        XCTAssertEqual(two.titleWidth, 156)
        XCTAssertEqual(HeaderLayout(total: 440, titleNeeds: 900, lyricNeeds: 300).titleWidth, 202)
    }

    @MainActor
    func testTitleThatFitsDoesNotScroll() {
        // 正好按字宽留的位置，不算放不下。
        for width in [30.0, 121, 300] {
            let pair = width * 2 + MarqueeText.gap
            XCTAssertFalse(MarqueeText.overflows(pairWidth: pair, frameWidth: width + 4))
            XCTAssertFalse(MarqueeText.overflows(pairWidth: pair, frameWidth: width))
            XCTAssertTrue(MarqueeText.overflows(pairWidth: pair, frameWidth: width - 2))
        }
        XCTAssertFalse(MarqueeText.overflows(pairWidth: 0, frameWidth: 0))
    }
}

@MainActor
final class NotchPinTests: XCTestCase {
    func testClosingAlwaysClearsThePin() {
        let vm = BoringViewModel()
        vm.isPinned = true
        vm.close()
        XCTAssertFalse(vm.isPinned)
    }
}
