//
//  IdleHomeView.swift
//  boringNotch
//
//  没有播放内容时的主页：左边是可左右滑动的日期条，右边是当天日程。
//

import Defaults
import SwiftUI

struct IdleHomeView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject private var calendarManager = CalendarManager.shared
    @State private var selectedDate = Calendar.current.startOfDay(for: Date.now)
    /// 右侧正在显示的日期。连续滑动时等停稳再换，避免一路闪过去。
    @State private var shownDate = Calendar.current.startOfDay(for: Date.now)
    @State private var movesForward = true
    /// 整段日期范围的日程一次读好，换日期时直接取用，不用等。
    /// nil 表示还没读到，此时不显示“无日程”。
    @State private var loadedEvents: [EventModel]? = IdleHomeView.lastEvents
    /// 上次读到的，再打开时先用着，右边就不会先空一下。
    private static var lastEvents: [EventModel]?
    @State private var reloadToken = 0

    /// 只有播放器空闲、日历已开启时，才用日程替换空播放器。
    static func shouldReplacePlayer(
        isPlaying: Bool, isPlayerIdle: Bool, showCalendar: Bool
    ) -> Bool {
        !isPlaying && isPlayerIdle && showCalendar
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            dateColumn
                .frame(width: 270)

            Rectangle()
                .fill(Color.white.opacity(0.15))
                .frame(width: 1)
                .padding(.vertical, 6)
                .padding(.horizontal, 18)

            eventColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 8)
        .task(id: selectedDate) {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, shownDate != selectedDate else { return }
            movesForward = selectedDate > shownDate
            withAnimation(.smooth(duration: 0.24)) { shownDate = selectedDate }
        }
        .task(id: reloadToken) {
            // 日历同步时会连续通知，合并成一次读取。
            if loadedEvents != nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            await reloadEvents()
        }
        .onReceive(calendarManager.$events.dropFirst()) { _ in reloadToken += 1 }
        .onReceive(calendarManager.$allCalendars.dropFirst()) { _ in reloadToken += 1 }
        .onChange(of: vm.notchState) { _, _ in resetToToday() }
        .onAppear { resetToToday() }
    }

    private var dateColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 星期几在下面的日期条上已经有了。
            Text(selectedDate.formatted(.dateTime.month().day()))
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundColor(.white)
                .padding(.leading, 8)

            DetentDayPicker(selectedDate: $selectedDate)
                .mask(Self.edgeFade(.horizontal, length: 32))

            ResumeBar()
                .padding(.leading, 8)
        }
        .padding(.top, 6)
    }

    private var eventColumn: some View {
        ZStack {
            if let loadedEvents {
                dayEvents(Self.events(loadedEvents, on: shownDate))
                    .id(shownDate)
                    .transition(
                        .asymmetric(
                            insertion: .offset(x: movesForward ? 14 : -14).combined(with: .opacity),
                            removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mask(Self.edgeFade(.vertical, length: 14))
    }

    @ViewBuilder
    private func dayEvents(_ events: [EventModel]) -> some View {
        if EventListView.filteredEvents(events: events).isEmpty {
            EmptyEventsView(selectedDate: shownDate)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                EventListView(
                    events: events, showsEndedLabel: true,
                    usesElasticScroll: true,
                    // 只有今天需要跳到下一项，其他日期从头看起。
                    scrollsToRelevantEvent: Calendar.current.isDateInToday(shownDate))
            }
        }
    }

    /// 某一天的日程，跨天的日程会出现在它覆盖的每一天。
    /// 过期没勾的提醒事项从原来那天挪到今天最上面。
    static func events(_ events: [EventModel], on day: Date, today: Date = Calendar.current.startOfDay(for: .now)) -> [EventModel] {
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return [] }
        let overdue = events.filter { $0.isOverdueReminder(today: today) }
        let own = events.filter {
            $0.start < end && ($0.end > start || $0.start >= start) && !$0.isOverdueReminder(today: today)
        }
        return start == today ? overdue + own : own
    }

    /// 往前找多少天的过期提醒事项，比日期条能滑到的更远。
    static let overdueDays = 30

    private func reloadEvents() async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date.now)
        let range = DayDetentModel.defaultRange
        guard let start = calendar.date(byAdding: .day, value: -Self.overdueDays, to: today),
              let end = calendar.date(byAdding: .day, value: range.upperBound + 1, to: today)
        else { return }
        let events = await calendarManager.events(from: start, to: end)
        guard !Task.isCancelled else { return }
        Self.lastEvents = events
        guard events != loadedEvents else { return }
        loadedEvents = events
    }

    /// 两端渐隐的遮罩，用来柔化滑动区域的边缘。
    private static func edgeFade(_ axis: Axis, length: CGFloat) -> some View {
        let horizontal = axis == .horizontal
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let start: UnitPoint = horizontal ? .leading : .top
        let end: UnitPoint = horizontal ? .trailing : .bottom
        return layout {
            LinearGradient(colors: [.clear, .black], startPoint: start, endPoint: end)
                .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: start, endPoint: end)
                .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
        }
    }

    private func resetToToday() {
        let today = Calendar.current.startOfDay(for: Date.now)
        selectedDate = today
        shownDate = today
        reloadToken += 1
    }
}

