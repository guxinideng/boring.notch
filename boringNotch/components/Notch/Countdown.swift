//
//  Countdown.swift
//  boringNotch
//
//  倒计时：按快捷键打开这一页，方向键或左右滑选时间；走的时候有五种样子，在设置里换。
//

import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

enum CountdownStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case rim, dots, sand, moon, ticks

    var id: Self { self }

    var name: String {
        switch self {
        case .rim: "描边"
        case .dots: "点阵"
        case .sand: "沙漏"
        case .moon: "月亮"
        case .ticks: "刻度"
        }
    }

    /// 放歌时右边是跳动的声波，月亮没地方放，换成描边。
    func resolved(isMusicShowing: Bool) -> CountdownStyle {
        self == .moon && isMusicShowing ? .rim : self
    }

    /// 刘海下面多出来的高度。描边平时只有细细一圈，最后十秒才把数字放出来。
    func height(isEnding: Bool) -> CGFloat {
        switch self {
        case .rim: isEnding ? 42 : 11
        case .dots: 48
        case .sand: 60
        case .moon: 0
        case .ticks: 54
        }
    }
}

extension Defaults.Keys {
    static let countdownStyle = Key<CountdownStyle>("countdownStyle", default: .rim)
    static let countdownPageStyle = Key<CountdownPageStyle>("countdownPageStyle", default: .arc)
    static let countdownMinutes = Key<Int>("countdownMinutes", default: 25)
}

// MARK: - 状态

@MainActor
final class CountdownModel: ObservableObject {
    static let shared = CountdownModel()

    enum Phase: Equatable {
        case off
        case running(start: Date, end: Date)
        case paused(total: Double, remaining: Double, since: Date)
        case done(start: Date, end: Date)
    }

    static let endingSeconds: TimeInterval = 10
    @Published private(set) var phase = Phase.off
    /// 只剩最后十秒，或者已经到点。
    @Published private(set) var isEnding = false
    /// 刚按了暂停或继续，全屏时也露出来一下，好知道按到了。
    @Published private(set) var isFlashing = false
    private(set) var startedInFullscreen = false
    var isPaused: Bool { if case .paused = phase { true } else { false } }
    var isDone: Bool { if case .done = phase { true } else { false } }

    private var isHeld = false
    private var runTask: Task<Void, Never>?
    private var flashTask: Task<Void, Never>?
    /// 测试时不出声，也不改记住的时间。
    private let isLive: Bool

    init(isLive: Bool = true) {
        self.isLive = isLive
    }

    /// 在全屏里开始的，收起后也一直看得见。
    func start(minutes: Int, inFullscreen: Bool = false) {
        startedInFullscreen = inFullscreen
        if isLive { Defaults[.countdownMinutes] = minutes }
        start(seconds: Double(minutes) * 60)
    }

    func start(seconds: TimeInterval) {
        let now = Date()
        run(from: now, to: now.addingTimeInterval(seconds))
    }

    /// 走着就暂停，停着就继续，到点了就收起。
    func togglePause() {
        switch phase {
        case .off: return
        case .done: stop()
        case .running(let start, let end):
            let remaining = end.timeIntervalSinceNow
            guard remaining > 0 else { return }
            runTask?.cancel()
            phase = .paused(total: end.timeIntervalSince(start), remaining: remaining, since: .now)
            flash()
        case .paused(let total, let remaining, _):
            let end = Date().addingTimeInterval(remaining)
            run(from: end.addingTimeInterval(-total), to: end)
            flash()
        }
    }

