//
//  DustStage.swift
//  boringNotch
//
//  收起的刘海里的细尘舞台：同一团细尘在星尘、天气、月亮、倒计时和封面之间变形，
//  换歌时封面原地散开，再聚成新封面。
//

import AppKit
import SwiftUI

/// 收起的刘海此刻该显示什么。
enum DustScene: Equatable {
    case hidden(Hidden)
    case cover
    case shape(IdleShape)

    enum Hidden {
        /// 展开着，或有别的内容。
        case other
        /// 因为全屏藏起来了。
        case fullscreen
        /// 从全屏回来，NotchDust 正在把原来的内容拼回去。
        case gathering
    }
}

/// 各样东西的位置，单位是像素，原点在左上角。
struct DustLayout: Equatable {
    var cover: CGRect = .zero
    var idle: CGPoint = .zero
    /// 播放时右边的音浪。
    var wave: CGRect = .zero
    /// 细尘只能出现在黑色胶囊里面，不能飘到菜单栏上。
    var visible: ClosedRange<Float> = 0...0
    /// 标准屏幕（2 倍）上为 1。
    var unit: Float = 1
}

private func ease(_ value: Float) -> Float {
    let t = min(max(value, 0), 1)
    return t * t * (3 - 2 * t)
}

// MARK: - 变形的细尘

struct DustField {
    enum Kind: Equatable {
        case orb, moon, tucked, wave
        case sky(Sky)
        case countdown(fraction: Float)

        init(_ shape: IdleShape) {
            switch shape {
            case .orb: self = .orb
            case .moon: self = .moon
            case .sky(let sky): self = .sky(sky)
            case .tucked: self = .tucked
            case .countdown(let minutes): self = .countdown(fraction: Float(minutes) / 60)
            }
        }
    }

    struct Look {
        var x, y, opacity: Float
        var color: SIMD3<Float>
    }

    private struct Grain {
        let index: Int
        let sphere: SIMD3<Float>
        let moon: SIMD2<Float>
        let cloud: SIMD2<Float>
        let spot: SIMD2<Float>
        let ringRadius, phase, depth, delay: Float
        /// 取自上一个封面的颜色。
        var tint: SIMD3<Float>
        /// 封面上这一点本来的颜色。
        var coverColor: SIMD3<Float>
        var look: Look
        var origin: Look
    }

    static let count = 260
    static let duration: Float = 1.15
    /// 天气变化、从全屏回来时慢一些，看得清；开始和停止播放、收进刘海要利落。
    static let gatherDuration: Float = 1.95

    private var isSlow = false
    /// 音浪的颜色。
    var waveColor = Self.white
    static let white = SIMD3<Float>(repeating: 255)

    private(set) var kind: Kind = .tucked
    private var grains: [Grain]
    private var since: Float = -10

    init() {
        let hidden = Look(x: 0, y: 0, opacity: 0, color: Self.white)
        grains = (0..<Self.count).map { index in
            let y = 1 - 2 * (Float(index) + 0.5) / Float(Self.count)
            let radius = (1 - y * y).squareRoot()
            let angle = Float(index) * 2.39996
            return Grain(
                index: index,
                sphere: SIMD3(cos(angle) * radius, y, sin(angle) * radius),
                moon: Self.moon[index], cloud: Self.cloud[index],
                spot: SIMD2(.random(in: 0...1), .random(in: 0...1)),
                ringRadius: .random(in: 0...1), phase: .random(in: 0...6.3),
                depth: .random(in: 0...1), delay: .random(in: 0...0.35),
                // 还没放过东西时，用偏暖的白色。
                tint: SIMD3(222, 206, 192), coverColor: Self.white,
                look: hidden, origin: hidden)
        }
    }

    /// 圆里去掉右上方的另一个圆，剩下的就是弯月。
    private static let moon = spread(count, x: -1...1, y: -1...1) { point in
        let bite = point - SIMD2(0.5, -0.35)
        return (point * point).sum() <= 1 && (bite * bite).sum() >= 0.78
    }

