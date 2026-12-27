//
//  EventReminder.swift
//  boringNotch
//
//  日程快开始时，刘海下面冒出一小块：竖杠、名字、地点，还有多久。
//  提醒事项到点时也冒出一行：前面的圆圈能勾掉，下面一条线慢慢收完就自己收走。
//

import AppKit
import Combine
import CoreGraphics
import Defaults
import EventKit
import SwiftUI

extension Defaults.Keys {
    static let eventReminder = Key<Bool>("eventReminder", default: true)
    static let taskReminder = Key<Bool>("taskReminder", default: true)
    static let eventReminderSound = Key<Bool>("eventReminderSound", default: true)
    static let taskReminderSound = Key<Bool>("taskReminderSound", default: true)
    /// 弹过的提醒事项和它的到点时间，重开软件后不再弹第二遍。
    static let shownTasks = Key<[String: Double]>("shownTasks", default: [:])
    /// 滑过「几分钟后再提醒」的，和再弹的时间。
    static let snoozedTasks = Key<[String: Double]>("snoozedTasks", default: [:])
    /// 从什么时候开始管提醒事项，更早到点的不补弹。
    static let taskReminderSince = Key<Double>("taskReminderSince", default: 0)
}

@MainActor
final class EventReminderModel: ObservableObject {
    static let shared = EventReminderModel()

    struct Alert: Equatable {
        enum Kind: String { case soon, now, task }

        let event: EventModel
        let kind: Kind
        let shownAt: Date

        var id: String { EventReminderModel.key(event, kind) }
    }

    /// 下面那条线：还剩多少，鼠标停上去就不走了。
    struct Fuse: Equatable {
        /// 自己用的那版定死：日程到点那次 30 秒，其他 20 秒。
        static func length(for kind: Alert.Kind) -> TimeInterval { kind == .now ? 30 : 20 }
        /// 公开版由用户选，选几秒就是几秒，0 是一直留到处理。
        /// 日程不能一直留着，不然后面的都出不来，最多一分钟。
        static func length(for kind: Alert.Kind, chosen: Double) -> TimeInterval {
            chosen > 0 ? chosen : kind == .task ? .infinity : 60
        }
        /// 刚移开鼠标时至少还留这么多，免得马上消失。
        static let leastAfterHold: TimeInterval = 4

        var left = 1.0
        var since: Date
        var isRunning = true
        /// 一共走多少秒，无穷大是一直留着。
        var length: TimeInterval = 20

        func fraction(at now: Date) -> Double {
            isRunning ? min(max(left - now.timeIntervalSince(since) / length, 0), 1) : left
        }

        func held(at now: Date) -> Fuse { Fuse(left: fraction(at: now), since: now, isRunning: false, length: length) }
        func resumed(at now: Date) -> Fuse { Fuse(left: max(fraction(at: now), Self.leastAfterHold / length), since: now, length: length) }
    }

    /// 要动身的日程提前多久提醒。
    nonisolated static var lead: TimeInterval { TimeInterval(Defaults[.eventLeadMinutes]) * 60 }
    /// 说明里最多能写提前多久。
    nonisolated static let longestLead: TimeInterval = 3 * 3600
    /// 这么久没碰键盘鼠标，就当人不在。
    nonisolated static let awayAfter: TimeInterval = 2 * 60
    /// 正在放视频或歌时，人可能只是看着没动手，多等一会儿。
    nonisolated static let awayAfterWhilePlaying: TimeInterval = 10 * 60

    /// 提醒事项到点时人不在，多久以内回来还补弹。
    nonisolated static let taskCatchUp: TimeInterval = 12 * 3600

    @Published private(set) var alert: Alert?
    @Published private(set) var fuse = Fuse(since: .distantPast, isRunning: false)
    /// 刚勾掉，正在收走。
    @Published private(set) var isCompleted = false
    /// 两指正在滑着挑时间，或者刚挑好、正在收走。
    @Published private(set) var isSnoozing = false
    @Published private(set) var snoozedMinutes: Int?
    /// 鼠标一上来就展开备注。
    @Published private(set) var showsNote = false

    /// 键是哪一条提醒事项，值是什么时候再弹。
    private var snoozes: [String: Date] = [:]
    let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private var events: [EventModel] = []
    private var lastFetch = Date.distantPast
    private var shown: Set<String> = []
    private var isHeld = false
    private var hideTask: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var nap: Task<Void, Never>?
    private var needsTick = false
    private var cancellables: Set<AnyCancellable> = []
    private var demos: AnyCancellable?