    private func flash() {
        isFlashing = true
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.isFlashing = false
        }
    }

    private func run(from start: Date, to end: Date) {
        let seconds = end.timeIntervalSinceNow
        phase = .running(start: start, end: end)
        isEnding = seconds <= Self.endingSeconds
        runTask?.cancel()
        runTask = Task { [weak self] in
            // 合上盖子再打开，也按钟表时间算。
            try? await Task.sleep(until: .now + .seconds(max(seconds - Self.endingSeconds, 0)), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.isEnding = true
            try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled else { return }
            self?.finish(start: start, end: end)
            // 没人理也不一直挂着。
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        runTask?.cancel()
        phase = .off
        isEnding = false
    }

    #if DEBUG
    /// 截图用：直接摆在走到一半的地方。
    func preview(total: Double, remaining: Double) {
        phase = .running(start: Date().addingTimeInterval(remaining - total), end: Date().addingTimeInterval(remaining))
    }
    #endif

    /// 到点后看过一眼，鼠标移开就收起。
    func setHeld(_ held: Bool) {
        let wasHeld = isHeld
        isHeld = held
        if isDone, wasHeld, !held { stop() }
    }

    private func finish(start: Date, end: Date) {
        isEnding = true
        phase = .done(start: start, end: end)
        guard isLive, let sound = NSSound(named: "Glass") else { return }
        sound.volume = 0.4
        sound.play()
    }
}

/// 某一刻的样子。
struct CountdownFrame {
    var total: Double
    var remaining: Double
    /// 到点以后过了多久。
    var overtime: Double = 0
    var time: Double = 0

    init(total: Double, remaining: Double, overtime: Double = 0, time: Double = 0) {
        self.total = max(total, 1)
        self.remaining = min(max(remaining, 0), self.total)
        self.overtime = overtime
        self.time = time
    }

    init(phase: CountdownModel.Phase, now: Date) {
        switch phase {
        case .off: self.init(total: 1, remaining: 0)
        case .running(let start, let end):
            // 最后一瞬间也算 1 秒，等真的到点再变。
            self.init(
                total: end.timeIntervalSince(start), remaining: max(end.timeIntervalSince(now), 0.01),
                time: now.timeIntervalSince(start))
        case .paused(let total, let remaining, _):
            self.init(total: total, remaining: max(remaining, 0.01), time: total - remaining)
        case .done(let start, let end):
            self.init(
                total: end.timeIntervalSince(start), remaining: 0, overtime: max(now.timeIntervalSince(end), 0),
                time: now.timeIntervalSince(start))
        }
    }

    var fraction: Double { remaining / total }
    var isOver: Bool { remaining <= 0 }
    var seconds: Int { Int(remaining.rounded(.up)) }
    var isWarm: Bool { remaining <= CountdownModel.endingSeconds }
    var clock: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    /// 到点后闪三下，然后停在亮的地方。
    var pulse: Double { overtime < 3 ? 0.5 + 0.5 * cos(overtime * 2 * .pi) : 0.85 }
}

// MARK: - 画

/// 平时一秒画一次，省电；最后十秒和到点时才连着动。
struct CountdownArt: View {
    let style: CountdownStyle
    let phase: CountdownModel.Phase
    let isEnding: Bool
    var corners: (top: CGFloat, bottom: CGFloat) = (6, 14)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if case .paused = phase {
                CountdownBreath(phase: phase) { art(.now).opacity($0) }
            } else if isEnding, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 30)) { art($0.date) }
            } else {
                TimelineView(.periodic(from: startDate, by: 1)) { art($0.date) }
            }
        }
        .overlay {
            if style == .sand, !reduceMotion, case .running = phase { SandStream(phase: phase) }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "倒计时"))
    }

    private var startDate: Date {
        switch phase {
        case .off, .paused: .now
        case .running(let start, _), .done(let start, _): start
        }
    }

    private func art(_ date: Date) -> some View {
        // 闪烁对有些人不舒服，关掉动画的就一直亮着。
        var frame = CountdownFrame(phase: phase, now: date)
        if reduceMotion { frame.overtime = 10 }
        return Canvas { canvas, size in
            CountdownPainter(frame: frame, size: size).draw(style, corners: corners, in: canvas)
        }
        .accessibilityValue(Text(verbatim: frame.isOver ? "时间到" : frame.clock))
    }
}

/// 暂停时慢慢明暗三次，然后停在暗的地方，不一直耗电。
struct CountdownBreath<Content: View>: View {
    let phase: CountdownModel.Phase
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func brightness(after seconds: Double) -> Double {
        let (dim, period) = (0.45, 2.4)
        guard seconds < period * 3.5 else { return dim }
        return dim + (1 - dim) * (0.5 + 0.5 * cos(max(seconds, 0) / period * 2 * .pi))
    }

