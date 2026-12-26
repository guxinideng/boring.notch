import XCTest
@testable import boringNotch

@MainActor
final class ClosedActivityTests: XCTestCase {
    private var manager: MusicManager!

    override func setUp() async throws {
        manager = MusicManager()
        // 断开真实的播放来源，只看我们喂进去的数据。
        manager.destroy()
        manager.updateFromPlaybackState(state(title: "视频一", playing: true))
    }

    private func state(title: String, playing: Bool) -> PlaybackState {
        PlaybackState(
            bundleIdentifier: title.isEmpty ? "" : "com.google.Chrome", isPlaying: playing, title: title, lastUpdated: Date())
    }

    func testPausingHidesTheClosedNotchBeforeThePlayer() async throws {
        XCTAssertTrue(manager.showsClosedActivity)
        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertFalse(manager.showsClosedActivity)
        XCTAssertFalse(manager.isPlayerIdle, "展开时播放器还要留一会儿，方便接着点播放")
    }

    /// 翻开着暂停，鼠标还在上面：不管停多久都不能自己换成日历。
    func testPausingWhileOpenKeepsThePlayerUntilReopened() async throws {
        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        try await Task.sleep(for: .seconds(4))
        XCTAssertFalse(manager.isPlayerIdle)
        manager.settleForOpening()
        XCTAssertTrue(manager.isPlayerIdle)
    }

    /// 暂停以后网页也关了，没什么可接着放的，才换成日历。
    func testClosingThePausedSourceShowsTheCalendar() {
        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        XCTAssertFalse(manager.isPlayerIdle)
        manager.updateFromPlaybackState(state(title: "", playing: false))
        XCTAssertTrue(manager.isPlayerIdle)
    }

    /// 从全屏回来时，刚停的播放器直接收起，不先拼回来。
    func testReturningFromFullscreenSettlesAPausedPlayer() {
        XCTAssertFalse(manager.settleIfPaused())
        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        XCTAssertTrue(manager.settleIfPaused())
        XCTAssertFalse(manager.showsClosedActivity)
    }

    /// 收着时暂停或关掉网页，马上翻开就该是日历。
    func testOpeningAfterStoppingGoesStraightToTheCalendar() async throws {
        manager.settleForOpening()
        XCTAssertTrue(manager.isPlaying)
        XCTAssertFalse(manager.isPlayerIdle)

        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        manager.settleForOpening()
        XCTAssertTrue(manager.isPlayerIdle)
        XCTAssertEqual(manager.songTitle, "视频一", "留着「继续播放」")

        manager.updateFromPlaybackState(state(title: "视频一", playing: true))
        manager.updateFromPlaybackState(state(title: "", playing: false))
        XCTAssertTrue(manager.isPlaying, "还在等是不是换视频")
        manager.settleForOpening()
        XCTAssertFalse(manager.isPlaying)
        XCTAssertTrue(manager.isPlayerIdle)

        // 接着放，旧的等待不能再把它收掉。
        manager.updateFromPlaybackState(state(title: "视频二", playing: true))
        try await Task.sleep(for: .seconds(2.2))
        XCTAssertTrue(manager.isPlaying)
        XCTAssertFalse(manager.isPlayerIdle)
    }

    func testABriefStallDoesNotFlicker() async throws {
        manager.updateFromPlaybackState(state(title: "视频一", playing: false))
        try await Task.sleep(for: .seconds(0.1))
        manager.updateFromPlaybackState(state(title: "视频一", playing: true))
        try await Task.sleep(for: .seconds(0.7))
        XCTAssertTrue(manager.showsClosedActivity)
    }

    func testSwitchingVideosKeepsThePreviousOneOnScreen() async throws {
        manager.updateFromPlaybackState(state(title: "", playing: false))
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(manager.showsClosedActivity)
        XCTAssertEqual(manager.songTitle, "视频一")
        manager.updateFromPlaybackState(state(title: "视频二", playing: true))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(manager.showsClosedActivity)
        XCTAssertEqual(manager.songTitle, "视频二")
    }

    func testWhenPlaybackIsGoneItGoesStraightToIdle() async throws {
        manager.updateFromPlaybackState(state(title: "", playing: false))
        try await Task.sleep(for: .seconds(2.4))
        XCTAssertFalse(manager.showsClosedActivity)
        XCTAssertTrue(manager.isPlayerIdle)
        XCTAssertFalse(manager.isPlaying)
        XCTAssertEqual(manager.songTitle, "")
        XCTAssertFalse(manager.albumArt === defaultImage, "不能换成爱心占位图")
    }
}
