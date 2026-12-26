//
//  LevelStyle.swift
//  boringNotch
//
//  调音量和亮度时刘海上的提示。音量画成声波，亮度画成光，在设置里各选各的。
//

import Defaults
import SwiftUI

enum LevelStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case dots, rim, bar, ticks, plain

    var id: Self { self }

    var name: String {
        switch self {
        case .dots: "点阵"
        case .rim: "描边"
        case .bar: "长条"
        case .ticks: "刻度"
        case .plain: "简洁"
        }
    }

    /// 图案本身的大小；设置里按这个画，刘海上再放大。
    var artSize: CGSize {
        switch self {
        case .dots: CGSize(width: 178, height: 34)
        case .rim: CGSize(width: 212, height: 36)
        case .bar: CGSize(width: 232, height: 28)
        case .ticks, .plain: CGSize(width: 200, height: 37)
        }
    }

    /// 刘海上放大多少。
    var scale: CGFloat {
        switch self {
        case .dots, .rim: 1.25
        case .bar: 1.12
        case .ticks, .plain: 1.2
        }
    }

    /// 刘海下面那一行的大小，两边的留白另算。
    /// 至少比平时宽一截，提示出来时刘海会往两边长。
    func size(notchWidth: CGFloat) -> CGSize {
        let width = notchWidth + 76
        guard self != .rim else { return CGSize(width: width, height: 11) }
        return CGSize(width: max(width, artSize.width * scale), height: artSize.height * scale)
    }
}

extension Defaults.Keys {
    static let volumeLevelStyle = Key<LevelStyle>("volumeLevelStyle", default: .dots)
    static let brightnessLevelStyle = Key<LevelStyle>("brightnessLevelStyle", default: .dots)
}

enum LevelKind {
    case volume, brightness

    init?(_ type: SneakContentType) {
        switch type {
        case .volume: self = .volume
        case .brightness, .backlight: self = .brightness
        default: return nil
        }
    }

    var style: LevelStyle { Defaults[self == .volume ? .volumeLevelStyle : .brightnessLevelStyle] }
    var name: String { self == .volume ? "音量" : "亮度" }
}

/// 数值平滑过渡；每按一下键轻轻跳一下。
@MainActor
final class LevelMotion {
    private(set) var shown = 0.0
    private(set) var kick = 0.0
    private(set) var time = 0.0
    private var target = 0.0
    private var last: Date?

    func step(to date: Date, value: Double, reduceMotion: Bool) {
        let value = min(max(value, 0), 1)
        guard let last else {
            self.last = date
            (shown, target) = (value, value)
            kick = reduceMotion ? 0 : 1
            return
        }
        let dt = min(max(date.timeIntervalSince(last), 0), 0.05)
        self.last = date
        if value != target {
            target = value
            kick = reduceMotion ? 0 : 1
        }
        if !reduceMotion { time += dt }
        shown += (target - shown) * min(1, dt * 13)
        kick *= exp(-dt * 5)
    }
}

/// 描边沿着刘海走一圈，其余几种画在刘海下面。
struct LevelArt: View {
    let style: LevelStyle
    let kind: LevelKind
    let value: Double
    /// 描边用：刘海上下两种圆角。
    var corners: (top: CGFloat, bottom: CGFloat) = (6, 14)
    var scale: CGFloat = 1
    /// 设置里没选中的预览：摆好样子就停住，不一直画。
    var isStill = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = LevelMotion()
    @State private var settled = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: settled)) { context in
            Canvas { canvas, size in
                motion.step(to: context.date, value: value, reduceMotion: reduceMotion)
                canvas.scaleBy(x: scale, y: scale)
                LevelPainter(
                    motion: motion, kind: kind, isMuted: kind == .volume && value <= 0,
                    size: CGSize(width: size.width / scale, height: size.height / scale)
                )
                .draw(style, corners: (corners.top / scale, corners.bottom / scale), in: &canvas)
            }
        }
        .allowsHitTesting(false)
        .task(id: isStill) {
            settled = false
            guard isStill else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { settled = true }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: kind.name))
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }
}

@MainActor
struct LevelPainter {
    let motion: LevelMotion
    let kind: LevelKind
    let isMuted: Bool
    let size: CGSize

    private static let cool = RGB(0.69, 0.8, 1)
    private static let warm = RGB(1, 0.77, 0.41)

    /// 太阳的颜色：暗的时候是余烬，亮的时候发白。
    static func heat(_ value: Double) -> RGB { RGB(0.84, 0.44, 0.2).mixed(with: RGB(1, 0.965, 0.87), value) }

