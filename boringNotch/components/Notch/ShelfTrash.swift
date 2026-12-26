//
//  ShelfTrash.swift
//  boringNotch
//
//  按住暂存区里的文件往右拖，拖到方框右边松手就删掉。样子有三种，在设置里换。
//

import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

enum ShelfTrashStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case sand, edge, dots

    var id: Self { self }

    var name: String {
        switch self {
        case .sand: "细沙"
        case .edge: "边框"
        case .dots: "点阵"
        }
    }
}

extension Defaults.Keys {
    static let shelfTrashStyle = Key<ShelfTrashStyle>("shelfTrashStyle", default: .sand)
}

// MARK: - 拖动

@MainActor
final class ShelfTrash: ObservableObject {
    static let shared = ShelfTrash()

    /// 正在靠近右边，或者刚松手还没散完。
    @Published private(set) var isActive = false
    /// 松手后正在消失，这时候刘海不能收起来。
    @Published private(set) var isReleasing = false

    weak var panel: NSView?
    let motion = ShelfTrashMotion()
    private(set) var isArmed = false
    private var startCenter = NSPoint.zero
    /// 图标中心离鼠标多远。
    private var grip = CGSize.zero
    private var endTask: Task<Void, Never>?

    /// 文件的中心离右边这么近就算到了。
    nonisolated static let zone: CGFloat = 100
    /// 至少往右移这么多才算，免得本来就靠右的文件动一下就没了。
    nonisolated static let minimumTravel: CGFloat = 36

    nonisolated static func evaluate(center: NSPoint, start: NSPoint, panel: NSRect) -> (closeness: Double, isArmed: Bool) {
        // 右边多留一点，拖过头一点点也算；再往外就是要拖到别的地方去了。
        guard center.y >= panel.minY, center.y <= panel.maxY, center.x <= panel.maxX + 14, center.x > start.x else { return (0, false) }
        let fadeStart = panel.maxX - zone - 90
        let near = min(max((center.x - fadeStart) / 90, 0), 1)
        let travel = min((center.x - start.x) / minimumTravel, 1)
        return (near * travel, near >= 1 && travel >= 1)
    }

    func begin(at mouse: NSPoint, image: NSImage, frame: NSRect) {
        endTask?.cancel()
        isActive = false
        isReleasing = false
        isArmed = false
        startCenter = NSPoint(x: frame.midX, y: frame.midY)
        grip = CGSize(width: frame.midX - mouse.x, height: frame.midY - mouse.y)
        motion.begin(image: image)
    }

    func drag(to mouse: NSPoint) {
        guard let panel, let window = panel.window else { return }
        let frame = window.convertToScreen(panel.convert(panel.bounds, to: nil))
        let center = NSPoint(x: mouse.x + grip.width, y: mouse.y + grip.height)
        let result = Self.evaluate(center: center, start: startCenter, panel: frame)
        // 画布的原点在左上角。
        motion.center = CGPoint(x: center.x - frame.minX, y: frame.maxY - center.y)
        motion.closeness = result.closeness
        motion.isArmed = result.isArmed
        if isActive != (result.closeness > 0) { isActive = result.closeness > 0 }
        guard result.isArmed != isArmed else { return }
        isArmed = result.isArmed
        if isArmed, Defaults[.dayPickerHaptics] { Task { await XPCHelperClient.shared.performTrackpadTick() } }
    }

    /// 松手。返回要不要删。
    func end(at mouse: NSPoint) -> Bool {
        drag(to: mouse)
        guard isArmed else {
            isActive = false
            return false
        }
        isArmed = false
        release()
        return true
    }

    /// 把消失的过程放完。
    func release() {
        motion.release()
        isActive = true
        isReleasing = true
        endTask?.cancel()
        endTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ShelfTrashFrame.releaseDuration + 0.1))
            guard !Task.isCancelled else { return }
            self?.isActive = false
            self?.isReleasing = false
        }
    }
}