    var body: some View {
        if case .paused(_, _, let since) = phase {
            if reduceMotion {
                content(Self.brightness(after: .infinity))
            } else {
                TimelineView(.explicit((0...180).map { since.addingTimeInterval(Double($0) * 0.05) })) {
                    content(Self.brightness(after: max($0.date, .now).timeIntervalSince(since)))
                }
            }
        } else {
            content(1)
        }
    }
}

/// 沙漏里正在往下掉的那几粒，单独画，不用连着重画整堆沙。
private struct SandStream: View {
    let phase: CountdownModel.Phase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24)) { context in
            Canvas { canvas, size in
                let frame = CountdownFrame(phase: phase, now: context.date)
                let depth = size.height - 6 - CountdownPainter.pile(1 - frame.fraction).height
                for index in 0..<9 {
                    let fall = (frame.time * 0.9 + Double(index) / 9).truncatingRemainder(dividingBy: 1)
                    CanvasLight.dot(
                        canvas, CGPoint(x: size.width / 2 + sin(Double(index) * 7) * 1.1, y: fall * fall * depth), 0.8,
                        CountdownPainter.warm.color(white: 0.3, 0.9))
                }
            }
        }
    }
}

struct CountdownPainter {
    let frame: CountdownFrame
    let size: CGSize

    static let cool = RGB(0.69, 0.8, 1)
    static let warm = RGB(1, 0.77, 0.41)

    private var tint: RGB { frame.isWarm ? Self.warm : Self.cool }

    func draw(_ style: CountdownStyle, corners: (top: CGFloat, bottom: CGFloat), in canvas: GraphicsContext) {
        switch style {
        case .rim: rim(canvas, corners)
        case .dots: dots(canvas)
        case .sand: sand(canvas)
        case .moon: moon(canvas)
        case .ticks: ticks(canvas)
        }
    }

    // MARK: 描边