    /// 在一个形状里撒点。每粒都尽量离别的远一点，铺得才匀。
    private static func spread(
        _ count: Int, x: ClosedRange<Float>, y: ClosedRange<Float>, where isInside: (SIMD2<Float>) -> Bool
    ) -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        while points.count < count {
            var best = SIMD2<Float>.zero, bestGap: Float = -1, tries = 0
            while tries < 14 {
                let point = SIMD2<Float>(.random(in: x), .random(in: y))
                guard isInside(point) else { continue }
                tries += 1
                let gap = points.map { (($0 - point) * ($0 - point)).sum() }.min() ?? .infinity
                if gap > bestGap { (best, bestGap) = (point, gap) }
            }
            points.append(best)
        }
        return points
    }

    /// 三个圆拼成的云，底是平的。
    private static func cloud(_ count: Int) -> [SIMD2<Float>] {
        let puffs: [SIMD3<Float>] = [SIMD3(-9.6, 3.9, 5.1), SIMD3(-2.2, -2.6, 7.7), SIMD3(8.4, 2.4, 6.6)]
        return spread(count, x: -15...15, y: -10.5...9) { point in
            if point.y > 1, point.x > -9.6, point.x < 8.4 { return true }
            return puffs.contains { puff in
                let gap = point - SIMD2(puff.x, puff.y)
                return (gap * gap).sum() <= puff.z * puff.z
            }
        }
    }

    private static let cloud = cloud(count)
    /// 下雨和打雷时的云，小一点、靠上，给下面留地方。
    private static let highCloud = cloud(165).map { SIMD2<Float>($0.x * 0.94, $0.y * 0.8 - 5.6) }

    private static let bolt: [SIMD2<Float>] = {
        let corners: [SIMD2<Float>] = [
            SIMD2(3.4, 0.5), SIMD2(-4.6, 8.6), SIMD2(-0.6, 8.6), SIMD2(-3, 16), SIMD2(5.4, 6.6), SIMD2(1.2, 6.6), SIMD2(5.6, 0.5),
        ]
        return spread(65, x: -4.6...5.6, y: 0.5...16) { point in
            var isInside = false
            var last = corners[corners.count - 1]
            for corner in corners {
                if (corner.y > point.y) != (last.y > point.y) {
                    let slope = (last.x - corner.x) / (last.y - corner.y)
                    if point.x < corner.x + slope * (point.y - corner.y) { isInside.toggle() }
                }
                last = corner
            }
            return isInside
        }
    }()

    /// 雪花的六根枝：角度、离中心多远、偏离枝干多少。
    private static let flake: [SIMD3<Float>] = (0..<6).flatMap { arm -> [SIMD3<Float>] in
        let angle = Float(arm) * .pi / 3
        var points = (0..<17).map { SIMD3<Float>(angle, 1 + Float($0) * 0.86, 0) }
        for (start, length) in [(Float(5.4), 5), (Float(9.8), 4)] {
            for step in 1...length {
                let out = start + Float(step) * 0.55, side = Float(step) * 0.85
                points.append(SIMD3(angle, out, side))
                points.append(SIMD3(angle, out, -side))
            }
        }
        return points
    }

    private static func mix(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        from + (to - from) * min(max(amount, 0), 1)
    }

    /// 天气的样子，以中心为原点。
    private static func sky(_ sky: Sky, _ grain: Grain, time: Float) -> Look {
        /// 中间的圆盘，从里到外排得很匀。
        func disc(_ count: Int, radius: Float, spin: Float) -> (x: Float, y: Float, edge: Float) {
            let edge = ((Float(grain.index) + 0.5) / Float(count)).squareRoot()
            let angle = Float(grain.index) * 2.39996 + time * spin
            return (cos(angle) * radius * edge, sin(angle) * radius * edge, edge)
        }
        /// 从圆盘往外伸的一条，side 是偏离中线多少。
        func ray(_ angle: Float, _ radius: Float, _ side: Float) -> (x: Float, y: Float) {
            (cos(angle) * radius - sin(angle) * side, sin(angle) * radius + cos(angle) * side)
        }

        switch sky {
        case .sunny:
            let core = 170
            if grain.index < core {
                let point = disc(core, radius: 8.6 * (1 + 0.025 * sin(time * 1.2)), spin: 0.12)
                return Look(
                    x: point.x, y: point.y, opacity: 0.88 + 0.12 * sin(grain.phase + time),
                    color: mix(SIMD3(255, 190, 66), SIMD3(255, 232, 160), grain.depth * (1 - point.edge * 0.72)))
            }
            let (row, beam) = (grain.index - core).quotientAndRemainder(dividingBy: 8)
            let outward = Float(row) / 11
            let length = 4.6 + 0.7 * sin(time * 1.2 + (beam % 2 == 0 ? 0 : 3.1))
            let point = ray(
                Float(beam) * .pi / 4 + time * 0.12, 11.4 + outward * length,
                (row % 2 == 0 ? -0.75 : 0.75) * (1 - outward))
            return Look(x: point.x, y: point.y, opacity: 0.95 - 0.4 * outward, color: SIMD3(255, 205, 96))
        case .hot:
            let core = 116
            if grain.index < core {
                let point = disc(core, radius: 7.4 * (1 + 0.03 * sin(time * 2.4)), spin: 0.2)
                return Look(
                    x: point.x, y: point.y, opacity: 0.98,
                    color: mix(SIMD3(255, 240, 186), SIMD3(255, 146, 40), point.edge * point.edge))
            }
            // 八条火舌，越往外越弯、越红。
            let (row, beam) = (grain.index - core).quotientAndRemainder(dividingBy: 8)
            let outward = Float(row) / 17, flame = Float(beam)
            let length = 6.4 * (1 + 0.2 * sin(time * 3 + flame * 2.3) + 0.1 * sin(time * 5.1 + flame * 4.1))
            let sway = 0.62 * outward * outward + 0.1 * sin(time * 2.6 + flame + outward * 3) * outward
            let point = ray(
                flame * .pi / 4 + time * 0.2 + sway, 8.3 + outward * length,
                Float(row % 3 - 1) * 1.75 * pow(1 - outward, 0.8))
            return Look(
                x: point.x, y: point.y, opacity: 0.98 - 0.2 * outward,
                color: mix(SIMD3(255, 132, 36), SIMD3(236, 44, 30), outward * 1.3))
        case .cloudy:
            let point = grain.cloud
            return Look(
                x: point.x + 0.9 * sin(time * 0.45) + 0.2 * sin(grain.phase + time * 0.9),
                y: point.y + 0.6 + 0.45 * sin(time * 0.5 + point.x * 0.12) + 0.2 * cos(grain.phase + time * 0.8),
                opacity: 0.96,
                color: mix(SIMD3(226, 233, 242), SIMD3(98, 114, 140), ease((point.y + 8) / 18)))
        case .rain: return rain(grain, time: time)
        case .storm: return storm(grain, time: time)
        case .snow: return snow(grain, time: time)
        case .fog: return fog(grain, time: time)
        }
    }

    private static func fraction(_ value: Float) -> Float { value - value.rounded(.down) }

    private static func highCloud(_ grain: Grain, top: SIMD3<Float>, bottom: SIMD3<Float>, flash: Float, time: Float) -> Look {
        let point = highCloud[grain.index], low = ease((point.y + 13) / 15)
        return Look(
            x: point.x + 0.6 * sin(time * 0.45) + 0.15 * sin(grain.phase + time),
            y: point.y + 0.15 * cos(grain.phase + time * 0.8), opacity: 0.96,
            color: mix(mix(top, bottom, low), SIMD3(236, 238, 255), flash * 0.55 * (0.4 + 0.6 * low)))
    }

    /// 斜着落的雨，五粒连成一滴。
    private static func drop(_ index: Int, part: Int, lane: Float, speed: Float, time: Float) -> Look {
        let number = Float(index), tail = Float(part)
        let life = fraction(time * speed + number * 0.618 + 0.13 * sin(number * 5.3))
        let y = 3.4 + life * 10.5 + tail * 0.62
        return Look(
            x: lane + 2.2 - (y - 3) * 0.24, y: y,
            opacity: ease(life * 6) * ease((1 - life) * 5) * (0.55 + tail * 0.11),
            color: mix(SIMD3(88, 150, 226), SIMD3(176, 214, 255), tail / 4))
    }

    private static func rain(_ grain: Grain, time: Float) -> Look {
        guard grain.index >= highCloud.count else {
            return highCloud(grain, top: SIMD3(206, 217, 232), bottom: SIMD3(96, 116, 148), flash: 0, time: time)
        }
        let (index, part) = (grain.index - highCloud.count).quotientAndRemainder(dividingBy: 5)
        return drop(index, part: part, lane: -13 + 26 * Float(index) / 18, speed: 1.15, time: time)
    }

    /// 每 3.4 秒连闪两下，云跟着亮。
    private static func storm(_ grain: Grain, time: Float) -> Look {
        let beat = fraction(time / 3.4)
        let flash = max(exp(-beat * 16), beat > 0.09 ? exp(-(beat - 0.09) * 22) : 0)
        guard grain.index >= highCloud.count else {
            return highCloud(grain, top: SIMD3(150, 160, 186), bottom: SIMD3(62, 70, 98), flash: flash, time: time)
        }
        let rest = grain.index - highCloud.count
        guard rest >= bolt.count else {
            return Look(
                x: bolt[rest].x + 0.6 * sin(time * 0.45), y: bolt[rest].y,
                opacity: min(1, 0.62 + 0.38 * flash + 0.06 * sin(time * 9)),
                color: mix(SIMD3(255, 196, 58), SIMD3(255, 250, 222), flash))
        }
        let (index, part) = (rest - bolt.count).quotientAndRemainder(dividingBy: 5)
        let lanes: [Float] = [-12, -9, -6.5, 8, 10.5, 13]
        return drop(index, part: part, lane: lanes[index % lanes.count], speed: 1.5, time: time)
    }

    private static func snow(_ grain: Grain, time: Float) -> Look {
        let white = SIMD3<Float>(repeating: 255)
        guard grain.index >= flake.count else {
            let point = flake[grain.index]
            let angle = point.x + time * 0.16, radius = point.y * (1 + 0.02 * sin(time * 1.1))
            return Look(
                x: cos(angle) * radius - sin(angle) * point.z, y: sin(angle) * radius + cos(angle) * point.z,
                opacity: 0.84 + 0.16 * sin(grain.phase + time * 1.6),
                color: mix(white, SIMD3(158, 204, 244), point.y / 15))
        }
        // 剩下的一些在旁边飘，一些补在花心。
        let index = grain.index - flake.count, number = Float(index)
        guard index < 15 else { return Look(x: cos(number) * 1.6, y: sin(number) * 1.6, opacity: 0.8, color: white) }
        let life = fraction(time * 0.13 + number * 0.618)
        return Look(
            x: -15 + 30 * Float(index * 5 % 15) / 14 + 1.3 * sin(time * 0.9 + grain.phase), y: -16 + 32 * life,
            opacity: 0.5 * ease(life * 5) * ease((1 - life) * 5), color: SIMD3(196, 222, 246))
    }

    /// 五条长短不一的雾，各飘各的。
    private static func fog(_ grain: Grain, time: Float) -> Look {
        let bands: [(half: Float, middle: Float, speed: Float, opacity: Float)] = [
            (8, 2, 0.035, 0.6), (14, -1.5, -0.028, 0.85), (16, 0.5, 0.04, 0.98), (13, 2, -0.032, 0.8), (8.5, -2.5, 0.036, 0.55),
        ]
        let (step, row) = grain.index.quotientAndRemainder(dividingBy: bands.count)
        let band = bands[row], line = Float(row)
        let along = fraction(Float(step) / 52 + time * band.speed)
        let x = band.middle + (along * 2 - 1) * band.half
        let wave = 1.05 * sin(x * 0.34 + time * 0.9 + line * 1.7)
        return Look(
            x: x, y: -11 + line * 5.5 + wave + (step % 2 == 0 ? -0.575 : 0.575),
            opacity: ease(min(along, 1 - along) * 7) * band.opacity,
            color: mix(SIMD3(232, 236, 240), SIMD3(132, 146, 162), line / 4))
    }

    /// 从封面上取色。太暗的提亮一些，在黑底上才看得见。
    mutating func takeColors(from cover: CoverPixels) {
        for index in grains.indices {
            let color = cover.color(at: grains[index].spot)
            grains[index].coverColor = color
            let brightest = max(color.max(), 1)
            let lifted = color * max(1, 175 / brightest)
            grains[index].tint = brightest < 40 ? SIMD3(repeating: 190) : lifted
        }
    }

    mutating func move(to kind: Kind, at time: Float, slowly: Bool = false) {
        self.kind = kind
        isSlow = slowly
        since = time
        for index in grains.indices { grains[index].origin = grains[index].look }
    }

    /// 从封面化开：细尘先放到封面上，再开始变形。
    mutating func spill(from cover: CGRect, to kind: Kind, at time: Float) {
        for index in grains.indices {
            let grain = grains[index]
            grains[index].look = Look(
                x: Float(cover.minX) + grain.spot.x * Float(cover.width),
                y: Float(cover.minY) + grain.spot.y * Float(cover.height),
                opacity: 0.95, color: grain.coverColor)
        }
        move(to: kind, at: time)
    }

    /// 从刘海边上飘出来。起点就在边缘后面一点，很快就能看见。
    mutating func emerge(as kind: Kind, at time: Float, layout: DustLayout, slowly: Bool) {
        for index in grains.indices {
            let grain = grains[index]
            grains[index].look = Look(
                x: Float(layout.idle.x) - (38 + grain.depth * 26) * layout.unit,
                y: Float(layout.idle.y) + (grain.ringRadius - 0.5) * 40 * layout.unit,
                opacity: 0, color: grain.tint)
        }
        move(to: kind, at: time, slowly: slowly)
    }

    /// 倒计时少了一分钟，只动圆环，不整团重来。
    mutating func adjust(to kind: Kind) { self.kind = kind }

    /// 不要过程，直接就是这个样子。
    mutating func settle(as kind: Kind, at time: Float) {
        self.kind = kind
        since = time - 10
    }

    /// 静止的一张，以中心为原点，标准屏幕（2 倍）的像素为单位。给应用图标用。
    static func still(_ kind: Kind) -> [Look] {
        var field = DustField()
        // 这一刻闪电正亮着，雨滴也散得开。
        let time: Float = 0.25
        field.settle(as: kind, at: time)
        return field.looks(at: time, layout: DustLayout())
    }

    func isMoving(at time: Float) -> Bool { time - since < (isSlow ? Self.gatherDuration : Self.duration) }

    private func target(_ grain: Grain, layout: DustLayout, time: Float) -> Look {
        let unit = layout.unit
        let center = SIMD2(Float(layout.idle.x), Float(layout.idle.y))
        switch kind {
        case .orb:
            let angle = time * 0.55
            let x = grain.sphere.x * cos(angle) + grain.sphere.z * sin(angle)
            let z = grain.sphere.z * cos(angle) - grain.sphere.x * sin(angle)
            let breath = (1 + 0.05 * sin(time * 1.3)) * (1 + 0.1 * sin(grain.phase + time * 1.7))
            let radius = 18 * breath * unit
            let near = (z + 1) / 2
            return Look(
                x: center.x + x * radius, y: center.y + (grain.sphere.y * 0.95 + z * 0.18) * radius,
                opacity: 0.2 + 0.8 * near,
                color: grain.tint + (Self.white - grain.tint) * (near * grain.depth * 0.7))
        case .moon:
            return Look(
                x: center.x - 2 * unit + grain.moon.x * 16 * unit, y: center.y + grain.moon.y * 16 * unit,
                opacity: 0.7 + 0.3 * sin(grain.phase + time * 1.5),
                color: SIMD3(250, 199, 117) + SIMD3(5, 41, 88) * grain.depth)
        case .sky(let sky):
            var look = Self.sky(sky, grain, time: time)
            look.x = center.x + look.x * 1.42 * unit
            look.y = center.y + look.y * 1.42 * unit
            return look
        case .countdown(let fraction):
            let position = (grain.sphere.y * -1 + 1) / 2
            let isLit = position < fraction
            let angle = -Float.pi / 2 + position * 2 * .pi
            let radius = (13 + grain.ringRadius * 4 + 0.4 * sin(grain.phase + time * 2)) * unit
            return Look(
                x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius,
                opacity: isLit ? 1 : 0.3,
                color: isLit ? SIMD3(93, 202, 165) : SIMD3(repeating: 150))
        case .tucked:
            return Look(
                x: center.x - (75 + grain.depth * 50) * unit, y: center.y + (grain.ringRadius - 0.5) * 22 * unit,
                opacity: 0, color: grain.look.color)
        case .wave:
            // 拼成六根竖条，和 MusicVisualizer 里的大小、位置一样，拼好后让位给真正的音浪。
            let fade = 1 - ease((time - since - 0.8) / 0.35)
            let heights: [Float] = [0.5, 0.8, 1, 0.65, 0.9, 0.55]
            let bar = grain.index % heights.count, phase = Float(bar)
            let half = 13 * heights[bar] * (0.85 + 0.15 * sin(time * 6 + phase * 1.9)) * unit
            return Look(
                x: Float(layout.wave.minX) + (phase * 6 + 1 + grain.spot.x * 2) * unit,
                y: Float(layout.wave.maxY) - 14 * unit + (grain.spot.y * 2 - 1) * half,
                opacity: 0.95 * fade, color: waveColor)
        }
    }

    mutating func looks(at time: Float, layout: DustLayout) -> [Look] {
        let (travel, stagger): (Float, Float) = isSlow ? (1.25, 0.65 / 0.35) : (0.75, 1)
        for index in grains.indices {
            let grain = grains[index]
            let goal = target(grain, layout: layout, time: time)
            let progress = ease((time - since - grain.delay * stagger) / travel)
            guard progress < 1 else {
                grains[index].look = goal
                continue
            }
            // 中途绕一点弯，不走直线。
            let bend = sin(progress * .pi) * layout.unit
            let origin = grain.origin
            grains[index].look = Look(
                x: origin.x + (goal.x - origin.x) * progress + bend * (grain.depth - 0.5) * 26,
                y: origin.y + (goal.y - origin.y) * progress + bend * (grain.ringRadius - 0.5) * 22,
                opacity: origin.opacity + (goal.opacity - origin.opacity) * progress,
                color: origin.color + (goal.color - origin.color) * progress)
        }
        return grains.map(\.look)
    }
}