/// 数值平滑过渡。
@MainActor
final class ShelfTrashMotion {
    var center = CGPoint.zero
    var closeness = 0.0
    var isArmed = false
    private(set) var image: NSImage?
    private(set) var grains: [ShelfTrashGrain] = []
    private var cells: [ShelfTrashGrain] = []
    private var near = 0.0
    private var arm = 0.0
    private var time = 0.0
    private var released: Double?
    private var last: Date?

    func begin(image: NSImage) {
        self.image = image
        grains = ShelfTrashGrain.sample(image)
        cells = ShelfTrashGrain.cells(image)
        (closeness, near, arm, time) = (0, 0, 0, 0)
        isArmed = false
        released = nil
        last = nil
    }

    func release() { released = 0 }

    func step(to date: Date, reduceMotion: Bool) -> ShelfTrashFrame {
        let dt = min(max(date.timeIntervalSince(last ?? date), 0), 0.05)
        last = date
        if !reduceMotion { time += dt }
        if let released { self.released = released + dt } else {
            near += (closeness - near) * min(1, dt * 18)
            arm += ((isArmed ? 1 : 0) - arm) * min(1, dt * 14)
        }
        return ShelfTrashFrame(
            image: image, grains: grains, cells: cells, center: center, near: near, arm: arm, release: released, time: time)
    }
}

/// 从文件图标上取下来的一粒沙，颜色就是那一点本来的颜色。
struct ShelfTrashGrain {
    let place: CGPoint
    let color: RGB
    let depth, phase: Double

    /// 点阵里相邻两点的距离。
    static let cellSize = 3.6

    private struct Bitmap {
        let rep: NSBitmapImageRep
        let width, height: Int

        /// 某一点的颜色和不透明度。
        func pixel(_ x: Int, _ y: Int) -> (color: RGB, alpha: Double) {
            guard let data = rep.bitmapData, x >= 0, y >= 0, x < width, y < height else { return (.zero, 0) }
            let pixel = data + y * rep.bytesPerRow + x * 4
            let alpha = Double(pixel[3]) / 255
            guard alpha > 0.01 else { return (.zero, 0) }
            return (RGB(Double(pixel[0]), Double(pixel[1]), Double(pixel[2])) / (255 * alpha), alpha)
        }
    }

    @MainActor
    private static func bitmap(_ image: NSImage) -> Bitmap? {
        let (width, height) = (Int(image.size.width), Int(image.size.height))
        guard width > 1, height > 1,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return Bitmap(rep: rep, width: width, height: height)
    }

    /// 整齐排好的小圆点，depth 是这一格有多满。
    @MainActor
    static func cells(_ image: NSImage) -> [ShelfTrashGrain] {
        guard let bitmap = bitmap(image) else { return [] }
        var cells: [ShelfTrashGrain] = []
        for row in 0..<Int(Double(bitmap.height) / cellSize) {
            for column in 0..<Int(Double(bitmap.width) / cellSize) {
                let center = CGPoint(x: (Double(column) + 0.5) * cellSize, y: (Double(row) + 0.5) * cellSize)
                var (color, full) = (RGB.zero, 0.0)
                for dy in -1...1 {
                    for dx in -1...1 {
                        let pixel = bitmap.pixel(Int(center.x) + dx, Int(center.y) + dy)
                        // 文件名下面那层半透明的底不算。
                        guard pixel.alpha > 0.62 else { continue }
                        color += pixel.color * pixel.alpha
                        full += pixel.alpha
                    }
                }
                guard full > 1.2 else { continue }
                cells.append(ShelfTrashGrain(
                    place: CGPoint(x: center.x / Double(bitmap.width), y: center.y / Double(bitmap.height)),
                    color: visible(color / full), depth: full / 9, phase: .random(in: 0...1)))
            }
        }
        return cells
    }

