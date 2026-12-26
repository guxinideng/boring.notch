import XCTest
@testable import boringNotch

@MainActor
final class VideoPanelTests: XCTestCase {
    private let width: CGFloat = 414

    func testKeepsOnlyTheMainTitle() {
        XCTAssertEqual(
            VideoTitle.mainPart(of: "《沙丘3》辱华：达赖喇嘛的袍子惹谁了？抵制美国大片，砸的是谁的饭碗？ | 沙丘3服装设计师争议 | 好莱坞 | 老周横眉"),
            "《沙丘3》辱华：达赖喇嘛的袍子惹谁了？抵制美国大片，砸的是谁的饭碗？")
        XCTAssertEqual(VideoTitle.mainPart(of: "没有竖线的标题"), "没有竖线的标题")
        XCTAssertEqual(VideoTitle.mainPart(of: "这是一个完整标题｜频道"), "这是一个完整标题")
    }

    func testShortLeadingLabelKeepsWhatFollows() {
        XCTAssertEqual(VideoTitle.mainPart(of: "新闻 | 今天发生了什么事情 | 频道"), "新闻 | 今天发生了什么事情")
        XCTAssertEqual(VideoTitle.mainPart(of: "|"), "|")
        XCTAssertEqual(VideoTitle.mainPart(of: ""), "")
    }

    func testLongerTitlesUseSmallerTextThenAThirdLine() {
        XCTAssertEqual(VideoTitle.fit("一口气看懂票房怎么分", width: width), .init(fontSize: 22, lines: 1))
        XCTAssertEqual(VideoTitle.fit(String(repeating: "国", count: 36), width: width), .init(fontSize: 17, lines: 2))
        XCTAssertEqual(VideoTitle.fit(String(repeating: "国", count: 60), width: width).lines, 2)
        // 油管标题最多 100 个字符，全是汉字也要放得下。
        XCTAssertEqual(VideoTitle.fit(String(repeating: "国", count: 100), width: width), .init(fontSize: 12, lines: 3))
    }

    func testOnlyBrowserVideosUseTheVideoLayout() {
        let wide = CGSize(width: 150, height: 83), square = CGSize(width: 300, height: 300)
        XCTAssertTrue(MusicManager.isBrowserVideo(bundleIdentifier: "com.google.Chrome.app.abc", artworkSize: wide))
        XCTAssertTrue(MusicManager.isBrowserVideo(bundleIdentifier: "com.apple.Safari", artworkSize: nil))
        XCTAssertFalse(MusicManager.isBrowserVideo(bundleIdentifier: "com.google.Chrome", artworkSize: square))
        XCTAssertFalse(MusicManager.isBrowserVideo(bundleIdentifier: "com.apple.Music", artworkSize: wide))
        XCTAssertFalse(MusicManager.isBrowserVideo(bundleIdentifier: nil, artworkSize: wide))
    }
}