// MARK: - 封面

/// 按显示大小画好的封面，预乘透明度的 RGBA。
struct CoverPixels: Equatable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init?(image: NSImage, size: CGSize, cornerRadius: CGFloat) {
        let (width, height) = (Int(size.width.rounded()), Int(size.height.rounded()))
        guard width > 0, height > 0,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil), source.width > 0, source.height > 0
        else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = DustSnapshot.makeContext(
                buffer.baseAddress, width: width, height: height, space: Self.colorSpace) else { return }
            let ratio = min(CGFloat(width) / CGFloat(source.width), CGFloat(height) / CGFloat(source.height))
            let fitted = CGSize(width: CGFloat(source.width) * ratio, height: CGFloat(source.height) * ratio)
            let target = CGRect(
                x: (CGFloat(width) - fitted.width) / 2, y: (CGFloat(height) - fitted.height) / 2,
                width: fitted.width, height: fitted.height)
            let radius = min(cornerRadius, fitted.width / 2, fitted.height / 2)
            context.interpolationQuality = .high
            context.addPath(CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            context.draw(source, in: target)
        }
        self.init(width: width, height: height, pixels: pixels)
    }

    func color(at spot: SIMD2<Float>) -> SIMD3<Float> {
        let x = min(Int(spot.x * Float(width)), width - 1), y = min(Int(spot.y * Float(height)), height - 1)
        let offset = (y * width + x) * 4
        return SIMD3(Float(pixels[offset]), Float(pixels[offset + 1]), Float(pixels[offset + 2]))
    }

    var values: [SIMD4<Float>] {
        stride(from: 0, to: pixels.count, by: 4).map {
            SIMD4(Float(pixels[$0]), Float(pixels[$0 + 1]), Float(pixels[$0 + 2]), Float(pixels[$0 + 3]))
        }
    }
}

