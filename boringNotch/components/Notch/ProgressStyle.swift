//
//  ProgressStyle.swift
//  boringNotch
//
//  播放界面进度条的几种样子，在设置的「媒体」里选。颜色都跟着封面走。
//

import AppKit
import Defaults
import SwiftUI

enum ProgressStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case star, streak, moon, string, ink, ticks, plain

    var id: Self { self }

    var name: String {
        switch self {
        case .star: "恒星"
        case .streak: "流光"
        case .moon: "月相"
        case .string: "琴弦"
        case .ink: "墨迹"
        case .ticks: "刻度"
        case .plain: "简洁"
        }
    }
}

extension Defaults.Keys {
    static let progressStyle = Key<ProgressStyle>("progressStyle", default: .star)
    /// 网页视频的进度条左右贯穿、画面更空，所以单独选，默认用原来的线。
    static let videoProgressStyle = Key<ProgressStyle>("videoProgressStyle", default: .plain)
}

/// 画一帧要用到的全部信息。
struct ProgressInput: Equatable {
    var progress: Double
    var isPlaying: Bool
    var isDragging: Bool
    var tint: RGB
    /// 换歌时会变，用来触发过场，也决定墨迹的笔触。
    var track: String
}

/// 0～1 的颜色分量，方便混色。
typealias RGB = SIMD3<Double>

extension RGB {
    init(_ color: Color) {
        let converted = NSColor(color).usingColorSpace(.sRGB)
        let value = converted.map { RGB(Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)) }
        // 全黑的封面提亮时会除以零，这时用浅灰。
        if let value, value.x.isFinite, value.y.isFinite, value.z.isFinite, value.max() > 0.05 {
            self = value
        } else {
            self = RGB(repeating: 0.85)
        }
    }

    /// 封面颜色在黑底上要看得清：先整体提亮，到顶了再掺白，色相不变。
    static func readable(_ color: NSColor) -> RGB {
        var value = RGB(Color(nsColor: color))
        func luminance(_ value: RGB) -> Double { (value * RGB(0.2126, 0.7152, 0.0722)).sum() }
        let goal = 0.5
        value *= Swift.min(Swift.max(1, goal / luminance(value)), 1 / value.max())
        let now = luminance(value)
        return now < goal ? value.mixed(with: RGB(repeating: 1), (goal - now) / (1 - now)) : value
    }

    func mixed(with other: RGB, _ amount: Double) -> RGB { self + (other - self) * amount }

    /// 掺白之后的颜色。
    func color(white: Double = 0, _ opacity: Double = 1) -> Color {
        let value = mixed(with: RGB(repeating: 1), white)
        return Color(.sRGB, red: value.x, green: value.y, blue: value.z, opacity: opacity)
    }
}

/// 让进度、明暗、颜色都平滑过渡，并安排换歌的过场。
@MainActor
final class ProgressMotion {
    /// 恒星熄灭用的时间；连着切歌时只用短的。
    static let burstTime = 0.7
    static let fadeTime = 0.25
    /// 离上次换歌不到这么久就算连着切。
    static let quickGap: TimeInterval = 8

    private(set) var shown = 0.0
    private(set) var tint = RGB(repeating: 1)
    /// 1 是正在播放，0 是停住。
    private(set) var energy = 0.0
    /// 1 是正在拖动。
    private(set) var loose = 0.0
    /// 琴弦被拨动后的余震。
    private(set) var pluck = 0.0
    private(set) var opacity = 1.0
    private(set) var size = 1.0
    /// 恒星散开到哪一步，0～1；没在散开就是 nil。
    private(set) var burst: Double?
    private(set) var seed = 0.0
    private(set) var time = 0.0

    private var last: Date?
    private var track = ""
    private var changedAt = Date.distantPast
    private var leaving = 0.0
    private var leavingTime = 0.0
    private var isBurst = false

