import XCTest
@testable import boringNotch

@MainActor
final class BrowserMediaBridgeTests: XCTestCase {
    private func state(_ title: String, _ bundle: String, playing: Bool) -> PlaybackState {
        PlaybackState(bundleIdentifier: bundle, isPlaying: playing, title: title, lastUpdated: Date())
    }

    private let video = #"{"browser":"Google Chrome","artworkKey":"a","artwork":"AQID","state":{"title":"视频","artist":"作者","album":"","duration":82,"time":3,"rate":1,"playing":true,"canNext":true,"canPrevious":false}}"#

    // MARK: 选哪个来源

    func testBrowserInfoRelayedByTheSystemIsIgnoredOnceConnected() {
        var arbiter = PlaybackArbiter()
        arbiter.update(system: state("过期的标题", "com.google.Chrome.app.abc", playing: true))
        XCTAssertEqual(arbiter.resolve().title, "过期的标题")
        arbiter.update(browser: state("真正的标题", "com.google.Chrome", playing: true), connectedBrowser: "com.google.Chrome")
        XCTAssertEqual(arbiter.resolve().title, "真正的标题")
        arbiter.update(browser: nil, connectedBrowser: "com.google.Chrome")
        XCTAssertEqual(arbiter.resolve().title, "")
        arbiter.update(browser: nil, connectedBrowser: nil)
        XCTAssertEqual(arbiter.resolve().title, "过期的标题")
    }

    func testPlayingSourceWinsThenTheMostRecentOne() {
        var arbiter = PlaybackArbiter()
        arbiter.update(browser: state("视频", "com.google.Chrome", playing: true), connectedBrowser: "com.google.Chrome")
        arbiter.update(system: state("歌", "com.apple.Music", playing: false))
        XCTAssertEqual(arbiter.resolve().title, "视频")
        arbiter.update(system: state("歌", "com.apple.Music", playing: true))
        XCTAssertEqual(arbiter.resolve().title, "歌")
        XCTAssertEqual(arbiter.source, .system)
        arbiter.update(system: state("歌", "com.apple.Music", playing: false))
        XCTAssertEqual(arbiter.resolve().title, "视频")
        XCTAssertEqual(arbiter.source, .browser)
    }

    // MARK: 读消息

    func testArtworkIsKeptUntilTheKeyChanges() throws {
        let bridge = BrowserMediaBridge(port: 47654)
        bridge.handle(Data(video.utf8))
        XCTAssertEqual(bridge.media?.playback.artwork, Data([1, 2, 3]))
        XCTAssertEqual(bridge.media?.playback.duration, 82)
        XCTAssertEqual(bridge.media?.canPrevious, false)
        bridge.handle(Data(video.replacingOccurrences(of: #""artwork":"AQID","#, with: "").utf8))
        XCTAssertEqual(bridge.media?.playback.artwork, Data([1, 2, 3]))
        bridge.handle(Data(video.replacingOccurrences(of: #""artworkKey":"a","artwork":"AQID","#, with: #""artworkKey":"b","#).utf8))
        XCTAssertNil(bridge.media?.playback.artwork)
        bridge.handle(Data(#"{"ping":true}"#.utf8))
        XCTAssertNotNil(bridge.media)
        bridge.handle(Data("乱码".utf8))
        XCTAssertNotNil(bridge.media)
        bridge.handle(Data(#"{"browser":"Google Chrome","state":null}"#.utf8))
        XCTAssertNil(bridge.media)
        XCTAssertEqual(bridge.connectedBrowser, "com.google.Chrome")
    }

    // MARK: 真实连接

    private func socket(origin: String, port: UInt16) throws -> URLSessionWebSocketTask {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)")))
        request.setValue(origin, forHTTPHeaderField: "Origin")
        let task = URLSession.shared.webSocketTask(with: request)
        task.resume()
        return task
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testExchangesStateAndCommandsWithTheExtension() async throws {
        let bridge = BrowserMediaBridge(port: 47655)
        bridge.start()
        defer { bridge.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let task = try socket(origin: BrowserMediaBridge.allowedOrigin, port: 47655)
        try await task.send(.string(video))
        try await wait { bridge.media != nil }
        XCTAssertEqual(bridge.media?.playback.title, "视频")

        bridge.send(BrowserMediaCommand(name: "seek", time: 12))
        guard case .string(let text) = try await task.receive() else { return XCTFail("应该收到文字命令") }
        let command = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(command["name"] as? String, "seek")
        XCTAssertEqual(command["time"] as? Double, 12)

        task.cancel(with: .goingAway, reason: nil)
        try await wait { bridge.media == nil }
        XCTAssertNil(bridge.media)
        XCTAssertNil(bridge.connectedBrowser)
    }

    /// 从网页发来消息，到刘海显示，再到按钮命令送回网页，走完整条路。
    func testWebPlaybackReachesTheNotchAndButtonsReachThePage() async throws {
        let manager = MusicManager(browserBridge: BrowserMediaBridge(port: 47657))
        defer { manager.destroy() }
        try await Task.sleep(for: .milliseconds(300))
        let task = try socket(origin: BrowserMediaBridge.allowedOrigin, port: 47657)
        try await task.send(.string(#"{"browser":"Google Chrome","state":null}"#))
        try await task.send(.string(video))
        try await wait { manager.songTitle == "视频" }
        XCTAssertEqual(manager.songTitle, "视频")
        XCTAssertEqual(manager.artistName, "作者")
        XCTAssertTrue(manager.isPlaying)
        XCTAssertTrue(manager.showsClosedActivity)
        XCTAssertTrue(manager.canGoNext)
        XCTAssertFalse(manager.canGoPrevious)

        for (press, name) in [(manager.togglePlay, "toggle"), (manager.playPause, "toggle"), (manager.nextTrack, "next")] {
            press()
            guard case .string(let text) = try await task.receive() else { return XCTFail("应该收到文字命令") }
            XCTAssertTrue(text.contains("\"\(name)\""), text)
        }

        try await task.send(.string(video.replacingOccurrences(of: #""playing":true"#, with: #""playing":false"#)))
        try await wait { !manager.isPlaying }
        XCTAssertFalse(manager.isPlaying)
        task.cancel(with: .goingAway, reason: nil)
    }

    func testOrdinaryWebPagesCannotConnect() async throws {
        let bridge = BrowserMediaBridge(port: 47656)
        bridge.start()
        defer { bridge.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let task = try socket(origin: "https://example.com", port: 47656)
        // 被拒绝的一方要等一分钟才超时，不必等它；正常连接 0.1 秒内就能收到。
        task.send(.string(video)) { _ in }
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(bridge.media)
        XCTAssertNil(bridge.connectedBrowser)
        task.cancel()
    }
}
