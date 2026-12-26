//
//  IdleDust.swift
//  boringNotch
//
//  没有播放时，收起的刘海右边那团细尘该是什么样子：
//  白天跟着天气变，夜里是月亮，一小时内有安排时是倒计时，很久没用就收起来。
//  不知道天气时，白天是取自封面颜色的星尘。
//

import Combine
import Defaults
import EventKit
import SwiftUI

enum IdleShape: Equatable {
    case orb
    case moon
    case sky(Sky)
    case countdown(minutes: Int)
    case tucked

    static var tuckDelay: TimeInterval {
        let minutes = Defaults[.tuckMinutes]
        return minutes > 0 ? TimeInterval(minutes) * 60 : .infinity
    }
    static let countdownWindow: TimeInterval = 60 * 60
    /// 每周重复的日程，圆圈只在最后这么久出现。
    static let routineWindow: TimeInterval = 10 * 60

    /// 快到点最优先，其次是久不用收起，再看天气和是不是夜里。
    static func resolve(
        now: Date, nextEvent: Date?, lastActive: Date, isHovering: Bool, weather: WeatherReport? = nil,
        calendar: Calendar = .current
    ) -> IdleShape {
        if let nextEvent {
            let remaining = nextEvent.timeIntervalSince(now)
            if remaining > 0, remaining <= countdownWindow {
                return .countdown(minutes: Int((remaining / 60).rounded(.up)))
            }
        }
        if !isHovering, now.timeIntervalSince(lastActive) >= tuckDelay { return .tucked }
        return outdoors(now: now, weather: weather, calendar: calendar)
    }

    /// 外面现在的样子。有天气时按当地的日出日落分白天黑夜，没有时按钟点。
    static func outdoors(now: Date, weather: WeatherReport?, calendar: Calendar = .current) -> IdleShape {
        if let shape = weather?.shape(at: now) { return shape }
        let hour = calendar.component(.hour, from: now)
        return hour >= 22 || hour < 6 ? .moon : .orb
    }

    var key: String {
        switch self {
        case .orb: "orb"
        case .moon: "moon"
        case .sky(let sky): "sky-\(sky)"
        case .countdown: "countdown"
        case .tucked: "tucked"
        }
    }
}

@MainActor
final class IdleDustModel: ObservableObject {
    static let shared = IdleDustModel()

    @Published private(set) var shape: IdleShape = .orb
    /// 细尘先收进刘海，胶囊随后才缩回去，所以比 shape 晚一点。
    @Published private(set) var isTucked = false

    private let weather = LocalWeather()
    private let icon = AppIconSwitcher()
    private let appearance = SystemAppearanceFollower()
    private let startedAt = Date()
    private var lastActive = Date()
    private var isHovering = false
    /// 圆圈说的就是它，鼠标移上去时拉下来看。
    @Published private(set) var nextEvent: EventModel?
    /// 正在进行的和一小时多一点以内要开始的。
    private var upcoming: [EventModel] = []
    private var lastEventCheck = Date.distantPast
    private var clock: Task<Void, Never>?
    private var tuckTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        clock = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        CalendarManager.shared.changes
            .sink { [weak self] in self?.lastEventCheck = .distantPast }
            .store(in: &cancellables)
        weather.$report
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        MusicManager.shared.$showsClosedActivity
            .removeDuplicates()
            .sink { [weak self] _ in self?.touch() }
            .store(in: &cancellables)
    }

    /// 刚用过刘海，重新开始计时。
    func touch() {
        lastActive = Date()
        refresh()
    }

    func setHovering(_ hovering: Bool) {
        isHovering = hovering
        touch()
    }

    private func tick() async {
        // 测试时不弹定位询问，不联网，也不改图标。
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            // 第一次打开先走完引导，再问定位。
            if Defaults[.showNotHumanFace], !BoringViewCoordinator.shared.firstLaunch { weather.refreshIfNeeded() }
            refreshIcon()
            // 知道当地日出日落时，带着系统的深浅色一起切。
            if Defaults[.followsDaylight], let outdoors = weather.report?.shape(at: Date()) { appearance.follow(isDaylight: outdoors != .moon) }
        }
        if Date().timeIntervalSince(lastEventCheck) >= EventReminderModel.fetchInterval {
            lastEventCheck = Date()
            upcoming = await upcomingEvents()
        }
        let event = Self.next(in: upcoming, after: Date())
        if event != nextEvent { nextEvent = event }
        refresh()
    }

    private func upcomingEvents() async -> [EventModel] {
        let manager = CalendarManager.shared
        guard manager.calendarAuthorizationStatus == .fullAccess else { return [] }
        let now = Date()
        // 多看几分钟，免得在两次读取之间跨进一小时的晚一拍。
        return await manager.events(from: now, to: now.addingTimeInterval(IdleShape.countdownWindow + EventReminderModel.fetchInterval + 60))
    }

    /// 圆圈该说哪一件。临时的事提前一小时；每周重复的（比如课）心里有数，
    /// 手上正有事时也顾不上，都只在最后十分钟才出现。
    static func next(in events: [EventModel], after now: Date) -> EventModel? {
        let isBusy = events.contains { $0.isOngoing(now: now) }
        return events.filter { event in
            guard case .event(let status) = event.type, status != .declined, !event.isAllDay else { return false }
            let left = event.start.timeIntervalSince(now)
            return left > 0 && left <= ringWindow(for: event, isBusy: isBusy)
        }.min { $0.start < $1.start }
    }

    /// 圆圈提前多久出现。说明里写了「圆圈：10 分钟」「圆圈：1 小时」「圆圈：不要」的，照写的来，最多一小时。
    static func ringWindow(for event: EventModel, isBusy: Bool) -> TimeInterval {
        if let notes = event.notes,
           let match = notes.firstMatch(of: /圆圈\s*[:：]\s*(?:(不要|不出现)|(?:最后|提前)?\s*(\d{1,3})\s*(小时|分)?)/) {
            if match.1 != nil { return 0 }
            if let number = match.2.flatMap({ Double($0) }) {
                return min(number * (match.3 == "小时" ? 3600 : 60), IdleShape.countdownWindow)
            }
        }
        let chosen = TimeInterval(Defaults[.ringMinutes]) * 60
        return min(isBusy || event.hasRecurrenceRules ? IdleShape.routineWindow : IdleShape.countdownWindow, chosen)
    }

    /// 图标只看外面的天气，不管有没有在放歌。
    private func refreshIcon() {
        // 刚打开时先等等天气，免得图标连着换两次。
        guard weather.report != nil || Date().timeIntervalSince(startedAt) > 20 else { return }
        let outdoors = IdleShape.outdoors(now: Date(), weather: weather.report)
        icon.show(outdoors == .orb ? .sky(.sunny) : .init(outdoors))
    }

    private func refresh() {
        let new = IdleShape.resolve(
            now: Date(), nextEvent: nextEvent?.start, lastActive: lastActive, isHovering: isHovering, weather: weather.report)
        guard new != shape else { return }
        shape = new
        tuckTask?.cancel()
        if new == .tucked {
            tuckTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.75))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.35)) { self?.isTucked = true }
            }
        } else if isTucked {
            withAnimation(.smooth(duration: 0.3)) { isTucked = false }
        }
    }
}