/// 封面散开又聚成另一张。每个像素一粒，散开时带着颜色一起变。
struct CoverMorph {
    static let duration: Float = 0.8
    /// 从全屏回来时慢一些，和平时聚拢差不多快。
    static let returnDuration: Float = 1.6

    let width: Int
    private let duration: Float
    private(set) var since: Float
    private var from: [SIMD4<Float>]
    private var to: [SIMD4<Float>]
    /// 被打断时还剩多少散开的程度。
    private var carry: [Float]
    private let start: [Float]
    private let drift: [SIMD2<Float>]

    /// old 为空表示从无到有。
    init(from old: CoverPixels?, to new: CoverPixels, at time: Float, unit: Float, duration: Float = Self.duration) {
        self.duration = duration
        width = new.width
        since = time
        to = new.values
        let sameSize = old.map { $0.width == new.width && $0.height == new.height } ?? false
        from = sameSize ? (old?.values ?? []) : [SIMD4<Float>](repeating: .zero, count: to.count)
        carry = [Float](repeating: sameSize ? 0 : 1, count: to.count)
        let columns = Float(max(new.width, 1))
        start = to.indices.map { Float($0 % new.width) / columns * 0.3 + .random(in: 0...0.18) }
        drift = to.map { _ in
            let angle = Float.random(in: 0...(2 * .pi)), random = Float.random(in: 0...1)
            let distance = (6 + random * random * 30) * unit
            return SIMD2(cos(angle) * distance, sin(angle) * distance * 0.62)
        }
    }