    /// 太黑的在黑底上看不见，提亮一点。
    private static func visible(_ color: RGB) -> RGB { color.mixed(with: RGB(1, 1, 1), color.max() < 0.35 ? 0.35 : 0) }

    @MainActor
    static func sample(_ image: NSImage, count: Int = 2400) -> [ShelfTrashGrain] {
        guard let bitmap = bitmap(image) else { return [] }
        let (width, height) = (bitmap.width, bitmap.height)
        var grains: [ShelfTrashGrain] = []
        for _ in 0..<count * 6 where grains.count < count {
            let (x, y) = (Int.random(in: 0..<width), Int.random(in: 0..<height))
            let (color, alpha) = bitmap.pixel(x, y)
            // 文件名下面那层半透明的底不算。
            guard alpha > 0.62 else { continue }
            grains.append(ShelfTrashGrain(
                place: CGPoint(x: (Double(x) + .random(in: 0...1)) / Double(width), y: (Double(y) + .random(in: 0...1)) / Double(height)),
                color: visible(color), depth: .random(in: 0...1), phase: .random(in: 0...1)))
        }
        return grains
    }
}

// MARK: - 画

struct ShelfTrashFrame {
    static let releaseDuration = 2.0

    var image: NSImage?
    var grains: [ShelfTrashGrain]
    /// 点阵用：文件排成整齐的小圆点。
    var cells: [ShelfTrashGrain] = []
    /// 文件中心，以方框左上角为原点。
    var center: CGPoint
    var near: Double
    var arm: Double
    /// 松手后过了多久。
    var release: Double?
    var time: Double
}

@MainActor
struct ShelfTrashPainter {
    let frame: ShelfTrashFrame
    let size: CGSize

    static let red = RGB(1, 0.4, 0.37)
    private static let corner = 16.0

    private var near: Double { frame.near }
    private var arm: Double { frame.arm }
    /// 松手后走到哪了，没松手是 0。
    private var out: Double { min((frame.release ?? 0) / ShelfTrashFrame.releaseDuration, 1) }
    private var isReleased: Bool { frame.release != nil }
    private var right: Double { size.width }
    /// 光跟着手上下走，但不跑到圆角里去。
    private var focus: Double { min(max(frame.center.y, Self.corner + 22), size.height - Self.corner - 22) }

    private func smooth(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    func draw(_ style: ShelfTrashStyle, in canvas: GraphicsContext) {
        switch style {
        case .sand: sand(canvas)
        case .edge: edge(canvas)
        case .dots: dots(canvas)
        }
    }

    private func file(_ canvas: GraphicsContext, at center: CGPoint, scale: CGSize, opacity: Double) {
        guard let image = frame.image, opacity > 0.003 else { return }
        var layer = canvas
        layer.opacity = opacity
        layer.translateBy(x: center.x, y: center.y)
        layer.scaleBy(x: scale.width, y: scale.height)
        layer.draw(
            Image(nsImage: image),
            in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height))
    }

    // MARK: 边框

