import Defaults
import KeyboardShortcuts
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class CountdownTests: XCTestCase {
    func testStartingAndStopping() {
        let saved = Defaults[.countdownMinutes]
        let model = CountdownModel(isLive: false)
        model.start(minutes: 12, inFullscreen: true)
        XCTAssertEqual(Defaults[.countdownMinutes], saved)
        XCTAssertTrue(model.startedInFullscreen)
        guard case .running(let start, let end) = model.phase else { return XCTFail("没有开始") }
        XCTAssertEqual(end.timeIntervalSince(start), 720, accuracy: 0.01)
        model.stop()
        XCTAssertEqual(model.phase, .off)
    }

    func testPausingKeepsTheRemainingTime() async throws {
        let model = CountdownModel(isLive: false)
        model.togglePause()
        XCTAssertEqual(model.phase, .off)
        model.start(seconds: 0.6)
        try await Task.sleep(for: .seconds(0.2))
        model.togglePause()
        guard case .paused(let total, let remaining, _) = model.phase else { return XCTFail("没有暂停") }
        XCTAssertEqual(total, 0.6, accuracy: 0.01)
        XCTAssertLessThan(remaining, 0.41)
        // 停着的时候不会到点。
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertTrue(model.isPaused)
        model.togglePause()
        guard case .running(let start, let end) = model.phase else { return XCTFail("没有继续") }
        XCTAssertEqual(end.timeIntervalSinceNow, remaining, accuracy: 0.05)
        XCTAssertEqual(end.timeIntervalSince(start), total, accuracy: 0.01)
        try await Task.sleep(for: .seconds(remaining + 0.4))
        XCTAssertTrue(model.isDone)
        model.togglePause()
        XCTAssertEqual(model.phase, .off)
    }

    func testPausedLooksDimAndSettles() {
        XCTAssertEqual(CountdownBreath<EmptyView>.brightness(after: 0), 1)
        XCTAssertEqual(CountdownBreath<EmptyView>.brightness(after: 8.4), 0.45, accuracy: 0.001)
        XCTAssertEqual(CountdownBreath<EmptyView>.brightness(after: 1000), 0.45)
    }

    func testDialSticksToEachMarkAndTicks() {
        let dial = DayDetentModel(range: 0...(CountdownDial.minutes.count - 1), distance: 22)
        var ticks = 0
        dial.onStep = { ticks += 1 }
        dial.jump(to: CountdownDial.index(of: 25), animated: false)
        // 滑得不够就被拽着，松手弹回原来那一格。
        dial.scroll(by: -15)
        XCTAssertEqual(CountdownDial.minutes[dial.index], 25)
        XCTAssertNotEqual(dial.pull, 0)
        dial.settle()
        XCTAssertEqual(dial.pull, 0)
        // 手指往左推，时间变长；过了一格震一下。
        dial.scroll(by: -44)
        XCTAssertEqual(CountdownDial.minutes[dial.index], 35)
        XCTAssertEqual(ticks, 2)
        dial.scroll(by: 5000)
        XCTAssertEqual(CountdownDial.minutes[dial.index], 1)
    }

    func testDialPositions() {
        XCTAssertEqual(CountdownDial.minutes[CountdownDial.index(of: 37)], 35)
        XCTAssertEqual(CountdownDial.position(of: 25), Double(CountdownDial.index(of: 25)))
        XCTAssertEqual(CountdownDial.position(of: 22.5), Double(CountdownDial.index(of: 20)) + 0.5)
        XCTAssertEqual(CountdownDial.position(of: 0), -1)
        XCTAssertEqual(CountdownDial.position(of: 90), Double(CountdownDial.minutes.count - 1))
    }

    func testFinishesOnTimeAndGoesAwayAfterAGlance() async throws {
        let model = CountdownModel(isLive: false)
        model.start(seconds: 0.4)
        XCTAssertTrue(model.isEnding)
        XCTAssertFalse(model.isDone)
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertTrue(model.isDone)
        model.setHeld(true)
        XCTAssertTrue(model.isDone)
        model.setHeld(false)
        XCTAssertEqual(model.phase, .off)
    }

    func testFrameNumbers() {
        XCTAssertEqual(CountdownFrame(total: 1500, remaining: 899.2).clock, "15:00")
        XCTAssertEqual(CountdownFrame(total: 5400, remaining: 5400).clock, "90:00")
        XCTAssertFalse(CountdownFrame(total: 60, remaining: 0.2).isOver)
        XCTAssertTrue(CountdownFrame(total: 60, remaining: 0).isOver)
        XCTAssertEqual(CountdownPainter.lit(0).count, 4 * 12 + 2)
        XCTAssertNotEqual(CountdownPainter.lit(61), CountdownPainter.lit(62))
    }

    func testMoonBecomesRimWhileMusicIsShowing() {
        XCTAssertEqual(CountdownStyle.moon.resolved(isMusicShowing: true), .rim)
        XCTAssertEqual(CountdownStyle.moon.resolved(isMusicShowing: false), .moon)
        XCTAssertEqual(CountdownStyle.sand.resolved(isMusicShowing: true), .sand)
        XCTAssertEqual(Defaults.Keys.countdownStyle.defaultValue, .rim)
    }
}