    private init() {
        // 测试时不去读真的日历。
        guard !isTesting else { return }
        demos = Publishers.MergeMany([Alert.Kind.soon, .now, .task].map { kind in
            DistributedNotificationCenter.default().publisher(for: .init("boringNotch.demo.\(kind.rawValue)")).map { _ in kind }
        })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.demo($0) }
        snoozes = Defaults[.snoozedTasks].mapValues(Date.init(timeIntervalSince1970:))
        if Defaults[.taskReminderSince] == 0 { Defaults[.taskReminderSince] = Date().timeIntervalSince1970 }
        shown = Set(Defaults[.shownTasks].keys)
        clock = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                needsTick = false
                await tick()
                // 正在看的时候又有变化，马上再看一遍。
                if needsTick { continue }
                let rest = self.rest
                nap = Task { try? await Task.sleep(for: .seconds(rest)) }
                await nap?.value
            }
        }
        CalendarManager.shared.changes
            .sink { [weak self] in
                self?.lastFetch = .distantPast
                self?.wake()
            }
            .store(in: &cancellables)
        Defaults.publisher(keys: .eventReminder, .taskReminder, .eventLeadMinutes, options: [])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.wake() }
            .store(in: &cancellables)
    }

    /// 不等睡够，马上看一遍。
    private func wake() {
        needsTick = true
        nap?.cancel()
    }

    /// 日历有变化会马上重读，这只是以防万一。
    nonisolated static let fetchInterval: TimeInterval = 5 * 60
    /// 没事时最多睡这么久。
    nonisolated static let longestRest: TimeInterval = 60

    private var rest: TimeInterval {
        Self.rest(
            in: events, now: Date(), shown: shown, since: Date(timeIntervalSince1970: Defaults[.taskReminderSince]),
            snoozes: snoozes, watchesEvents: Defaults[.eventReminder], watchesTasks: Defaults[.taskReminder])
    }

    /// 离下一次该弹还有多久，中间不用醒着。已经该弹却在等的（人不在，或前一条没收），两秒看一次。
    static func rest(
        in events: [EventModel], now: Date, shown: Set<String>, since: Date, snoozes: [String: Date] = [:],
        watchesEvents: Bool = true, watchesTasks: Bool = true
    ) -> TimeInterval {
        if watchesEvents, due(in: events, now: now, shown: shown) != nil { return 2 }
        if watchesTasks, dueTask(in: events, now: now, shown: shown, since: since, isPresent: true, snoozes: snoozes) != nil { return 2 }
        let moments = events.flatMap { event -> [Date] in
            guard !event.isAllDay else { return [] }
            switch event.type {
            case .event(let status):
                guard watchesEvents, status != .declined else { return [] }
                let plan = plan(for: event)
                return (plan.atStart ? [event.start] : []) + (plan.lead.map { [event.start.addingTimeInterval(-$0)] } ?? [])
            case .reminder(completed: false):
                return watchesTasks ? [snoozes[key(event, .task)] ?? event.start] : []
            default: return []
            }
        }
        guard let next = moments.filter({ $0 > now }).min() else { return longestRest }
        // 多睡一点点，醒来时一定已经到点。
        return min(next.timeIntervalSince(now) + 0.05, longestRest)
    }

    nonisolated static func key(_ event: EventModel, _ kind: Alert.Kind) -> String {
        "\(event.id)|\(event.start.timeIntervalSince1970)|\(kind.rawValue)"
    }

    /// 一条日程弹几次。
    struct Plan: Equatable {
        /// 提前多久弹一次，nil 是不提前。
        var lead: TimeInterval?
        var atStart = true
    }

    /// 写了地点或有会议链接，要动身或准备，提前弹一次再到点弹；都没有的只在到点弹。
    /// 说明里写了「提醒：提前 20 分钟」「提醒：只到点」「提醒：不弹」的，照写的来。
    nonisolated static func plan(for event: EventModel) -> Plan {
        if let notes = event.notes,
           let match = notes.firstMatch(of: /提醒\s*[:：]\s*(?:(不弹|不提醒)|(只?到点)|提前\s*(\d{1,3})\s*(小时|分)?)/) {
            if match.1 != nil { return Plan(lead: nil, atStart: false) }
            if match.2 != nil { return Plan(lead: nil) }
            if let number = match.3.flatMap({ Double($0) }), number > 0 {
                return Plan(lead: min(number * (match.4 == "小时" ? 3600 : 60), longestLead))
            }
        }
        let hasPlace = event.location?.contains { !$0.isWhitespace } == true
        return Plan(lead: hasPlace || event.meetingLink != nil ? lead : nil)
    }

    /// 现在该提醒哪一个：到点的优先，其次是快要开始的。
    /// 人不在时先不预告，等回来再补。
    static func due(in events: [EventModel], now: Date, shown: Set<String>, isPresent: Bool = true) -> (event: EventModel, kind: Alert.Kind)? {
        let candidates = events
            .filter { event in
                guard case .event(let status) = event.type, status != .declined else { return false }
                return !event.isAllDay
            }
            .sorted { $0.start < $1.start }
        if let event = candidates.first(where: {
            (-60...0).contains($0.start.timeIntervalSince(now)) && plan(for: $0).atStart && !shown.contains(key($0, .now))
        }) { return (event, .now) }
        guard isPresent else { return nil }
        // 不到半分钟就开始的，等到点再说，免得连着弹两次。
        if let event = candidates.first(where: {
            let left = $0.start.timeIntervalSince(now)
            return left > 30 && left <= plan(for: $0).lead ?? 0 && !shown.contains(key($0, .soon))
        }) { return (event, .soon) }
        return nil
    }

    /// 日程到点要紧，可以顶掉别的；但几件同时开始时一件收完再出下一件。
    nonisolated static func canShow(_ kind: Alert.Kind, over current: Alert.Kind?) -> Bool {
        current == nil || kind == .now && current != .now
    }

    /// 到点还没弹过的提醒事项，先到点的先弹。人不在就等回来。
    static func dueTask(
        in events: [EventModel], now: Date, shown: Set<String>, since: Date, isPresent: Bool,
        snoozes: [String: Date] = [:]
    ) -> EventModel? {
        guard isPresent else { return nil }
        return events.filter {
            guard $0.type == .reminder(completed: false), !$0.isAllDay else { return false }
            // 说好过会儿再提醒的，只看说好的时间。
            if let again = snoozes[key($0, .task)] { return again <= now }
            return $0.start <= now && $0.start >= max(since, now.addingTimeInterval(-taskCatchUp))
                && !shown.contains(key($0, .task))
        }.min { $0.start < $1.start }
    }

    nonisolated static func isPresent(idle: TimeInterval, isPlaying: Bool, isScreenOff: Bool) -> Bool {
        !isScreenOff && idle < (isPlaying ? awayAfterWhilePlaying : awayAfter)
    }

    /// 电脑亮着、没锁屏，而且刚用过。
    private var isPresent: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let isLocked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let idle = CGEventType(rawValue: ~0).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        } ?? 0
        return Self.isPresent(
            idle: idle, isPlaying: MusicManager.shared.isPlaying,
            isScreenOff: isLocked || CGDisplayIsAsleep(CGMainDisplayID()) != 0)
    }

    private func tick() async {
        let watchesEvents = Defaults[.eventReminder] && EKEventStore.authorizationStatus(for: .event) == .fullAccess
        let watchesTasks = Defaults[.taskReminder] && EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        guard watchesEvents || watchesTasks else { return }
        if Date().timeIntervalSince(lastFetch) >= Self.fetchInterval {
            lastFetch = Date()
            let now = Date()
            events = await CalendarManager.shared.events(
                from: now.addingTimeInterval(watchesTasks ? -2 * Self.taskCatchUp : -120), to: now.addingTimeInterval(Self.longestLead + Self.fetchInterval + 60))
        }
        // 在手机或手表上勾掉了，这边也收走。
        if let alert, alert.kind == .task, !isCompleted,
           events.contains(where: { $0.id == alert.event.id && $0.type == .reminder(completed: true) }) {
            dismiss()
        }
        let isPresent = isPresent
        if watchesEvents, let next = Self.due(in: events, now: Date(), shown: shown, isPresent: isPresent),
           Self.canShow(next.kind, over: alert?.kind) {
            // 日程到点要紧，被它顶掉的提醒事项等会儿再弹。
            if let alert, alert.kind == .task, !isCompleted, snoozedMinutes == nil { forget(alert) }
            show(next.event, next.kind)
            if Defaults[.eventReminderSound] { ReminderSound.event.play() }
        } else if watchesTasks, alert == nil, let task = Self.dueTask(
            in: events, now: Date(), shown: shown,
            since: Date(timeIntervalSince1970: Defaults[.taskReminderSince]), isPresent: isPresent, snoozes: snoozes) {
            Defaults[.shownTasks] = Defaults[.shownTasks]
                .filter { $0.value > Date().timeIntervalSince1970 - 2 * Self.taskCatchUp }
                .merging([Self.key(task, .task): task.start.timeIntervalSince1970]) { $1 }
            setSnooze(nil, for: Self.key(task, .task))
            show(task, .task)
            if Defaults[.taskReminderSound] { ReminderSound.task.play() }
        }
    }

    /// diy/demo.sh 用的：弹一条假的看看样子、听听声音，不碰真的日历和提醒事项。
    func demo(_ kind: Alert.Kind) {
        guard alert == nil else { return }
        show(Self.sample(kind, now: Date()), kind)
        if !isTesting { (kind == .task ? ReminderSound.task : .event).play() }
    }

    static func sample(_ kind: Alert.Kind, now: Date) -> EventModel {
        let start = kind == .soon ? now.addingTimeInterval(lead) : now
        return EventModel(
            id: "demo-\(UUID().uuidString)", start: start, end: start.addingTimeInterval(3600),
            title: kind == .task ? "取快递" : "小组讨论", location: kind == .task ? nil : "图书馆三楼",
            notes: kind == .task ? "菜鸟驿站\n这是演示，勾掉和推迟都不会动真的提醒事项" : nil, url: nil, isAllDay: false,
            type: kind == .task ? .reminder(completed: false) : .event(.accepted),
            calendar: CalendarModel(
                id: "demo", account: "", title: "演示", color: .systemTeal, isSubscribed: false, isReminder: kind == .task),
            participants: [], timeZone: nil, hasRecurrenceRules: false, priority: nil, meetingLink: nil)
    }

    private func forget(_ alert: Alert) {
        shown.remove(alert.id)
        Defaults[.shownTasks][alert.id] = nil
    }

    func show(_ event: EventModel, _ kind: Alert.Kind) {
        shown.insert(Self.key(event, kind))
        isCompleted = false
        isSnoozing = false
        snoozedMinutes = nil
        alert = Alert(event: event, kind: kind, shownAt: Date())
        let length = Edition.isPersonal ? Fuse.length(for: kind) : Fuse.length(for: kind, chosen: Defaults[.reminderStay])
        fuse = Fuse(since: Date(), isRunning: !isHeld, length: length)
        showsNote = false
        openNote()
        scheduleHide()
    }

    private func openNote() {
        guard isHeld, !showsNote, !isCompleted, let alert, alert.kind == .task, Self.note(of: alert.event) != nil else { return }
        withAnimation(.smooth(duration: 0.25)) { showsNote = true }
    }

    private func hideNote() {
        guard showsNote else { return }
        withAnimation(.smooth(duration: 0.25)) { showsNote = false }
    }

    /// 去掉空行和两头的空白，什么都没写就是没有备注。
    nonisolated static func note(of event: EventModel) -> String? {
        let lines = (event.notes ?? "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    func dismiss() {
        hideTask?.cancel()
        alert = nil
    }

    /// 鼠标停在上面时先不收。
    func setHeld(_ held: Bool) {
        isHeld = held
        // 滑着的时候大小不变，备注留在原处。
        guard alert != nil, !isSnoozing else { return }
        if held { openNote() } else if !isCompleted { hideNote() }
        fuse = held ? fuse.held(at: Date()) : fuse.resumed(at: Date())
        scheduleHide()
    }

    /// 勾掉。手机和手表上的同一条也会跟着勾掉。
    func complete() {
        guard let alert, alert.kind == .task, !isCompleted else { return }
        isCompleted = true
        ReminderSound.playTaskDone()
        isSnoozing = false
        snoozedMinutes = nil
        setSnooze(nil, for: alert.id)
        fuse = fuse.held(at: Date())
        Task { await CalendarManager.shared.setReminderCompleted(reminderID: alert.event.id, completed: true) }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            self?.alert = nil
        }
    }

    /// 能推迟多少分钟，第一格是不推迟。
    nonisolated static var snoozeMinutes: [Int] { Defaults[.snoozeChoice].minutes }

    /// 开始滑，线停下来变成刻度。刚松手又接着滑，就当还没定。
    func beginSnoozing() -> Bool {
        guard let alert, alert.kind == .task, !isCompleted else { return false }
        hideTask?.cancel()
        if snoozedMinutes != nil { setSnooze(nil, for: alert.id) }
        snoozedMinutes = nil
        if !isSnoozing {
            fuse = fuse.held(at: Date())
            isSnoozing = true
        }
        return true
    }

    /// 松手。停在第一格就是不推迟，线接着走。
    func endSnoozing(minutes: Int) {
        guard let alert, isSnoozing, snoozedMinutes == nil else { return }
        guard minutes > 0 else {
            isSnoozing = false
            if isHeld {
                openNote()
            } else {
                hideNote()
                fuse = fuse.resumed(at: Date())
            }
            scheduleHide()
            return
        }
        snoozedMinutes = minutes
        setSnooze(Date().addingTimeInterval(Double(minutes) * 60), for: alert.id)
        // 多留一会儿，看清楚推迟了多久，也来得及改。
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.alert = nil
        }
    }

    private func setSnooze(_ date: Date?, for key: String) {
        snoozes[key] = date
        snoozes = snoozes.filter { $0.value > Date().addingTimeInterval(-2 * Self.taskCatchUp) }
        if date != nil { wake() }
        guard !isTesting else { return }
        Defaults[.snoozedTasks] = snoozes.mapValues(\.timeIntervalSince1970)
    }

    func join() {
        if let url = alert?.event.meetingLink?.url { NSWorkspace.shared.open(url) }
        dismiss()
    }

    private func scheduleHide() {
        // 勾掉以后不管鼠标在不在都会收走。
        guard !isCompleted, !isSnoozing else { return }
        hideTask?.cancel()
        guard alert != nil, !isHeld else { return }
        guard fuse.length.isFinite else { return }
        let rest = fuse.fraction(at: Date()) * fuse.length
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(rest))
            guard !Task.isCancelled else { return }
            self?.alert = nil
        }
    }
}