    private func edge(_ canvas: GraphicsContext) {
        let shown = smooth(near) * (1 - smooth((out - 0.7) / 0.3))
        let flash = isReleased ? sin(min(max((out - 0.2) / 0.6, 0), 1) * .pi) : 0

        var inside = canvas
        inside.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Self.corner))
        CanvasLight.glow(
            inside, CGPoint(x: right + 6, y: focus), 46 + 40 * arm + 26 * flash, Self.red,
            (0.22 + 0.3 * arm + 0.35 * flash) * shown)

        // 从手的高度往上下两头长，越远越淡。
        let length = (size.height * 0.55 + 100 * arm) * smooth(near) * (1 - smooth((out - 0.7) / 0.3))
        for direction in [-1.0, 1.0] {
            let path = rimHalf(direction)
            let total = (direction < 0 ? focus - Self.corner : size.height - Self.corner - focus) + Self.corner * .pi / 2 + 150
            let end = min(length / total, 1)
            let pieces = 26
            for index in 0..<pieces {
                let (from, to) = (Double(index) / Double(pieces) * end, Double(index + 1) / Double(pieces) * end)
                let fade = pow(1 - Double(index) / Double(pieces), 1.25)
                // 到位后有一小段光沿着边往外走。
                let run = arm * exp(-pow((Double(index) / Double(pieces) - (frame.time * 0.9).truncatingRemainder(dividingBy: 1.3)) * 7, 2))
                let light = min(fade * (0.45 + 0.55 * arm) + (run * 0.5 + flash * 0.5) * fade, 1) * shown
                canvas.stroke(
                    path.trimmedPath(from: from, to: min(to + 0.002, end)),
                    with: .color((Self.red.mixed(with: RGB(1, 1, 1), 0.35 * run + 0.45 * flash) * light).color()),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }

        if isReleased {
            pour(canvas)
        } else {
            file(canvas, at: frame.center, scale: CGSize(width: 1 - 0.08 * arm, height: 1 - 0.08 * arm), opacity: 1 - 0.3 * arm)
        }
    }

    /// 文件竖着切成很多条，靠右的先走，整张被拉长、收窄，流进那道光里。
    private func pour(_ canvas: GraphicsContext) {
        guard let image = frame.image else { return }
        let (width, height) = (image.size.width * 0.92, image.size.height * 0.92)
        let left = frame.center.x - width / 2
        let slices = 44
        func travel(_ u: Double) -> Double {
            let t = min(max((out - 0.03 - (1 - u) * 0.3) / 0.5, 0), 1)
            return t * t * (0.55 + 0.45 * t)
        }
        func edge(_ u: Double) -> Double { mix(left + u * width, right + 1, travel(u)) }

        var inside = canvas
        inside.clip(to: Path(CGRect(x: -40, y: -40, width: right + 41, height: size.height + 80)))
        inside.opacity = 0.7 * (1 - smooth((out - 0.58) / 0.24))
        inside.drawLayer { layer in
            for index in 0..<slices {
                let (from, to) = (Double(index) / Double(slices), Double(index + 1) / Double(slices))
                let (start, end) = (edge(from), edge(to))
                guard end - start > 0.05 else { continue }
                let gone = travel((from + to) / 2)
                let tall = height * mix(1, 0.34, smooth(gone))
                let middle = mix(frame.center.y, focus, smooth(gone))
                var slice = layer
                slice.clip(to: Path(CGRect(x: start, y: middle - tall / 2, width: end - start + 0.4, height: tall)))
                let stretch = (end - start) / (width / Double(slices))
                slice.draw(
                    Image(nsImage: image),
                    in: CGRect(x: start - from * width * stretch, y: middle - tall / 2, width: width * stretch, height: tall))
            }
        }
    }

    /// 从右边中间出发，绕过圆角，沿着上边或下边往左。
    private func rimHalf(_ direction: Double) -> Path {
        let y = direction < 0 ? 0 : size.height
        return Path { path in
            path.move(to: CGPoint(x: right, y: focus))
            path.addLine(to: CGPoint(x: right, y: y - direction * Self.corner))
            path.addQuadCurve(to: CGPoint(x: right - Self.corner, y: y), control: CGPoint(x: right, y: y))
            path.addLine(to: CGPoint(x: right - Self.corner - 150, y: y))
        }
    }

    // MARK: 细沙

    private func sand(_ canvas: GraphicsContext) {
        guard let image = frame.image else { return }
        let origin = CGPoint(x: frame.center.x - image.size.width / 2, y: frame.center.y - image.size.height / 2)
        let shown = smooth(near) * (1 - smooth((out - 0.8) / 0.2))
        // 还没散的部分：从右往左一点点变少，松手后全散。
        let before = mix(1.05, 0.46, smooth((near - 0.1) / 0.9))
        let solid = isReleased ? mix(before, -0.1, smooth(out / 0.5)) : before

        var body = canvas
        // 边界不是一刀切，跟着波纹起伏。
        body.clip(to: Path { path in
            path.move(to: origin)
            for step in 0...90 {
                let v = Double(step) / 90
                let ripple = 0.016 * sin(v * 19 + frame.time * 2) + 0.011 * sin(v * 83 - frame.time * 2) + 0.009 * sin(v * 197)
                path.addLine(to: CGPoint(x: origin.x + image.size.width * max(solid + ripple, 0), y: origin.y + image.size.height * v))
            }
            path.addLine(to: CGPoint(x: origin.x, y: origin.y + image.size.height))
            path.closeSubpath()
        })
        file(body, at: frame.center, scale: CGSize(width: 1, height: 1), opacity: 1)

        // 松手时飘到哪了，就从哪接着走。
        let held = frame.time - (frame.release ?? 0)
        func drifted(_ from: CGPoint, _ travel: Double, _ grain: ShelfTrashGrain) -> CGPoint {
            let swirl = sin(frame.time * 2.4 + grain.phase * 12 + travel * 5) * 9 * travel * (1 - travel) * 2.4
                + sin(grain.place.y * 9 + frame.time * 1.6) * 5 * smooth(travel * 3) * (1 - travel)
            let target = focus + (grain.place.y - 0.5) * 54 + (grain.phase - 0.5) * 26
            return CGPoint(x: mix(from.x, right + 2, travel), y: mix(from.y, target, smooth(travel)) + swirl)
        }
        for grain in frame.grains {
            guard grain.place.x - solid > -0.05 * grain.phase else { continue }
            var at = CGPoint(x: origin.x + grain.place.x * image.size.width, y: origin.y + grain.place.y * image.size.height)
            var (travel, opacity) = (0.0, 1.0)
            let loose = min(max((grain.place.x - before) * 2.2, 0), 1)
            if loose > 0 || !isReleased {
                let cycle = (held * (0.38 + 0.3 * grain.depth) + grain.phase).truncatingRemainder(dividingBy: 1)
                travel = loose * cycle * cycle * (0.55 + 0.45 * grain.depth)
                opacity = min(cycle * 8, 1) * (1 - smooth((cycle - 0.55) / 0.45) * 0.95)
                at = drifted(at, travel, grain)
            }
            if isReleased {
                // 靠右的先走，越走越快。
                let t = min(max((out - 0.02 - (1 - grain.place.x) * 0.36 - grain.depth * 0.16) / 0.44, 0), 1)
                let gone = t * t * (0.4 + 0.6 * t)
                at = drifted(at, gone, grain)
                travel = max(travel, gone)
                opacity = max(opacity, smooth(out / 0.2) * 0.85) * (1 - smooth((t - 0.88) / 0.12))
            }
            guard opacity > 0.01 else { continue }
            // 快到边上时染上那道光的颜色。
            let warm = smooth((travel - 0.35) / 0.5)
            CanvasLight.dot(canvas, at, 0.34 + 0.42 * grain.depth, grain.color.mixed(with: Self.red, warm).color(white: 0, opacity))
        }

        let flash = isReleased ? sin(min(max((out - 0.25) / 0.7, 0), 1) * .pi) : 0
        let half = (18 + 16 * arm + 8 * flash) * shown
        var inside = canvas
        inside.clip(to: Path(CGRect(x: 0, y: 0, width: right + 2, height: size.height)))
        CanvasLight.glow(inside, CGPoint(x: right, y: focus), 22 + 14 * arm + 16 * flash, Self.red, (0.25 + 0.25 * arm + 0.3 * flash) * shown)
        canvas.fill(
            Path(roundedRect: CGRect(x: right - 1.5, y: focus - half, width: 3, height: half * 2), cornerRadius: 1.5),
            with: .color(Self.red.color(white: 0.2 + 0.4 * flash, shown)))
    }

    // MARK: 点阵

    private func dots(_ canvas: GraphicsContext) {
        let shown = smooth(near) * (1 - smooth((out - 0.72) / 0.28))
        var inside = canvas
        inside.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3), cornerRadius: Self.corner - 3))
        let gap = 6.6
        let reach = (62 + 74 * arm) * shown
        let rows = Int(size.height / gap)
        for column in 0..<Int(max(reach / gap, 0) + 1) {
            for row in 0...rows {
                let at = CGPoint(x: right - 9 - Double(column) * gap, y: 6 + Double(row) * gap)
                let (dx, dy) = ((right - at.x) / max(reach, 1), (at.y - focus) / (52 + 22 * arm))
                let light = 1 - (dx * dx + dy * dy).squareRoot()
                guard light > 0 else { continue }
                let wave = 0.76 + 0.24 * sin(frame.time * 4.2 - Double(column) * 0.75 + Double(row) * 0.3)
                // 松手时从落点荡开一圈。
                var ring = 0.0
                if isReleased {
                    let far = hypot(at.x - right, at.y - focus)
                    ring = exp(-pow((far - (out - 0.42) * 300) / 15, 2)) * (1 - smooth((out - 0.78) / 0.2)) * (out > 0.38 ? 1 : 0)
                }
                let strength = min(pow(light, 0.85) * wave * (0.7 + 0.3 * arm) + ring * 0.7, 1.15)
                CanvasLight.dot(
                    inside, at, 0.5 + 1.95 * strength, Self.red.color(white: 0.5 * ring + 0.12 * strength, min(0.2 + 0.8 * strength, 1) * shown))
            }
        }
        guard isReleased, let image = frame.image else {
            return file(canvas, at: frame.center, scale: CGSize(width: 1 - 0.06 * arm, height: 1 - 0.06 * arm), opacity: 1)
        }
        // 文件先变成自己颜色的小圆点，再从右往左一列列滑过去，染红、熄灭。
        file(canvas, at: frame.center, scale: CGSize(width: 0.94, height: 0.94), opacity: 1 - smooth(out / 0.14))
        let formed = smooth(out / 0.16)
        for cell in frame.cells {
            let t = min(max((out - 0.14 - (1 - cell.place.x) * 0.34 - cell.phase * 0.05) / 0.36, 0), 1)
            let gone = t * t
            let home = CGPoint(
                x: frame.center.x + (cell.place.x - 0.5) * image.size.width * 0.94,
                y: frame.center.y + (cell.place.y - 0.5) * image.size.height * 0.94)
            let at = CGPoint(x: mix(home.x, right - 9, gone), y: mix(home.y, focus + (home.y - frame.center.y) * 0.7, smooth(gone)))
            let glowing = cell.color.mixed(with: Self.red, smooth((gone - 0.1) / 0.6))
            CanvasLight.dot(
                inside, at, ShelfTrashGrain.cellSize * 0.5 * (0.55 + 0.4 * cell.depth) * (1 - 0.35 * gone),
                glowing.color(white: 0.25 * sin(gone * .pi), formed * (1 - smooth((t - 0.82) / 0.18))))
        }
    }
}