final class FullscreenFilletTests: XCTestCase {
    func testFilletsOnlyAppearBelowTheStrip() {
        func box(_ height: CGFloat) -> CGRect {
            FullscreenFillets(strip: 33, span: -735...735, radius: 10, topCornerRadius: 6, bottomCornerRadius: 14)
                .path(in: CGRect(x: 0, y: 0, width: 280, height: height)).boundingRect
        }
        // 没有东西露出来，就什么都不画。
        XCTAssertTrue(box(32).isEmpty)
        XCTAssertEqual(box(80).minX, -4, accuracy: 0.01)
        XCTAssertEqual(box(80).maxX, 284, accuracy: 0.01)
        XCTAssertEqual(box(80).minY, 33, accuracy: 0.01)
        XCTAssertEqual(box(80).maxY, 43, accuracy: 0.01)
        // 只露出细细一条时，不能伸到外面去。
        XCTAssertLessThan(box(43).maxY, 43)
    }

    func testFilletsLeaveWithTheStrip() {
        func box(_ offset: CGFloat) -> CGRect {
            FullscreenFillets(strip: 33, span: (offset - 735)...(offset + 735), radius: 10, topCornerRadius: 6, bottomCornerRadius: 14)
                .path(in: CGRect(x: 0, y: 0, width: 280, height: 80)).boundingRect
        }
        // 黑边往右滑：左边的角先没有黑边，左弧先收，右弧还在。
        XCTAssertGreaterThan(box(620).minX, 200)
        XCTAssertEqual(box(620).maxX, 284, accuracy: 3)
        XCTAssertTrue(box(900).isEmpty)
        XCTAssertTrue(box(-900).isEmpty)
    }

    func testTellsTheStripFromAnOrdinaryMenuBar() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        func bar(_ x: CGFloat) -> FullscreenStrip.Window { .init(layer: 24, frame: CGRect(x: x, y: 0, width: 1470, height: 33)) }
        func desktop(_ x: CGFloat) -> FullscreenStrip.Window {
            .init(layer: Int(CGWindowLevelForKey(.desktopIconWindow)), frame: CGRect(x: x, y: 0, width: 1470, height: 956))
        }
        XCTAssertEqual(FullscreenStrip.span(of: [bar(0)], on: screen), -735...735)
        XCTAssertNil(FullscreenStrip.span(of: [bar(0), desktop(0)], on: screen))
        // 从全屏往桌面滑到一半，后面还排着另一个全屏。
        XCTAssertEqual(FullscreenStrip.span(of: [bar(-1000), desktop(-1000), bar(534), bar(2068)], on: screen), -201...1269)
    }
}

final class OpenFitTests: XCTestCase {
    /// 实测的一排图标：系统的隔 16 点，微信在中间。
    private let icons: [(CGFloat, CGFloat)] = [(939, 988), (1004, 1026), (1042, 1064), (1080, 1102), (1118, 1145), (1161, 1183)]
    private let bar = CGRect(x: 0, y: 0, width: 1470, height: 60)

    private func rects(_ spans: [(CGFloat, CGFloat)]) -> [CGRect] {
        spans.map { CGRect(x: $0.0, y: 0, width: $0.1 - $0.0, height: 33) }
    }

