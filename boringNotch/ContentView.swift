//
//  ContentView.swift
//  boringNotchApp
//
//  Created by Harsh Vardhan Goswami  on 02/08/24
//  Modified by Richard Kunkli on 24/08/2024.
//

import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect

@MainActor
struct ContentView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var brightnessManager = BrightnessManager.shared
    @ObservedObject var volumeManager = VolumeManager.shared
    /// Which entry of the closed-notch activity stack is on top.
    @State private var activityIndex: Int = 0
    @State private var hoverTask: Task<Void, Never>?
    @State private var isHovering: Bool = false
    @State private var anyDropDebounceTask: Task<Void, Never>?

    @State private var gestureProgress: CGFloat = .zero
    @State private var horizontalMediaGestureTriggered = false
    @State private var horizontalMediaGestureFeedback: CGFloat = .zero
    @State private var isHoveringMusicArea = false

    @State private var haptics: Bool = false

    @Namespace var albumArtNamespace

    @Default(.showNotHumanFace) var showNotHumanFace
    @StateObject private var dustStage = DustStage()
    @ObservedObject private var idleDust = IdleDustModel.shared
    @ObservedObject private var countdown = CountdownModel.shared
    @StateObject private var strip = FullscreenStrip()
    @ObservedObject private var eventReminder = EventReminderModel.shared
    @Default(.countdownStyle) private var countdownStyle

    // Use standardized animations from StandardAnimations enum
    private let animationSpring = StandardAnimations.interactive

    private let extendedHoverPadding: CGFloat = 30
    private let zeroHeightHoverPadding: CGFloat = 10
    private let nowPlayingFallbackNoticeWidth: CGFloat = 330
    /// Matches the popovers' dismiss delay; long enough to reach a control
    /// inside the panel without closing under the pointer.
    private let hoverExitDelayMilliseconds = 350

    // MARK: - Corner Radius Scaling
    private var cornerRadiusScaleFactor: CGFloat? {
        guard Defaults[.cornerRadiusScaling] else { return nil }
        let effectiveHeight = displayClosedNotchHeight
        guard effectiveHeight > 0 else { return nil }
        return effectiveHeight / 38.0
    }

    private var openedInsets: (top: CGFloat, bottom: CGFloat) {
        (vm.openFit.flare, cornerRadiusInsets.opened.bottom)
    }

    private var topCornerRadius: CGFloat {
        // If the notch is open, return the opened radius.
        if vm.notchState == .open {
            return openedInsets.top
        }

        // For the closed notch, scale if enabled
        let baseClosedTop = cornerRadiusInsets.closed.top
        guard let scaleFactor = cornerRadiusScaleFactor else {
            return displayClosedNotchHeight > 0 ? baseClosedTop : 0
        }
        return max(0, baseClosedTop * scaleFactor)
    }

    private var screen: NSScreen? { vm.screenUUID.flatMap { NSScreen.screen(withUUID: $0) } }

    /// 有没有东西露在黑边下面。
    private var hangsBelowStrip: Bool {
        vm.notchState == .open || closedExtra != nil || coordinator.shouldShowSneakPeek(on: vm.screenUUID)
    }

    private var currentNotchShape: NotchShape {
        // Scale bottom corner radius for closed notch shape when scaling is enabled.
        let baseClosedBottom = cornerRadiusInsets.closed.bottom
        let bottomCorner: CGFloat

        if vm.notchState == .open {
            bottomCorner = openedInsets.bottom
        } else if let scaleFactor = cornerRadiusScaleFactor {
            bottomCorner = max(0, baseClosedBottom * scaleFactor)
        } else {
            bottomCorner = displayClosedNotchHeight > 0 ? baseClosedBottom : 0
        }

        return NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCorner
        )
    }

    /// Closed-notch activities.
    private var liveActivities: [LiveActivityItem] {
        var items: [LiveActivityItem] = []

        let musicIsShowing = (!coordinator.expandingView.show || coordinator.expandingView.type == .music)
            && musicManager.showsClosedActivity
            && coordinator.musicLiveActivityEnabled
        // The inline song-change peek is drawn inside the music pill, so it
        // has to bring the pill with it even when the persistent live
        // activity is turned off — otherwise the peek never appears.
        if musicIsShowing || showingInlineMusicPeek {
            items.append(.music)
        }

        return items
    }

    private var showsHeader: Bool { vm.notchState == .open }

    /// The activity currently on top of the stack — what the chin has to be
    /// sized for.
    private var selectedActivity: LiveActivityItem? {
        let items = liveActivities
        guard !items.isEmpty else { return nil }
        return items[min(max(activityIndex, 0), items.count - 1)]
    }

    /// 收起状态下两侧显示的是什么；全屏时即使藏起来了也照样算。
    private var dustContentKey: String {
        if let selectedActivity { return selectedActivity.id }
        if showsCountdownMoon { return "" }
        return !musicManager.showsClosedActivity && showNotHumanFace ? "\(NotchDust.idlePrefix)\(idleDust.shape.key)" : ""
    }

    /// 没有播放、也没有别的内容时，右边显示那团细尘。
    private var showsIdleDust: Bool {
        !musicManager.showsClosedActivity && (showsCountdownMoon || showNotHumanFace && !idleDust.isTucked)
    }

    private var dustScene: DustScene {
        guard vm.notchState == .closed, !showsCountdownMoon else { return .hidden(.other) }
        if vm.hideOnClosed || vm.isDustGathering { return .hidden(vm.hideOnClosed ? .fullscreen : .gathering) }
        // 提示加在下面，上面的月亮或封面照样留着。
        let content = closedLevel == nil ? closedNotchContent : .idle
        switch content {
        case .activities, .osd(.music), .face, .idle:
            if let selectedActivity {
                return selectedActivity == .music ? .cover : .hidden(.other)
            }
            // 收起以后仍算在场，再出来时是从刘海里飘出来，而不是凭空出现。
            guard !musicManager.showsClosedActivity, showNotHumanFace, !coordinator.expandingView.show else {
                return .hidden(.other)
            }
            return .shape(idleDust.shape)
        default:
            return .hidden(.other)
        }
    }

    /// 收起时正在调的音量或亮度。
    private var closedLevel: (kind: LevelKind, value: Double)? {
        guard vm.notchState == .closed, !Defaults[.inlineOSD], coordinator.shouldShowSneakPeek(on: vm.screenUUID) else { return nil }
        let state = coordinator.sneakPeekState(for: vm.screenUUID)
        return LevelKind(state.type).map { ($0, Double(state.value)) }
    }

    /// 收起时刘海下面多出来的那一行，同一时间只放一样。
    private enum ClosedExtra: Equatable {
        case level, reminder, countdown, peek

        /// 正等着人点，鼠标碰到时不能把整个刘海展开。
        var keepsClosed: Bool { self == .reminder }
    }

    private var closedExtra: ClosedExtra? {
        guard vm.notchState == .closed, !coordinator.helloAnimationRunning, !shouldDisplayNowPlayingFallbackNotice else { return nil }
        if closedLevel != nil { return .level }
        if eventReminder.alert != nil { return .reminder }
        if canPeek, isHovering { return .peek }
        guard countdown.phase != .off, activeCountdownStyle != .moon else { return nil }
        // 全屏时不打扰，快到点了才出来；就在全屏里开始的，一直看得见。
        return vm.hideOnClosed && !countdown.isEnding && !countdown.startedInFullscreen && !countdown.isFlashing ? nil : .countdown
    }

    /// 右边正显示着日程的圆圈：鼠标移上来先拉下一小块说接下来是什么，点一下或往下滑才展开成日历。
    private var canPeek: Bool {
        guard vm.notchState == .closed, countdown.phase == .off, !vm.hideOnClosed, showsIdleDust,
              idleDust.nextEvent != nil, case .countdown = idleDust.shape else { return false }
        return true
    }

    private var staysClosed: Bool { closedExtra?.keepsClosed == true || (countdown.isDone && vm.notchState == .closed) }

    private var activeCountdownStyle: CountdownStyle {
        countdownStyle.resolved(isMusicShowing: !liveActivities.isEmpty || vm.hideOnClosed)
    }

    private var showsCountdownMoon: Bool { countdown.phase != .off && activeCountdownStyle == .moon }

    @ViewBuilder
    private func closedExtraRow(_ extra: ClosedExtra) -> some View {
        let width = vm.closedNotchSize.width + 76
        Group {
            switch extra {
            case .level:
                EmptyView()
            case .reminder:
                if let alert = eventReminder.alert {
                    if alert.kind == .task {
                        TaskReminderRow(
                            alert: alert, fuse: eventReminder.fuse, isCompleted: eventReminder.isCompleted,
                            isSnoozing: eventReminder.isSnoozing, snoozedMinutes: eventReminder.snoozedMinutes,
                            showsNote: eventReminder.showsNote, width: width)
                            .id(alert.id + "\(alert.shownAt.timeIntervalSince1970)")
                    } else {
                        EventReminderRow(event: alert.event, fuse: eventReminder.fuse, width: width)
                    }
                }
            case .peek:
                if let event = idleDust.nextEvent { EventReminderRow(event: event, width: width) }
            case .countdown:
                let style = activeCountdownStyle
                Group {
                    if style == .rim {
                        // 圈画在整个刘海上，这里只留地方和放数字。
                        if countdown.isEnding { CountdownEndingText(phase: countdown.phase) } else { Color.clear }
                    } else {
                        CountdownArt(style: style, phase: countdown.phase, isEnding: countdown.isEnding)
                    }
                }
                .frame(width: width, height: style.height(isEnding: countdown.isEnding))
            }
        }
        .padding(.top, -8)
        .transition(.opacity)
    }

    private enum ClosedNotchContent: Equatable {
        case hello
        case nowPlayingFallback
        case osd(SneakContentType)
        case activities([LiveActivityItem])
        case face
        case idle
    }

    private var closedNotchContent: ClosedNotchContent {
        if coordinator.helloAnimationRunning { return .hello }
        if nowPlayingFallbackNoticeActive { return .nowPlayingFallback }
        if coordinator.shouldShowSneakPeek(on: vm.screenUUID) {
            return .osd(coordinator.sneakPeekState(for: vm.screenUUID).type)
        }
        if !liveActivities.isEmpty, !vm.hideOnClosed {
            return .activities(liveActivities)
        }
        if !coordinator.expandingView.show,
           showsIdleDust,
           !vm.hideOnClosed {
            return .face
        }
        return .idle
    }

    private var computedChinWidth: CGFloat {
        var chinWidth: CGFloat = vm.closedNotchSize.width

        if shouldDisplayNowPlayingFallbackNotice {
            chinWidth = nowPlayingFallbackNoticeWidth
        } else if vm.notchState == .closed, !vm.hideOnClosed, let activity = selectedActivity {
            // Sized for whichever activity is actually on top, not for
            // whichever happens to exist.
            switch activity {
            case .music:
                chinWidth += (2 * max(0, displayClosedNotchHeight - 12) + 20 + 2 * liveActivityEdgeMargin + 2)
                // The inline song-change peek widens the pill itself, so the
                // chin has to grow with it — otherwise the hover region is
                // narrower than what's on screen.
                if showingInlineMusicPeek {
                    chinWidth += 2 * inlineMusicPeekLabelWidth
                }
            }
        } else if !coordinator.expandingView.show && vm.notchState == .closed
            && showsIdleDust
            && !vm.hideOnClosed {
            chinWidth += (2 * max(0, displayClosedNotchHeight - 12) + 20)
        }

        return chinWidth
    }

    private var shouldDisplayNowPlayingFallbackNotice: Bool {
        vm.notchState == .closed && nowPlayingFallbackNoticeActive
    }

    private var nowPlayingFallbackNoticeActive: Bool {
        guard musicManager.nowPlayingNotice != nil else { return false }

        let selectedScreen = NSScreen.screen(withUUID: coordinator.selectedScreenUUID)
        let targetScreenUUID = selectedScreen?.displayUUID ?? NSScreen.main?.displayUUID
        let currentScreen = vm.screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        let isConnected = vm.screenUUID == nil || currentScreen != nil
        let isTargetDisplay = vm.screenUUID == nil || vm.screenUUID == targetScreenUUID

        return isConnected
            && isTargetDisplay
            && !isNotchHeightZero
    }

    // If the closed notch height is 0 (any display/setting), display a 10pt nearly-invisible notch
    // instead of fully hiding it. This preserves layout while avoiding visual artifacts.
    private var isNotchHeightZero: Bool { vm.effectiveClosedNotchHeight == 0 }

    private var displayClosedNotchHeight: CGFloat { isNotchHeightZero ? 10 : vm.effectiveClosedNotchHeight }

    var body: some View {
        @Bindable var dropInteraction = vm.dropInteraction

        // Calculate scale based on gesture progress only
        let gestureScale: CGFloat = {
            guard gestureProgress != 0 else { return 1.0 }
            let scaleFactor = 1.0 + gestureProgress * 0.01
            return max(0.6, scaleFactor)
        }()

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                let mainLayout = NotchLayout()
                    .frame(alignment: .top)
                    .padding(
                        .horizontal,
                        vm.notchState == .open ? openedInsets.top : cornerRadiusInsets.closed.bottom
                    )
                    .padding([.horizontal, .bottom], vm.notchState == .open ? 12 : 0)
                    .background(.black)
                    .overlay {
                        if let level = closedLevel, level.kind.style == .rim {
                            LevelArt(
                                style: .rim, kind: level.kind, value: level.value,
                                corners: (currentNotchShape.topCornerRadius, currentNotchShape.bottomCornerRadius),
                                scale: LevelStyle.rim.scale)
                                .transition(.opacity)
                        } else if closedExtra == .countdown, activeCountdownStyle == .rim {
                            CountdownArt(
                                style: .rim, phase: countdown.phase, isEnding: countdown.isEnding,
                                corners: (currentNotchShape.topCornerRadius, currentNotchShape.bottomCornerRadius))
                                .transition(.opacity)
                        }
                    }
                    .clipShape(currentNotchShape)
                    .background {
                        // 一直留着，展开时才会跟着刘海一起长；临时加进来的会直接出现在终点。
                        if let top = screen?.safeAreaInsets.top, top > 0 {
                            FullscreenFillets(
                                strip: top + 1, span: strip.span ?? 0...0, radius: vm.notchState == .open ? openedInsets.top : 10,
                                topCornerRadius: currentNotchShape.topCornerRadius,
                                bottomCornerRadius: currentNotchShape.bottomCornerRadius)
                                .fill(.black)
                        }
                    }
                    .task(id: hangsBelowStrip) { await strip.follow(screen, isHanging: hangsBelowStrip) }
                          .overlay(alignment: .top) {
                              displayClosedNotchHeight.isZero && vm.notchState == .closed ? nil
                        : Rectangle()
                            .fill(.black)
                            .frame(height: 1)
                            .padding(.horizontal, topCornerRadius)
                    }
                    .shadow(
                        color: ((vm.notchState == .open || isHovering) && Defaults[.enableShadow])
                            ? .black.opacity(0.7) : .clear, radius: 6
                    )
                    // Removed conditional bottom padding when using custom 0 notch to keep layout stable
                    .opacity((isNotchHeightZero && vm.notchState == .closed) ? 0.01 : 1)

                mainLayout
                    // alignment: .top keeps the content flush with the window's
                    // top-anchored origin.
                    .frame(
                        width: showsHeader && vm.openFit != .standard ? vm.openFit.width : nil,
                        height: vm.notchState == .open ? vm.notchSize.height : nil, alignment: .top)
                    .conditionalModifier(true) { view in
                        return view
                            .animation(vm.notchState == .open ? StandardAnimations.open : StandardAnimations.close, value: vm.notchState)
                            .animation(.smooth, value: gestureProgress)
                            // Outermost on purpose: it only fires when the
                            // closed-state content changes (the key is stable
                            // across open/close), and when several keys change
                            // at once the innermost animation wins, so the
                            // open/close springs below keep precedence.
                            .animation(.smooth(duration: 0.3), value: closedNotchContent)
                            .animation(.smooth(duration: 0.3), value: closedExtra)
                            .animation(.smooth(duration: 0.3), value: countdown.isEnding)
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        handleHover(hovering)
                    }
                    .onTapGesture {
                        guard vm.notchState == .closed, !shouldDisplayNowPlayingFallbackNotice else { return }
                        switch closedExtra {
                        case .reminder:
                            let opensCalendar = eventReminder.alert?.kind != .task
                            eventReminder.dismiss()
                            if opensCalendar { doOpen() }
                        default:
                            if countdown.isDone { countdown.stop() } else { doOpen() }
                        }
                    }
                    .conditionalModifier(Defaults[.enableGestures] && !shouldDisplayNowPlayingFallbackNotice) { view in
                        view
                            .panGesture(direction: .down) { translation, phase in
                                handleDownGesture(translation: translation, phase: phase)
                            }
                    }
                    .conditionalModifier(Defaults[.closeGestureEnabled] && Defaults[.enableGestures] && !shouldDisplayNowPlayingFallbackNotice) { view in
                        view
                            .panGesture(direction: .up) { translation, phase in
                                handleUpGesture(translation: translation, phase: phase)
                            }
                    }
                    .conditionalModifier(Defaults[.enableHorizontalMediaGestures] && Defaults[.enableGestures] && !shouldDisplayNowPlayingFallbackNotice) { view in
                        view
                            .panGesture(direction: .left) { translation, phase in
                                handleNextTrackGesture(translation: translation, phase: phase)
                            }
                            .panGesture(direction: .right) { translation, phase in
                                handlePreviousTrackGesture(translation: translation, phase: phase)
                            }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                        scheduleCloseIfNotHovering(overNotch: vm)
                    }
                    .onReceive(ShelfTrash.shared.$isReleasing.dropFirst().removeDuplicates()) { releasing in
                        // 消失的过程中鼠标已经移走的，放完再收。
                        if !releasing, !vm.isMouseHovering() { scheduleCloseIfNotHovering(overNotch: vm) }
                    }
                    // Activities disappear on their own (music stops). Keep the selection in range so
                    // the stack falls back to whatever is left instead of
                    // pointing past the end.
                    .onChange(of: liveActivities.count) { _, count in
                        if activityIndex >= count { activityIndex = max(count - 1, 0) }
                    }
                    .onChange(of: vm.isPinned) { _, pinned in
                        if !pinned { scheduleCloseIfNotHovering(overNotch: vm) }
                    }
                    .onChange(of: vm.isPopoverActive) { _, _ in
                        scheduleCloseIfNotHovering(overNotch: vm)
                    }
                    .sensoryFeedback(.alignment, trigger: haptics)
                if vm.chinHeight > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.01))
                        .frame(width: computedChinWidth, height: vm.chinHeight)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .ignoresSafeArea(.all)
        .compositingGroup()
        .scaleEffect(
            x: gestureScale,
            y: gestureScale,
            anchor: .top
        )
        .animation(.smooth, value: gestureProgress)
        // 画在黑色胶囊外面，细尘才不会被胶囊的边切断。
        .overlay(alignment: .top) {
            NotchDustOverlay(dust: vm.dust)
                // 不跟随 displayClosedNotchHeight：没有刘海的屏幕全屏时它会变小，把细尘压扁。
                .frame(width: windowSize.width, height: vm.closedNotchSize.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
            DustStageOverlay(stage: dustStage)
                .frame(width: windowSize.width, height: vm.closedNotchSize.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: computedChinWidth, initial: true) { _, width in
            dustStage.setCapsuleWidth(width, in: windowSize.width)
        }
        .onChange(of: dustScene, initial: true) { _, scene in dustStage.show(scene) }
        .onChange(of: vm.notchState) { _, _ in idleDust.touch() }
        .onChange(of: dustContentKey, initial: true) { _, key in
            vm.dust.contentKey = key
            guard vm.isDustGathering, !vm.dust.isGathering(key) else { return }
            // 拼到一半发现内容换了（比如刚停止播放），原来的淡掉，新的从刘海里出来。
            dustStage.emergeNext()
            vm.abandonDustGathering()
        }
        .onReceive(musicManager.$albumArt) {
            vm.dust.artwork = $0
            dustStage.setArtwork($0)
        }
        .onReceive(musicManager.$avgColor) {
            dustStage.setWaveColor(
                Defaults[.coloredSpectrogram] ? NSColor(Color(nsColor: $0).ensureMinimumBrightness(factor: 0.5)) : .gray)
        }
        .background(dragDetector)
        .preferredColorScheme(.dark)
        .environmentObject(vm)
        .onChange(of: dropInteraction.anyDropZoneTargeting) { _, isTargeted in
            anyDropDebounceTask?.cancel()

            if isTargeted {
                if Defaults[.boringShelf] && vm.notchState == .closed {
                    if doOpen() {
                        coordinator.currentView = .shelf
                    }
                }
                return
            }

            anyDropDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }

                if dropInteraction.dropEvent {
                    dropInteraction.dropEvent = false
                    return
                }

                dropInteraction.dropEvent = false
                // 鼠标还在里面就先不收，可能还要接着拖下一个。
                while vm.notchState == .open, vm.isMouseHovering() || ShelfTrash.shared.isReleasing {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                }
                if vm.notchState == .open, !SharingStateManager.shared.preventNotchClose, !vm.isPinned {
                    vm.close()
                }
            }
        }
    }

    @ViewBuilder
    func NotchLayout() -> some View {
        @Bindable var dropInteraction = vm.dropInteraction

        VStack(alignment: .leading) {
            // 收起时下面那行可能比上面宽，居中才不会把封面挤偏。
            VStack(alignment: vm.notchState == .closed ? .center : .leading) {
                if coordinator.helloAnimationRunning {
                    Spacer()
                    HelloAnimation(onFinish: {
                        vm.closeHello()
                    }).frame(
                        width: getClosedNotchSize().width,
                        height: 80
                    )
                    .padding(.top, 40)
                    Spacer()
                } else {
                    if shouldDisplayNowPlayingFallbackNotice,
                       let notice = musicManager.nowPlayingNotice {
                        nowPlayingFallbackNotice(notice)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    } else if coordinator.shouldShowSneakPeek(on: vm.screenUUID) && Defaults[.inlineOSD] && (coordinator.sneakPeekState(for: vm.screenUUID).type != .music) && vm.notchState == .closed {
                           InlineOSD(
                              type: coordinator.binding(for: vm.screenUUID).type,
                              value: coordinator.binding(for: vm.screenUUID).value,
                              icon: coordinator.binding(for: vm.screenUUID).icon,
                              accent: coordinator.binding(for: vm.screenUUID).accent,
                              hoverAnimation: $isHovering,
                              gestureProgress: $gestureProgress
                          )
                              .transition(.opacity)
                      } else if !liveActivities.isEmpty && vm.notchState == .closed && !vm.hideOnClosed {
                          LiveActivityStack(items: liveActivities, index: $activityIndex) { item in
                              switch item {
                              case .music:
                                  MusicLiveActivity()
                                      .frame(alignment: .center)
                              }
                          }
                          .opacity(vm.isDustGathering ? 0 : 1)
                      } else if !coordinator.expandingView.show && vm.notchState == .closed && showsIdleDust && !vm.hideOnClosed {
                          idleDustSpace
                              .opacity(vm.isDustGathering ? 0 : 1)
                       } else if showsHeader {
                           BoringHeader()
                               .frame(height: max(38, displayClosedNotchHeight))
                               .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
                       }
                        // New case to enable compact notch on external displays
                        else if !vm.hasNotch {
                           Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: 11) // idle notch height is halved on non notch display
                       } else {
                           Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: displayClosedNotchHeight)
                       }

                        if coordinator.shouldShowSneakPeek(on: vm.screenUUID) {
                           if (coordinator.sneakPeekState(for: vm.screenUUID).type != .music) && !Defaults[.inlineOSD] && vm.notchState == .closed {
                              if let level = closedLevel, level.kind.style != .plain {
                                  let size = level.kind.style.size(notchWidth: vm.closedNotchSize.width)
                                  Group {
                                      if level.kind.style == .rim {
                                          Color.clear
                                      } else {
                                          LevelArt(style: level.kind.style, kind: level.kind, value: level.value, scale: level.kind.style.scale)
                                              .frame(width: level.kind.style.artSize.width * level.kind.style.scale)
                                      }
                                  }
                                  .frame(width: size.width, height: size.height)
                                  .padding(.top, level.kind.style == .rim ? -8 : -6)
                                  .padding(.bottom, level.kind.style == .rim ? 0 : 8)
                                  .transition(.opacity)
                              } else {
                              SystemEventIndicatorModifier(
                                  eventType: coordinator.binding(for: vm.screenUUID).type,
                                  value: coordinator.binding(for: vm.screenUUID).value,
                                  icon: coordinator.binding(for: vm.screenUUID).icon,
                                  accent: coordinator.binding(for: vm.screenUUID).accent,
                                  sendEventBack: { newVal in
                                      switch coordinator.sneakPeekState(for: vm.screenUUID).type {
                                      case .volume:
                                          VolumeManager.shared.setAbsolute(Float32(newVal))
                                      case .brightness:
                                          BrightnessManager.shared.setAbsolute(value: Float32(newVal))
                                      default:
                                          break
                                      }
                                  }
                              )
                              .frame(width: closedLevel == nil ? nil : LevelStyle.plain.size(notchWidth: vm.closedNotchSize.width).width - 12)
                              .padding(.top, closedLevel == nil ? 0 : 2)
                              .padding(.bottom, closedLevel == nil ? 10 : 14)
                              .padding(.leading, 4)
                              .padding(.trailing, 8)
                              }
                          }
                           // Old sneak peek music
                           else if coordinator.sneakPeekState(for: vm.screenUUID).type == .music {
                               if vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard {
                                   HStack(alignment: .center) {
                                       Image(systemName: "music.note")
                                       GeometryReader { geo in
                                           MarqueeText(musicManager.displayTitle + " - " + musicManager.displayArtist, color: Defaults[.playerColorTinting] ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6) : .gray, delayDuration: 1.0, frameWidth: geo.size.width)
                                       }
                                   }
                                   .foregroundStyle(.gray)
                                   .padding(.bottom, 10)
                               }
                           }
                       }
                        if let extra = closedExtra, extra != .level {
                            closedExtraRow(extra)
                        }
                        }
                      }
                      .conditionalModifier(closedExtra != nil || (coordinator.shouldShowSneakPeek(on: vm.screenUUID) && (coordinator.sneakPeekState(for: vm.screenUUID).type == .music) && vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard) || (coordinator.shouldShowSneakPeek(on: vm.screenUUID) && (coordinator.sneakPeekState(for: vm.screenUUID).type != .music) && (vm.notchState == .closed))) { view in
                          view
                              .fixedSize()
                      }
                      .zIndex(1)
            if vm.notchState == .open {
                VStack {
                    switch coordinator.currentView {
                    case .home:
                        NotchHomeView(
                            albumArtNamespace: albumArtNamespace,
                            horizontalMediaGestureFeedback: horizontalMediaGestureFeedback,
                            isHoveringMusicArea: $isHoveringMusicArea
                        )
                    case .shelf:
                        ShelfView(
                            dropInteraction: vm.dropInteraction,
                            animation: vm.animation
                        )
                    case .countdown:
                        CountdownPage(inFullscreen: vm.hideOnClosed)
                    }
                }
                .transition(
                    .scale(scale: 0.8, anchor: .top)
                    .combined(with: .opacity)
                    .animation(.smooth(duration: 0.35))
                )
                .zIndex(1)
                .allowsHitTesting(vm.notchState == .open)
                .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], delegate: GeneralDropTargetDelegate(isTargeted: $dropInteraction.generalDropTargeting))
    }

    private func nowPlayingFallbackNotice(_ notice: NowPlayingFallbackNotice) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.orange)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                Text(notice.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.62))
            }
            .lineLimit(2)

            Spacer(minLength: 5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(width: nowPlayingFallbackNoticeWidth)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
        .onAppear {
            if musicManager.markNowPlayingNoticePresented(notice.id) {
                announceNowPlayingFallbackNotice(notice)
            }
        }
    }

    private func announceNowPlayingFallbackNotice(_ notice: NowPlayingFallbackNotice) {
        let announcement = "\(String(localized: notice.title)). \(String(localized: notice.subtitle))."
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }

    /// 给细尘留出位置；细尘本身由 DustStage 画。左边平时留空，快到点时写还剩几分钟。
    private var idleDustSpace: some View {
        let scale = min(1.0, displayClosedNotchHeight / 30.0)
        return HStack {
            Rectangle()
                .fill(.black)
                .frame(width: vm.closedNotchSize.width + 20)
            Color.clear
                .frame(width: 30 * scale, height: 24 * scale)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dustStage.setIdleFrame($0) }
                .overlay {
                    if showsCountdownMoon {
                        CountdownArt(style: .moon, phase: countdown.phase, isEnding: countdown.isEnding)
                            .transition(.opacity)
                    }
                }
        }
        .frame(height: displayClosedNotchHeight, alignment: .center)
        .overlay(alignment: .leading) {
            // 下面已经写着还有多久了，这里不重复。
            if closedExtra == .peek || eventReminder.alert.map({ $0.kind != .task }) == true {
                EmptyView()
            } else if case .countdown(let minutes) = idleDust.shape {
                Text("\(minutes)m")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .fixedSize()
                    .frame(width: 30 * scale)
                    .contentTransition(.numericText(countsDown: true))
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.4), value: idleDust.shape)
    }

    /// True while the song-change peek is expanding the closed pill inline.
    private var showingInlineMusicPeek: Bool {
        coordinator.expandingView.show
            && coordinator.expandingView.type == .music
            && Defaults[.sneakPeekStyles] == .inline
    }

    /// Width of the black centre section of the closed music pill.
    ///
    /// Derived from the real notch width rather than the previous hard-coded
    /// 380. That constant assumed a particular notch size: the title sits
    /// left of the cutout and the artist right of it, separated by a spacer
    /// as wide as the notch itself, so on a wider notch there was no room
    /// left for the artist and the labels collided. Sizing from
    /// closedNotchSize keeps a fixed label budget either side whatever the
    /// hardware is, and keeps liveActivityEdgeMargin in play so content
    /// clears the bezel — the inline path had dropped it entirely.
    private var musicActivityCenterWidth: CGFloat {
        let margin = vm.closedNotchSize.width - 4 + (2 * liveActivityEdgeMargin)
        guard showingInlineMusicPeek else { return margin }
        return margin + (2 * inlineMusicPeekLabelWidth)
    }

    /// Space reserved for the title (left of the cutout) and artist (right).
    private let inlineMusicPeekLabelWidth: CGFloat = 110

    @ViewBuilder
    func MusicLiveActivity() -> some View {
        HStack(spacing: 0) {
            // Closed-mode album art: scale padding and corner radius according to cornerRadiusScaleFactor
            let baseArtSize = displayClosedNotchHeight - 12
            let scaledArtSize: CGFloat = {
                if let scale = cornerRadiusScaleFactor {
                    return displayClosedNotchHeight - 12 * scale
                }
                return baseArtSize
            }()
            // The art's top/bottom gap to the pill; the leading offset below
            // trims the row's edge slack down to this same inset.
            let artVerticalInset = (displayClosedNotchHeight - scaledArtSize) / 2

            let closedCornerRadius: CGFloat = {
                let base = MusicPlayerImageSizes.cornerRadiusInset.closed
                if let scale = cornerRadiusScaleFactor {
                    return max(0, base * scale)
                }
                return base
            }()

            Image(nsImage: musicManager.albumArt)
                .resizable().scaledToFit()
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: closedCornerRadius)
                )
                .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
                .frame(
                    width: scaledArtSize,
                    height: scaledArtSize
                )
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    vm.dust.artworkFrame = $0
                    dustStage.setArtworkFrame($0)
                }
                // 细尘拼好封面之前，真正的封面先藏着。
                .opacity(dustStage.hidesCover ? 0 : 1)
                .animation(nil, value: dustStage.hidesCover)
                .offset(x: artVerticalInset - liveActivityEdgeMargin)

            Rectangle()
                .fill(.black)
                .overlay(
                    // .center, not .top: the album art beside this is
                    // vertically centered, so top-aligned labels sat visibly
                    // high against it.
                    HStack(alignment: .center) {
                        if coordinator.expandingView.show
                            && coordinator.expandingView.type == .music {
                            MarqueeText(
                                musicManager.displayTitle,
                                color: Defaults[.coloredSpectrogram]
                                    ? Color(nsColor: musicManager.avgColor) : Color.gray,
                                delayDuration: 0.4,
                                frameWidth: inlineMusicPeekLabelWidth
                            )
                            .opacity(
                                (coordinator.expandingView.show
                                    && Defaults[.sneakPeekStyles] == .inline)
                                    ? 1 : 0
                            )
                            Spacer(minLength: vm.closedNotchSize.width)
                            // Song Artist
                            Text(musicManager.displayArtist)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: inlineMusicPeekLabelWidth, alignment: .trailing)
                                .foregroundStyle(
                                    Defaults[.coloredSpectrogram]
                                        ? Color(nsColor: musicManager.avgColor)
                                        : Color.gray
                                )
                                .opacity(
                                    (coordinator.expandingView.show
                                        && coordinator.expandingView.type == .music
                                        && Defaults[.sneakPeekStyles] == .inline)
                                        ? 1 : 0
                                )
                        }
                    }
                    .padding(.horizontal, 8)
                )
                .frame(width: musicActivityCenterWidth)

            HStack {
                MusicVisualizer(
                    // 收起前音浪照常动，不先缩成一排小点。
                    isPlaying: musicManager.showsClosedActivity,
                    tintColor: Defaults[.coloredSpectrogram]
                    ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.5)
                    : Color.gray
                )
                .frame(width: 18, height: 12)
                .opacity(dustStage.hidesWave ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dustStage.setWaveFrame($0) }
            }
            .frame(
                width: max(
                    0,
                    displayClosedNotchHeight - 12
                        + gestureProgress / 2
                ),
                height: max(
                    0,
                    displayClosedNotchHeight - 12
                ),
                alignment: .center
            )
        }
        .frame(
            height: displayClosedNotchHeight,
            alignment: .center
        )
    }

    @ViewBuilder
    var dragDetector: some View {
        @Bindable var dropInteraction = vm.dropInteraction

        if Defaults[.boringShelf] && vm.notchState == .closed && !shouldDisplayNowPlayingFallbackNotice {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $dropInteraction.dragDetectorTargeting) { providers in
            dropInteraction.dropEvent = true
            ShelfStateViewModel.shared.load(providers)
            return true
        }
        } else {
            EmptyView()
        }
    }

}
// MARK: - Gesture & Hover Handling

