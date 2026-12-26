//
//  ElasticScroll.swift
//  boringNotch
//
//  位置始终连续的纵向滚动。系统滚动视图在回弹途中被反向拖动时会直接归零，
//  画面会跳一下；这里自己计算位移，回弹途中随时可以从当前位置接手。
//

import AppKit
import SwiftUI

@MainActor
final class ElasticScroller: ObservableObject {
    /// 内容的纵向位移：0 为顶部，往下看为负，超出两端的部分就是拉伸。
    @Published private(set) var offset: CGFloat = 0

    private(set) var viewportHeight: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0
    private(set) var isSpringing = false

    private var velocity: CGFloat = 0
    private var ignoresMomentum = false
    private var hasInteracted = false
    private var focusOffset: CGFloat?
    /// 后面的内容不够长时，也让那一行停在顶上，下面空着。
    private var pinsFocus = false
    private var hasPlaced = false
    private var lastEventTime: TimeInterval = 0
    private var link: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0

    /// 回弹快慢，越大越干脆。
    private static let springFrequency: CGFloat = 16
    private static let stretch: CGFloat = 0.4
    private static let maxVelocity: CGFloat = 2000

    private var minOffset: CGFloat {
        min(0, viewportHeight - contentHeight, pinsFocus ? focusOffset ?? 0 : 0)
    }
    private var isOutside: Bool { offset > 0 || offset < minOffset }

    // MARK: 布局

    func updateSizes(viewport: CGFloat? = nil, content: CGFloat? = nil) {
        if let viewport { viewportHeight = viewport }
        if let content { contentHeight = content }
        guard viewportHeight > 0, contentHeight > 0 else { return }
        if !isSpringing, offset < minOffset { offset = minOffset }
        applyFocus()
    }

    /// 用户还没动过时，把某一行停到顶部附近。
    func focus(rowTop: CGFloat, margin: CGFloat, pins: Bool = false) {
        pinsFocus = pins
        focusOffset = margin - rowTop
        applyFocus()
    }

    /// 行位置和高度谁先测出来都不一定，凑齐了才生效。
    private func applyFocus() {
        guard let focusOffset, !hasInteracted, viewportHeight > 0, contentHeight > 0 else { return }
        let target = min(0, max(minOffset, focusOffset))
        guard target != offset else { hasPlaced = true; return }
        // 刚打开时直接到位；之后勾掉一条，再平滑地换到下一条。
        var transaction = Transaction(animation: hasPlaced ? .smooth(duration: 0.35) : nil)
        transaction.disablesAnimations = !hasPlaced
        withTransaction(transaction) { offset = target }
        hasPlaced = true
    }

    // MARK: 输入

    func beginDrag(at time: TimeInterval) {
        hasInteracted = true
        ignoresMomentum = false
        stopSpring()
        velocity = 0
        lastEventTime = time
    }

    func drag(by delta: CGFloat, at time: TimeInterval) {
        hasInteracted = true
        stopSpring()
        move(by: delta, at: time)
    }

    func endDrag(at time: TimeInterval) {
        guard isOutside else { return }
        // 手指停住一会儿再松开，就不该带着之前的速度。
        if time - lastEventTime > 0.05 { velocity = 0 }
        ignoresMomentum = true
        startSpring()
    }

    func momentum(by delta: CGFloat, at time: TimeInterval) {
        guard !ignoresMomentum else { return }
        let elapsed = max(time - lastEventTime, 1.0 / 240)
        let next = offset + delta
        if next > 0 || next < minOffset {
            // 惯性撞到边缘：把剩余速度交给弹簧，后面的惯性事件不再理会。
            velocity = clampVelocity(delta / elapsed)
            offset = min(0, max(minOffset, next))
            ignoresMomentum = true
            startSpring()
        } else {
            move(by: delta, at: time)
        }
    }

    /// 普通鼠标滚轮，不拉伸。
    func wheel(by delta: CGFloat) {
        hasInteracted = true
        stopSpring()
        offset = min(0, max(minOffset, offset + delta))
    }

