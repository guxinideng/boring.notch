//
//  FullscreenStrip.swift
//  boringNotch
//
//  全屏时屏幕顶上那条黑边在哪里。切换桌面时黑边会跟着滑走，刘海下面的弧要跟着它收掉或长出来，
//  而系统要等切换完才发通知，所以直接看黑边那个窗口滑到了哪。
//

import AppKit

@MainActor
final class FullscreenStrip: ObservableObject {
    struct Window {
        let layer: Int
        let frame: CGRect
    }

    /// 黑边左右两端离屏幕正中多远；没有黑边就是空。
    @Published private(set) var span: ClosedRange<CGFloat>?

    /// 刘海下面有东西露出来时才跟着看，平时不查。
    func follow(_ screen: NSScreen?, isHanging: Bool) async {
        guard let screen, screen.safeAreaInsets.top > 0,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // 正在收起时再跟一会儿，等它缩回去。
        let deadline = isHanging ? Date.distantFuture : Date().addingTimeInterval(1)
        while !Task.isCancelled, Date() < deadline {
            let isMoving = update(screen)
            // 平时慢慢看，滑起来了才逐帧跟；在普通桌面上可以更慢，弧长出来晚一点看不出。
            try? await Task.sleep(for: .milliseconds(isMoving ? 8 : span == nil ? 150 : 60))
        }
        if !Task.isCancelled { span = nil }
    }

    /// 返回黑边是不是正在滑。
    private func update(_ screen: NSScreen) -> Bool {
        let (windows, frame) = Self.windows(on: screen)
        let new = Self.span(of: windows, on: frame)
        if new != span { span = new }
        return Self.bars(in: windows, on: frame).count > 1
    }

    static func span(on screen: NSScreen) -> ClosedRange<CGFloat>? {
        let (windows, frame) = windows(on: screen)
        return span(of: windows, on: frame)
    }

    private static func windows(on screen: NSScreen) -> ([Window], CGRect) {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = info.compactMap { item -> Window? in
            guard let layer = item[kCGWindowLayer as String] as? Int, let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(layer: layer, frame: frame)
        }
        // 窗口列表的纵坐标从主屏顶上往下数。
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY
        let frame = CGRect(x: screen.frame.minX, y: top, width: screen.frame.width, height: screen.frame.height)
        return (windows, frame)
    }

    /// 横跨整个屏幕、贴着顶的窄条：普通桌面的菜单栏和全屏的黑边都是。
    nonisolated static func bars(in windows: [Window], on screen: CGRect) -> [CGRect] {
        windows.filter {
            $0.layer == Int(CGWindowLevelForKey(.mainMenuWindow)) && $0.frame.minY == screen.minY
                && abs($0.frame.width - screen.width) < 1 && $0.frame.height < 60
        }.map(\.frame)
    }

    /// 底下没有桌面跟着一起动的，就是全屏的黑边。
    nonisolated static func span(of windows: [Window], on screen: CGRect) -> ClosedRange<CGFloat>? {
        let desktops = windows.filter { $0.layer == Int(CGWindowLevelForKey(.desktopIconWindow)) && $0.frame.minY == screen.minY }
        return bars(in: windows, on: screen)
            .filter { bar in !desktops.contains { abs($0.frame.minX - bar.minX) < 1 } }
            // 两个全屏之间切换时有两条，看占屏幕多的那条。
            .min { abs($0.midX - screen.midX) < abs($1.midX - screen.midX) }
            .map { ($0.minX - screen.midX)...($0.maxX - screen.midX) }
    }
}