/// 日程的一小块：左边竖杠是那个日历自己的颜色，然后名字和地点，右边还有多久。
/// 自己弹出来的下面多一条慢慢收完的线；鼠标移到圆圈上拉下来的没有线，移开就收。
struct EventReminderRow: View {
    let event: EventModel
    var fuse: EventReminderModel.Fuse?
    let width: CGFloat

    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 9

    /// 有会议链接时下面有「进会议」，不再写地点；地点里只有网址也不写。
    private var place: String? {
        guard event.meetingLink == nil, let place = event.location?.trimmingCharacters(in: .whitespacesAndNewlines),
              !place.isEmpty, !place.contains("://") else { return nil }
        return place.replacingOccurrences(of: "\n", with: " ")
    }

    static func countdownText(to start: Date, now: Date) -> String {
        let left = start.timeIntervalSince(now)
        return left <= 0 ? "现在开始" : "\(Int((left / 60).rounded(.up))) 分钟后"
    }

    /// 固定用 24 小时制。
    private var clock: String {
        event.start.formatted(
            .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: place == nil ? .center : .top, spacing: Self.gap) {
                VStack(alignment: .leading, spacing: 2) {
                    // 名字长就换行，不截断。
                    Text(verbatim: event.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .fixedSize(horizontal: false, vertical: true)
                    if let place {
                        Text(verbatim: place)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(verbatim: Self.countdownText(to: event.start, now: context.date))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .frame(minHeight: 16)
                    Text(verbatim: clock).foregroundStyle(.white.opacity(0.6))
                }
                .font(.system(size: 11.5))
                .monospacedDigit()
                .fixedSize()
            }
            .padding(.leading, Self.barWidth + Self.gap)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color(nsColor: event.calendar.color))
                    .frame(width: Self.barWidth)
                    .accessibilityHidden(true)
            }
            if event.meetingLink != nil, fuse != nil {
                Button { EventReminderModel.shared.join() } label: {
                    Text(verbatim: "进会议")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 62, height: 25)
                        .background(.white.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let fuse {
                // 只说还留多久，用灰白，不跟竖杠抢。
                FuseLine(fuse: fuse, color: .white.opacity(0.32)).padding(.leading, Self.barWidth + Self.gap)
            }
        }
        .frame(width: width - 8)
        .frame(width: width)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

/// 慢慢收完的那条线，收完就自己收走，鼠标停上去就不走。
struct FuseLine: View {
    let fuse: EventReminderModel.Fuse
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !fuse.isRunning || !fuse.length.isFinite)) { context in
            Canvas { canvas, size in
                let length = size.width * fuse.fraction(at: context.date)
                guard length > 0.5 else { return }
                canvas.fill(
                    Path(roundedRect: CGRect(x: 0, y: 0, width: length, height: size.height), cornerRadius: size.height / 2),
                    with: .color(color))
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

/// 弹出时轻轻响一声，用系统自带的声音，跟着系统音量走。两种不一样，不用看也分得出。
@MainActor
final class ReminderSound {
    /// 日程：低一点的「咚」。
    static let event = ReminderSound("Submarine")
    /// 提醒事项：清脆的「叮」。
    static let task = ReminderSound("Glass")

    /// 推迟时每滑过一格「嗒」一声，越往后越高一点。由 diy/snooze-sounds.py 合成。
    static let snoozeTicks = EventReminderModel.snoozeMinutes.indices.map { ReminderSound(asset: "SnoozeTick\($0)", volume: 0.22) }
    /// 松手定下来：轻轻落两下，带一点余音。
    static let snoozeSet = ReminderSound(asset: "SnoozeSet", volume: 0.3)
    /// 勾掉时：系统提示音里的「水滴」，一滴落下。直接读系统里的原声，不带进软件；哪天系统里没有了，就用系统的「瓶子」。
    static let taskDone = ReminderSound(file: dropletPath, volume: 0.6, fallback: "Bottle")
    static let dropletPath = "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/AlertTones/EncoreInfinitum/Droplet-EncoreInfinitum.caf"

    /// 弹出来的和日历列表里的，勾掉都响；取消勾选不响。跟着「提醒事项响一声」走，测试时不响。
    static func playTaskDone() {
        guard Defaults[.taskReminderSound], !EventReminderModel.shared.isTesting else { return }
        taskDone.play()
    }

    let sound: NSSound?
    private let volume: Float

    private init(_ name: String) {
        sound = NSSound(named: name)
        volume = 0.4
    }

    private init(asset: String, volume: Float) {
        sound = NSDataAsset(name: asset).flatMap { NSSound(data: $0.data) }
        self.volume = volume
    }

    private init(file: String, volume: Float, fallback: String) {
        sound = NSSound(contentsOfFile: file, byReference: false) ?? NSSound(named: fallback)
        self.volume = volume
    }

    func play() {
        sound?.stop()
        sound?.volume = volume
        sound?.play()
    }
}

/// 两指左右滑，挑几分钟后再提醒：每格吸住一下，松手就定。
@MainActor
final class SnoozeSlide: ObservableObject {
    /// 手指滑这么多点才换一格，比日期那条更紧。
    static let distance: CGFloat = 42
    let dial = DayDetentModel(range: 0...(EventReminderModel.snoozeMinutes.count - 1), distance: SnoozeSlide.distance)
    /// 定下来时再震两下。
    var onSet: (() -> Void)?
    private var isSliding = false
    /// 一次滑动只认一个方向。
    private var isHorizontal: Bool?
    private var wheelEnd: Task<Void, Never>?
    private var cancellable: AnyCancellable?

    init() {
        cancellable = dial.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        dial.onStep = { [weak self] in
            if let self { Self.play(ReminderSound.snoozeTicks[dial.index]) }
            guard Defaults[.dayPickerHaptics] else { return }
            Task { await XPCHelperClient.shared.performTrackpadTick() }
        }
        onSet = {
            Self.play(.snoozeSet)
            guard Defaults[.dayPickerHaptics] else { return }
            Task {
                await XPCHelperClient.shared.performTrackpadTick()
                try? await Task.sleep(for: .milliseconds(90))
                await XPCHelperClient.shared.performTrackpadTick()
            }
        }
    }

    var minutes: Int { EventReminderModel.snoozeMinutes[dial.index] }

    /// 跟着「提醒事项响一声」走，关了就都不响。测试时也不响。
    private static func play(_ sound: ReminderSound) {
        guard Defaults[.taskReminderSound], !EventReminderModel.shared.isTesting else { return }
        sound.play()
    }

    func handle(_ event: NSEvent) -> Bool {
        // 手指往右，光点就往右，不管系统里滚动方向怎么设。
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        return scroll(
            dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY, phase: event.phase,
            isMomentum: !event.momentumPhase.isEmpty, isPrecise: event.hasPreciseScrollingDeltas)
    }

    /// 返回这次滑动是不是归它管。
    @discardableResult
    func scroll(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, isMomentum: Bool = false, isPrecise: Bool = true) -> Bool {
        guard isPrecise else { return wheel(dx != 0 ? dx : dy) }
        // 松手那一刻就定了，后面的惯性不算。
        if isMomentum { return isHorizontal == true }
        if phase == .began || phase == .mayBegin { isHorizontal = nil }
        if isHorizontal == nil, dx != 0 || dy != 0 { isHorizontal = abs(dx) > abs(dy) }
        if isHorizontal == true, dx != 0 {
            guard isSliding || start() else { return false }
            dial.scroll(by: -dx)
        }
        if !phase.isDisjoint(with: [.ended, .cancelled]) { finish() }
        return isHorizontal == true
    }

    private func wheel(_ delta: CGFloat) -> Bool {
        guard delta != 0, isSliding || start() else { return false }
        dial.step(by: delta > 0 ? 1 : -1)
        wheelEnd?.cancel()
        wheelEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
        return true
    }

    private func start() -> Bool {
        guard EventReminderModel.shared.beginSnoozing() else { return false }
        isSliding = true
        return true
    }

    private func finish() {
        guard isSliding else { return }
        isSliding = false
        dial.settle()
        EventReminderModel.shared.endSnoozing(minutes: minutes)
        if minutes > 0 { onSet?() }
    }
}

/// 收下刘海这一块的两指滑动，自己不挡点击。
private struct SnoozeScrollCatcher: NSViewRepresentable {
    let slide: SnoozeSlide

    func makeNSView(context: Context) -> CatcherView { CatcherView(slide: slide) }
    func updateNSView(_ view: CatcherView, context: Context) {}
    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.removeMonitor() }

    final class CatcherView: NSView {
        private let slide: SnoozeSlide
        private var monitor: Any?

        init(slide: SnoozeSlide) {
            self.slide = slide
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window,
                      // 连上面的刘海一起算，不用对得很准。
                      bounds.insetBy(dx: -16, dy: -44).contains(convert(event.locationInWindow, from: nil))
                else { return event }
                return slide.handle(event) ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// 滑的时候线变成的刻度：光点先粘在格子上被拉长，拉够了才弹到下一格。
private struct SnoozeRuler: View {
    @ObservedObject var dial: DayDetentModel
    let tint: Color
    /// 松手定下来了。
    let isSet: Bool
    @State private var bump = 0.0

    /// 快要跳走时，光点最多被拉出去这么长。
    private static let stretch: CGFloat = 15

    /// 刚开始几乎拉不动，越接近下一格拉得越长。
    static func pulled(_ pull: CGFloat) -> CGFloat {
        let part = min(abs(pull) / (SnoozeSlide.distance * DayDetentModel.resistance), 1)
        return (pull < 0 ? 1 : -1) * stretch * pow(part, 1.6)
    }

    var body: some View {
        GeometryReader { geo in
            let count = EventReminderModel.snoozeMinutes.count - 1
            let step = (geo.size.width - 8) / CGFloat(count)
            let x = CGFloat(dial.index) * step
            let pulled = min(max(Self.pulled(dial.pull), -x), geo.size.width - 8 - x)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: 1.5).padding(.horizontal, 4)
                Capsule().fill(tint).frame(width: x, height: 2).offset(x: 4)
                ForEach(0...count, id: \.self) { i in
                    Circle().fill(i <= dial.index ? tint : Color(white: 0.5))
                        .frame(width: 5, height: 5)
                        .offset(x: 1.5 + CGFloat(i) * step)
                }
                Circle().fill(tint.opacity(0.28 + 0.3 * bump))
                    .frame(width: 14, height: 14)
                    // 亮起来也不能碰到刘海的下边。
                    .scaleEffect(1 + 0.4 * bump)
                    .offset(x: x - 3)
                Capsule().fill(Color(red: 0.87, green: 0.92, blue: 1))
                    .frame(width: 8 + abs(pulled), height: 8 - abs(pulled) * 0.16)
                    .offset(x: x + min(pulled, 0))
            }
            .frame(height: geo.size.height)
            // 弹过去时稍微冲过一点再回来。
            .animation(.spring(response: 0.2, dampingFraction: 0.52), value: dial.index)
        }
        .onChange(of: dial.index) { _, _ in flash() }
        .onChange(of: isSet) { _, isSet in if isSet { flash() } }
    }

    private func flash() {
        bump = 1
        withAnimation(.easeOut(duration: 0.32)) { bump = 0 }
    }
}

/// 划掉用的遮罩：一行一行从左往右露出来，两行的先划完第一行。
struct StrikeReveal: Shape {
    var progress: Double
    let lineHeight: CGFloat
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let lines = max(1, Int((rect.height / lineHeight).rounded()))
        let height = rect.height / CGFloat(lines)
        var path = Path()
        for line in 0..<lines {
            let part = min(max(progress * Double(lines) - Double(line), 0), 1)
            guard part > 0 else { break }
            path.addRect(CGRect(x: rect.minX, y: rect.minY + CGFloat(line) * height, width: rect.width * part, height: height))
        }
        return path
    }
}

private struct StruckOut: ViewModifier {
    let isOn: Bool
    let title: String
    let font: Font
    let lineHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            // 同样的字再排一遍，字透明，只留横线，换行的地方才对得上。
            Text(verbatim: title)
                .font(font)
                .strikethrough(true, color: .white.opacity(0.6))
                .foregroundStyle(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask { StrikeReveal(progress: isOn ? 1 : 0, lineHeight: lineHeight) }
                // 跟方块填满同时。
                .animation(reduceMotion ? nil : .smooth(duration: 0.3).delay(isOn ? 0.1 : 0), value: isOn)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// 做完的事：一条横线从左往右把标题划掉。
    func struckOut(_ isOn: Bool, title: String, font: Font, lineHeight: CGFloat) -> some View {
        modifier(StruckOut(isOn: isOn, title: title, font: font, lineHeight: lineHeight))
    }
}

/// 长方块右下角挂着一个圆圈，勾掉时两个都填满。
struct TaskCheckTile: View {
    static let box = CGSize(width: 36, height: 26)
    /// 圆圈伸出长方块的那一截。
    static let hang: CGFloat = 7
    static let width = box.width + hang

    let isOn: Bool
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .circular)
        ZStack(alignment: .topLeading) {
            // 颜色从圆圈那边直着推过去，每一刻都是方的，最后正好填到四个角。
            Rectangle().fill(tint)
                .frame(width: isOn ? Self.box.width : 0, height: Self.box.height)
                .frame(width: Self.box.width, height: Self.box.height, alignment: .trailing)
                .clipShape(shape)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3).delay(0.1), value: isOn)
            shape.strokeBorder(isOn ? tint : Color(white: 0.29), lineWidth: 1)
                .frame(width: Self.box.width, height: Self.box.height)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3).delay(0.1), value: isOn)
            // 黑底把圆圈和长方块隔开一道缝，填满以后还分得清。
            Circle().fill(.black)
                .frame(width: 22, height: 22)
                .overlay {
                    Circle().strokeBorder(tint, lineWidth: isOn ? 9 : 2)
                        .frame(width: 18, height: 18)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: isOn)
                }
                .offset(x: Self.width - 20, y: Self.box.height + Self.hang - 20)
        }
        .frame(width: Self.width, height: Self.box.height + Self.hang, alignment: .topLeading)
    }
}