    private func progress(_ index: Int, _ time: Float) -> Float {
        ease(((time - since) / duration - start[index]) / 0.52)
    }

    private func spread(_ index: Int, _ progress: Float) -> Float {
        progress >= 1 ? 0 : sin(.pi * progress) + carry[index] * (1 - progress)
    }

    /// 还没变完又换了一张：从现在散开的样子直接去最新那张。
    mutating func redirect(to new: CoverPixels, at time: Float) {
        for index in from.indices {
            let progress = progress(index, time)
            carry[index] = spread(index, progress)
            from[index] += (to[index] - from[index]) * progress
        }
        to = new.values
        since = time
    }

    func isFinished(at time: Float) -> Bool { time - since >= duration }

    func forEach(at time: Float, _ body: (_ x: Float, _ y: Float, _ color: SIMD4<Float>) -> Void) {
        for index in to.indices {
            let progress = progress(index, time), spread = spread(index, progress)
            let color = (from[index] + (to[index] - from[index]) * progress) * (1 - 0.45 * min(1, spread))
            guard color.w > 2 else { continue }
            body(
                Float(index % width) + drift[index].x * spread,
                Float(index / width) + drift[index].y * spread, color)
        }
    }
}

// MARK: - 舞台

@MainActor
final class DustStage: ObservableObject {
    /// 封面正由细尘拼成，真正的封面先藏着。
    @Published private(set) var hidesCover = false