    private func rim(_ canvas: GraphicsContext, _ corners: (top: CGFloat, bottom: CGFloat)) {
        let path = LevelPainter.rimPath(in: size, corners: corners)
        canvas.stroke(path, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        let value = frame.isOver ? 1 : frame.fraction
        guard value > 0.002 else { return }
        let glow = frame.isOver ? 0.25 + 0.75 * frame.pulse : 1
        let pieces = 48
        for index in 0..<pieces {
            let (from, to) = (Double(index) / Double(pieces) * value, Double(index + 1) / Double(pieces) * value)
            let near = frame.isOver ? 0.7 : exp(-(value - to) * 4)
            canvas.stroke(
                path.trimmedPath(from: from, to: min(to + 0.002, value)),
                with: .color((tint.mixed(with: RGB(1, 1, 1), 0.35 * near) * ((0.45 + 0.55 * near) * glow)).color()),
                style: StrokeStyle(lineWidth: 2 + near * 0.8, lineCap: .round))
        }
        if !frame.isOver, let head = path.trimmedPath(from: 0, to: value).currentPoint {
            CanvasLight.glow(canvas, head, 11, tint, 0.5)
            CanvasLight.dot(canvas, head, 2.4, tint.color(white: 0.6))
        }
    }

    // MARK: 点阵

    /// 每个数字 3×5 个点，每行一个二进制数。
    private static let glyphs = [
        [7, 5, 5, 5, 7], [2, 6, 2, 2, 7], [7, 1, 7, 4, 7], [7, 1, 7, 1, 7], [5, 5, 7, 1, 1],
        [7, 4, 7, 1, 7], [7, 4, 7, 5, 7], [7, 1, 1, 1, 1], [7, 5, 7, 5, 7], [7, 5, 7, 1, 7],
    ]

    /// 「24:31」占 17 列。
    static func lit(_ seconds: Int) -> Set<SIMD2<Int>> {
        var points: Set<SIMD2<Int>> = [SIMD2(8, 1), SIMD2(8, 3)]
        let digits = [seconds / 600 % 10, seconds / 60 % 10, seconds % 60 / 10, seconds % 10]
        for (digit, left) in zip(digits, [0, 4, 10, 14]) {
            for (row, bits) in glyphs[digit].enumerated() {
                for column in 0..<3 where bits >> (2 - column) & 1 == 1 { points.insert(SIMD2(left + column, row)) }
            }
        }
        return points
    }

    private func dots(_ canvas: GraphicsContext) {
        let (columns, first, width) = (45, 14, 17)
        let digits = Self.lit(frame.seconds)
        for column in 0..<columns {
            let isMiddle = column >= first - 2 && column < first + width + 2
            // 两边一共 24 列，从右往左一颗颗灭。
            let side = column < first ? column : column - width - 4
            for row in 0..<5 {
                let at = CGPoint(x: size.width / 2 + Double(column - 22) * 5.7, y: 13 + Double(row) * 5.3)
                if digits.contains(SIMD2(column - first, row)) {
                    CanvasLight.dot(canvas, at, 2, tint.color(white: 0.5, frame.isOver ? 0.35 + 0.65 * frame.pulse : 1))
                } else if isMiddle {
                    CanvasLight.dot(canvas, at, 0.7, .white.opacity(0.1))
                } else {
                    // 同一列里也一颗颗灭，变化才看得出来。
                    let left = frame.fraction * 24 * 5 - Double(side * 5 + row)
                    let on = frame.isOver ? frame.pulse : min(max(left, 0), 1)
                    CanvasLight.dot(
                        canvas, at, 0.8 + 0.7 * on, on > 0.02 ? tint.color(white: 0, 0.15 + 0.4 * on) : .white.opacity(0.13))
                }
            }
        }
    }

    // MARK: 沙漏

    private struct Sand {
        let x, y, radius, light: Double
    }

    private static let grains: [Sand] = {
        var seed: UInt64 = 7
        func next() -> Double {
            seed = seed * 16807 % 2_147_483_647
            return Double(seed) / 2_147_483_647
        }
        return (0..<900).map { _ in
            Sand(x: (next() + next() + next()) / 1.5 - 1, y: next(), radius: 0.5 + next() * 0.6, light: 0.45 + next() * 0.55)
        }
    }()

    /// 沙堆现在多高、多宽。
    static func pile(_ elapsed: Double) -> (height: Double, spread: Double) {
        let grown = min(max(elapsed, 0), 1).squareRoot()
        return (44 * grown, 30 + 88 * grown)
    }

    private func sand(_ canvas: GraphicsContext) {
        let pile = Self.pile(1 - frame.fraction)
        let glow = frame.isOver ? 0.4 + 0.6 * frame.pulse : 1
        for grain in Self.grains {
            let (x, y) = (grain.x * 118, grain.y * 44)
            guard y <= pile.height * exp(-x * x / (pile.spread * pile.spread * 0.32)) else { continue }
            CanvasLight.dot(
                canvas, CGPoint(x: size.width / 2 + x, y: size.height - 6 - y), grain.radius,
                Self.warm.color(white: 0.1 + 0.3 * y / 44, grain.light * glow))
        }
        text(canvas, frame.isOver ? "时间到" : frame.clock, CGPoint(x: size.width / 2 - 126, y: 15), 12.5, .medium, .leading, 0.85)
    }

    // MARK: 月亮

    /// 圆里撒的细点。每粒都尽量离别的远一点，铺得匀又不成纹路。
    private static let moonGrains: [SIMD2<Double>] = {
        var seed: UInt64 = 11
        func next() -> Double {
            seed = seed * 16807 % 2_147_483_647
            return Double(seed) / 2_147_483_647 * 2 - 1
        }
        var points: [SIMD2<Double>] = []
        while points.count < 300 {
            var best = SIMD2<Double>.zero, bestGap = -1.0, tries = 0
            while tries < 8 {
                let point = SIMD2(next(), next())
                guard (point * point).sum() <= 1 else { continue }
                tries += 1
                let gap = points.map { (($0 - point) * ($0 - point)).sum() }.min() ?? .infinity
                if gap > bestGap { (best, bestGap) = (point, gap) }
            }
            points.append(best)
        }
        return points
    }()

    /// 跟平时那个月亮一样，用细点拼成；从圆慢慢缺到没有。
    private func moon(_ canvas: GraphicsContext) {
        let radius = 8.0
        let edge = frame.isOver ? 1 : 2 * frame.fraction - 1
        let glow = frame.isOver ? 0.25 + 0.75 * frame.pulse : 1
        for (index, grain) in Self.moonGrains.enumerated() {
            let isLit = grain.x <= edge * (1 - grain.y * grain.y).squareRoot()
            let shade = 0.5 + 0.5 * sin(Double(index) * 3.7)
            CanvasLight.dot(
                canvas, CGPoint(x: size.width / 2 + grain.x * radius, y: size.height / 2 + grain.y * radius), 0.6,
                isLit ? Color(red: 1, green: 0.8 + 0.12 * shade, blue: 0.5 + 0.24 * shade).opacity((0.82 + 0.18 * shade) * glow)
                    : .white.opacity(0.12))
        }
    }

    // MARK: 刻度

    private func ticks(_ canvas: GraphicsContext) {
        text(canvas, frame.isOver ? "时间到" : frame.clock, CGPoint(x: size.width / 2, y: 14), 15, .semibold, .center, 0.96)
        CountdownRuler.draw(
            canvas, size: size, y: 36, position: frame.remaining / 60, range: 0...Int((frame.total / 60).rounded(.up)),
            spacing: 9, tint: tint, glow: frame.isOver ? 0.3 + 0.5 * frame.pulse : 0.35)
    }

    private func text(
        _ canvas: GraphicsContext, _ string: String, _ point: CGPoint, _ size: Double, _ weight: Font.Weight, _ anchor: UnitPoint,
        _ opacity: Double
    ) {
        canvas.draw(
            Text(verbatim: string).font(.system(size: size, weight: weight)).monospacedDigit()
                .foregroundColor(.white.opacity(opacity)),
            at: point, anchor: anchor)
    }
}

enum CountdownRuler {
    static func draw(
        _ canvas: GraphicsContext, size: CGSize, y: Double, position: Double, range: ClosedRange<Int>, spacing: Double,
        tint: RGB, glow: Double
    ) {
        let (center, reach) = (size.width / 2, 120.0)
        for minute in range {
            let x = (Double(minute) - position) * spacing
            guard abs(x) < reach else { continue }
            let near = exp(-x * x / 320)
            let height = (minute % 5 == 0 ? 8 : 4.5) + near * 4
            var layer = canvas
            layer.opacity = 1 - pow(abs(x) / reach, 2)
            layer.fill(
                Path(roundedRect: CGRect(x: center + x - 0.7, y: y - height / 2, width: 1.4, height: height), cornerRadius: 0.7),
                with: .color(x <= 0.5 ? tint.color(white: near * 0.4, 0.55 + 0.45 * near) : .white.opacity(0.25 + 0.2 * near)))
        }
        CanvasLight.glow(canvas, CGPoint(x: center, y: y), 14, tint, glow)
        canvas.fill(
            Path(roundedRect: CGRect(x: center - 1, y: y - 9, width: 2, height: 18), cornerRadius: 1), with: .color(.white))
    }
}

// MARK: - 选时间那一页

/// 刻度尺上能停的时间：短的一分钟一格，长的五分钟一格，25 分钟滑几下就到。
enum CountdownDial {
    static let minutes = Array(1...10) + [12, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 75, 90]
    static let major: Set<Int> = [1, 5, 10, 15, 30, 45, 60, 90]
    static let spacing = 17.0