struct ShelfTrashOverlay: View {
    @ObservedObject private var trash = ShelfTrash.shared
    @Default(.shelfTrashStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 画布比方框大一圈，文件碰到边也不会被切掉。
    private static let margin = 12.0

    var body: some View {
        ZStack {
            PanelReader()
            if trash.isActive {
                TimelineView(.animation) { context in
                    Canvas { canvas, size in
                        canvas.translateBy(x: Self.margin, y: Self.margin)
                        ShelfTrashPainter(
                            frame: trash.motion.step(to: context.date, reduceMotion: reduceMotion),
                            size: CGSize(width: size.width - Self.margin * 2, height: size.height - Self.margin * 2)
                        )
                        .draw(style, in: canvas)
                    }
                }
                .padding(-Self.margin)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 拖动时要知道方框在屏幕上的位置。
    private struct PanelReader: NSViewRepresentable {
        final class View: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> View {
            let view = View()
            ShelfTrash.shared.panel = view
            return view
        }

        func updateNSView(_ view: View, context: Context) { ShelfTrash.shared.panel = view }
    }
}

// MARK: - 设置

struct ShelfTrashStylePicker: View {
    @Default(.shelfTrashStyle) private var selection

    var body: some View {
        VStack(spacing: 6) {
            ForEach(ShelfTrashStyle.allCases) { style in
                Button { selection = style } label: { row(style) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: style.name))
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ style: ShelfTrashStyle) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: style.name)
                .foregroundStyle(.white)
                .frame(width: 34, alignment: .leading)
            ShelfTrashDemo(style: style, isPlaying: selection == style)
                .frame(height: 112)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: 132)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selection == style ? Color.effectiveAccent : .white.opacity(0.08), lineWidth: selection == style ? 2 : 1)
        }
        .contentShape(Rectangle())
    }
}