/// 提醒事项到点：圆圈、名字、一条慢慢收完的线。两指左右滑，线变成刻度，挑几分钟后再提醒。
struct TaskReminderRow: View {
    let alert: EventReminderModel.Alert
    let fuse: EventReminderModel.Fuse
    let isCompleted: Bool
    let isSnoozing: Bool
    let snoozedMinutes: Int?
    var showsNote = false
    let width: CGFloat
    @StateObject var slide = SnoozeSlide()

    private static let tint = RGB(0.69, 0.8, 1).color(white: 0)

    static func agoText(since start: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(start) / 60)
        return minutes < 1 ? "现在" : minutes < 60 ? "\(minutes) 分钟前" : "\(minutes / 60) 小时前"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 9) {
                Button { EventReminderModel.shared.complete() } label: {
                    TaskCheckTile(isOn: isCompleted, tint: Self.tint).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 圆圈挂出来的那一截不算高度，名字跟长方块对齐。
                .frame(height: TaskCheckTile.box.height, alignment: .top)
                .accessibilityLabel(Text(verbatim: "勾掉 " + alert.event.title))
                // 名字长就换行，不截断。
                Text(verbatim: alert.event.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(isCompleted ? 0.5 : 0.96))
                    .fixedSize(horizontal: false, vertical: true)
                    .struckOut(isCompleted, title: alert.event.title, font: .system(size: 13.5, weight: .semibold), lineHeight: 16)
                    .animation(.smooth(duration: 0.3), value: isCompleted)
                Spacer(minLength: 0)
                // 按最长的字留好位置，滑的时候字变了，名字也不会被挤换行。
                Text(verbatim: "00 分钟后")
                    .hidden()
                    .overlay(alignment: .trailing) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(verbatim: timeText(now: context.date))
                                .foregroundStyle(.white.opacity(isSnoozing ? 0.95 : 0.6))
                        }
                        .fixedSize()
                        // 直接换字，不要新旧两个叠在一起淡。
                        .transaction { $0.animation = nil }
                    }
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .fixedSize()
            }
            FuseLine(fuse: fuse, color: Self.tint)
            .opacity(isCompleted || isSnoozing ? 0 : 1)
            .overlay {
                SnoozeRuler(dial: slide.dial, tint: Self.tint, isSet: snoozedMinutes != nil)
                    .frame(height: 16)
                    .opacity(isSnoozing ? 1 : 0)
            }
            .padding(.leading, TaskCheckTile.width + 9)
            .animation(.smooth(duration: 0.2), value: isCompleted)
            .animation(.smooth(duration: 0.2), value: isSnoozing)
            .accessibilityHidden(true)
            // 放在线的下面，展开时上面的都不动。
            if showsNote, let note = EventReminderModel.note(of: alert.event) {
                Text(verbatim: note)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .lineLimit(3)
                    .foregroundStyle(.white.opacity(isSnoozing || isCompleted ? 0.28 : 0.72))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, TaskCheckTile.width + 9)
                    .animation(.smooth(duration: 0.2), value: isSnoozing)
                    .transition(.opacity)
            }
        }
        .frame(width: width - 8)
        .frame(width: width)
        .padding(.top, 2)
        .padding(.bottom, 13)
        .background(SnoozeScrollCatcher(slide: slide))
        .accessibilityElement(children: .contain)
        .accessibilityActions {
            ForEach(EventReminderModel.snoozeMinutes.dropFirst(), id: \.self) { minutes in
                Button {
                    guard EventReminderModel.shared.beginSnoozing() else { return }
                    EventReminderModel.shared.endSnoozing(minutes: minutes)
                } label: { Text(verbatim: "\(minutes) 分钟后再提醒") }
            }
        }
    }

    private func timeText(now: Date) -> String {
        if let snoozedMinutes { return "\(snoozedMinutes) 分钟后" }
        if isSnoozing { return slide.minutes > 0 ? "\(slide.minutes) 分钟后" : "不推迟" }
        return Self.agoText(since: alert.event.start, now: now)
    }
}