    /// 离这个时间最近的一格。
    static func index(of value: Int) -> Int {
        minutes.indices.min { abs(minutes[$0] - value) < abs(minutes[$1] - value) } ?? 0
    }

    /// 走着的时候，剩余时间落在尺子的哪里。
    static func position(of value: Double) -> Double {
        guard value > Double(minutes[0]) else { return value - Double(minutes[0]) }
        guard let next = minutes.firstIndex(where: { Double($0) >= value }) else { return Double(minutes.count - 1) }
        let (low, high) = (Double(minutes[next - 1]), Double(minutes[next]))
        return Double(next - 1) + (value - low) / (high - low)
    }
}

/// 这一页开着的时候借用的几个键。登记成临时热键，不抢正在打字的窗口，收起就还回去。
enum CountdownKey: CaseIterable {
    case shorter, longer, confirm, close

    var shortcuts: [KeyboardShortcuts.Shortcut] {
        switch self {
        case .shorter: [.init(.leftArrow)]
        case .longer: [.init(.rightArrow)]
        case .confirm: [.init(.return), .init(.keypadEnter)]
        case .close: [.init(.escape)]
        }
    }

    enum Mode { case none, picking, running, paused, done }

    /// 走着的时候不收回车，免得看一眼时间、接着打字就误按。暂停用全局的那个快捷键。
    static func active(in mode: Mode) -> [CountdownKey] {
        switch mode {
        case .none: []
        case .picking, .paused: allCases
        case .running: [.close]
        case .done: [.confirm, .close]
        }
    }
}

extension BoringViewModel {
    /// 快捷键：没开就打开倒计时，正开着就收起。
    @MainActor
    func toggleCountdown() {
        guard !coordinator.firstLaunch else { return }
        if notchState == .closed {
            coordinator.currentView = .countdown
            _ = open()
        } else if coordinator.currentView == .countdown {
            close()
        } else {
            withAnimation(.smooth(duration: 0.3)) { coordinator.currentView = .countdown }
        }
    }
}

struct CountdownPage: View {
    let inFullscreen: Bool
    @EnvironmentObject private var vm: BoringViewModel
    @ObservedObject var model = CountdownModel.shared
    @Default(.countdownPageStyle) private var style
    /// 和日期滚轮同一套手感：先拽着，过了才跳到下一格，跳一格震一下。
    @StateObject private var dial = DayDetentModel(range: 0...(CountdownDial.minutes.count - 1), distance: 22)
    @State private var bump = 0.0
    @State private var dragged: CGFloat = 0
    /// 0 是在选时间，1 是已经开始。
    @State private var started = 0.0
    /// 开始时从中间往两边扫开的亮光。
    @State private var wave = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var minutes: Int { CountdownDial.minutes[dial.index] }
    private var canPick: Bool { model.phase == .off || model.isPaused }

