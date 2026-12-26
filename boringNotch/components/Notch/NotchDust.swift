//
//  NotchDust.swift
//  boringNotch
//
//  切到全屏时，收起状态的内容化成细尘飘散；切回来时细尘从刘海两侧出来，在黑色里面聚拢。
//

import AppKit
import SwiftUI

/// 一粒细尘。位置和速度的单位都是像素。
struct DustParticle {
    let x, y: Float
    let red, green, blue, alpha: Float
    /// 从总进度的哪一刻开始飘。离刘海越远越早。
    let start: Float
    let driftX, driftY, phase: Float
    /// 聚拢时从离原位多远的地方开始，总是在靠刘海的一侧。
    let arrivalX, arrivalY: Float

    static let lifetime: Float = 0.42

    struct State {
        let x, y, opacity: Float
    }

    /// progress 为 0 时在原位，为 1 时已完全消失。
    func state(at progress: Float) -> State {
        let time = min(max((progress - start) / Self.lifetime, 0), 1)
        let travel = time * time * (1.6 - 0.6 * time)
        let fade = min(max((time - 0.25) / 0.75, 0), 1)
        return State(
            x: x + driftX * travel,
            y: y + driftY * travel + sin(phase + time * 5) * 3.5 * travel,
            opacity: 1 - fade * fade * (3 - 2 * fade))
    }

    /// 聚拢时的样子。progress 从 1 走到 0，为 0 时在原位。
    func arrival(at progress: Float) -> State {
        func ease(_ value: Float) -> Float {
            let time = min(max(value, 0), 1)
            return time * time * (3 - 2 * time)
        }
        // 每粒走三分之二的时间，先后错开。
        let done = ease((1 - progress - phase / 6.3 * 0.34) / 0.66), left = 1 - done
        return State(
            x: x + arrivalX * left + sin(phase + done * 4) * abs(arrivalX) * 0.12 * sin(.pi * done),
            y: y + arrivalY * left,
            opacity: ease(done * 2.2))
    }
}

/// 刘海内容的一张静态图（预乘透明度的 RGBA，第一行在最上面）。
struct DustSnapshot {
    let width: Int
    let height: Int
    let scale: CGFloat
    let colorSpace: CGColorSpace
    var pixels: [UInt8]

    static func makeContext(_ data: UnsafeMutableRawPointer?, width: Int, height: Int, space: CGColorSpace) -> CGContext? {
        CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// 在图上做修改，坐标原点在左下角，单位是像素。
    mutating func draw(_ body: (CGContext) -> Void) {
        let (width, height, space) = (width, height, colorSpace)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = Self.makeContext(buffer.baseAddress, width: width, height: height, space: space) else { return }
            body(context)
        }
    }