/// 画布上常用的圆点和光晕。
enum CanvasLight {
    static func dot(_ canvas: GraphicsContext, _ center: CGPoint, _ radius: Double, _ color: Color) {
        canvas.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color))
    }

    static func glow(_ canvas: GraphicsContext, _ center: CGPoint, _ radius: Double, _ tint: RGB, _ strength: Double) {
        let stops = [(0, 1), (0.25, 0.6), (0.5, 0.24), (0.75, 0.06), (1, 0)].map {
            Gradient.Stop(color: tint.color(white: 0.25, $0.1 * strength), location: $0.0)
        }
        canvas.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .radialGradient(Gradient(stops: stops), center: center, startRadius: 0, endRadius: radius))
    }
}

struct TaskReminderToggle: View {
    @Default(.taskReminder) private var isOn

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Defaults.Toggle(key: .taskReminder) { Text(verbatim: "提醒事项到点时提醒") }
            if isOn, EKEventStore.authorizationStatus(for: .reminder) != .fullAccess {
                Text(verbatim: "还没有提醒事项权限，到点不会弹出。请在系统设置的「隐私与安全性 › 提醒事项」里允许 Boring Notch。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if isOn {
                Defaults.Toggle(key: .taskReminderSound) { Text(verbatim: "提醒事项响一声") }
                    // 打开时响一下，听听是什么声音。
                    .onChange { if $0 { ReminderSound.task.play() } }
                    // 缩进一格，看得出是上面那个开关的子项。
                    .padding(.leading, 20)
            }
        }
    }
}

struct EventReminderToggle: View {
    @Default(.eventReminder) private var isOn

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Defaults.Toggle(key: .eventReminder) { Text(verbatim: "日程快开始时提醒") }
            if isOn, EKEventStore.authorizationStatus(for: .event) != .fullAccess {
                Text(verbatim: "还没有日历权限，提醒不会出现。请在系统设置的「隐私与安全性 › 日历」里允许 Boring Notch 完全访问。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if isOn {
                Defaults.Toggle(key: .eventReminderSound) { Text(verbatim: "日程提醒响一声") }
                    .onChange { if $0 { ReminderSound.event.play() } }
                    // 缩进一格，看得出是上面那个开关的子项。
                    .padding(.leading, 20)
            }
        }
    }
}