    var body: some View {
        face
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay { if canPick { DialScroll(dial: dial) } }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        guard canPick else { return }
                        dial.scroll(by: drag.translation.width - dragged)
                        dragged = drag.translation.width
                    }
                    .onEnded { _ in
                        dragged = 0
                        dial.settle()
                    })
            // 点一下数字，跟按快捷键一样。
            .overlay {
                Color.clear
                    .frame(width: 170, height: 76)
                    .contentShape(Rectangle())
                    .onTapGesture { confirm() }
                    .offset(y: 14)
            }
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "倒计时"))
            .accessibilityValue(Text(verbatim: model.phase == .off ? "\(minutes) 分钟" : model.isPaused ? "已暂停" : "正在走"))
            .accessibilityAdjustableAction { if canPick { dial.step(by: $0 == .increment ? 1 : -1) } }
            .accessibilityAction { confirm() }
            .onAppear {
                dial.jump(to: CountdownDial.index(of: Defaults[.countdownMinutes]), animated: false)
                dial.onStep = {
                    // 暂停时再选时间，原来那个就不要了。
                    if model.isPaused { model.stop() }
                    guard Defaults[.dayPickerHaptics] else { return }
                    Task { await XPCHelperClient.shared.performTrackpadTick() }
                }
                if model.phase != .off { (started, wave) = (1, 1) }
            }
            .onChange(of: dial.index) { _, _ in
                bump = 1
                withAnimation(.easeOut(duration: 0.28)) { bump = 0 }
            }
            .onChange(of: model.phase == .off) { _, isOff in
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { started = isOff ? 0 : 1 }
                wave = 0
                if !isOff { withAnimation(reduceMotion ? nil : .linear(duration: 1)) { wave = 1 } }
            }
            .task(id: keyMode) { await listen(to: CountdownKey.active(in: keyMode)) }
            .task(id: Activity(mode: keyMode, index: dial.index, pull: dial.pull)) { await closeWhenIdle() }
    }

    @ViewBuilder
    private var face: some View {
        switch model.phase {
        case .off:
            face(position: Double(dial.index) - Double(dial.pull) / CountdownDial.spacing)
        case .paused:
            CountdownBreath(phase: model.phase) { face(frame: CountdownFrame(phase: model.phase, now: .now), note: "已暂停", glow: $0) }
        case .running(let start, let end):
            TimelineView(.periodic(from: start, by: 1)) { context in
                face(
                    frame: CountdownFrame(phase: model.phase, now: context.date),
                    note: "到 " + end.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Self.clock)))
            }
        case .done:
            face(frame: CountdownFrame(total: 1, remaining: 0), note: "")
        }
    }

    /// 固定用 24 小时制。
    private static let clock = Locale(identifier: "en_GB")

    private func face(frame: CountdownFrame, note: String, glow: Double = 1) -> CountdownFace {
        face(
            position: CountdownDial.position(of: frame.remaining / 60), clock: frame.isOver ? "时间到" : frame.clock, note: note,
            tint: frame.isWarm ? CountdownPainter.warm : CountdownPainter.cool, glow: glow)
    }

    private func face(
        position: Double, clock: String = "", note: String = "", tint: RGB = CountdownPainter.cool, glow: Double = 1
    ) -> CountdownFace {
        CountdownFace(
            style: style, minutes: minutes, clock: clock, note: note, tint: tint, glow: glow, position: position, bump: bump,
            started: started, wave: wave)
    }

    private struct Activity: Equatable {
        var mode: CountdownKey.Mode
        var index: Int
        var pull: CGFloat
    }

    private var keyMode: CountdownKey.Mode {
        guard vm.notchState == .open else { return .none }
        switch model.phase {
        case .off: return .picking
        case .running: return .running
        case .paused: return .paused
        case .done: return .done
        }
    }

    private func listen(to keys: [CountdownKey]) async {
        // 跑测试时不占用这台电脑的真键盘。
        guard !keys.isEmpty, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // 点了别的地方，就是不用了。
        let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in vm.close() }
        }
        defer { if let clicks { NSEvent.removeMonitor(clicks) } }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                for shortcut in key.shortcuts {
                    group.addTask { @MainActor in
                        if key == .shorter || key == .longer {
                            for await _ in KeyboardShortcuts.repeatingKeyDownEvents(for: shortcut) { press(key) }
                        } else {
                            for await _ in KeyboardShortcuts.events(.keyDown, for: shortcut) { press(key) }
                        }
                    }
                }
            }
        }
    }

    private func press(_ key: CountdownKey) {
        switch key {
        case .shorter: dial.step(by: -1)
        case .longer: dial.step(by: 1)
        case .close: vm.close()
        case .confirm:
            // 看清“到几点”再收起。
            let pause = model.isDone ? 0.3 : 1.6
            confirm()
            Task {
                try? await Task.sleep(for: .seconds(pause))
                guard vm.notchState == .open, vm.coordinator.currentView == .countdown, !vm.isPointerInside else { return }
                vm.close()
            }
        }
    }

    private func confirm() {
        if model.phase == .off { model.start(minutes: minutes, inFullscreen: inFullscreen) } else { model.togglePause() }
    }

    /// 鼠标没在上面、也没按键，就收起，把键还回去。
    private func closeWhenIdle() async {
        guard keyMode != .none else { return }
        repeat {
            try? await Task.sleep(for: .seconds(keyMode == .running ? 3.0 : 8.0))
            guard !Task.isCancelled else { return }
        } while vm.isPointerInside
        vm.close()
    }
}