    /// 刚开始放时，等那团细尘拼成音浪，真正的音浪再出现。
    @Published private(set) var hidesWave = false

    var layout = DustLayout()
    fileprivate weak var view: DustStageView?

    private(set) var scene: DustScene = .hidden(.other)
    private var field = DustField()
    private var morph: CoverMorph?
    private var artwork: NSImage?
    private var cover: CoverPixels?
    /// 只在画的时候走。全屏藏起来时停住，回来接着转，不会跳一下。
    private var time: Float = 0
    private var fadeStart: Float?
    private var isWaitingForCover = false
    private var emergesNext = false
    /// 从全屏回来，没有原来的样子可拼：封面和音浪都直接从刘海里出来。
    private var isReturning = false
    private var revealTimeout: Task<Void, Never>?
    private var waveTask: Task<Void, Never>?

    private var prefersStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // 位置由界面报告，单位是点。
    func setArtworkFrame(_ frame: CGRect) {
        let scale = view?.scale ?? 2
        layout.cover = CGRect(
            x: (frame.minX * scale).rounded(), y: (frame.minY * scale).rounded(),
            width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        layout.unit = Float(scale / 2)
        if cover?.width != Int(layout.cover.width) || cover?.height != Int(layout.cover.height) { cover = renderCover() }
        startPlayingIfReady()
    }

    func setIdleFrame(_ frame: CGRect) {
        let scale = view?.scale ?? 2
        layout.idle = CGPoint(x: frame.midX * scale, y: frame.midY * scale)
        layout.unit = Float(scale / 2)
    }

    func setWaveFrame(_ frame: CGRect) {
        let scale = view?.scale ?? 2
        layout.wave = CGRect(
            x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
        startPlayingIfReady()
    }

    func setWaveColor(_ color: NSColor) {
        guard let color = color.usingColorSpace(.displayP3) else { return }
        field.waveColor = SIMD3(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent)) * 255
    }

    /// 从全屏回来，正拼着原来的内容，却发现已经换了：下一个图案改从刘海里出来。
    func emergeNext() { emergesNext = true }

    /// 胶囊的宽度，单位是点。
    func setCapsuleWidth(_ width: CGFloat, in total: CGFloat) {
        let scale = view?.scale ?? 2
        layout.visible = Float((total - width) / 2 * scale)...Float((total + width) / 2 * scale)
    }

    private func renderCover() -> CoverPixels? {
        guard let artwork, layout.cover.width > 0 else { return nil }
        let radius = MusicPlayerImageSizes.cornerRadiusInset.closed * CGFloat(layout.unit * 2)
        return CoverPixels(image: artwork, size: layout.cover.size, cornerRadius: radius)
    }

    func setArtwork(_ image: NSImage) {
        guard image !== artwork else { return }
        artwork = image
        let old = cover
        cover = renderCover()
        guard let cover, cover != old else { return }
        guard scene == .cover, !prefersStill, view?.window != nil else { return }
        if morph != nil {
            morph?.redirect(to: cover, at: time)
        } else if let old {
            morph = CoverMorph(from: old, to: cover, at: time, unit: layout.unit)
        }
        field.takeColors(from: cover)
        holdCover()
        run()
    }

    func show(_ new: DustScene) {
        guard new != scene else { return }
        let old = scene
        scene = new
        fadeStart = nil

        switch (old, new) {
        case (_, .hidden):
            endMorph()
            view?.clear()
            view?.pause()
            return
        case (.hidden(let reason), .shape(let shape)):
            if reason == .fullscreen || emergesNext {
                // 从刘海里飘出来，再聚成图案。
                field.emerge(as: .init(shape), at: time, layout: layout, slowly: !emergesNext)
            } else {
                // 从全屏回来时，聚拢动画已经把它拼好了，直接接上。
                field.settle(as: .init(shape), at: time)
                if reason == .other { fadeStart = time + 0.1 }
            }
        case (.hidden(let reason), .cover):
            // 在全屏里才开始放，或者一启动就在全屏，都没有旧的样子可以拼回来。
            guard reason == .fullscreen || emergesNext, !prefersStill else { return }
            emergesNext = false
            isReturning = true
            holdCover()
            hidesWave = true
            isWaitingForCover = true
            startPlayingIfReady()
            return
        case (.shape, .cover):
            guard !prefersStill else {
                view?.pause()
                view?.clear()
                return
            }
            holdCover()
            hidesWave = true
            isWaitingForCover = true
            startPlayingIfReady()
            return
        case (.cover, .shape(let shape)):
            endMorph()
            if let cover { field.takeColors(from: cover) }
            field.spill(from: layout.cover, to: .init(shape), at: time)
        case (.shape(.countdown), .shape(let shape)) where shape.key == IdleShape.countdown(minutes: 0).key:
            field.adjust(to: .init(shape))
        case (.shape, .shape(let shape)):
            field.move(to: .init(shape), at: time, slowly: shape != .tucked)
        case (.cover, .cover):
            return
        }
        emergesNext = false
        if prefersStill, case .shape(let shape) = new { field.settle(as: .init(shape), at: time) }
        run()
    }

    /// 封面从左边聚出来，右边的图案原地散开、拼成音浪。第一次放歌时，位置要等界面排好才知道。
    private func startPlayingIfReady() {
        guard isWaitingForCover, let cover, layout.wave.width > 0 else { return }
        isWaitingForCover = false
        field.takeColors(from: cover)
        if isReturning {
            var place = layout
            place.idle = CGPoint(x: layout.wave.midX, y: layout.wave.midY)
            field.emerge(as: .wave, at: time, layout: place, slowly: false)
        } else {
            field.move(to: .wave, at: time)
        }
        morph = CoverMorph(
            from: nil, to: cover, at: time + (isReturning ? 0 : 0.2), unit: layout.unit,
            duration: isReturning ? CoverMorph.returnDuration : CoverMorph.duration)
        isReturning = false
        waveTask?.cancel()
        waveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { self?.hidesWave = false }
        }
        run()
    }

