//
//  MusicManager.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 03/08/24.
//
import AppKit
import Combine
import Defaults
import SwiftUI

let defaultImage: NSImage = .init(
    systemSymbolName: "heart.fill",
    accessibilityDescription: "Album Art"
)!

struct NowPlayingFallbackNotice: Identifiable, Equatable {
    let id = UUID()
    let fallbackSource: MediaControllerType
    let failure: NowPlayingFailure

    var title: LocalizedStringResource {
        switch failure {
        case .setup:
            LocalizedStringResource(
                "Now Playing components unavailable",
                comment: "Title of the passive notice shown when required Now Playing components cannot be used."
            )
        case .probe:
            LocalizedStringResource(
                "Could not verify Now Playing",
                comment: "Title of the passive notice shown when the Now Playing availability probe fails."
            )
        case .runtime:
            LocalizedStringResource(
                "Now Playing connection lost",
                comment: "Title of the passive notice shown when an active Now Playing stream fails."
            )
        }
    }

    var subtitle: LocalizedStringResource {
        if failure == .setup {
            LocalizedStringResource(
                "Using \(fallbackSource.localizedString) instead",
                comment: "Now Playing setup failure notice. The placeholder is the fallback music source name."
            )
        } else {
            LocalizedStringResource(
                "Using \(fallbackSource.localizedString) temporarily",
                comment: "Temporary Now Playing fallback notice. The placeholder is the fallback music source name."
            )
        }
    }
}

@MainActor
final class MusicManager: ObservableObject {
    // MARK: - Properties
    static let shared = MusicManager()
    private static let noticeDuration: Duration = .seconds(6)
    private static let runtimeRecoveryDelay: Duration = .seconds(1)

    private var controllerCancellables = Set<AnyCancellable>()
    private var averageColorTask: Task<Void, Never>?
    private var availabilityTask: Task<Void, Never>?
    private var runtimeFailureTask: Task<Void, Never>?
    private var runtimeRecoveryTask: Task<Void, Never>?
    private var noticeDismissalTask: Task<Void, Never>?
    private var isDestroyed = false
    private var lastNoticedFailure: NowPlayingFailure?

    // Helper to check if macOS can use NowPlayingController
    @Published private(set) var preferredMediaController: MediaControllerType
    @Published private(set) var nowPlayingAvailability: NowPlayingAvailability = .unchecked
    @Published private(set) var effectiveMediaController: MediaControllerType?
    @Published private(set) var nowPlayingNotice: NowPlayingFallbackNotice?

    // Active controller
    private var activeController: (any MediaControllerProtocol)?
    private let browserBridge: BrowserMediaBridge
    private var browserCancellable: AnyCancellable?
    private var arbiter = PlaybackArbiter()
    @Published private(set) var canGoNext = true
    @Published private(set) var canGoPrevious = true

    // Published properties for UI
    @Published var songTitle: String = ""
    @Published var artistName: String = ""
    @Published var albumArt: NSImage = defaultImage
    @Published var isPlaying = false
    @Published var album: String = ""
    @Published var isPlayerIdle: Bool = true
    /// 收起的刘海两侧要不要显示封面和音浪。一停就收起，不等 isPlayerIdle；
    /// isPlayerIdle 管展开后是播放器还是日历：在刘海里暂停，播放器一直留着，
    /// 收起再翻开（settleForOpening）或者播放来源没了，才换成日历。
    @Published private(set) var showsClosedActivity: Bool = false
    private var hideClosedActivityTask: Task<Void, Never>?
    private var pendingClearTask: Task<Void, Never>?
    /// 网页关掉以后，正等着确认的那个“什么都没放”。
    private var pendingClearState: PlaybackState?
    private var fallbackArtworkTask: Task<Void, Never>?
    @Published var animations: BoringAnimations = .init()
    @Published var avgColor: NSColor = .white
    @Published var bundleIdentifier: String?
    @Published var audioCaptureBundleIdentifiers: [String] = []
    @Published var songDuration: TimeInterval = 0
    @Published var elapsedTime: TimeInterval = 0
    @Published var timestampDate: Date = .init()
    @Published var playbackRate: Double = 1
    @Published var isShuffled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var volume: Double = 0.5
    @Published var volumeControlSupported: Bool = true
    @Published var usingAppIconForArtwork: Bool = false
    @Published var canFavoriteTrack: Bool = false