/// 两指左右滑、鼠标滚轮。上下滑不管，留给收起刘海。
private struct DialScroll: NSViewRepresentable {
    let dial: DayDetentModel

    func makeNSView(context: Context) -> ScrollView { ScrollView(dial: dial) }
    func updateNSView(_ view: ScrollView, context: Context) {}
    static func dismantleNSView(_ view: ScrollView, coordinator: ()) { view.removeMonitor() }

    final class ScrollView: NSView {
        private let dial: DayDetentModel
        private var monitor: Any?
        /// 一次滑动只认一个方向。
        private var isHorizontal: Bool?

        init(dial: DayDetentModel) {
            self.dial = dial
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
                      // 尺子上下多留一点，不用对得很准。
                      bounds.insetBy(dx: 0, dy: -60).contains(convert(event.locationInWindow, from: nil)) else { return event }
                return handle(event) ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            let (dx, dy) = (event.scrollingDeltaX, event.scrollingDeltaY)
            guard event.hasPreciseScrollingDeltas else {
                let delta = dy != 0 ? dy : -dx
                if delta != 0 { dial.step(by: delta > 0 ? 1 : -1) }
                return true
            }
            if event.phase == .began || event.phase == .mayBegin { isHorizontal = nil }
            if isHorizontal == nil, dx != 0 || dy != 0 { isHorizontal = abs(dx) >= abs(dy) }
            guard isHorizontal ?? true else { return false }
            // 松手后的惯性减半，轻轻一甩多走几格，然后稳稳停住。
            if dx != 0 { dial.scroll(by: dx * (event.momentumPhase.isEmpty ? 1 : 0.5)) }
            let ended: NSEvent.Phase = [.ended, .cancelled]
            if !event.phase.isDisjoint(with: ended) || !event.momentumPhase.isDisjoint(with: ended) { dial.settle() }
            return true
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// 描边最后十秒的数字，和「时间到」。
struct CountdownEndingText: View {
    let phase: CountdownModel.Phase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let frame = CountdownFrame(phase: phase, now: context.date)
            Text(verbatim: frame.isOver ? "时间到" : "\(frame.seconds)")
                .font(.system(size: frame.isOver ? 15 : 20, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.96))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 设置

/// 快捷键打开的那一页选哪种样子。
struct CountdownPagePicker: View {
    @Default(.countdownPageStyle) private var selection

    var body: some View {
        HStack(spacing: 8) {
            ForEach(CountdownPageStyle.allCases) { style in
                Button { selection = style } label: {
                    VStack(spacing: 6) {
                        CountdownFace(style: style, position: Double(CountdownDial.index(of: 25)))
                            .frame(width: 420, height: CountdownFace.height)
                            .scaleEffect(0.34)
                            .frame(width: 143, height: 50)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(
                                        selection == style ? Color.effectiveAccent : .white.opacity(0.08),
                                        lineWidth: selection == style ? 2 : 1)
                            }
                        Text(verbatim: style.name).font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: style.name))
                .accessibilityAddTraits(selection == style ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

struct CountdownStylePicker: View {
    @Default(.countdownStyle) private var selection

    /// 预览停在还剩六成的地方。
    private static let sample = CountdownFrame(total: 1500, remaining: 900)

    var body: some View {
        VStack(spacing: 6) {
            ForEach(CountdownStyle.allCases) { style in
                Button { selection = style } label: { row(style) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: style.name))
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ style: CountdownStyle) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: style.name)
                .foregroundStyle(.white)
                .frame(width: 34, alignment: .leading)
            Canvas { canvas, size in
                CountdownPainter(frame: Self.sample, size: size).draw(style, corners: (6, 14), in: canvas)
            }
            .frame(width: 261, height: style == .rim ? 38 : max(style.height(isEnding: false), 26))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .frame(height: style == .rim || style == .moon ? 46 : 62)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selection == style ? Color.effectiveAccent : .white.opacity(0.08), lineWidth: selection == style ? 2 : 1)
        }
        .contentShape(Rectangle())
    }
}