    /// 接近纯黑的像素落在黑边上看不见，不必变成细尘。
    func particles() -> [DustParticle] {
        let middle = width / 2
        var bounds = (left: width, right: 0, top: height, bottom: 0)
        var visible: [(x: Int, y: Int, offset: Int)] = []
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                guard max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > 24 else { continue }
                visible.append((x, y, offset))
                bounds.left = min(bounds.left, x)
                bounds.right = max(bounds.right, x)
                bounds.top = min(bounds.top, y)
                bounds.bottom = max(bounds.bottom, y)
            }
        }
        let unit = Float(scale / 2)
        // 每一侧从最外缘开始散，封面大约 26 点宽。
        let reach = 52 * unit
        let center = Float(bounds.top + bounds.bottom) / 2
        return visible.map { item in
            let isLeft = item.x < middle
            let depth = Float(isLeft ? item.x - bounds.left : bounds.right - item.x)
            let speed = Float.random(in: 0...1)
            return DustParticle(
                x: Float(item.x), y: Float(item.y),
                red: Float(pixels[item.offset]), green: Float(pixels[item.offset + 1]),
                blue: Float(pixels[item.offset + 2]), alpha: Float(pixels[item.offset + 3]),
                start: min(depth / reach, 1) * 0.42 + Float.random(in: 0...0.16),
                driftX: (isLeft ? -1 : 1) * (26 + speed * speed * 110) * unit,
                driftY: Float.random(in: -0.62...0.38) * 34 * unit,
                phase: Float.random(in: 0...6.3),
                arrivalX: (isLeft ? 1 : -1) * Float.random(in: 12...96) * unit,
                arrivalY: center - Float(item.y) + Float.random(in: -25...25) * unit)
        }
    }

    /// 画出某一刻的样子。细尘落在像素之间时按比例分给相邻像素，移动才顺滑。
    func render(_ particles: [DustParticle], progress: Float, isArriving: Bool = false) -> CGImage? {
        var output = [UInt8](repeating: 0, count: width * height * 4)
        for particle in particles {
            let state = isArriving ? particle.arrival(at: progress) : particle.state(at: progress)
            guard state.opacity > 0.01 else { continue }
            let (left, top) = (state.x.rounded(.down), state.y.rounded(.down))
            let (fractionX, fractionY) = (state.x - left, state.y - top)
            for (stepX, weightX) in [(0, 1 - fractionX), (1, fractionX)] where weightX > 0 {
                for (stepY, weightY) in [(0, 1 - fractionY), (1, fractionY)] where weightY > 0 {
                    let (x, y) = (Int(left) + stepX, Int(top) + stepY)
                    guard x >= 0, x < width, y >= 0, y < height else { continue }
                    let weight = weightX * weightY * state.opacity
                    let offset = (y * width + x) * 4
                    // 聚拢时很多粒挤在一起，后画的盖住先画的，不然会叠得发白。
                    let rest = isArriving ? 1 - particle.alpha / 255 * weight : 1
                    func add(_ channel: Int, _ value: Float) {
                        output[offset + channel] = UInt8(min(255, Float(output[offset + channel]) * rest + value * weight))
                    }
                    add(0, particle.red)
                    add(1, particle.green)
                    add(2, particle.blue)
                    add(3, particle.alpha)
                }
            }
        }
        return output.withUnsafeMutableBytes {
            Self.makeContext($0.baseAddress, width: width, height: height, space: colorSpace)?.makeImage()
        }
    }
}

@MainActor
final class NotchDust {
    static let dissolveDuration: CFTimeInterval = 1.0
    static let gatherDuration: CFTimeInterval = 1.9
    /// 还没散完就切回来，直接倒着收回。
    private static let returnDuration: CFTimeInterval = 0.8

    fileprivate weak var view: NotchDustView?
    /// 收起状态下正在显示什么。聚拢时内容若已换成别的，就不用旧的细尘。
    var contentKey = ""
    var artwork: NSImage?
    /// 封面在窗口里的位置，左上角为原点。
    var artworkFrame: CGRect = .zero

    private var snapshot: DustSnapshot?
    private var savedKey = ""
    private var savedArtwork: NSImage?

    nonisolated init() {}

    /// 把当前内容变成细尘。返回 false 表示没有东西可散，由调用方照常处理。
    func dissolve() -> Bool {
        guard let view else { return false }
        if view.isRunning {
            view.run(to: 1, duration: Self.dissolveDuration)
            return true
        }
        guard let snapshot = view.capture() else { return false }
        let particles = snapshot.particles()
        guard !particles.isEmpty else { return false }
        self.snapshot = snapshot
        savedKey = contentKey
        savedArtwork = artwork
        view.isArriving = false
        view.start(snapshot: snapshot, particles: particles, from: 0)
        view.run(to: 1, duration: Self.dissolveDuration)
        return true
    }

    /// 让细尘聚回原样。返回 false 表示内容已经变了，由调用方照常处理。
    func gather(completion: @escaping () -> Void) -> Bool {
        let isReturning = view?.isRunning ?? false
        guard let view, var snapshot, savedKey == contentKey else {
            cancel()
            return false
        }
        // 图案由 DustStage 自己从刘海里聚出来，不用旧的截图。
        if savedKey.hasPrefix(Self.idlePrefix), !isReturning {
            cancel()
            return false
        }
        if savedArtwork !== artwork {
            guard contentKey == LiveActivityItem.music.id, let artwork, !artworkFrame.isEmpty else {
                cancel()
                return false
            }
            replaceArtwork(in: &snapshot, with: artwork)
            self.snapshot = snapshot
            savedArtwork = artwork
            view.start(snapshot: snapshot, particles: snapshot.particles(), from: isReturning ? view.progress : 1)
        } else if !isReturning {
            view.start(snapshot: snapshot, particles: snapshot.particles(), from: 1)
        }
        if !isReturning { view.isArriving = true }
        view.run(to: 0, duration: isReturning && !view.isArriving ? Self.returnDuration : Self.gatherDuration, completion: completion)
        return true
    }

    static let idlePrefix = "idle-"

    func isGathering(_ key: String) -> Bool { key == savedKey }