    func step(to date: Date, input: ProgressInput, style: ProgressStyle, reduceMotion: Bool) {
        time = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
        guard let last else {
            self.last = date
            (shown, tint, track) = (input.progress, input.tint, input.track)
            energy = input.isPlaying && !reduceMotion ? 1 : 0
            seed = Self.seed(for: input.track)
            return
        }
        let dt = min(max(date.timeIntervalSince(last), 0), 0.05)
        self.last = date

        if input.track != track {
            track = input.track
            if leaving <= 0 {
                let quick = date.timeIntervalSince(changedAt) < Self.quickGap
                isBurst = style == .star && !quick && !reduceMotion
                leavingTime = isBurst ? Self.burstTime : Self.fadeTime
                leaving = leavingTime
            }
            changedAt = date
        }
        let wasLeaving = leaving > 0
        if wasLeaving {
            leaving -= dt
            if leaving <= 0 {
                shown = input.progress
                seed = Self.seed(for: track)
                if isBurst { size = 0 }
                isBurst = false
            }
        }
        burst = isBurst ? 1 - max(leaving, 0) / leavingTime : nil
        size = isBurst ? max(size - dt * 3.4, 0) : min(size + dt * 1.7, 1)
        opacity += ((leaving > 0 && !isBurst ? 0 : 1) - opacity) * min(1, dt * 14)

        func ease(_ value: inout Double, _ target: Double, _ rate: Double) {
            value += (target - value) * min(1, dt * rate)
        }
        ease(&energy, input.isPlaying && !reduceMotion ? 1 : 0, 3)
        ease(&loose, input.isDragging && !reduceMotion ? 1 : 0, input.isDragging ? 10 : 4)
        tint = tint.mixed(with: input.tint, min(1, dt * 5))
        let before = shown
        if leaving <= 0 { ease(&shown, input.progress, input.isDragging ? 30 : 14) }
        pluck = min(pluck * exp(-dt * 2.6) + (input.isDragging && !reduceMotion ? abs(shown - before) * 5 : 0), 1)
    }

    /// 同一首歌每次都得到同一个数。
    static func seed(for track: String) -> Double {
        var hash: UInt32 = 2_166_136_261
        for byte in track.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Double(hash % 997)
    }
}

/// 只负责画，不处理拖动。
struct ProgressArt: View {
    /// 光会超出进度条两端和上下，多留的地方。
    static let margin = CGSize(width: 60, height: 19)

    let style: ProgressStyle
    let input: ProgressInput
    /// 设置里没选中的预览：摆好样子就停住，不一直画。
    var isStill = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = ProgressMotion()
    @State private var settled = false

    private struct Activity: Equatable {
        let input: ProgressInput
        let style: ProgressStyle
        let isStill: Bool
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: settled)) { context in
            Canvas { canvas, size in
                motion.step(to: context.date, input: input, style: style, reduceMotion: reduceMotion)
                canvas.translateBy(x: Self.margin.width, y: size.height / 2)
                canvas.opacity = motion.opacity
                ProgressPainter(motion: motion, width: size.width - Self.margin.width * 2).draw(style, in: &canvas)
            }
        }
        .padding(.horizontal, -Self.margin.width)
        .padding(.vertical, -Self.margin.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // 停住之后不再重画，省电。
        .task(id: input.isPlaying && !input.isDragging && !isStill ? nil : Activity(input: input, style: style, isStill: isStill)) {
            settled = false
            guard isStill || !input.isPlaying && !input.isDragging else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { settled = true }
        }
    }
}

@MainActor
struct ProgressPainter {
    let motion: ProgressMotion
    let width: Double

    private var x: Double { min(max(motion.shown, 0), 1) * width }
    private var tint: RGB { motion.tint }
    private var energy: Double { motion.energy }
    private var loose: Double { motion.loose }
    private var time: Double { motion.time }

    func draw(_ style: ProgressStyle, in canvas: inout GraphicsContext) {
        guard width > 1 else { return }
        switch style {
        case .star: star(&canvas)
        case .streak: streak(&canvas)
        case .moon: moon(&canvas)
        case .string: string(&canvas)
        case .ink: ink(&canvas)
        case .ticks: ticks(&canvas)
        case .plain: break
        }
    }

    // MARK: 恒星

    struct Grain {
        let place, y, radius, brightness, speed, phase, driftX, driftY: Double
    }

    private static let grains: [Grain] = {
        var generator = SplitMix(state: 26)
        func random() -> Double { generator.next() }
        func bell() -> Double { (random() + random() + random() - 1.5) / 1.5 }
        let count = 900
        return (0..<count).map { index in
            Grain(
                place: (Double(index) + random()) / Double(count), y: bell() * 3.3,
                radius: random() < 0.05 ? 1.1 + random() * 0.3 : 0.4 + random() * random() * 0.7,
                brightness: 0.45 + random() * 0.5, speed: 0.5 + random() * 1.1, phase: random() * 2 * .pi,
                driftX: bell(), driftY: bell())
        }
    }()