extension ContentView {
    @discardableResult
    private func doOpen() -> Bool {
        var didOpen = false
        withAnimation(animationSpring) {
            didOpen = vm.open()
        }
        return didOpen
    }

    // MARK: - Hover Management

    /// Closes the open notch after the hover grace period unless a popover
    /// still owns the pointer.
    private func scheduleCloseIfNotHovering(overNotch notchViewModel: BoringViewModel) {
        guard notchViewModel.notchState == .open,
              !isHovering,
              !notchViewModel.isPopoverActive else { return }
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(hoverExitDelayMilliseconds))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.vm.notchState == .open,
                   !self.isHovering,
                   !self.vm.isPopoverActive,
                   !self.vm.isPinned,
                   !SharingStateManager.shared.preventNotchClose {
                    self.vm.close()
                }
            }
        }
    }

    private func handleHover(_ hovering: Bool) {
        if coordinator.firstLaunch { return }
        hoverTask?.cancel()
        vm.isPointerInside = hovering
        idleDust.setHovering(hovering)
        if hovering, vm.notchState == .closed { MenuBarIcons.shared.refresh() }
        countdown.setHeld(hovering)
        eventReminder.setHeld(hovering)

        if hovering {
            withAnimation(animationSpring) {
                isHovering = true
            }

            if vm.notchState == .closed && Defaults[.enableHaptics] {
                haptics.toggle()
            }

            guard vm.notchState == .closed,
                  !shouldDisplayNowPlayingFallbackNotice,
                  !staysClosed, !canPeek,
                  !coordinator.shouldShowSneakPeek(on: vm.screenUUID),
                  Defaults[.openNotchOnHover] else { return }

            hoverTask = Task {
                try? await Task.sleep(for: .seconds(Defaults[.minimumHoverDuration]))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard self.vm.notchState == .closed,
                          self.isHovering,
                          !self.shouldDisplayNowPlayingFallbackNotice,
                          !self.staysClosed, !self.canPeek,
                          !self.coordinator.shouldShowSneakPeek(on: self.vm.screenUUID) else { return }

                    self.doOpen()
                }
            }
        } else {
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(hoverExitDelayMilliseconds))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    withAnimation(animationSpring) {
                        self.isHovering = false
                    }

                    if self.vm.notchState == .open,
                       !self.vm.isPopoverActive,
                       !self.vm.isPinned,
                       !SharingStateManager.shared.preventNotchClose {
                        self.vm.close()
                    }
                }
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleDownGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .closed, !staysClosed else { return }

        if phase == .ended {
            withAnimation(animationSpring) { gestureProgress = .zero }
            return
        }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * 20
        }

        if translation > Defaults[.gestureSensitivity] {
            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
            doOpen()
        }
    }

    private func handleUpGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .open && !vm.isHoveringCalendar else { return }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * -20
        }

        if phase == .ended {
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            withAnimation(animationSpring) {
                isHovering = false
            }
            if !SharingStateManager.shared.preventNotchClose {
                gestureProgress = .zero
                vm.close()
            }

            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
        }
    }

    private func handleNextTrackGesture(translation: CGFloat, phase: NSEvent.Phase) {
        handleHorizontalMediaGesture(translation: translation, phase: phase, feedback: -1) {
            musicManager.nextTrack()
        }
    }

    private func handlePreviousTrackGesture(translation: CGFloat, phase: NSEvent.Phase) {
        handleHorizontalMediaGesture(translation: translation, phase: phase, feedback: 1) {
            musicManager.previousTrack()
        }
    }

    private func handleHorizontalMediaGesture(
        translation: CGFloat,
        phase: NSEvent.Phase,
        feedback: CGFloat,
        action: () -> Void
    ) {
        // 提醒弹着的时候，左右滑是挑时间，不切歌。
        guard isHorizontalMediaGestureContext, closedExtra != .reminder else {
            resetHorizontalMediaGesture()
            return
        }
        guard phase != .ended else {
            resetHorizontalMediaGesture()
            return
        }
        guard !horizontalMediaGestureTriggered else { return }
        guard translation > Defaults[.gestureSensitivity] else { return }

        horizontalMediaGestureTriggered = true
        triggerHorizontalMediaFeedback(feedback)
        action()

        if Defaults[.enableHaptics] {
            haptics.toggle()
        }
    }

    private func resetHorizontalMediaGesture() {
        horizontalMediaGestureTriggered = false
    }

    private func triggerHorizontalMediaFeedback(_ feedback: CGFloat) {
        withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.62)) {
            horizontalMediaGestureFeedback = feedback
            if vm.notchState == .closed {
                gestureProgress = 2
            }
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            withAnimation(animationSpring) {
                horizontalMediaGestureFeedback = .zero
                if vm.notchState == .closed {
                    gestureProgress = .zero
                }
            }
        }
    }

    private var isHorizontalMediaGestureContext: Bool {
        switch vm.notchState {
        case .closed:
            guard !vm.hideOnClosed, !staysClosed else { return false }

            if coordinator.shouldShowSneakPeek(on: vm.screenUUID) {
                return coordinator.sneakPeekState(for: vm.screenUUID).type == .music
            }

            guard !coordinator.expandingView.show || coordinator.expandingView.type == .music else {
                return false
            }

            return coordinator.musicLiveActivityEnabled && musicManager.showsClosedActivity

        case .open:
            return coordinator.currentView == .home && !musicManager.isPlayerIdle && isHoveringMusicArea
        }
    }
}

struct FullScreenDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onDrop: () -> Void

    func dropEntered(info _: DropInfo) {
        isTargeted = true
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func performDrop(info _: DropInfo) -> Bool {
        isTargeted = false
        onDrop()
        return true
    }
}

struct GeneralDropTargetDelegate: DropDelegate {
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        return DropProposal(operation: .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        return false
    }
}

#Preview {
    let vm = BoringViewModel()
    vm.open()
    return ContentView()
        .environmentObject(vm)
        .frame(width: vm.notchSize.width, height: vm.notchSize.height)
}