    private func move(by delta: CGFloat, at time: TimeInterval) {
        let previous = offset
        let bound: CGFloat = previous > 0 ? 0 : (previous < minOffset ? minOffset : previous)
        // 从当前画面位置反推手指位置，所以任何时候接手都不会跳。
        let raw = bound + unstretched(previous - bound) + delta
        if raw > 0 {
            offset = stretched(raw)
        } else if raw < minOffset {
            offset = minOffset + stretched(raw - minOffset)
        } else {
            offset = raw
        }
        let elapsed = max(time - lastEventTime, 1.0 / 240)
        velocity = clampVelocity((offset - previous) / elapsed)
        lastEventTime = time
    }

    private func clampVelocity(_ value: CGFloat) -> CGFloat {
        min(Self.maxVelocity, max(-Self.maxVelocity, value))
    }

    /// 越拉越紧的阻尼曲线，以及它的反函数。
    private func stretched(_ distance: CGFloat) -> CGFloat {
        let size = max(viewportHeight, 1)
        let pulled = abs(distance) * Self.stretch
        return (distance < 0 ? -1 : 1) * size * pulled / (size + pulled)
    }

    private func unstretched(_ distance: CGFloat) -> CGFloat {
        let size = max(viewportHeight, 1)
        let shown = min(abs(distance), size * 0.95)
        return (distance < 0 ? -1 : 1) * shown * size / (Self.stretch * (size - shown))
    }

    // MARK: 回弹

    private func startSpring() {
        isSpringing = true
        guard link == nil, let screen = NSScreen.main else { return }
        lastFrameTime = CACurrentMediaTime()
        let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stopSpring() {
        isSpringing = false
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let elapsed = min(max(now - lastFrameTime, 0), 1.0 / 30)
        lastFrameTime = now
        advanceSpring(by: elapsed)
    }

    /// 临界阻尼弹簧的精确解：平稳回位、不来回晃，和帧率无关。
    func advanceSpring(by elapsed: TimeInterval) {
        guard isSpringing else { return }
        let target = min(0, max(minOffset, offset))
        // 刚撞到边缘时还在边界上，由速度带出去，再被拉回来。
        let distance = offset - target
        let w = Self.springFrequency, t = CGFloat(elapsed)
        let decay = exp(-w * t)
        let c = velocity + w * distance
        let newDistance = (distance + c * t) * decay
        velocity = (velocity - w * c * t) * decay
        if abs(newDistance) < 0.25, abs(velocity) < 8 {
            offset = target
            velocity = 0
            stopSpring()
        } else {
            offset = target + newDistance
        }
    }
}

struct ElasticScroll<Content: View>: View {
    /// 再大一点，上一条就会露出半截字。
    var focusMargin: CGFloat = 7
    var pinsFocus = false
    @ViewBuilder var content: Content

    static var coordinateSpace: String { "ElasticScrollContent" }

    @StateObject private var scroller = ElasticScroller()
    @State private var isHovering = false
    @State private var monitor: Any?

    var body: some View {
        GeometryReader { geo in
            content
                .frame(width: geo.size.width, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .coordinateSpace(name: Self.coordinateSpace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    scroller.updateSizes(content: $0)
                }
                .onPreferenceChange(ElasticScrollFocusKey.self) { top in
                    guard let top else { return }
                    MainActor.assumeIsolated {
                        scroller.updateSizes(viewport: geo.size.height)
                        scroller.focus(rowTop: top, margin: focusMargin, pins: pinsFocus)
                    }
                }
                .modifier(VerticalSlide(y: scroller.offset))
                .onAppear { scroller.updateSizes(viewport: geo.size.height) }
                .onChange(of: geo.size.height) { _, height in scroller.updateSizes(viewport: height) }
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onAppear(perform: installMonitor)
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            scroller.stopSpring()
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isHovering else { return event }
            handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas else {
            scroller.wheel(by: delta * 12)
            return
        }
        if !event.momentumPhase.isEmpty {
            if delta != 0 { scroller.momentum(by: delta, at: event.timestamp) }
            return
        }
        if event.phase == .began { scroller.beginDrag(at: event.timestamp) }
        if delta != 0 { scroller.drag(by: delta, at: event.timestamp) }
        if event.phase == .ended || event.phase == .cancelled { scroller.endDrag(at: event.timestamp) }
    }
}

/// 打开时要停到顶部附近的那一行，由那一行自己上报位置。
struct ElasticScrollFocusKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

private struct VerticalSlide: GeometryEffect {
    var y: CGFloat
    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
    }
}