    private var value: Double { isMuted ? 0 : motion.shown }
    private var time: Double { motion.time }
    private var kick: Double { motion.kick }
    private var tint: RGB { kind == .volume ? Self.cool : Self.warm }

    func draw(_ style: LevelStyle, corners: (top: CGFloat, bottom: CGFloat), in canvas: inout GraphicsContext) {
        switch style {
        case .dots: dots(canvas)
        case .rim: rim(canvas, corners)
        case .bar: bar(canvas)
        case .ticks: ticks(canvas)
        case .plain: break
        }
    }

    // MARK: 点阵

    private func dots(_ canvas: GraphicsContext) {
        let (columns, rows) = (30, 5)
        let gap = CGSize(width: (size.width - 6) / Double(columns - 1), height: 5.4)
        let top = (size.height - gap.height * Double(rows - 1)) / 2
        for column in 0..<columns {
            let (i, place) = (Double(column), Double(column) / Double(columns - 1))
            let swing = (0.5 + 0.5 * sin(i * 0.9 + time * 3) * sin(i * 0.37 - time * 1.9))
                * (0.45 + 0.75 * value) * (1 + kick * 0.4) * 2.6
            for row in 0..<rows {
                let distance = abs(Double(row) - 2)
                let at = CGPoint(x: 3 + i * gap.width, y: top + Double(row) * gap.height)
                if kind == .volume {
                    let lit = distance <= swing ? clamp((value - place) * Double(columns) + 0.6) : 0
                    let on = isMuted ? 0 : lit
                    dot(canvas, at, 0.8 + 0.9 * on,
                        on > 0 ? tint.color(white: 0.35) : .white.opacity(distance == 0 ? 0.3 : 0.13))
                } else {
                    let flicker = 0.86 + 0.14 * sin(time * 2 + i * 1.3 + Double(row) * 2)
                    let on = clamp((value * 1.12 - place) * 4 + 0.1) * (1 - distance * 0.17 * (1 - value)) * flicker
                    dot(canvas, at, 0.8 + 1.25 * on,
                        on > 0.04 ? Self.heat(value).color(white: 0.25 * on, 0.2 + 0.8 * on) : .white.opacity(0.13))
                }
            }
        }
    }

    // MARK: 描边

