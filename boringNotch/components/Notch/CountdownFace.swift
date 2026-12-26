//
//  CountdownFace.swift
//  boringNotch
//
//  倒计时那一页的三种样子：长刻度、弧形、滚轮。选时间时只有刻度和数字，开始以后下面才浮出“到几点”。
//

import Defaults
import SwiftUI

enum CountdownPageStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case line, arc, wheel

    var id: Self { self }

    var name: String {
        switch self {
        case .line: "长刻度"
        case .arc: "弧形"
        case .wheel: "滚轮"
        }
    }
}

struct CountdownFace: View, Animatable {
    static let height = 142.0

    let style: CountdownPageStyle
    var minutes = 25
    var clock = ""
    var note = ""
    var tint = CountdownPainter.cool
    /// 暂停时变暗。
    var glow = 1.0
    var position: Double
    /// 刚跳了一格时是 1，很快回到 0。
    var bump = 0.0
    var started = 0.0
    var wave = 0.0

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(position, bump), AnimatablePair(started, wave)) }
        set { (position, bump, started, wave) = (newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    var body: some View {
        Canvas { canvas, size in
            var layer = canvas
            layer.translateBy(x: size.width / 2, y: (size.height - Self.height) / 2)
            switch style {
            case .line: line(layer, reach: min(size.width / 2 - 14, 286))
            case .arc: arc(layer)
            case .wheel: wheel(layer)
            }
        }
    }

    // MARK: 三种样子，横坐标的 0 都在正中间

    private func line(_ canvas: GraphicsContext, reach: Double) {
        number(canvas, y: 40, size: 52)
        note(canvas, y: 72)
        for (index, minute) in CountdownDial.minutes.enumerated() {
            let x = (Double(index) - position) * 26
            guard abs(x) < reach else { continue }
            let (near, fade, light) = (exp(-x * x / 420), 1 - pow(abs(x) / reach, 2), lit(x))
            let isMajor = CountdownDial.major.contains(minute)
            bar(canvas, CGPoint(x: x, y: 104), 2, (isMajor ? 20 : 12) + near * (9 + 4 * bump) + light * 3, color(x, near, light, fade))
            if isMajor { label(canvas, minute, CGPoint(x: x, y: 130), 0.5 * fade * (1 - near * 0.95)) }
        }
        bar(canvas, CGPoint(x: 0, y: 104), 2.6, 32 + 5 * bump, Color(white: glow))
    }

    private func arc(_ canvas: GraphicsContext) {
        let (radius, top, widest) = (290.0, 4.0, 0.98)
        let center = top + radius
        for (index, minute) in CountdownDial.minutes.enumerated() {
            let angle = (Double(index) - position) * 0.088
            guard abs(angle) < widest else { continue }
            let x = angle * radius
            let (near, fade, light) = (exp(-x * x / 420), 1 - pow(abs(angle) / widest, 2), lit(x))
            let isMajor = CountdownDial.major.contains(minute)
            let height = (isMajor ? 17 : 10) + near * (8 + 4 * bump) + light * 3
            func at(_ distance: Double) -> CGPoint { CGPoint(x: sin(angle) * distance, y: center - cos(angle) * distance) }
            bar(canvas, at(radius - height / 2), 2, height, color(x, near, light, fade), angle: angle)
            if isMajor { label(canvas, minute, at(radius - 32), 0.55 * fade * (1 - near * 0.98)) }
        }
        bar(canvas, CGPoint(x: 0, y: top + 14 + 2.5 * bump), 2.6, 28 + 5 * bump, Color(white: glow))
        number(canvas, y: 86 - 8 * started, size: 58)
        note(canvas, y: 122 + 6 * (1 - started))
    }

    private func wheel(_ canvas: GraphicsContext) {
        // 开始以后两边的数字往外散开，只留中间。
        let (hide, spread) = (max(1 - started * 2, 0), 1 + started * 0.6)
        if hide > 0 {
            for (index, minute) in CountdownDial.minutes.enumerated() {
                let offset = Double(index) - position
                let distance = abs(offset)
                guard distance < 4.4 else { continue }
                let near = exp(-offset * offset * 1.6)
                let x = (offset < 0 ? -1 : 1) * (distance < 1 ? distance * 92 : 92 + (distance - 1) * 56) * spread
                text(
                    canvas, "\(minute)", CGPoint(x: x, y: 44), 20 + 40 * near, near > 0.5 ? .semibold : .regular,
                    (0.2 + 0.8 * near) * (1 - pow(distance / 4.4, 2)) * hide)
            }
        }
        text(canvas, clock, CGPoint(x: 0, y: 44), 56, .semibold, max(started * 2 - 1, 0) * glow)
        note(canvas, y: 82)
        let fraction = position.truncatingRemainder(dividingBy: 1)
        for index in -15...15 {
            let x = (Double(index) - fraction) * 17
            let fade = 1 - pow(abs(x) / 245, 2)
            guard fade > 0 else { continue }
            let (near, light) = (exp(-x * x / 300), lit(x))
            bar(canvas, CGPoint(x: x, y: 114), 2, 6 + 8 * near + light * 4, color(x, near * 0.85, light, fade * 0.9))
        }
        bar(canvas, CGPoint(x: 0, y: 114), 2.6, 18 + 4 * bump, Color(white: glow))
    }

    // MARK: 零件

    /// 亮光从中间往两边扫：扫过的左半边一直亮着，右半边亮一下就暗。
    private func lit(_ x: Double) -> Double {
        let ahead = abs(x) - wave * 620
        guard wave > 0, ahead < 0 else { return 0 }
        return x <= 1 ? 0.45 + 0.55 * exp(ahead / 60) : 0.5 * exp(ahead / 40)
    }

    private func color(_ x: Double, _ near: Double, _ light: Double, _ fade: Double) -> Color {
        x <= 1 ? tint.color(white: 0, max(0.35 + 0.65 * near, light) * fade * glow)
            : .white.opacity(min(0.24 + 0.4 * near + light, 1) * fade * glow)
    }

    private func bar(_ canvas: GraphicsContext, _ at: CGPoint, _ width: Double, _ height: Double, _ color: Color, angle: Double = 0) {
        var layer = canvas
        layer.translateBy(x: at.x, y: at.y)
        layer.rotate(by: .radians(angle))
        layer.fill(
            Path(roundedRect: CGRect(x: -width / 2, y: -height / 2, width: width, height: height), cornerRadius: width / 2), with: .color(color))
    }

    private func number(_ canvas: GraphicsContext, y: Double, size: Double) {
        let picking = max(1 - started * 2, 0)
        if picking > 0 {
            let half = canvas.resolve(Text(verbatim: "\(minutes)").font(.system(size: size, weight: .semibold)).monospacedDigit())
                .measure(in: CGSize(width: 400, height: 100)).width / 2
            text(canvas, "\(minutes)", CGPoint(x: 0, y: y + bump * 1.5), size, .semibold, picking)
            text(canvas, "分钟", CGPoint(x: half + 20, y: y + size * 0.24), 13, .regular, 0.5 * picking)
        }
        text(canvas, clock, CGPoint(x: 0, y: y), size * 0.9, .semibold, max(started * 2 - 1, 0) * glow)
    }

    private func note(_ canvas: GraphicsContext, y: Double) {
        text(canvas, note, CGPoint(x: 0, y: y), 13, .regular, 0.6 * max(started * 2 - 1, 0))
    }

    private func label(_ canvas: GraphicsContext, _ minute: Int, _ at: CGPoint, _ opacity: Double) {
        text(canvas, "\(minute)", at, 11, .regular, opacity * glow)
    }

    private func text(
        _ canvas: GraphicsContext, _ string: String, _ at: CGPoint, _ size: Double, _ weight: Font.Weight, _ opacity: Double
    ) {
        guard opacity > 0.01, !string.isEmpty else { return }
        canvas.draw(
            Text(verbatim: string).font(.system(size: size, weight: weight)).monospacedDigit().foregroundColor(.white.opacity(opacity)),
            at: at)
    }
}