    /// 均匀抽出几粒，给别的地方也能用。
    static func grains(count: Int) -> [Grain] {
        (0..<count).map { grains[$0 * grains.count / count] }
    }

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }

    private func star(_ canvas: inout GraphicsContext) {
        let breath = 1 + 0.1 * sin(time * 1.5) * energy
        let light = motion.size * breath * (0.42 + 0.58 * energy) * (1 + loose * 0.35)
        let hot = tint.mixed(with: RGB(1, 0.965, 0.894), 0.78)

        glow(&canvas, radius: CGSize(width: 58, height: 17), white: 0, strength: 0.34 * light)
        glow(&canvas, radius: CGSize(width: 17, height: 15), white: 0.35, strength: 0.6 * light)

        // 前面的路，挨着恒星的一小段被照亮。
        let start = min(x + 9, width)
        if start < width {
            let near = 0.13 + 0.5 * min(light, 1.1)
            canvas.fill(
                Path(CGRect(x: start, y: -0.4, width: width - start, height: 0.8)),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: hot.color(near), location: 0),
                        .init(color: hot.color(0.13 + (near - 0.13) * 0.3), location: 0.35),
                        .init(color: .white.opacity(0.13), location: 1)
                    ]),
                    startPoint: CGPoint(x: start, y: 0), endPoint: CGPoint(x: start + 110, y: 0)))
        }

        // 走过的路是一条星河，越靠近恒星越亮。
        let count = min(Self.grains.count, Int(width * 1.7))
        let spread = motion.burst ?? 0
        for index in 0..<count {
            let grain = Self.grains[index * Self.grains.count / count]
            let home = grain.place * width
            let distance = x - home
            guard distance > 0 else { break }
            let lit = exp(-distance / 42) * min(light, 1.15)
            let stir = energy * (1 + loose * exp(-distance / 60) * 1.6)
            let shake = 1 + loose * exp(-distance / 60) * 1.6
            let opacity = min(distance / 5, 1) * (1 - spread)
                * min(1, grain.brightness * (0.5 + 0.5 * exp(-distance / 170)) + lit * 0.6)
            guard opacity > 0.01 else { continue }
            let px = home + sin(time * grain.speed + grain.phase) * 2.6 * stir + grain.driftX * spread * 16
            let py = grain.y * (0.42 + 0.58 * energy) * shake + grain.driftY * spread * 9
            dot(&canvas, px, min(max(py, -8), 8), grain.radius * (1 + lit * 0.2),
                tint.mixed(with: hot, min(lit, 1)).color(opacity))
        }

        let radius = 5.2 * (1 + loose * 0.18) * motion.size
        guard radius > 0.3 else { return }
        let warmth = 0.45 + 0.55 * energy
        let dim = 0.82 + 0.18 * energy
        canvas.fill(
            Path(ellipseIn: CGRect(x: x - radius, y: -radius, width: radius * 2, height: radius * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: (tint.mixed(with: RGB(1, 0.985, 0.95), 0.95 * warmth) * dim).color(), location: 0),
                    .init(color: (tint.mixed(with: RGB(1, 0.98, 0.93), 0.86 * warmth) * dim).color(), location: 0.6),
                    .init(color: (tint.mixed(with: RGB(1, 0.98, 0.93), 0.5 * warmth) * dim).color(), location: 1)
                ]),
                center: CGPoint(x: x, y: 0), startRadius: 0, endRadius: radius))
    }

    // MARK: 流光

    private func streak(_ canvas: inout GraphicsContext) {
        track(&canvas, from: x + 3)
        let half = 1.7 + loose * 0.8
        var shape = Path()
        shape.move(to: CGPoint(x: 0, y: -0.5))
        shape.addLine(to: CGPoint(x: x, y: -half))
        shape.addArc(center: CGPoint(x: x, y: 0), radius: half, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        shape.addLine(to: CGPoint(x: 0, y: 0.5))
        shape.closeSubpath()
        canvas.fill(shape, with: .linearGradient(
            Gradient(stops: [
                .init(color: tint.color(0.16), location: 0), .init(color: tint.color(0.6), location: 0.6),
                .init(color: tint.color(white: 0.55), location: 1)
            ]),
            startPoint: .zero, endPoint: CGPoint(x: max(x, 1), y: 0)))
        let shine = ((time * 0.16).truncatingRemainder(dividingBy: 1.3) - 0.15) * x
        canvas.fill(shape, with: .linearGradient(
            Gradient(colors: [tint.color(white: 0.7, 0), tint.color(white: 0.7, 0.75 * energy), tint.color(white: 0.7, 0)]),
            startPoint: CGPoint(x: shine - 46, y: 0), endPoint: CGPoint(x: shine + 46, y: 0)))
        glow(&canvas, radius: CGSize(width: 20 + loose * 16, height: 7 + loose * 3), white: 0.5, strength: 0.3 + 0.5 * energy)
    }

    // MARK: 月相

    /// 从月牙到满月，`phase` 是照亮的比例。
    static func moonShape(phase: Double, radius: Double) -> Path {
        var path = Path()
        let steps = 24
        let inner = 1 - 2 * phase
        for step in 0...steps {
            let angle = (Double(step) / Double(steps) - 0.5) * .pi
            let point = CGPoint(x: radius * cos(angle), y: radius * sin(angle))
            step == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        for step in 0...steps {
            let angle = (0.5 - Double(step) / Double(steps)) * .pi
            path.addLine(to: CGPoint(x: inner * radius * cos(angle), y: radius * sin(angle)))
        }
        path.closeSubpath()
        return path
    }

    private func moon(_ canvas: inout GraphicsContext) {
        let radius = 6.6 + loose * 0.8
        line(&canvas, from: 0, to: x - radius - 4, height: 1.6, tint.color(0.5 + 0.35 * energy))
        track(&canvas, from: x + radius + 4)
        dot(&canvas, x, 0, radius, Color(white: 0.18))
        let lit = Self.moonShape(phase: 0.12 + 0.88 * min(max(motion.shown, 0), 1), radius: radius)
        canvas.fill(lit.offsetBy(dx: x, dy: 0), with: .color(tint.color(white: 0.62, 0.55 + 0.45 * energy)))
    }

    // MARK: 琴弦

    private func string(_ canvas: inout GraphicsContext) {
        track(&canvas, from: x)
        let (swing, pluck) = (2.5 * energy + 5 * motion.pluck, motion.pluck)
        var path = Path()
        path.move(to: .zero)
        for at in stride(from: 1.5, to: x, by: 1.5) {
            let ends = min(1, at / 36) * min(1, (x - at) / 36)
            let slow = sin(at * 0.105 - time * 2.6) * 0.7 + sin(at * 0.047 + time * 1.7) * 0.45
            let fast = pluck * sin(at * 0.3) * sin(time * 38) * 0.6
            // 压在 9 点以内，波峰仍是圆的。
            path.addLine(to: CGPoint(x: at, y: 9 * tanh(swing * ends * (slow + fast) / 9)))
        }
        path.addLine(to: CGPoint(x: x, y: 0))
        canvas.stroke(path, with: .color(tint.color(white: 0.12, 0.95)), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        dot(&canvas, x, 0, 3 + loose, tint.color(white: 0.6))
    }

    // MARK: 墨迹

    private func hash(_ value: Double) -> Double {
        let mixed = sin(value * 127.1 + motion.seed * 311.7) * 43_758.5453
        return mixed - mixed.rounded(.down)
    }

    private func noise(_ value: Double) -> Double {
        let floor = value.rounded(.down)
        let part = value - floor
        let eased = part * part * (3 - 2 * part)
        return hash(floor) + (hash(floor + 1) - hash(floor)) * eased
    }

    private func ink(_ canvas: inout GraphicsContext) {
        track(&canvas, from: x + 4)
        let tip = min(x, 9)
        func edge(_ at: Double, _ shift: Double) -> Double {
            let taper = min(1, (at + 3) / 16)
            let left = x - at
            let round = left < tip && tip > 0 ? sqrt(max(0, 1 - pow(1 - left / tip, 2))) : 1
            return (1.3 + noise(at * 0.022 + shift) * 2.1 + noise(at * 0.22 + shift * 2) * 0.4)
                * taper * round * (1 + loose * 0.35 * exp(-left / 20))
        }
        let points = Array(stride(from: 0, to: x, by: 1.5)) + [x]
        var path = Path()
        path.move(to: CGPoint(x: 0, y: -edge(0, 0)))
        for at in points { path.addLine(to: CGPoint(x: at, y: -edge(at, 0))) }
        for at in points.reversed() { path.addLine(to: CGPoint(x: at, y: edge(at, 40))) }
        path.closeSubpath()
        canvas.fill(path, with: .color(tint.color(white: 0.08, 0.82 + 0.12 * energy)))
        // 几道干笔留下的空隙。
        for index in 0..<Int(width / 24) {
            let key = Double(index)
            let (start, length) = (hash(key + 300) * width, 10 + hash(key + 500) * 34)
            guard start + length < x - 10 else { continue }
            let y = (hash(key + 700) - 0.5) * 6
            canvas.fill(
                Path(ellipseIn: CGRect(x: start, y: y - 0.32, width: length, height: 0.64)),
                with: .color(.black.opacity(0.35 + hash(key + 900) * 0.4)))
        }
    }

    // MARK: 刻度

    private func ticks(_ canvas: inout GraphicsContext) {
        let count = max(Int(width / 5), 1)
        let gap = width / Double(count)
        let current = Int((x / gap).rounded())
        for index in 0...count {
            let at = Double(index) * gap
            let distance = at - x
            let near = exp(-distance * distance / (2 * pow(13 + loose * 7, 2)))
            let ripple = distance < 0 ? energy * sin(time * 2.4 + Double(index) * 0.55) * 0.7 : 0
            let height = 4 + (index % 10 == 0 ? 2.5 : 0) + near * (7.5 + loose * 2) + ripple
            let color: Color = if index == current {
                .white
            } else if distance < 0 {
                tint.color(white: near * 0.5, 0.62 + 0.38 * near)
            } else {
                .white.opacity(0.2 + 0.25 * near)
            }
            canvas.fill(
                Path(roundedRect: CGRect(x: at - 0.65, y: -height / 2, width: 1.3, height: height), cornerRadius: 0.65),
                with: .color(color))
        }
    }

    // MARK: 共用

    private func track(_ canvas: inout GraphicsContext, from start: Double) {
        line(&canvas, from: start, to: width, height: 1, .white.opacity(0.17))
    }

    private func line(_ canvas: inout GraphicsContext, from start: Double, to end: Double, height: Double, _ color: Color) {
        guard end > start else { return }
        canvas.fill(
            Path(roundedRect: CGRect(x: start, y: -height / 2, width: end - start, height: height), cornerRadius: height / 2),
            with: .color(color))
    }

    private func dot(_ canvas: inout GraphicsContext, _ x: Double, _ y: Double, _ radius: Double, _ color: Color) {
        canvas.fill(
            Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
    }

    private func glow(_ canvas: inout GraphicsContext, radius: CGSize, white: Double, strength: Double) {
        guard strength > 0.004 else { return }
        var layer = canvas
        layer.translateBy(x: x, y: 0)
        layer.scaleBy(x: radius.width / radius.height, y: 1)
        let stops = [(0, 1), (0.25, 0.62), (0.5, 0.24), (0.75, 0.06), (1, 0)].map {
            Gradient.Stop(color: tint.color(white: white, $0.1 * strength), location: $0.0)
        }
        layer.fill(
            Path(ellipseIn: CGRect(x: -radius.height, y: -radius.height, width: radius.height * 2, height: radius.height * 2)),
            with: .radialGradient(Gradient(stops: stops), center: .zero, startRadius: 0, endRadius: radius.height))
    }
}

/// 设置里的选择：每种样子都是真的在动的一条，点一下就换。
struct ProgressStylePicker: View {
    @Default(.progressStyle) private var musicStyle
    @Default(.videoProgressStyle) private var videoStyle
    @State var showsVideo = false
    @ObservedObject private var musicManager = MusicManager.shared

    private var selection: ProgressStyle { showsVideo ? videoStyle : musicStyle }

    private func select(_ style: ProgressStyle) {
        if showsVideo { videoStyle = style } else { musicStyle = style }
    }

    private var tint: Color {
        // 没放歌时用一个暖色示意。
        musicManager.songDuration > 0
            ? RGB.readable(musicManager.avgColor).color()
            : Color(red: 0.94, green: 0.6, blue: 0.48)
    }

    var body: some View {
        VStack(spacing: 6) {
            Picker(selection: $showsVideo) {
                Text(verbatim: "听歌").tag(false)
                Text(verbatim: "看视频").tag(true)
            } label: {
                Text(verbatim: "进度条")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.bottom, 4)
            ForEach(ProgressStyle.allCases) { style in
                Button { select(style) } label: { row(style) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: style.name))
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ style: ProgressStyle) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: style.name)
                .foregroundStyle(.white)
                .frame(width: 34, alignment: .leading)
            Group {
                if style == .plain {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.gray.opacity(0.3))
                            Capsule().fill(tint).frame(width: geo.size.width * 0.58)
                        }
                    }
                    .frame(height: 5)
                } else {
                    ProgressArt(
                        style: style,
                        input: ProgressInput(
                            progress: 0.58, isPlaying: true, isDragging: false, tint: RGB(tint), track: "预览"),
                        isStill: selection != style)
                }
            }
            .frame(height: 10)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selection == style ? Color.effectiveAccent : .white.opacity(0.08), lineWidth: selection == style ? 2 : 1)
        }
        .contentShape(Rectangle())
    }
}