    private func cut(_ fit: OpenFit, _ items: [CGRect]) -> [CGRect] {
        items.filter {
            let (near, far) = $0.midX > 735 ? ($0.minX - 735, $0.maxX - 735) : (735 - $0.maxX, 735 - $0.minX)
            return far > fit.side && near < fit.side + fit.flare
        }
    }

    func testNeverCutsAnIconInHalf() {
        XCTAssertFalse(cut(.standard, rects(icons)).isEmpty, "原来的宽度会切到微信")
        for shift in stride(from: CGFloat(-60), through: 60, by: 1) {
            let items = rects(icons.map { ($0.0 + shift, $0.1 + shift) })
            let fit = MenuBarIcons.fit(items, middle: 735, in: bar)
            XCTAssertTrue(cut(fit, items).isEmpty, "挪 \(shift)")
            XCTAssertLessThanOrEqual(fit.width, 640)
            XCTAssertGreaterThan(fit.width, 510)
        }
    }

    func testLooksAtTheMenusOnTheLeftToo() {
        let items = rects(icons + [(300, 340), (356, 400), (416, 450)])
        XCTAssertTrue(cut(MenuBarIcons.fit(items, middle: 735, in: bar), items).isEmpty)
    }

    func testKeepsTheUsualSizeWhenNothingIsInTheWay() {
        XCTAssertEqual(MenuBarIcons.fit([], middle: 735, in: bar), .standard)
        XCTAssertEqual(MenuBarIcons.fit(rects([(1200, 1220)]), middle: 735, in: bar), .standard)
        XCTAssertEqual(OpenFit.standard.width, 640)
        XCTAssertEqual(MenuBarIcons.rects([1, 3, 0, 33, 9]), [CGRect(x: 1, y: 0, width: 2, height: 33)])
    }
}

@MainActor
final class CountdownShortcutTests: XCTestCase {
    /// 测试和正在用的软件共用一份设置，所以这里只读不写。
    func testShortcutOpensSwitchesAndCloses() throws {
        let coordinator = BoringViewCoordinator.shared
        try XCTSkipIf(coordinator.firstLaunch)
        coordinator.currentView = .home
        let vm = BoringViewModel()

        vm.toggleCountdown()
        XCTAssertEqual(vm.notchState, .open)
        XCTAssertEqual(coordinator.currentView, .countdown)
        vm.toggleCountdown()
        XCTAssertEqual(vm.notchState, .closed)
        // 下次鼠标移上去，看到的不能还是倒计时。
        XCTAssertNotEqual(coordinator.currentView, .countdown)

        coordinator.currentView = .home
        _ = vm.open()
        vm.toggleCountdown()
        XCTAssertEqual(vm.notchState, .open)
        XCTAssertEqual(coordinator.currentView, .countdown)
        vm.close()
    }

    func testCountdownPageIsNeverRemembered() {
        XCTAssertEqual(BoringViewModel.viewAfterClosing(opensShelf: false), .home)
        XCTAssertEqual(BoringViewModel.viewAfterClosing(opensShelf: true), .shelf)
    }

    func testPauseShortcutIsOnlyTakenDuringACountdown() throws {
        let model = CountdownModel.shared
        try XCTSkipIf(KeyboardShortcuts.getShortcut(for: .pauseCountdown) == nil)
        XCTAssertFalse(KeyboardShortcuts.isEnabled(for: .pauseCountdown))
        model.start(seconds: 60)
        XCTAssertTrue(KeyboardShortcuts.isEnabled(for: .pauseCountdown))
        model.togglePause()
        XCTAssertTrue(KeyboardShortcuts.isEnabled(for: .pauseCountdown))
        model.stop()
        XCTAssertFalse(KeyboardShortcuts.isEnabled(for: .pauseCountdown))
    }

    func testKeysAreBorrowedOnlyWhenNeeded() {
        XCTAssertTrue(CountdownKey.active(in: .none).isEmpty)
        XCTAssertEqual(CountdownKey.active(in: .picking), [.shorter, .longer, .confirm, .close])
        XCTAssertEqual(CountdownKey.active(in: .running), [.close])
        XCTAssertEqual(CountdownKey.active(in: .paused), [.shorter, .longer, .confirm, .close])
        XCTAssertEqual(CountdownKey.active(in: .done), [.confirm, .close])
    }
}

