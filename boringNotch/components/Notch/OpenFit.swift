//
//  OpenFit.swift
//  boringNotch
//
//  展开时两边停在哪：菜单栏上的图标要么整个盖住，要么完全不碰，不切成两半。
//

import AppKit

/// 从屏幕正中往外数。
struct OpenFit: Equatable {
    /// 直边离正中多远。
    var side: CGFloat
    /// 顶上往外翻的弧。
    var flare: CGFloat

    var width: CGFloat { 2 * (side + flare) }

    static let standard = OpenFit(
        side: openNotchSize.width / 2 - cornerRadiusInsets.opened.top, flare: cornerRadiusInsets.opened.top)

    /// 弧那一段是斜的，盖不全，所以图标只能在直边以内，或者在弧以外。
    private func isClear(of items: [ClosedRange<CGFloat>]) -> Bool {
        items.allSatisfy { $0.upperBound <= side || $0.lowerBound >= side + flare }
    }

    /// 在平时的宽度附近找一个两边都不切的；两边顾不全就先顾右边的图标；再不行就照旧。
    static func best(left: [ClosedRange<CGFloat>], right: [ClosedRange<CGFloat>]) -> OpenFit {
        func search(_ items: [ClosedRange<CGFloat>]) -> OpenFit? {
            var found: (fit: OpenFit, cost: CGFloat)?
            for side in stride(from: standard.side - 52, through: openNotchSize.width / 2 - 8, by: 1) {
                for flare in stride(from: CGFloat(8), through: min(standard.flare, openNotchSize.width / 2 - side), by: 1) {
                    let cost = abs(side - standard.side) + 1.2 * (standard.flare - flare)
                    guard cost < found?.cost ?? .infinity else { continue }
                    let fit = OpenFit(side: side, flare: flare)
                    if fit.isClear(of: items) { found = (fit, cost) }
                }
            }
            return found?.fit
        }
        return search(left + right) ?? search(right) ?? .standard
    }
}

@MainActor
final class MenuBarIcons {
    static let shared = MenuBarIcons()

    private var items: [CGRect] = []
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private init() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                // 菜单换好了再看。
                MainActor.assumeIsolated { MenuBarIcons.shared.refresh(after: 0.4) }
            })
        }
        refresh()
    }

    func refresh(after delay: Double = 0) {
        guard !observers.isEmpty else { return }
        refreshTask?.cancel()
        refreshTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            let numbers = await XPCHelperClient.shared.menuBarItemSpans(frontmost: pid)
            guard !Task.isCancelled else { return }
            items = Self.rects(numbers)
        }
    }

    nonisolated static func rects(_ numbers: [Double]) -> [CGRect] {
        stride(from: 0, to: numbers.count - numbers.count % 4, by: 4).map {
            CGRect(x: numbers[$0], y: numbers[$0 + 2], width: numbers[$0 + 1] - numbers[$0], height: numbers[$0 + 3] - numbers[$0 + 2])
        }
    }

    func fit(on screen: NSScreen?) -> OpenFit {
        // 全屏时那一排是黑边，没有图标。
        guard let screen, !items.isEmpty, FullscreenStrip.span(on: screen) == nil else { return .standard }
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY
        return Self.fit(items, middle: screen.frame.midX, in: CGRect(x: screen.frame.minX, y: top, width: screen.frame.width, height: 60))
    }

    nonisolated static func fit(_ items: [CGRect], middle: CGFloat, in bar: CGRect) -> OpenFit {
        let items = items.filter { $0.width > 0 && bar.contains(CGPoint(x: $0.midX, y: $0.midY)) }
        return OpenFit.best(
            left: items.filter { $0.midX < middle }.map { (middle - $0.maxX)...(middle - $0.minX) },
            right: items.filter { $0.midX >= middle }.map { ($0.minX - middle)...($0.maxX - middle) })
    }
}