    /// 沿着刘海内侧从左上走到右上。
    nonisolated static func rimPath(in size: CGSize, corners: (top: CGFloat, bottom: CGFloat)) -> Path {
        let inset = 3.5
        let (left, right, bottom) = (corners.top + inset, size.width - corners.top - inset, size.height - inset)
        let radius = max(min(corners.bottom, size.height / 2) - inset, 2)
        var path = Path()
        path.move(to: CGPoint(x: left, y: 5))
        path.addLine(to: CGPoint(x: left, y: bottom - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: bottom), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: right - radius, y: bottom))
        path.addQuadCurve(to: CGPoint(x: right, y: bottom - radius), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: right, y: 5))
        return path
    }

    private func rim(_ canvas: GraphicsContext, _ corners: (top: CGFloat, bottom: CGFloat)) {
        let path = Self.rimPath(in: size, corners: corners)
        canvas.stroke(
            path, with: .color(.white.opacity(isMuted ? 0.3 : 0.18)),
            style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: isMuted ? [0.1, 4] : []))
        guard value > 0.004 else { return }
        let color = kind == .volume ? tint : Self.heat(value)
        let pieces = 48
        for index in 0..<pieces {
            let (from, to) = (Double(index) / Double(pieces) * value, Double(index + 1) / Double(pieces) * value)
            // 越靠近头越亮；音量还会一鼓一鼓地往前走。
            let near = exp(-(value - to) * 4)
            let pulse = kind == .volume ? max(0, sin(Double(index) * 0.9 - time * 7)) * 1.1 * value : 0
            canvas.stroke(
                path.trimmedPath(from: from, to: min(to + 0.002, value)),
                // 用不透明的暗色，小段重叠的地方才不会亮成一颗颗珠子。
                with: .color((color.mixed(with: RGB(1, 1, 1), 0.4 * near) * (0.35 + 0.65 * near)).color()),
                style: StrokeStyle(lineWidth: 1.6 + near * 0.8 + pulse, lineCap: .round))
        }
        guard let head = path.trimmedPath(from: 0, to: value).currentPoint else { return }
        let strength = kind == .volume ? 0.3 : value
        glow(canvas, head, CGSize(width: 9 + 8 * strength, height: 9 + 8 * strength), 0.35 + 0.4 * strength)
        dot(canvas, head, (kind == .volume ? 2 : 2 + 1.1 * value) * (1 + kick * 0.2), color.color(white: 0.6))
    }

    // MARK: 长条

    private func bar(_ canvas: GraphicsContext) {
        let width = size.width - 34
        let y = size.height / 2
        if kind == .volume {
            let count = 48
            for index in 0..<count {
                let (i, place) = (Double(index), Double(index) / Double(count - 1))
                let on = isMuted ? 0 : clamp((value - place) * Double(count) + 0.6)
                let wave = 0.5 + 0.5 * sin(i * 1.7 + time * 3.1) * sin(i * 0.6 - time * 2.2)
                let height = 1.6 + (0.9 + 15 * (0.35 + 0.65 * wave) * (0.3 + 0.7 * value) * (1 + kick * 0.5)) * on
                let rect = CGRect(x: 1 + place * (width - 2) - 1, y: y - height / 2, width: 2, height: height)
                canvas.fill(
                    Path(roundedRect: rect, cornerRadius: 1),
                    with: .color(on > 0.02 ? tint.color(white: 0.35 * on, 0.28 + 0.72 * on) : .white.opacity(0.24)))
            }
        } else {
            light(canvas, y: y, width: width)
        }
        number(canvas, at: CGPoint(x: size.width, y: y), anchor: .trailing, size: 11, opacity: 0.62)
    }

    private func light(_ canvas: GraphicsContext, y: Double, width: Double) {
        let radius = 3.2 + 2.4 * value
        let head = radius + value * (width - radius * 2)
        let strength = 0.25 + 0.75 * value
        glow(canvas, CGPoint(x: head, y: y), CGSize(width: 20 + 28 * value, height: 9 + 5 * value), 0.2 + 0.5 * value)
        if head + 8 < width {
            canvas.fill(
                Path(CGRect(x: head + 8, y: y - 0.5, width: width - head - 8, height: 1)), with: .color(.white.opacity(0.17)))
        }
        for grain in ProgressPainter.grains(count: 170) {
            let distance = head - grain.place * width
            guard distance > 0 else { break }
            let near = exp(-distance / 40) * strength
            let opacity = min(distance / 4, 1)
                * min(1, grain.brightness * (0.35 + 0.65 * strength) * (0.5 + 0.5 * exp(-distance / 120)) + near * 0.6)
            dot(canvas,
                CGPoint(x: grain.place * width + sin(time * grain.speed + grain.phase) * 2, y: y + grain.y * (1 + kick * 0.6)),
                grain.radius, tint.color(white: min(near, 0.8), opacity))
        }
        dot(canvas, CGPoint(x: head, y: y), radius * (1 + kick * 0.12), Self.heat(value).color())
    }

    // MARK: 刻度

    /// 刻度从指针下面滑过。音量的刻度像声波一样起伏，亮度的是一排光。
    private func ticks(_ canvas: GraphicsContext) {
        let (center, reach) = (size.width / 2, size.width / 2)
        let y = size.height - 12
        caption(canvas, at: CGPoint(x: center, y: 8))
        let light = kind == .brightness
        for index in 0...64 {
            let i = Double(index)
            let x = (i / 64 - value) * 64 * 5.5
            guard abs(x) < reach else { continue }
            let near = exp(-x * x / 260)
            let isLit = x <= 1 && !isMuted
            var height = (index % 8 == 0 ? 7 : 4) + near * 4
            if isLit, !light {
                let wave = 0.5 + 0.5 * sin(i * 1.7 + time * 3.1) * sin(i * 0.6 - time * 2.2)
                height = 3 + 15 * wave * (0.3 + 0.7 * value) * (1 + kick * 0.3)
            }
            var layer = canvas
            layer.opacity = 1 - pow(abs(x) / reach, 2)
            let lit = light
                ? Self.heat(value).color(white: near * 0.4, 0.3 + 0.35 * value + 0.35 * near)
                : tint.color(white: near * 0.4, 0.55 + 0.45 * near)
            layer.fill(
                Path(roundedRect: CGRect(x: center + x - 0.6, y: y - height / 2, width: 1.2, height: height), cornerRadius: 0.6),
                with: .color(isLit ? lit : .white.opacity(0.22 + 0.2 * near)))
        }
        if light {
            glow(canvas, CGPoint(x: center, y: y), CGSize(width: 14 + 26 * value, height: 9 + 3 * value), 0.25 + 0.5 * value)
            dot(canvas, CGPoint(x: center, y: y), (3 + 1.8 * value) * (1 + kick * 0.15), Self.heat(value).color(white: 0.3))
        } else {
            let height = 18 + kick * 2
            canvas.fill(
                Path(roundedRect: CGRect(x: center - 0.9, y: y - height / 2, width: 1.8, height: height), cornerRadius: 0.9),
                with: .color(.white))
        }
    }

    /// 「音量 65」：光有数字看不出在调什么。
    private func caption(_ canvas: GraphicsContext, at point: CGPoint) {
        let name = Text(verbatim: kind.name + " ").font(.system(size: 11)).foregroundColor(.white.opacity(0.55))
        let level = Text(verbatim: isMuted ? "静音" : "\(Int((value * 100).rounded()))")
            .font(.system(size: isMuted ? 11 : 13, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.95))
        canvas.draw(isMuted ? level : name + level, at: point, anchor: .center)
    }

    // MARK: 共用

    private func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    private func number(_ canvas: GraphicsContext, at point: CGPoint, anchor: UnitPoint, size: Double, opacity: Double) {
        let text = isMuted ? "静音" : "\(Int((value * 100).rounded()))"
        canvas.draw(
            Text(verbatim: text).font(.system(size: isMuted ? min(size, 12) : size, weight: .medium)).monospacedDigit()
                .foregroundColor(.white.opacity(opacity)),
            at: point, anchor: anchor)
    }

    private func dot(_ canvas: GraphicsContext, _ center: CGPoint, _ radius: Double, _ color: Color) {
        canvas.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color))
    }

    private func glow(_ canvas: GraphicsContext, _ center: CGPoint, _ radius: CGSize, _ strength: Double) {
        guard strength > 0.004 else { return }
        var layer = canvas
        layer.translateBy(x: center.x, y: center.y)
        layer.scaleBy(x: radius.width / radius.height, y: 1)
        let stops = [(0, 1), (0.25, 0.6), (0.5, 0.24), (0.75, 0.06), (1, 0)].map {
            Gradient.Stop(color: tint.color(white: 0.25, $0.1 * strength), location: $0.0)
        }
        layer.fill(
            Path(ellipseIn: CGRect(x: -radius.height, y: -radius.height, width: radius.height * 2, height: radius.height * 2)),
            with: .radialGradient(Gradient(stops: stops), center: .zero, startRadius: 0, endRadius: radius.height))
    }
}