@MainActor
final class EventReminderTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func event(
        _ id: String, in seconds: TimeInterval, allDay: Bool = false, type: EventType = .event(.accepted), notes: String? = nil,
        place: String? = "图书馆", repeats: Bool = false
    ) -> EventModel {
        EventModel(
            id: id, start: now.addingTimeInterval(seconds), end: now.addingTimeInterval(seconds + 3600), title: id,
            location: place, notes: notes, url: nil, isAllDay: allDay, type: type,
            calendar: CalendarModel(id: "c", account: "a", title: "t", color: .systemTeal, isSubscribed: false, isReminder: false),
            participants: [], timeZone: nil, hasRecurrenceRules: repeats, priority: nil, meetingLink: nil)
    }

    func testRemindsTenMinutesBeforeAndAgainAtTheStart() {
        let soon = event("会", in: 590)
        let first = EventReminderModel.due(in: [soon], now: now, shown: [])
        XCTAssertEqual(first?.kind, .soon)
        let shown: Set = [EventReminderModel.key(soon, .soon)]
        XCTAssertNil(EventReminderModel.due(in: [soon], now: now.addingTimeInterval(100), shown: shown))
        XCTAssertEqual(EventReminderModel.due(in: [soon], now: now.addingTimeInterval(591), shown: shown)?.kind, .now)
        XCTAssertNil(EventReminderModel.due(in: [event("早", in: 601)], now: now, shown: []))
        XCTAssertNil(EventReminderModel.due(in: [event("过", in: -90)], now: now, shown: []))
    }

    func testWaitsUntilSomeoneIsBackButStillShowsTheStart() {
        let soon = event("会", in: 590)
        XCTAssertNil(EventReminderModel.due(in: [soon], now: now, shown: [], isPresent: false))
        XCTAssertEqual(EventReminderModel.due(in: [soon], now: now.addingTimeInterval(300), shown: [])?.kind, .soon)
        XCTAssertEqual(
            EventReminderModel.due(in: [soon], now: now.addingTimeInterval(591), shown: [], isPresent: false)?.kind, .now)
    }

    func testDemoShowsWithoutTouchingTheCalendar() {
        let model = EventReminderModel.shared
        model.setHeld(false)
        model.dismiss()
        for kind in [EventReminderModel.Alert.Kind.soon, .now, .task] {
            model.demo(kind)
            XCTAssertEqual(model.alert?.kind, kind)
            model.dismiss()
        }
        let now = Date()
        XCTAssertEqual(
            EventReminderRow.countdownText(to: EventReminderModel.sample(.soon, now: now).start, now: now), "10 分钟后")
    }

    /// 没事就睡，但每个该弹的时刻都要刚好醒来。
    func testRestsUntilTheNextMoment() {
        func rest(_ events: [EventModel], shown: Set<String> = [], snoozes: [String: Date] = [:], events on: Bool = true) -> TimeInterval {
            EventReminderModel.rest(
                in: events, now: now, shown: shown, since: now.addingTimeInterval(-100_000), snoozes: snoozes, watchesEvents: on)
        }
        XCTAssertEqual(rest([]), 60)
        XCTAssertEqual(rest([event("远", in: 7200)]), 60)
        XCTAssertEqual(rest([event("提前", in: 630)]), 30.05, accuracy: 0.01)
        XCTAssertEqual(rest([event("提前", in: 630)], events: false), 60)
        let soon = event("到点", in: 40)
        XCTAssertEqual(rest([soon]), 2, "该预告了，人不在就一直等着")
        XCTAssertEqual(rest([soon], shown: [EventReminderModel.key(soon, .soon)]), 40.05, accuracy: 0.01)
        XCTAssertEqual(rest([event("拒绝", in: 10, type: .event(.declined)), event("全天", in: 10, allDay: true)]), 60)

        XCTAssertEqual(rest([event("取快递", in: 12, type: .reminder(completed: false))]), 12.05, accuracy: 0.01)
        XCTAssertEqual(rest([event("勾掉了", in: 12, type: .reminder(completed: true))]), 60)
        let task = event("推迟", in: -300, type: .reminder(completed: false))
        XCTAssertEqual(rest([task]), 2)
        let key = EventReminderModel.key(task, .task)
        XCTAssertEqual(rest([task], shown: [key]), 60)
        XCTAssertEqual(rest([task], shown: [key], snoozes: [key: now.addingTimeInterval(25)]), 25.05, accuracy: 0.01)
    }

    func testOnlyRepeatedCalendarNamesShowTheirAccount() {
        func calendar(_ id: String, _ title: String) -> CalendarModel {
            CalendarModel(id: id, account: id, title: title, color: .systemTeal, isSubscribed: false, isReminder: false)
        }
        XCTAssertEqual(
            CalendarChoices.repeatedTitles(in: [calendar("a", "倒数日"), calendar("b", "倒数日"), calendar("c", "课程表")]), ["倒数日"])
    }

    /// 只看算法，不写用户的设置。
    func testAdjustableTimes() {
        typealias Fuse = EventReminderModel.Fuse
        XCTAssertEqual(Fuse.length(for: .task, chosen: 30), 30)
        XCTAssertEqual(Fuse.length(for: .task, chosen: 0), .infinity)
        XCTAssertEqual(Fuse.length(for: .now, chosen: 0), 60, "日程一直留着，后面的就出不来了")

        let short = Fuse(since: now, length: 10)
        XCTAssertEqual(short.fraction(at: now.addingTimeInterval(5)), 0.5, accuracy: 0.001)
        let resumed = short.held(at: now.addingTimeInterval(5)).resumed(at: now.addingTimeInterval(60))
        XCTAssertEqual(Fuse.length(for: .now, chosen: 20), 20, "选几秒就是几秒")
        XCTAssertEqual(resumed.fraction(at: now.addingTimeInterval(62)), 0.3, accuracy: 0.001)
        let forever = Fuse(since: now, length: .infinity)
        XCTAssertEqual(forever.fraction(at: now.addingTimeInterval(86400)), 1)

        for choice in SnoozeChoice.allCases {
            XCTAssertEqual(choice.minutes.count, ReminderSound.snoozeTicks.count)
            XCTAssertEqual(choice.minutes, choice.minutes.sorted())
            XCTAssertEqual(choice.minutes.first, 0)
        }
        XCTAssertEqual([0, 0.1, 0.3, 0.5, 1].map(TuningSection.nearestHoverDelay), [0, 0, 0.3, 0.6, 0.6])
        XCTAssertEqual(SnoozeChoice.medium.title, "10、30、60 分钟")
    }

    func testSnoozeSoundsAreBundled() {
        XCTAssertEqual(ReminderSound.snoozeTicks.count, EventReminderModel.snoozeMinutes.count)
        for sound in ReminderSound.snoozeTicks + [.snoozeSet] { XCTAssertNotNil(sound.sound) }
    }

    /// 勾掉的「水滴」是系统里的文件：软件里读得到，而且读到的就是它，不是备用的「瓶子」。
    func testTaskDoneUsesSystemDroplet() throws {
        let sound = try XCTUnwrap(ReminderSound.taskDone.sound)
        XCTAssertNil(sound.name)
        XCTAssertEqual(sound.duration, 1.299, accuracy: 0.01)
    }

    func testPresence() {
        XCTAssertTrue(EventReminderModel.isPresent(idle: 5, isPlaying: false, isScreenOff: false))
        XCTAssertFalse(EventReminderModel.isPresent(idle: 180, isPlaying: false, isScreenOff: false))
        XCTAssertTrue(EventReminderModel.isPresent(idle: 180, isPlaying: true, isScreenOff: false))
        XCTAssertFalse(EventReminderModel.isPresent(idle: 5, isPlaying: true, isScreenOff: true))
    }

    func testSkipsAllDayDeclinedAndReminders() {
        let events = [
            event("全天", in: 100, allDay: true), event("拒绝", in: 100, type: .event(.declined)),
            event("提醒事项", in: 100, type: .reminder(completed: false)),
        ]
        XCTAssertNil(EventReminderModel.due(in: events, now: now, shown: []))
    }

    func testTaskPopsOnceAtItsTimeOrWhenSomeoneIsBack() {
        func due(
            _ events: [EventModel], at offset: TimeInterval, shown: Set<String> = [], since: TimeInterval = -100_000,
            isPresent: Bool = true
        ) -> String? {
            EventReminderModel.dueTask(
                in: events, now: now.addingTimeInterval(offset), shown: shown,
                since: now.addingTimeInterval(since), isPresent: isPresent)?.id
        }
        let task = event("取快递", in: 0, type: .reminder(completed: false))
        XCTAssertNil(due([task], at: -1))
        XCTAssertEqual(due([task], at: 1), "取快递")
        XCTAssertNil(due([task], at: 1, shown: [EventReminderModel.key(task, .task)]))
        XCTAssertNil(due([task], at: 1, isPresent: false))
        XCTAssertEqual(due([task], at: 3 * 3600), "取快递")
        XCTAssertNil(due([task], at: 13 * 3600))
        XCTAssertNil(due([task], at: 1, since: 0.5))
        XCTAssertNil(due([event("勾了", in: 0, type: .reminder(completed: true))], at: 1))
        XCTAssertNil(due([event("没写时间", in: 0, allDay: true, type: .reminder(completed: false))], at: 1))
        XCTAssertNil(due([event("日程", in: 0)], at: 1))
        let earlier = event("更早", in: -60, type: .reminder(completed: false))
        XCTAssertEqual(due([task, earlier], at: 1), "更早")
    }

    func testSnoozedTaskWaitsForItsOwnTime() {
        let task = event("取快递", in: 0, type: .reminder(completed: false))
        let key = EventReminderModel.key(task, .task)
        func due(at offset: TimeInterval, _ events: [EventModel]) -> String? {
            EventReminderModel.dueTask(
                in: events, now: now.addingTimeInterval(offset), shown: [key], since: now.addingTimeInterval(-100),
                isPresent: true, snoozes: [key: now.addingTimeInterval(300)])?.id
        }
        XCTAssertNil(due(at: 299, [task]))
        XCTAssertEqual(due(at: 300, [task]), "取快递")
        XCTAssertNil(due(at: 300, [event("取快递", in: 0, type: .reminder(completed: true))]))
    }

    func testSlidePicksOnReleaseAndCanBeChangedOrCancelled() {
        let model = EventReminderModel.shared
        defer { model.dismiss() }
        model.setHeld(false)
        model.show(event("取快递", in: 0, type: .reminder(completed: false)), .task)
        let slide = SnoozeSlide()
        slide.dial.onStep = nil
        var sets = 0
        slide.onSet = { sets += 1 }

        // 上下滑不归它管。
        XCTAssertFalse(slide.scroll(dx: 1, dy: 20, phase: .began))
        slide.scroll(dx: 0, dy: 0, phase: .ended)
        XCTAssertFalse(model.isSnoozing)

        slide.scroll(dx: 10, dy: 0, phase: .began)
        XCTAssertTrue(model.isSnoozing)
        slide.scroll(dx: 78, dy: 0, phase: .changed)
        XCTAssertEqual(slide.minutes, 10)
        slide.scroll(dx: 0, dy: 0, phase: .ended)
        XCTAssertEqual(model.snoozedMinutes, 10)
        // 惯性不再改。
        slide.scroll(dx: 80, dy: 0, phase: [], isMomentum: true)
        XCTAssertEqual(model.snoozedMinutes, 10)

        // 还没收走时接着滑，能改；滑回头就是不推迟。
        slide.scroll(dx: 45, dy: 0, phase: .began)
        slide.scroll(dx: 0, dy: 0, phase: .ended)
        XCTAssertEqual(model.snoozedMinutes, 20)
        slide.scroll(dx: -200, dy: 0, phase: .began)
        slide.scroll(dx: 0, dy: 0, phase: .ended)
        XCTAssertNil(model.snoozedMinutes)
        XCTAssertEqual(sets, 2)
        XCTAssertFalse(model.isSnoozing)
        XCTAssertTrue(model.fuse.isRunning)
    }

    func testNoteOpensWithThePointerAndStaysWhileSliding() {
        let model = EventReminderModel.shared
        defer { model.setHeld(false); model.dismiss() }
        // 跑测试时真的鼠标可能正停在刘海上。
        model.setHeld(false)
        model.show(event("取快递", in: 0, type: .reminder(completed: false), notes: " \n菜鸟驿站\n\n3-2-1056 "), .task)
        XCTAssertEqual(EventReminderModel.note(of: model.alert!.event), "菜鸟驿站\n3-2-1056")
        XCTAssertFalse(model.showsNote)

        model.setHeld(true)
        XCTAssertTrue(model.showsNote)
        // 滑的时候不收，鼠标出去了也不收，免得跳。
        XCTAssertTrue(model.beginSnoozing())
        model.setHeld(false)
        XCTAssertTrue(model.showsNote)
        // 滑回头，鼠标又不在，才收。
        model.endSnoozing(minutes: 0)
        XCTAssertFalse(model.showsNote)

        // 没写备注的不展开。
        model.show(event("没备注", in: 0, type: .reminder(completed: false), notes: " \n "), .task)
        model.setHeld(true)
        XCTAssertFalse(model.showsNote)
    }

    func testFuseStopsWhileHeld() {
        let fuse = EventReminderModel.Fuse(since: now)
        XCTAssertEqual(fuse.fraction(at: now.addingTimeInterval(10)), 0.5, accuracy: 0.001)
        XCTAssertEqual(fuse.fraction(at: now.addingTimeInterval(21)), 0)
        let held = fuse.held(at: now.addingTimeInterval(8))
        XCTAssertEqual(held.fraction(at: now.addingTimeInterval(60)), 0.6, accuracy: 0.001)
        XCTAssertEqual(held.resumed(at: now.addingTimeInterval(60)).fraction(at: now.addingTimeInterval(62)), 0.5, accuracy: 0.001)
        let late = fuse.held(at: now.addingTimeInterval(19.9)).resumed(at: now.addingTimeInterval(30))
        XCTAssertEqual(late.left, 0.2)
        // 日程到点那次留 30 秒，移开鼠标后同样至少再留 4 秒。
        XCTAssertEqual([.soon, .now, .task].map { EventReminderModel.Fuse.length(for: $0) }, [20, 30, 20])
        let start = EventReminderModel.Fuse(since: now, length: 30)
        XCTAssertEqual(start.fraction(at: now.addingTimeInterval(15)), 0.5, accuracy: 0.001)
        let back = start.held(at: now.addingTimeInterval(29.9)).resumed(at: now.addingTimeInterval(40))
        XCTAssertEqual(back.left * back.length, 4, accuracy: 0.001)
        XCTAssertEqual(TaskReminderRow.agoText(since: now, now: now.addingTimeInterval(30)), "现在")
        XCTAssertEqual(TaskReminderRow.agoText(since: now, now: now.addingTimeInterval(300)), "5 分钟前")
        XCTAssertEqual(TaskReminderRow.agoText(since: now, now: now.addingTimeInterval(7300)), "2 小时前")
    }

    func testOnlyEventsYouHaveToGoToAreAnnouncedEarly() {
        typealias Plan = EventReminderModel.Plan
        func plan(_ place: String?, _ notes: String? = nil) -> Plan {
            EventReminderModel.plan(for: event("事", in: 0, notes: notes, place: place))
        }
        XCTAssertEqual(plan("科技馆 519"), Plan(lead: 600))
        XCTAssertEqual(plan(nil), Plan(lead: nil))
        XCTAssertEqual(plan("  "), Plan(lead: nil))
        // 说明里写了的，照写的来。
        XCTAssertEqual(plan(nil, "叶老师<br>提醒：提前 20 分钟"), Plan(lead: 1200))
        XCTAssertEqual(plan(nil, "提醒:提前5"), Plan(lead: 300))
        XCTAssertEqual(plan("高铁站", "提醒：提前 2 小时"), Plan(lead: 7200))
        XCTAssertEqual(plan("高铁站", "提醒：提前 9 小时"), Plan(lead: 10800))
        XCTAssertEqual(plan("宿舍", "提醒：只到点"), Plan(lead: nil))
        XCTAssertEqual(plan("宿舍", "提醒：到点"), Plan(lead: nil))
        XCTAssertEqual(plan("宿舍", "提醒：不弹"), Plan(lead: nil, atStart: false))
        // 平常的话不能误认。
        XCTAssertEqual(plan(nil, "记得提醒小王，提前到"), Plan(lead: nil))

        let home = event("写代码", in: 300, place: nil)
        XCTAssertNil(EventReminderModel.due(in: [home], now: now, shown: []))
        XCTAssertEqual(EventReminderModel.due(in: [home], now: now.addingTimeInterval(301), shown: [])?.kind, .now)
        let quiet = event("不弹", in: 0, notes: "提醒：不弹")
        XCTAssertNil(EventReminderModel.due(in: [quiet], now: now.addingTimeInterval(1), shown: []))
    }

    func testPeekShowsTheNearestEventOnly() {
        let events = [
            event("全天", in: 100, allDay: true), event("拒绝", in: 60, type: .event(.declined)),
            event("提醒事项", in: 90, type: .reminder(completed: false)), event("开始了", in: -5),
            event("晚一点", in: 900), event("最近的", in: 600),
        ]
        XCTAssertEqual(IdleDustModel.next(in: events, after: now)?.id, "最近的")
        XCTAssertNil(IdleDustModel.next(in: Array(events.prefix(4)), after: now))
    }

    func testRingStaysAwayFromClassesUntilTheLastTenMinutes() {
        func next(_ events: [EventModel]) -> String? { IdleDustModel.next(in: events, after: now)?.id }
        XCTAssertEqual(next([event("临时的", in: 3000)]), "临时的")
        XCTAssertNil(next([event("太早", in: 3700)]))
        XCTAssertNil(next([event("课", in: 1800, repeats: true)]))
        XCTAssertEqual(next([event("课", in: 590, repeats: true)]), "课")
        // 手上正有事，下一件也等最后十分钟。
        XCTAssertNil(next([event("正在上", in: -60), event("下一件", in: 1800)]))
        XCTAssertEqual(next([event("正在上", in: -60), event("下一件", in: 590)]), "下一件")
        // 全天的倒数日不算手上有事。
        XCTAssertEqual(next([event("倒数日", in: -60, allDay: true), event("下一件", in: 1800)]), "下一件")
    }

    func testRingFollowsTheMarkInTheNotes() {
        func window(_ notes: String?, repeats: Bool = false, isBusy: Bool = false) -> TimeInterval {
            IdleDustModel.ringWindow(for: event("事", in: 0, notes: notes, repeats: repeats), isBusy: isBusy)
        }
        XCTAssertEqual(window(nil), 3600)
        XCTAssertEqual(window(nil, repeats: true), 600)
        XCTAssertEqual(window("圆圈：10 分钟"), 600)
        XCTAssertEqual(window("叶老师<br>圆圈:最后20分钟", repeats: true), 1200)
        XCTAssertEqual(window("圆圈：1 小时", repeats: true, isBusy: true), 3600)
        XCTAssertEqual(window("圆圈：3 小时"), 3600)
        XCTAssertEqual(window("圆圈：不要"), 0)
        // 两种标记一起写，互不影响。
        let both = "提醒：提前 20 分钟\n圆圈：5 分钟"
        XCTAssertEqual(window(both), 300)
        XCTAssertEqual(EventReminderModel.plan(for: event("事", in: 0, notes: both)).lead, 1200)
        XCTAssertNil(IdleDustModel.next(in: [event("事", in: 60, notes: "圆圈：不要")], after: now))
    }

    func testTakesTurnsAndSoundsDiffer() {
        XCTAssertTrue(EventReminderModel.canShow(.soon, over: nil))
        XCTAssertTrue(EventReminderModel.canShow(.now, over: .soon))
        XCTAssertTrue(EventReminderModel.canShow(.now, over: .task))
        XCTAssertFalse(EventReminderModel.canShow(.now, over: .now))
        XCTAssertFalse(EventReminderModel.canShow(.soon, over: .task))

        XCTAssertNotNil(ReminderSound.event.sound)
        XCTAssertNotNil(ReminderSound.task.sound)
        XCTAssertNotEqual(ReminderSound.event.sound?.name, ReminderSound.task.sound?.name)
    }

    func testTimeLeftText() {
        XCTAssertEqual(EventReminderRow.countdownText(to: now.addingTimeInterval(241), now: now), "5 分钟后")
        XCTAssertEqual(EventReminderRow.countdownText(to: now, now: now), "现在开始")
    }
}