    private func holdCover() {
        hidesCover = true
        revealTimeout?.cancel()
        // 万一动画没走完（比如屏幕熄灭），封面也不能一直藏着。
        revealTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.endMorph()
        }
    }

    private func endMorph() {
        morph = nil
        isWaitingForCover = false
        isReturning = false
        waveTask?.cancel()
        revealTimeout?.cancel()
        if hidesCover { hidesCover = false }
        if hidesWave { hidesWave = false }
    }

    private func run() { view?.run() }

    /// 画一帧，并告诉视图接下来要多快。
    fileprivate func step(_ elapsed: Float, canvas: inout DustCanvas) -> DustStageView.Pace {
        time += elapsed
        canvas.clear()
        var fade: Float = 1
        if let fadeStart {
            fade = ease((time - fadeStart) / 0.35)
            if fade >= 1 { self.fadeStart = nil }
        }
        let grain = max(1, Int((layout.unit * 2).rounded()))
        for look in field.looks(at: time, layout: layout) where look.opacity > 0.01 {
            let alpha = look.opacity * fade
            canvas.add(
                x: look.x - Float(grain) / 2, y: look.y - Float(grain) / 2, size: grain,
                color: SIMD4(look.color * alpha, 255 * alpha), visible: layout.visible)
        }
        if let morph {
            let origin = SIMD2(Float(layout.cover.minX), Float(layout.cover.minY))
            morph.forEach(at: time) { x, y, color in
                canvas.add(x: origin.x + x, y: origin.y + y, size: 1, color: color, visible: layout.visible)
            }
            if morph.isFinished(at: time) {
                // 先露出真正的封面，下一帧再撤掉细尘，避免闪一下。
                endMorph()
                return .fast
            }
            return .fast
        }
        if field.isMoving(at: time) || fadeStart != nil { return .fast }
        guard case .shape(let shape) = scene, shape != .tucked else { return .stop }
        return prefersStill || ProcessInfo.processInfo.isLowPowerModeEnabled ? .stopAndKeep : .slow
    }
}

