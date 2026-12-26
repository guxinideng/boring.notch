//
//  BoringViewModel.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 04/08/24.
//

import Combine
import Defaults
import SwiftUI

final class BoringViewModel: NSObject, ObservableObject {
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var detector = FullscreenMediaDetector.shared

    let animationLibrary: BoringAnimations = .init()
    let animation: Animation?
    let dropInteraction = DropInteractionState()

    @Published private(set) var notchState: NotchState = .closed

    var cancellables: Set<AnyCancellable> = []

    @Published var hideOnClosed: Bool = true
    /// 全屏切换时的消散效果。
    let dust = NotchDust()
    /// 细尘正在聚拢，真正的内容先藏着，聚好了再露出来。
    @Published private(set) var isDustGathering: Bool = false
    private var gatherTimeout: Task<Void, Never>?

    @Published var edgeAutoOpenActive: Bool = false
    @Published var isHoveringCalendar: Bool = false
    /// Keeps the open notch alive while a popover is showing.
    @Published var isPopoverActive: Bool = false
    /// 固定后鼠标移开也不收回；任何一次真正收回都会解除固定。
    @Published var isPinned: Bool = false
    /// 鼠标是否在刘海上，用来决定固定按钮要不要显示。
    @Published var isPointerInside: Bool = false

    @Published var screenUUID: String?

    /// 展开时两边停在哪，免得把菜单栏图标切一半。
    private(set) var openFit = OpenFit.standard
    @Published var notchSize: CGSize = getClosedNotchSize()
    @Published var closedNotchSize: CGSize = getClosedNotchSize()

    deinit {
        destroy()
    }

    func destroy() {
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }

    init(screenUUID: String? = nil) {
        animation = animationLibrary.animation
        self.screenUUID = screenUUID

        super.init()

        notchSize = getClosedNotchSize(screenUUID: screenUUID)
        closedNotchSize = notchSize

        setupDetectorObserver()
    }

    private func setupDetectorObserver() {
        // Publisher for the user’s fullscreen detection setting
        let enabledPublisher = Defaults
            .publisher(.hideNotchOption)
            .map(\.newValue)
            .map { $0 != .never }
            .removeDuplicates()

        // Publisher for the current screen UUID (non-nil, distinct)
        let screenPublisher = $screenUUID
            .compactMap { $0 }
            .removeDuplicates()

        // Publisher for fullscreen status dictionary
        let fullscreenStatusPublisher = detector.$fullscreenStatus
            .removeDuplicates()

        // Combine all three: screen UUID, fullscreen status, and enabled setting
        Publishers.CombineLatest3(screenPublisher, fullscreenStatusPublisher, enabledPublisher)
            .map { screenUUID, fullscreenStatus, enabled in
                let isFullscreen = fullscreenStatus[screenUUID] ?? false
                return enabled && isFullscreen
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shouldHide in
                MainActor.assumeIsolated { self?.setHiddenWhenClosed(shouldHide) }
            }
            .store(in: &cancellables)
    }