/// 设置里的选择，音量和亮度各选各的。
struct LevelStylePicker: View {
    @Default(.volumeLevelStyle) private var volumeStyle
    @Default(.brightnessLevelStyle) private var brightnessStyle
    @State var kind = LevelKind.volume

    private var selection: LevelStyle { kind == .volume ? volumeStyle : brightnessStyle }

    var body: some View {
        VStack(spacing: 6) {
            Picker(selection: $kind) {
                Text(verbatim: "音量").tag(LevelKind.volume)
                Text(verbatim: "亮度").tag(LevelKind.brightness)
            } label: {
                Text(verbatim: "提示")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.bottom, 4)
            ForEach(LevelStyle.allCases) { style in
                Button {
                    if kind == .volume { volumeStyle = style } else { brightnessStyle = style }
                } label: { row(style) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: style.name))
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ style: LevelStyle) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: style.name)
                .foregroundStyle(.white)
                .frame(width: 34, alignment: .leading)
            Group {
                if style == .plain {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: 130)
                    }
                    .frame(width: 200, height: 6)
                } else {
                    LevelArt(style: style, kind: kind, value: 0.65, isStill: selection != style)
                        .frame(width: style.artSize.width, height: style.artSize.height)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, 48)
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selection == style ? Color.effectiveAccent : .white.opacity(0.08), lineWidth: selection == style ? 2 : 1)
        }
        .contentShape(Rectangle())
    }
}

/// 接管系统的音量、亮度提示。没有权限就按键接不过来，所以一打开就去要。
struct LevelReplacementToggle: View {
    @Default(.osdReplacement) private var isOn
    @State private var isAuthorized = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Defaults.Toggle(key: .osdReplacement) {
                Text("Replace System OSD")
            }
            if isOn, !isAuthorized {
                HStack {
                    Text(verbatim: "还没有权限，现在弹出来的仍是系统的提示。请在「设备控制和数据访问」里打开 Boring Notch。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: { Text(verbatim: "去打开") }
                }
            }
        }
        .task(id: isOn) {
            guard isOn else { return }
            isAuthorized = await XPCHelperClient.shared.isAccessibilityAuthorized()
            if !isAuthorized {
                isAuthorized = await XPCHelperClient.shared.ensureAccessibilityAuthorization(promptIfNeeded: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityAuthorizationChanged)) { note in
            if let granted = note.userInfo?["granted"] as? Bool { isAuthorized = granted }
        }
    }
}