    /// 拼到一半不要了，很快淡掉。
    func abandon() { view?.fadeOut() }

    func cancel() {
        view?.stop()
    }

    private func replaceArtwork(in snapshot: inout DustSnapshot, with image: NSImage) {
        let scale = snapshot.scale
        let frame = CGRect(
            x: artworkFrame.minX * scale, y: CGFloat(snapshot.height) - artworkFrame.maxY * scale,
            width: artworkFrame.width * scale, height: artworkFrame.height * scale)
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil), source.width > 0, source.height > 0 else { return }
        let ratio = min(frame.width / CGFloat(source.width), frame.height / CGFloat(source.height))
        let size = CGSize(width: CGFloat(source.width) * ratio, height: CGFloat(source.height) * ratio)
        let target = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        snapshot.draw { context in
            context.clear(frame.insetBy(dx: -1, dy: -1))
            context.interpolationQuality = .high
            let radius = min(4 * scale, size.width / 2, size.height / 2)
            context.addPath(CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            context.draw(source, in: target)
        }
    }
}

final class NotchDustView: NSView {
    private(set) var progress: Float = 0
    /// 用聚拢的走法，而不是把飘散倒着放。
    var isArriving = false
    private var opacity: Float = 1
    private var isFading = false
    var isRunning: Bool { link != nil }

    private var link: CADisplayLink?
    private var snapshot: DustSnapshot?
    private var particles: [DustParticle] = []
    private var target: Float = 0
    private var duration: CFTimeInterval = 1
    private var lastFrame: CFTimeInterval?
    private var completion: (() -> Void)?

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
        if window == nil { stop() }
    }

    /// 截下窗口里这一条现在的样子。
    func capture() -> DustSnapshot? {
        guard let content = window?.contentView, !bounds.isEmpty else { return nil }
        let area = convert(bounds, to: content)
        guard let rep = content.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        content.cacheDisplay(in: area, to: rep)
        guard let image = rep.cgImage else { return nil }
        let candidate = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let space = candidate.model == .rgb ? candidate : CGColorSpaceCreateDeviceRGB()
        var snapshot = DustSnapshot(
            width: image.width, height: image.height, scale: CGFloat(image.width) / area.width,
            colorSpace: space, pixels: [UInt8](repeating: 0, count: image.width * image.height * 4))
        snapshot.draw { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        return snapshot
    }

    func start(snapshot: DustSnapshot, particles: [DustParticle], from progress: Float) {
        self.snapshot = snapshot
        self.particles = particles
        self.progress = progress
        isFading = false
        opacity = 1
        show()
    }

    func run(to target: Float, duration: CFTimeInterval, completion: (() -> Void)? = nil) {
        self.target = target
        self.duration = duration
        self.completion = completion
        guard link == nil else { return }
        lastFrame = nil
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func fadeOut() {
        guard isRunning else { return stop() }
        completion = nil
        isFading = true
    }

    func stop() {
        isFading = false
        opacity = 1
        link?.invalidate()
        link = nil
        completion = nil
        snapshot = nil
        particles = []
        layer?.contents = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        // 主线程偶尔卡一下时，动画慢半拍也比跳过去好看。
        let elapsed = min(link.targetTimestamp - (lastFrame ?? link.timestamp), 1.0 / 30)
        lastFrame = link.targetTimestamp
        let change = Float(elapsed / duration)
        progress = target > progress ? min(target, progress + change) : max(target, progress - change)
        if isFading {
            opacity -= Float(elapsed / 0.3)
            if opacity <= 0 { return stop() }
        }
        show()
        guard progress == target else { return }
        let completion = completion
        self.completion = nil
        self.link?.invalidate()
        self.link = nil
        completion?()
        // 聚拢后等真正的内容先显示出来，再撤掉细尘，避免闪一下。
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.stop()
        }
    }

    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.contents = snapshot?.render(particles, progress: 0)
            layer?.opacity = (1 - progress) * opacity
        } else {
            layer?.contents = snapshot?.render(particles, progress: progress, isArriving: isArriving)
            layer?.opacity = opacity
        }
        CATransaction.commit()
    }
}

struct NotchDustOverlay: NSViewRepresentable {
    let dust: NotchDust

    func makeNSView(context: Context) -> NotchDustView {
        let view = NotchDustView()
        dust.view = view
        return view
    }

    func updateNSView(_ nsView: NotchDustView, context: Context) {
        dust.view = nsView
    }
}