    @MainActor
    func setHiddenWhenClosed(_ hidden: Bool) {
        if notchState == .closed {
            if hidden, dust.dissolve() {
                // 细尘已经盖在原位，真正的内容要立刻撤走，不能再播一遍收缩动画。
                isDustGathering = false
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { hideOnClosed = true }
                return
            }
            if !hidden, hideOnClosed {
                // 已经停了、只是还没来得及收起的播放器，不要先拼回来再撤掉。
                if MusicManager.shared.settleIfPaused() { dust.contentKey = "" }
                isDustGathering = dust.gather { [weak self] in self?.isDustGathering = false }
                gatherTimeout?.cancel()
                // 万一屏幕中途熄灭、动画没走完，也不能让内容一直藏着。
                gatherTimeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(NotchDust.gatherDuration + 1))
                    guard !Task.isCancelled, let self, self.isDustGathering else { return }
                    self.isDustGathering = false
                    self.dust.cancel()
                }
            }
        }
        withAnimation(.smooth) { hideOnClosed = hidden }
    }

    @MainActor
    func abandonDustGathering() {
        gatherTimeout?.cancel()
        dust.abandon()
        isDustGathering = false
    }

    // Computed property for effective notch height
    var effectiveClosedNotchHeight: CGFloat {
        let currentScreen = screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        let noNotchAndFullscreen = hideOnClosed && (currentScreen?.safeAreaInsets.top ?? 0 <= 0 || currentScreen == nil)
        return noNotchAndFullscreen ? 0 : closedNotchSize.height
    }

    /// Whether the current screen has a notch (safe area top inset > 0)
    var hasNotch: Bool {
        let currentScreen = screenUUID.flatMap { NSScreen.screen(withUUID: $0) } ?? NSScreen.main
        return (currentScreen?.safeAreaInsets.top ?? 0) > 0
    }

    var chinHeight: CGFloat {
        if !Defaults[.hideTitleBar] {
            return 0
        }

        guard let currentScreen = screenUUID.flatMap({ NSScreen.screen(withUUID: $0) }) else {
            return 0
        }

        if notchState == .open { return 0 }

        let menuBarHeight = currentScreen.frame.maxY - currentScreen.visibleFrame.maxY
        let currentHeight = effectiveClosedNotchHeight

        if currentHeight == 0 { return 0 }

        return max(0, menuBarHeight - currentHeight)
    }

    func isMouseHovering(position: NSPoint = NSEvent.mouseLocation) -> Bool {
        let screenFrame = getScreenFrame(screenUUID)
        if let frame = screenFrame {
            let baseY = frame.maxY - notchSize.height
            let baseX = frame.midX - notchSize.width / 2

            return position.y >= baseY && position.x >= baseX && position.x <= baseX + notchSize.width
        }

        return false
    }

    @discardableResult
    func open() -> Bool {
        guard !coordinator.firstLaunch, notchState != .open else { return false }

        MainActor.assumeIsolated {
            MusicManager.shared.settleForOpening()
            openFit = MenuBarIcons.shared.fit(on: screenUUID.flatMap { NSScreen.screen(withUUID: $0) })
        }
        self.notchSize = CGSize(width: openFit.width, height: openNotchSize.height)
        self.notchState = .open
        isDustGathering = false
        MainActor.assumeIsolated { dust.cancel() }

        // Force music information update when notch is opened
        MusicManager.shared.forceUpdate()

        return true
    }

    func close() {
        // 删掉的文件还没散完，放完再收。
        if ShelfTrash.shared.isReleasing { return }
        // Do not close while a share picker or sharing service is active
        if SharingStateManager.shared.preventNotchClose {
            return
        }
        self.notchSize = getClosedNotchSize(screenUUID: self.screenUUID)
        self.closedNotchSize = self.notchSize
        self.notchState = .closed
        self.isPopoverActive = false
        self.isPinned = false
        if self.coordinator.shouldShowSneakPeek(on: self.screenUUID) {
            self.coordinator.toggleSneakPeek(status: false, type: .music, targetScreenUUID: self.screenUUID)
        }
        self.edgeAutoOpenActive = false

        // Set the current view to shelf if it contains files and the user enables openShelfByDefault
        // Otherwise set the view to home
        coordinator.currentView = Self.viewAfterClosing(
            opensShelf: Defaults[.boringShelf] && !ShelfStateViewModel.shared.isEmpty && Defaults[.openShelfByDefault])
    }

    /// 收起后回到主页（倒计时那一页也不记住）；暂存区有文件且开了默认打开时回到暂存区。
    static func viewAfterClosing(opensShelf: Bool) -> NotchViews {
        opensShelf ? .shelf : .home
    }

    func closeHello() {
        Task { @MainActor in
            withAnimation(animationLibrary.animation) {
                coordinator.helloAnimationRunning = false
                close()
            }
        }
    }
}