// MARK: - 继续播放

/// 有暂停中的内容时，在日程界面留一个继续播放的入口。
private struct ResumeBar: View {
    @ObservedObject private var musicManager = MusicManager.shared

    var body: some View {
        if !musicManager.songTitle.isEmpty {
            ResumeBarContent(title: musicManager.displayTitle, artwork: musicManager.albumArt) {
                musicManager.togglePlay()
            }
            .transition(.opacity)
        }
    }
}

struct ResumeBarContent: View {
    let title: String
    let artwork: NSImage
    let onPlay: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: 7) {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(title)
                    .font(.caption)
                    .foregroundColor(Color(white: isHovering ? 0.9 : 0.65))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "play.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 6)
            .frame(width: 246, height: 24)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(isHovering ? 0.16 : 0.08)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("Play")
    }
}

// MARK: - 逐格锁定的日期条

/// 把触控板位移换算成一格一格的日期。每格先有一点阻力，越过阈值才跳到下一天。
@MainActor
final class DayDetentModel: ObservableObject {
    static let cellWidth: CGFloat = 50
    static let cellHeight: CGFloat = 66
    /// 手指滑过这么多点才换一天。
    static let threshold: CGFloat = 32
    /// 未越过阈值时，画面只跟随位移的一部分，形成“被锁住”的手感。
    static let resistance: CGFloat = 0.4

    private static let stepSpring = Animation.spring(response: 0.26, dampingFraction: 0.8)

    /// 相对今天的天数。
    @Published private(set) var index = 0
    /// 当前格内的位移（已乘阻力），用于显示。
    @Published private(set) var pull: CGFloat = 0

    static let defaultRange = -7...14
    let range: ClosedRange<Int>
    var onStep: (() -> Void)?
    private var accumulated: CGFloat = 0

    /// 滑多远跳一格。
    private let distance: CGFloat

    init(range: ClosedRange<Int> = DayDetentModel.defaultRange, distance: CGFloat = DayDetentModel.threshold) {
        self.range = range
        self.distance = distance
    }

    /// `delta` 为正表示内容向右移动，也就是往前一天。
    func scroll(by delta: CGFloat) {
        accumulated += delta
        let previousIndex = index
        while abs(accumulated) >= distance {
            let direction = accumulated > 0 ? -1 : 1
            guard range.contains(index + direction) else {
                // 到头了：停在原地，只保留被拉住的位移，松手后弹回。
                accumulated = accumulated > 0 ? distance : -distance
                break
            }
            accumulated += CGFloat(direction) * distance
            step(by: direction)
        }
        // 跳格和阻力位移放进同一段弹簧里，衔接处才不会往回抖一下。
        withAnimation(index == previousIndex ? .interactiveSpring(response: 0.12, dampingFraction: 0.9) : Self.stepSpring) {
            pull = accumulated * Self.resistance
        }
    }

    func step(by direction: Int) {
        guard range.contains(index + direction) else { return }
        withAnimation(Self.stepSpring) {
            index += direction
        }
        onStep?()
    }