/// 选中的那个循环演示一遍拖过去、松手；没选中的停在快到边上的样子。
private struct ShelfTrashDemo: View {
    let style: ShelfTrashStyle
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    private static let image = NSWorkspace.shared.icon(for: .pdf).resized(to: NSSize(width: 58, height: 58))
    private static let grains = ShelfTrashGrain.sample(image)
    private static let cells = ShelfTrashGrain.cells(image)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isPlaying || reduceMotion)) { context in
            Canvas { canvas, size in
                canvas.stroke(
                    Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5), cornerRadius: 16),
                    with: .color(.white.opacity(0.1)), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10]))
                let time = isPlaying && !reduceMotion ? context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 5.6) : 2.1
                ShelfTrashPainter(frame: Self.frame(at: time, size: size), size: size).draw(style, in: canvas)
            }
        }
        .onChange(of: isPlaying) { _, playing in if playing { start = Date() } }
    }

    static func frame(at time: Double, size: CGSize) -> ShelfTrashFrame {
        func smooth(_ value: Double) -> Double {
            let t = min(max(value, 0), 1)
            return t * t * (3 - 2 * t)
        }
        let move = smooth((time - 0.4) / 1.3)
        let (from, to) = (size.width * 0.42, size.width - ShelfTrash.zone + 12)
        let x = from + (to - from) * move
        let release = time > 2.7 ? time - 2.7 : nil
        return ShelfTrashFrame(
            image: image, grains: grains, cells: cells, center: CGPoint(x: x, y: size.height / 2 + sin(time * 1.4) * 6),
            near: smooth((move - 0.35) / 0.55), arm: smooth((time - 1.6) / 0.25), release: release, time: time)
    }
}

private extension NSImage {
    func resized(to size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            return true
        }
    }
}

/// 文件多了一页三个，左右翻。
struct ShelfPages<Item: Identifiable, Content: View>: View {
    static var perPage: Int { 3 }

    let items: [Item]
    @ViewBuilder let content: (Item) -> Content
    @State private var leading: Item.ID?

    static func page(leading index: Int) -> Int { (index + perPage - 1) / perPage }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    content(item)
                        .containerRelativeFrame(.horizontal, count: Self.perPage, spacing: 0)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $leading)
        .scrollIndicators(.never)
        .overlay(alignment: .bottom) {
            if items.count > Self.perPage {
                let current = Self.page(leading: items.firstIndex { $0.id == leading } ?? 0)
                HStack(spacing: 5) {
                    ForEach(0..<Self.page(leading: items.count), id: \.self) { page in
                        Circle()
                            .fill(.white.opacity(page == current ? 0.85 : 0.25))
                            .frame(width: 4, height: 4)
                    }
                }
                .animation(.smooth(duration: 0.2), value: current)
                .offset(y: 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