/// 一条像素画布，颜色是预乘透明度的。
struct DustCanvas {
    let width: Int
    let height: Int
    private(set) var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    mutating func clear() {
        pixels.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) }
    }

    /// 落在像素之间时按比例分给相邻像素，移动才顺滑。
    mutating func add(x: Float, y: Float, size: Int, color: SIMD4<Float>, visible: ClosedRange<Float>) {
        let (left, top) = (x.rounded(.down), y.rounded(.down))
        let (fractionX, fractionY) = (x - left, y - top)
        for row in 0...size {
            let weightY = row == 0 ? 1 - fractionY : (row == size ? fractionY : 1)
            let pixelY = Int(top) + row
            guard weightY > 0, pixelY >= 0, pixelY < height else { continue }
            // 胶囊下面两个角是圆的，靠近底边时往里收一点。
            let inset: Float = pixelY > height * 2 / 3 ? 12 : 3
            for column in 0...size {
                let weightX = column == 0 ? 1 - fractionX : (column == size ? fractionX : 1)
                let pixelX = Int(left) + column
                guard weightX > 0, pixelX >= 0, pixelX < width,
                      Float(pixelX) >= visible.lowerBound + inset, Float(pixelX) <= visible.upperBound - inset else { continue }
                let offset = (pixelY * width + pixelX) * 4
                // 后画的盖住先画的，不相加，否则叠几层就发白。
                let value = color * (weightX * weightY)
                let rest = 1 - value.w / 255
                for channel in 0..<4 {
                    pixels[offset + channel] = UInt8(min(255, Float(pixels[offset + channel]) * rest + value[channel] + 0.5))
                }
            }
        }
    }

    mutating func image() -> CGImage? {
        pixels.withUnsafeMutableBytes {
            DustSnapshot.makeContext($0.baseAddress, width: width, height: height, space: CoverPixels.colorSpace)?.makeImage()
        }
    }
}

final class DustStageView: NSView {
    enum Pace { case fast, slow, stop, stopAndKeep }

    weak var stage: DustStage?
    var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private var link: CADisplayLink?
    private var canvas = DustCanvas(width: 1, height: 1)
    private var lastFrame: CFTimeInterval?
    private var pace: Pace?

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { pause() } else { run() }
    }

    func run() {
        guard window != nil, !bounds.isEmpty else { return }
        if case .hidden = stage?.scene { return }
        if link == nil {
            let link = displayLink(target: self, selector: #selector(frame(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            lastFrame = nil
        }
        setPace(.fast)
        // 立刻画出第一帧，和界面的变化对上。
        draw(elapsed: 0)
    }

    func pause() {
        link?.invalidate()
        link = nil
        pace = nil
    }

    func clear() {
        setContents(nil)
    }

    private func setPace(_ new: Pace) {
        guard new != pace else { return }
        pace = new
        // 平时转得很慢，每秒 15 帧就够，省电。
        link?.preferredFrameRateRange = new == .slow
            ? CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    @objc private func frame(_ link: CADisplayLink) {
        let elapsed = min(link.targetTimestamp - (lastFrame ?? link.timestamp), 0.1)
        lastFrame = link.targetTimestamp
        draw(elapsed: Float(elapsed))
    }

    private func draw(elapsed: Float) {
        guard let stage else { return }
        let (width, height) = (Int(bounds.width * scale), Int(bounds.height * scale))
        guard width > 0, height > 0 else { return }
        if canvas.width != width || canvas.height != height { canvas = DustCanvas(width: width, height: height) }
        let next = stage.step(elapsed, canvas: &canvas)
        setContents(canvas.image())
        switch next {
        case .fast, .slow:
            setPace(next)
        case .stop:
            pause()
            clear()
        case .stopAndKeep:
            pause()
        }
    }

    private func setContents(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }
}

struct DustStageOverlay: NSViewRepresentable {
    let stage: DustStage

    func makeNSView(context: Context) -> DustStageView {
        let view = DustStageView()
        view.stage = stage
        stage.view = view
        return view
    }

    func updateNSView(_ nsView: DustStageView, context: Context) {
        nsView.stage = stage
        stage.view = nsView
    }
}