    func settle() {
        accumulated = 0
        guard pull != 0 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) { pull = 0 }
    }

    func jump(to newIndex: Int, animated: Bool) {
        let target = min(max(newIndex, range.lowerBound), range.upperBound)
        accumulated = 0
        withAnimation(animated ? .spring(response: 0.32, dampingFraction: 0.82) : nil) {
            index = target
            pull = 0
        }
    }
}

/// 把整条日期当成一个整体平移。用 `.offset` 时，每个文字和圆点会各自做动画，
/// 选中项变色的瞬间就会和其他日期错开、叠在一起。
private struct StripSlide: GeometryEffect {
    var x: CGFloat
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

struct DetentDayPicker: View {
    @Binding var selectedDate: Date
    @StateObject private var model = DayDetentModel()
    @State private var isHovering = false
    @State private var scrollMonitor: Any?
    /// 一次滑动只认一个方向，避免斜着滑时来回跳。
    @State private var usesHorizontalAxis: Bool?

    private var today: Date { Calendar.current.startOfDay(for: Date.now) }

    var body: some View {
        GeometryReader { geo in
            let cell = DayDetentModel.cellWidth
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.effectiveAccentBackground)
                    .frame(width: cell - 4, height: DayDetentModel.cellHeight)
                    .offset(x: (geo.size.width - cell) / 2 + 2)

                HStack(spacing: 0) {
                    ForEach(Array(model.range), id: \.self) { offset in
                        dayCell(offset: offset)
                    }
                }
                .modifier(
                    StripSlide(
                        x: (geo.size.width - cell) / 2
                            - CGFloat(model.index - model.range.lowerBound) * cell + model.pull))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .frame(height: DayDetentModel.cellHeight)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onAppear {
            model.jump(to: dayOffset(of: selectedDate), animated: false)
            model.onStep = {
                guard Defaults[.dayPickerHaptics] else { return }
                Task { await XPCHelperClient.shared.performTrackpadTick() }
            }
            installScrollMonitor()
        }
        .onDisappear {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
        }
        .onChange(of: model.index) { _, index in
            guard index != dayOffset(of: selectedDate) else { return }
            selectedDate = Calendar.current.date(byAdding: .day, value: index, to: today) ?? today
        }
        .onChange(of: selectedDate) { _, date in
            let index = dayOffset(of: date)
            if index != model.index { model.jump(to: index, animated: true) }
        }
    }

    private func dayCell(offset: Int) -> some View {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
        let isSelected = offset == model.index
        return Button {
            guard offset != model.index else { return }
            model.jump(to: offset, animated: true)
            model.onStep?()
        } label: {
            VStack(spacing: 5) {
                Text(date, format: .dateTime.weekday(.abbreviated))
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundColor(isSelected ? .white : Color(white: 0.65))
                Text(verbatim: "\(date.date)")
                    .font(.title2)
                    .fontWeight(.medium)
                    .foregroundColor(isSelected ? .white : Color(white: offset == 0 ? 0.9 : 0.65))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(offset == 0 ? Color.effectiveAccent : .clear))
            }
            .frame(width: DayDetentModel.cellWidth, height: DayDetentModel.cellHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func dayOffset(of date: Date) -> Int {
        Calendar.current.dateComponents(
            [.day], from: today, to: Calendar.current.startOfDay(for: date)).day ?? 0
    }

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isHovering else { return event }
            handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else {
            // 普通鼠标滚轮：滚一下换一天。
            let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            if delta != 0 { model.step(by: delta > 0 ? -1 : 1) }
            return
        }

        if event.phase == .began || event.phase == .mayBegin { usesHorizontalAxis = nil }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if usesHorizontalAxis == nil, dx != 0 || dy != 0 { usesHorizontalAxis = abs(dx) >= abs(dy) }

        // 松手后的惯性减半，轻轻一甩只多走几格，然后稳稳停住。
        let scale: CGFloat = event.momentumPhase.isEmpty ? 1 : 0.5
        let delta = (usesHorizontalAxis ?? true) ? dx : dy
        if delta != 0 { model.scroll(by: delta * scale) }

        let ended: NSEvent.Phase = [.ended, .cancelled]
        if !event.phase.isDisjoint(with: ended) || !event.momentumPhase.isDisjoint(with: ended) {
            model.settle()
        }
    }
}
