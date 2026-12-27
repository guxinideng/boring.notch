import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class IdleHomeViewTests: XCTestCase {
    private func replaces(
        playing: Bool = false, idle: Bool = true, calendar: Bool = true
    ) -> Bool {
        IdleHomeView.shouldReplacePlayer(
            isPlaying: playing, isPlayerIdle: idle, showCalendar: calendar)
    }

    func testIdlePlayerIsReplacedBySchedule() {
        XCTAssertTrue(replaces())
    }

    func testPlayerStaysWhilePlayingOrJustPaused() {
        XCTAssertFalse(replaces(playing: true, idle: false))
        XCTAssertFalse(replaces(playing: true, idle: true))
        XCTAssertFalse(replaces(playing: false, idle: false))
    }

    func testPlayerStaysWithoutCalendar() {
        XCTAssertFalse(replaces(calendar: false))
    }
}

@MainActor
final class DayDetentModelTests: XCTestCase {
    func testSmallMovementStaysLockedAndSpringsBack() {
        let model = DayDetentModel()
        model.scroll(by: -(DayDetentModel.threshold - 1))
        XCTAssertEqual(model.index, 0)
        XCTAssertLessThan(model.pull, 0)
        model.settle()
        XCTAssertEqual(model.pull, 0)
    }

    func testEachThresholdMovesExactlyOneDayWithOneTick() {
        let model = DayDetentModel()
        var ticks = 0
        model.onStep = { ticks += 1 }
        for _ in 0..<3 { model.scroll(by: -DayDetentModel.threshold) }
        XCTAssertEqual(model.index, 3)
        XCTAssertEqual(ticks, 3)
        model.scroll(by: DayDetentModel.threshold * 2)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(ticks, 5)
    }

    func testStopsAtTheEndsWithoutTicking() {
        let model = DayDetentModel(range: -1...1)
        var ticks = 0
        model.onStep = { ticks += 1 }
        model.scroll(by: -1000)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(ticks, 1)
        // 到头后往回滑，不需要先“还清”多滑的距离。
        model.scroll(by: DayDetentModel.threshold * 2)
        XCTAssertEqual(model.index, 0)
    }
}

@MainActor
final class IdleHomeEventsTests: XCTestCase {
    private let day = Calendar.current.startOfDay(for: Date())

    private func event(_ id: String, _ startHour: Double, _ endHour: Double, type: EventType = .event(.unknown), allDay: Bool = false) -> EventModel {
        EventModel(
            id: id, start: day.addingTimeInterval(startHour * 3600),
            end: day.addingTimeInterval(endHour * 3600), title: id, location: nil, notes: nil,
            url: nil, isAllDay: allDay, type: type,
            calendar: CalendarModel(
                id: "c", account: "a", title: "t", color: .systemTeal, isSubscribed: false,
                isReminder: false),
            participants: [], timeZone: nil, hasRecurrenceRules: false, priority: nil,
            meetingLink: nil)
    }

    func testEventsAreSplitByDay() {
        let all = [
            event("昨天到零点", -2, 0), event("跨夜", -1, 1), event("零点提醒", 0, 0),
            event("上午", 8, 9), event("明天", 30, 31),
        ]
        XCTAssertEqual(IdleHomeView.events(all, on: day).map(\.id), ["跨夜", "零点提醒", "上午"])
    }

    func testOverdueRemindersMoveToTodayUntilCompleted() {
        let all = [
            event("旧的没勾", -200, -190, type: .reminder(completed: false)),
            event("旧的勾了", -20, -1, type: .reminder(completed: true)),
            event("昨天没勾", -20, 0, type: .reminder(completed: false)), event("跨夜", -30, 1),
            event("今天", 8, 24, type: .reminder(completed: false)),
        ]
        XCTAssertEqual(IdleHomeView.events(all, on: day, today: day).map(\.id), ["旧的没勾", "昨天没勾", "跨夜", "今天"])
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: day)!
        XCTAssertEqual(IdleHomeView.events(all, on: yesterday, today: day).map(\.id), ["旧的勾了", "跨夜"])
    }

    func testTodayStartsAtTheFirstThingStillToDo() {
        let now = day.addingTimeInterval(19.9 * 3600)
        let all = [
            event("倒数日", 0, 24, allDay: true), event("没写时间", 0, 24, type: .reminder(completed: false), allDay: true),
            event("下午的课", 14.5, 16), event("过点没勾", 18, 24, type: .reminder(completed: false)),
            event("勾掉了", 19, 24, type: .reminder(completed: true)), event("晚上的事", 20, 21),
            event("提前勾了", 22, 24, type: .reminder(completed: true)),
        ]
        let list = EventListView.arranged(all, now: now)
        XCTAssertEqual(list.rows.map(\.id), ["下午的课", "勾掉了", "提前勾了", "倒数日", "没写时间", "过点没勾", "晚上的事"])
        XCTAssertEqual(list.focus?.id, "没写时间")
        XCTAssertEqual(EventListView.arranged([all[0], all[2]], now: now).focus?.id, "倒数日")
        XCTAssertNil(EventListView.arranged([all[2], all[4]], now: now).focus)
    }

    /// 横线一行一行划：两行的先划完第一行，再划第二行。
    func testStrikeGoesLineByLine() {
        let two = CGRect(x: 0, y: 0, width: 100, height: 32)
        func box(_ progress: Double) -> CGRect { StrikeReveal(progress: progress, lineHeight: 16).path(in: two).boundingRect }
        XCTAssertTrue(StrikeReveal(progress: 0, lineHeight: 16).path(in: two).isEmpty)
        XCTAssertEqual(box(0.25), CGRect(x: 0, y: 0, width: 50, height: 16))
        XCTAssertEqual(box(0.5), CGRect(x: 0, y: 0, width: 100, height: 16))
        XCTAssertFalse(StrikeReveal(progress: 0.75, lineHeight: 16).path(in: two).contains(CGPoint(x: 75, y: 24)))
        XCTAssertTrue(StrikeReveal(progress: 0.75, lineHeight: 16).path(in: two).contains(CGPoint(x: 25, y: 24)))
        XCTAssertEqual(box(1), two)
    }
}