    // Lyrics are now managed by LyricsService
    var lyricsService: LyricsService { LyricsService.shared }
    var currentLyrics: String { lyricsService.currentLyrics }
    var isFetchingLyrics: Bool { lyricsService.isFetchingLyrics }
    var syncedLyrics: [(time: Double, text: String)] { lyricsService.syncedLyrics }
    @Published var isFavoriteTrack: Bool = false

    private var artworkData: Data?

    // Store last values at the time artwork was changed
    private var lastArtworkTitle: String = ""
    private var lastArtworkArtist: String = ""
    private var lastArtworkAlbum: String = ""
    private var lastArtworkBundleIdentifier: String?

    @Published var isFlipping: Bool = false
    private var flipWorkItem: DispatchWorkItem?

    @Published var isTransitioning: Bool = false
    private var transitionWorkItem: DispatchWorkItem?

    // MARK: - Initialization
    /// browserBridge 只在测试里传入。
    init(browserBridge: BrowserMediaBridge? = nil) {
        self.browserBridge = browserBridge ?? BrowserMediaBridge()
        Self.migrateMediaControllerPreferenceIfNeeded()
        preferredMediaController = Defaults[.mediaController]

        if preferredMediaController == .nowPlaying {
            activateFallback()
            ensureNowPlayingAvailabilityChecked()
        } else {
            activateControllerIfNeeded(preferredMediaController)
        }
        // 跑测试时会另开一份应用，不能和正在用的抢连接。
        if browserBridge != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            startBrowserBridge()
        }
    }

    private func startBrowserBridge() {
        browserCancellable = browserBridge.$media.combineLatest(browserBridge.$connectedBrowser)
            // 等两个值都更新完再处理。
            .debounce(for: .milliseconds(10), scheduler: DispatchQueue.main)
            .sink { [weak self] media, connectedBrowser in
                guard let self else { return }
                self.arbiter.update(browser: media?.playback, connectedBrowser: connectedBrowser)
                self.showResolvedPlayback()
            }
        browserBridge.start()
    }

    private func showResolvedPlayback() {
        let state = arbiter.resolve()
        let media = arbiter.source == .browser ? browserBridge.media : nil
        if canGoNext != media?.canNext ?? true { canGoNext = media?.canNext ?? true }
        if canGoPrevious != media?.canPrevious ?? true { canGoPrevious = media?.canPrevious ?? true }
        updateFromPlaybackState(state)
    }

    /// 正在显示网页的播放时，把命令直接发给那个网页。返回 false 表示应该交给系统。
    private func sendToBrowser(_ name: String, time: Double? = nil) -> Bool {
        guard arbiter.source == .browser else { return false }
        browserBridge.send(BrowserMediaCommand(name: name, time: time))
        return true
    }

    private static func migrateMediaControllerPreferenceIfNeeded() {
        guard !Defaults[.didMigrateMediaControllerChoice] else { return }

        let firstLaunch = UserDefaults.standard.object(forKey: "firstLaunch") as? Bool ?? true
        let hasStoredController = UserDefaults.standard.object(forKey: "mediaController") != nil
        Defaults[.didChooseMediaController] = Defaults[.didChooseMediaController]
            || hasStoredController
            || !firstLaunch
        Defaults[.didMigrateMediaControllerChoice] = true
    }

    deinit {
        pendingClearTask?.cancel()
        fallbackArtworkTask?.cancel()
        hideClosedActivityTask?.cancel()
        availabilityTask?.cancel()
        runtimeFailureTask?.cancel()
        runtimeRecoveryTask?.cancel()
        noticeDismissalTask?.cancel()
        controllerCancellables.removeAll()
        flipWorkItem?.cancel()
        transitionWorkItem?.cancel()
    }

    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true

        pendingClearTask?.cancel()
        fallbackArtworkTask?.cancel()
        hideClosedActivityTask?.cancel()
        availabilityTask?.cancel()
        runtimeFailureTask?.cancel()
        runtimeRecoveryTask?.cancel()
        noticeDismissalTask?.cancel()
        availabilityTask = nil
        runtimeFailureTask = nil
        runtimeRecoveryTask = nil
        noticeDismissalTask = nil
        controllerCancellables.removeAll()
        browserCancellable = nil
        browserBridge.stop()
        flipWorkItem?.cancel()
        transitionWorkItem?.cancel()
        (activeController as? any NowPlayingRuntimeControlling)?.stopRuntimeStream()

        activeController = nil
        effectiveMediaController = nil
        nowPlayingNotice = nil
    }

    func selectMediaController(_ type: MediaControllerType) {
        guard !isDestroyed else { return }

        Defaults[.mediaController] = type
        Defaults[.didChooseMediaController] = true
        preferredMediaController = type
        cancelRuntimeRecovery()
        clearNotice()

        if type == .nowPlaying {
            if nowPlayingAvailability == .available {
                activateControllerIfNeeded(.nowPlaying)
            } else {
                activateFallback()
                refreshNowPlayingAvailability()
            }
        } else {
            activateControllerIfNeeded(type)
        }
    }

    private func resolvedNowPlayingFallback() -> MediaControllerType {
        guard let bundleIdentifier = Defaults[.lastSupportedNowPlayingBundleIdentifier],
              let controller = MediaControllerType(nowPlayingBundleIdentifier: bundleIdentifier)
        else {
            return .appleMusic
        }

        return controller
    }

    func ensureNowPlayingAvailabilityChecked() {
        guard nowPlayingAvailability == .unchecked else { return }
        startAvailabilityCheck()
    }

    func refreshNowPlayingAvailability() {
        cancelRuntimeRecovery()
        startAvailabilityCheck()
    }

    private func startAvailabilityCheck() {
        guard !isDestroyed, availabilityTask == nil else { return }

        nowPlayingAvailability = .checking
        availabilityTask = Task { @MainActor [weak self] in
            let availability: NowPlayingAvailability
            do {
                availability = try await MediaChecker().checkAvailability(maxAttempts: 3)
            } catch is CancellationError {
                return
            } catch {
                availability = .unavailable(.probe)
            }

            guard let self, !self.isDestroyed else { return }
            self.availabilityTask = nil
            self.nowPlayingAvailability = availability

            if availability == .available {
                self.clearNotice()
                if self.preferredMediaController == .nowPlaying {
                    self.activateControllerIfNeeded(.nowPlaying)
                }
            } else if self.preferredMediaController == .nowPlaying,
                      let failure = availability.failure {
                let noticeFailure = Defaults[.didChooseMediaController] ? failure : nil
                self.activateFallback(noticeFailure: noticeFailure)
            }
        }
    }

    private func activateFallback(noticeFailure: NowPlayingFailure? = nil) {
        let fallbackController = resolvedNowPlayingFallback()

        if let noticeFailure {
            requestNotice(fallbackController: fallbackController, failure: noticeFailure)
        }

        activateControllerIfNeeded(fallbackController)
    }

    private func requestNotice(
        fallbackController: MediaControllerType,
        failure: NowPlayingFailure
    ) {
        guard lastNoticedFailure != failure else { return }
        lastNoticedFailure = failure

        noticeDismissalTask?.cancel()
        noticeDismissalTask = nil
        nowPlayingNotice = NowPlayingFallbackNotice(
            fallbackSource: fallbackController,
            failure: failure
        )
    }

    @discardableResult
    func markNowPlayingNoticePresented(_ noticeID: UUID) -> Bool {
        guard nowPlayingNotice?.id == noticeID,
              noticeDismissalTask == nil
        else {
            return false
        }

        noticeDismissalTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: Self.noticeDuration)
            } catch {
                return
            }
            guard self.nowPlayingNotice?.id == noticeID else { return }
            self.nowPlayingNotice = nil
            self.noticeDismissalTask = nil
        }
        return true
    }

    private func clearNotice() {
        noticeDismissalTask?.cancel()
        noticeDismissalTask = nil
        nowPlayingNotice = nil
        lastNoticedFailure = nil
    }

    private func activateControllerIfNeeded(_ type: MediaControllerType) {
        guard !isDestroyed,
              activeController == nil || effectiveMediaController != type
        else {
            return
        }

        do {
            let controller = try makeController(for: type)
            activateController(controller, type: type)
        } catch {
            if type == .nowPlaying {
                let failure = NowPlayingFailure.setup
                nowPlayingAvailability = .unavailable(failure)
                let noticeFailure = Defaults[.didChooseMediaController] ? failure : nil
                activateFallback(noticeFailure: noticeFailure)
                return
            }

            guard type != .appleMusic else { return }
            activateController(AppleMusicController(), type: .appleMusic)
        }
    }

    private func makeController(
        for type: MediaControllerType
    ) throws -> any MediaControllerProtocol {
        switch type {
        case .nowPlaying:
            try NowPlayingController()
        case .appleMusic:
            AppleMusicController()
        case .spotify:
            SpotifyController()
        case .youtubeMusic:
            YouTubeMusicController()
        }
    }

    private func activateController(
        _ controller: any MediaControllerProtocol,
        type: MediaControllerType
    ) {
        let isReplacingController = activeController != nil

        runtimeFailureTask?.cancel()
        runtimeFailureTask = nil
        (activeController as? any NowPlayingRuntimeControlling)?.stopRuntimeStream()
        controllerCancellables.removeAll()

        flipWorkItem?.cancel()
        if isReplacingController {
            resetPublishedPlaybackState()
        }
        activeController = controller
        effectiveMediaController = type
        canFavoriteTrack = controller.supportsFavorite
        volumeControlSupported = controller.supportsVolumeControl

        controller.playbackStatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self, controller] state in
                guard let self,
                      self.activeController === controller,
                      state.lastUpdated != .distantPast
                else {
                    return
                }
                self.arbiter.update(system: state)
                self.showResolvedPlayback()
            }
            .store(in: &controllerCancellables)

        if let runtimeController = controller as? any NowPlayingRuntimeControlling {
            runtimeFailureTask = Task { @MainActor [weak self, runtimeController] in
                for await _ in runtimeController.runtimeFailures {
                    guard let self else { return }
                    self.handleRuntimeFailure(from: runtimeController)
                }
            }
        }

        forceUpdate()
        (controller as? any NowPlayingRuntimeControlling)?.startRuntimeStream()
    }

    private func resetPublishedPlaybackState() {
        arbiter.update(system: nil)
        pendingClearTask?.cancel()
        pendingClearState = nil
        fallbackArtworkTask?.cancel()
        hideClosedActivityTask?.cancel()
        showsClosedActivity = false

        songTitle = ""
        artistName = ""
        album = ""
        albumArt = defaultImage
        isPlaying = false
        isPlayerIdle = true
        avgColor = .white
        bundleIdentifier = nil
        audioCaptureBundleIdentifiers = []
        songDuration = 0
        elapsedTime = 0
        timestampDate = Date()
        playbackRate = 1
        isShuffled = false
        repeatMode = .off
        volume = 0.5
        usingAppIconForArtwork = false
        isFavoriteTrack = false

        artworkData = nil
        lastArtworkTitle = ""
        lastArtworkArtist = ""
        lastArtworkAlbum = ""
        lastArtworkBundleIdentifier = nil
        lyricsService.clearLyrics()
    }

    private func handleRuntimeFailure(from controller: any NowPlayingRuntimeControlling) {
        guard activeController === controller,
              effectiveMediaController == .nowPlaying,
              preferredMediaController == .nowPlaying
        else {
            return
        }

        NSLog("Now Playing runtime stream failed; switching to fallback")
        let failure = NowPlayingFailure.runtime
        nowPlayingAvailability = .unavailable(failure)
        let noticeFailure = Defaults[.didChooseMediaController] ? failure : nil
        activateFallback(noticeFailure: noticeFailure)
        scheduleRuntimeRecovery()
    }

    private func scheduleRuntimeRecovery() {
        cancelRuntimeRecovery()
        runtimeRecoveryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.runtimeRecoveryDelay)
            } catch {
                return
            }

            guard let self,
                  !self.isDestroyed,
                  self.preferredMediaController == .nowPlaying
            else {
                return
            }

            self.runtimeRecoveryTask = nil
            self.startAvailabilityCheck()
        }
    }

    private func cancelRuntimeRecovery() {
        runtimeRecoveryTask?.cancel()
        runtimeRecoveryTask = nil
    }

    // MARK: - Update Methods
    func updateFromPlaybackState(_ state: PlaybackState) {
        guard state.lastUpdated != .distantPast else { return }

        pendingClearTask?.cancel()
        pendingClearState = nil
        // 网页切换视频时，系统会有一两秒什么都不报告。先留着上一个画面，
        // 过后仍然没有，才算真的停了。
        if state.title.isEmpty, !state.isPlaying, isPlaying {
            pendingClearState = state
            pendingClearTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.pendingClearState = nil
                self?.applyPlaybackState(state)
            }
            return
        }
        applyPlaybackState(state)
    }

    private func applyPlaybackState(_ state: PlaybackState) {
        let hasNothing = state.title.isEmpty && !state.isPlaying
        let wasPlaying = isPlaying

        if effectiveMediaController == .nowPlaying,
           MediaControllerType(nowPlayingBundleIdentifier: state.bundleIdentifier) != nil,
           Defaults[.lastSupportedNowPlayingBundleIdentifier] != state.bundleIdentifier {
            Defaults[.lastSupportedNowPlayingBundleIdentifier] = state.bundleIdentifier
        }

        // Check for playback state changes (playing/paused)
        let playingStateChanged = state.isPlaying != self.isPlaying
        if playingStateChanged {
            NSLog("Playback state changed: \(state.isPlaying ? "Playing" : "Paused")")
            withAnimation(.smooth) {
                self.isPlaying = state.isPlaying
                if state.isPlaying { self.isPlayerIdle = false }
                self.updateClosedActivity(isPlaying: state.isPlaying, immediately: hasNothing)
            }

            if state.isPlaying && !state.title.isEmpty && !state.artist.isEmpty {
                self.updateSneakPeek()
            }
        }

        // 早就停着，这会儿连播放来源也没了：没什么可接着放的，换成日历。
        if hasNothing, !playingStateChanged, !isPlayerIdle {
            withAnimation(.smooth) { isPlayerIdle = true }
        }

        // Check for changes in track metadata using last artwork change values
        let titleChanged = state.title != self.lastArtworkTitle
        let artistChanged = state.artist != self.lastArtworkArtist
        let albumChanged = state.album != self.lastArtworkAlbum
        let bundleChanged = state.bundleIdentifier != self.lastArtworkBundleIdentifier

        // Check for artwork changes
        let artworkChanged = state.artwork != nil && state.artwork != self.artworkData
        let hasContentChange = titleChanged || artistChanged || albumChanged || artworkChanged || bundleChanged

        // Handle artwork and visual transitions for changed content
        if hasContentChange {
            self.triggerFlipAnimation()

            if artworkChanged, let artwork = state.artwork {
                self.updateArtwork(artwork)
            } else if hasNothing {
                // 正要收起，封面保持原样，不换成占位图。
            } else if state.artwork == nil {
                self.useFallbackArtwork(
                    for: state.bundleIdentifier, keepingCurrent: wasPlaying && state.isPlaying)
            }
            self.artworkData = state.artwork

            if artworkChanged || state.artwork == nil {
                // Update last artwork change values
                self.lastArtworkTitle = state.title
                self.lastArtworkArtist = state.artist
                self.lastArtworkAlbum = state.album
                self.lastArtworkBundleIdentifier = state.bundleIdentifier
            }

            // Only update sneak peek if there's actual content and something changed
            if !state.title.isEmpty && !state.artist.isEmpty && state.isPlaying {
                self.updateSneakPeek()
            }

            // Fetch lyrics on content change
            self.fetchLyricsIfAvailable(bundleIdentifier: state.bundleIdentifier, title: state.title, artist: state.artist)
        }

        let timeChanged = state.currentTime != self.elapsedTime
        let durationChanged = state.duration != self.songDuration
        let playbackRateChanged = state.playbackRate != self.playbackRate
        let shuffleChanged = state.isShuffled != self.isShuffled
        let repeatModeChanged = state.repeatMode != self.repeatMode
        let volumeChanged = state.volume != self.volume

        if state.title != self.songTitle {
            self.songTitle = state.title
        }

        if state.artist != self.artistName {
            self.artistName = state.artist
        }

        if state.album != self.album {
            self.album = state.album
        }

        if timeChanged {
            self.elapsedTime = state.currentTime
        }

        if durationChanged {
            self.songDuration = state.duration
        }

        if playbackRateChanged {
            self.playbackRate = state.playbackRate
        }

        if shuffleChanged {
            self.isShuffled = state.isShuffled
        }

        if state.bundleIdentifier != self.bundleIdentifier {
            self.bundleIdentifier = state.bundleIdentifier
            // Update volume control support from active controller
            self.volumeControlSupported = activeController?.supportsVolumeControl ?? false
        }

        let captureBundleIDs = state.effectiveAudioCaptureBundleIdentifiers
        if captureBundleIDs != self.audioCaptureBundleIdentifiers {
            self.audioCaptureBundleIdentifiers = captureBundleIDs
        }

        if repeatModeChanged {
            self.repeatMode = state.repeatMode
        }
        if state.isFavorite != self.isFavoriteTrack {
            self.isFavoriteTrack = state.isFavorite
        }

        if volumeChanged {
            self.volume = state.volume
        }

        // The slider extrapolates from (elapsedTime, timestampDate); only
        // republish when an extrapolation input actually changed — otherwise
        // every no-op stream event invalidates the whole view tree. A pause/
        // resume must rebase it too, or the estimate overshoots by the pause
        // duration.
        if timeChanged || playbackRateChanged || playingStateChanged {
            self.timestampDate = state.lastUpdated
        }
    }

    func toggleFavoriteTrack() {
        guard canFavoriteTrack else { return }
        // Toggle based on current state
        setFavorite(!isFavoriteTrack)
    }

    func setFavorite(_ favorite: Bool) {
        guard canFavoriteTrack else { return }
        guard let controller = activeController else { return }

        Task { @MainActor in
            await controller.setFavorite(favorite)
            try? await Task.sleep(for: .milliseconds(150))
            await controller.updatePlaybackInfo()
        }
    }

    /// Placeholder dislike function
    func dislikeCurrentTrack() {
        setFavorite(false)
    }

    // MARK: - Lyrics
    private func fetchLyricsIfAvailable(bundleIdentifier: String?, title: String, artist: String) {
        guard Defaults[.enableLyrics], !title.isEmpty else {
            Task { @MainActor in
                lyricsService.clearLyrics()
            }
            return
        }

        Task { @MainActor in
            await lyricsService.fetchLyrics(bundleIdentifier: bundleIdentifier, title: title, artist: artist)
        }
    }

    private func triggerFlipAnimation() {
        // Cancel any existing animation
        flipWorkItem?.cancel()

        // Create a new animation
        let workItem = DispatchWorkItem { [weak self] in
            self?.isFlipping = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self?.isFlipping = false
            }
        }

        flipWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    /// 没有封面时改用应用图标。换歌时封面常常晚一点才到，先留着旧封面等一等，
    /// 免得中间闪一下图标。
    private func useFallbackArtwork(for bundleIdentifier: String, keepingCurrent: Bool) {
        fallbackArtworkTask?.cancel()
        fallbackArtworkTask = Task { [weak self] in
            if keepingCurrent { try? await Task.sleep(for: .seconds(1.5)) }
            guard !Task.isCancelled, let self, self.artworkData == nil else { return }
            if let icon = appIconAsNSImage(for: bundleIdentifier) {
                self.usingAppIconForArtwork = true
                self.updateAlbumArt(newAlbumArt: icon)
            } else {
                self.usingAppIconForArtwork = false
                self.updateAlbumArt(newAlbumArt: defaultImage)
            }
        }
    }

    private func updateArtwork(_ artworkData: Data) {
        fallbackArtworkTask?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            if let artworkImage = NSImage(data: artworkData) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.artworkData == artworkData else { return }
                    self.usingAppIconForArtwork = false
                    self.updateAlbumArt(newAlbumArt: artworkImage)
                }
            }
        }
    }

    private func updateClosedActivity(isPlaying: Bool, immediately: Bool) {
        hideClosedActivityTask?.cancel()
        if isPlaying {
            showsClosedActivity = true
        } else if immediately {
            showsClosedActivity = false
            isPlayerIdle = true
        } else {
            // 拖动进度或缓冲时会瞬间停一下，等 0.4 秒再收，免得闪。
            hideClosedActivityTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.4))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth) { self?.showsClosedActivity = false }
            }
        }
    }

    /// 已经停了却还在等那 0.4 秒的话，马上收起。返回是否真的收了。
    func settleIfPaused() -> Bool {
        guard !isPlaying, showsClosedActivity else { return false }
        hideClosedActivityTask?.cancel()
        showsClosedActivity = false
        return true
    }

    /// 收着的时候已经停了或关了，翻开就直接是日历，不先露一下播放器再换。
    func settleForOpening() {
        if let state = pendingClearState {
            pendingClearTask?.cancel()
            pendingClearState = nil
            applyPlaybackState(state)
        }
        guard !isPlaying else { return }
        _ = settleIfPaused()
        if !isPlayerIdle { isPlayerIdle = true }
    }

    private var workItem: DispatchWorkItem?

    func updateAlbumArt(newAlbumArt: NSImage) {
        workItem?.cancel()
        averageColorTask?.cancel()
        withAnimation(.smooth) {
            self.albumArt = newAlbumArt
            if Defaults[.coloredSpectrogram] {
                self.calculateAverageColor()
            }
        }
    }

    // MARK: - Playback Position Estimation
    private static let browserPrefixes = [
        "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac", "org.mozilla.firefox",
        "company.thebrowser", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium"
    ]

    /// 正在放的是不是网页视频。网页也能听歌，歌的封面是正方形，那种仍算音乐。
    var isBrowserVideo: Bool {
        Self.isBrowserVideo(
            bundleIdentifier: bundleIdentifier, artworkSize: usingAppIconForArtwork ? nil : albumArt.size)
    }

    /// artworkSize 为空表示网页没有提供封面。
    static func isBrowserVideo(bundleIdentifier: String?, artworkSize: CGSize?) -> Bool {
        guard let bundleIdentifier, browserPrefixes.contains(where: bundleIdentifier.hasPrefix) else { return false }
        guard let artworkSize, artworkSize.width > 0, artworkSize.height > 0 else { return true }
        return abs(artworkSize.width / artworkSize.height - 1) > 0.1
    }

    /// 显示用的歌名和歌手（繁体转简体）。任一含假名就按日文处理，都不转。
    var displayTitle: String { isJapaneseTrack ? songTitle : songTitle.simplifiedChinese }
    var displayArtist: String { isJapaneseTrack ? artistName : artistName.simplifiedChinese }
    private var isJapaneseTrack: Bool { songTitle.containsKana || artistName.containsKana }

    func estimatedPlaybackPosition(at date: Date = Date()) -> TimeInterval {
        guard isPlaying else { return min(elapsedTime, songDuration) }

        let timeDifference = date.timeIntervalSince(timestampDate)
        let estimated = elapsedTime + (timeDifference * playbackRate)
        return min(max(0, estimated), songDuration)
    }

    func calculateAverageColor() {
        let artwork = albumArt
        averageColorTask = Task { [weak self, artwork] in
            let color = await artwork.averageColor()
            guard !Task.isCancelled,
                  let self,
                  self.albumArt === artwork else {
                return
            }

            withAnimation(.smooth) {
                self.avgColor = color ?? .white
            }
        }
    }

    private func updateSneakPeek() {
        guard isPlaying && Defaults[.enableSneakPeek] else { return }
        if Defaults[.sneakPeekStyles] == .standard {
            NotchUIEventBus.events.send(.sneakPeek(type: .music, value: 0))
        } else {
            NotchUIEventBus.events.send(.expandingView(type: .music))
        }
    }

    // MARK: - Public Methods for controlling playback
    func playPause() {
        if sendToBrowser("toggle") { return }
        Task {
            await activeController?.togglePlay()
        }
    }

    func play() {
        if sendToBrowser("play") { return }
        Task {
            await activeController?.play()
        }
    }

    func pause() {
        if sendToBrowser("pause") { return }
        Task {
            await activeController?.pause()
        }
    }

    func toggleShuffle() {
        Task {
            await activeController?.toggleShuffle()
        }
    }

    func toggleRepeat() {
        Task {
            await activeController?.toggleRepeat()
        }
    }

    func togglePlay() {
        if sendToBrowser("toggle") { return }
        Task {
            await activeController?.togglePlay()
        }
    }

    func nextTrack() {
        if sendToBrowser("next") { return }
        Task {
            await activeController?.nextTrack()
        }
    }

    func previousTrack() {
        if sendToBrowser("previous") { return }
        Task {
            await activeController?.previousTrack()
        }
    }

    func seek(to position: TimeInterval) {
        if sendToBrowser("seek", time: position) { return }
        Task {
            await activeController?.seek(to: position)
        }
    }
    func skip(seconds: TimeInterval) {
        let newPos = min(max(0, elapsedTime + seconds), songDuration)
        seek(to: newPos)
    }

    func setVolume(to level: Double) {
        if let controller = activeController {
            Task {
                await controller.setVolume(level)
            }
        }
    }
    func openMusicApp() {
        // 先让扩展切到正在播的那个标签页，再把浏览器带到前面。
        _ = sendToBrowser("focus")
        guard let bundleID = bundleIdentifier else {
            Log.music.error("Error: appBundleIdentifier is nil")
            return
        }

        let workspace = NSWorkspace.shared
        if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            workspace.openApplication(at: appURL, configuration: configuration) { (_, error) in
                if let error = error {
                    Log.music.error("Failed to launch app with bundle ID: \(bundleID), error: \(error)")
                } else {
                    Log.music.debug("Launched app with bundle ID: \(bundleID)")
                }
            }
        } else {
            Log.music.error("Failed to find app with bundle ID: \(bundleID)")
        }
    }

    func forceUpdate() {
        // Request immediate update from the active controller
        Task { [weak self] in
            if self?.activeController?.isActive() == true {
                if let youtubeController = self?.activeController as? YouTubeMusicController {
                    await youtubeController.pollPlaybackState()
                } else {
                    await self?.activeController?.updatePlaybackInfo()
                }
            }
        }
    }

    func syncVolumeFromActiveApp() async {
        // Check if bundle identifier is valid and if the app is actually running
        guard let bundleID = bundleIdentifier, !bundleID.isEmpty,
              NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID }) else { return }

        var script: String?
        if bundleID == MediaAppBundleID.appleMusic {
            script = """
            tell application "Music"
                if it is running then
                    get sound volume
                else
                    return 50
                end if
            end tell
            """
        } else if bundleID == MediaAppBundleID.spotify {
            script = """
            tell application "Spotify"
                if it is running then
                    get sound volume
                else
                    return 50
                end if
            end tell
            """
        } else {
            // For unsupported apps, don't sync volume
            return
        }

        if let volumeScript = script,
           let result = try? await AppleScriptHelper.execute(volumeScript) {
            let volumeValue = result.int32Value
            let currentVolume = Double(volumeValue) / 100.0

            await MainActor.run {
                if abs(currentVolume - self.volume) > 0.01 {
                    self.volume = currentVolume
                }
            }
        }
    }
}
