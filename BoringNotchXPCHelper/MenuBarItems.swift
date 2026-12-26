//
//  MenuBarItems.swift
//  BoringNotchXPCHelper
//
//  菜单栏上每个图标、每个菜单标题占了哪一段，刘海展开时好停在它们之间的空隙里。
//

import AppKit

enum MenuBarItems {
    /// 每四个数一组：左、右、上、下，从主屏左上角算起。没有权限或系统不一样就是空的。
    static func spans(frontmost: pid_t) -> [Double] {
        guard AXIsProcessTrusted() else { return [] }
        return (icons() + titles(of: frontmost)).flatMap { [$0.minX, $0.maxX, $0.minY, $0.maxY].map(Double.init) }
    }

    /// 只看最外面一层：别的软件的图标，里面装的是整个软件，不能往下翻。
    private static func icons() -> [CGRect] {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { return [] }
        let app = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        return children(of: app).flatMap(children(of:)).compactMap { item in
            guard let frame = frame(of: item), frame.width > 0, frame.height < 60 else { return nil }
            // 别的软件的图标跟菜单栏一样高、两边自带 8 点空白；系统的没有。
            let isSystem = children(of: item).first.flatMap { value($0, kAXSubroleAttribute) as? String } == "AXHostingView"
            return !isSystem && frame.minY == 0 && frame.width > 20 ? frame.insetBy(dx: 8, dy: 0) : frame
        }
    }

    private static func titles(of pid: pid_t) -> [CGRect] {
        guard pid > 0 else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar = value(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return children(of: bar as! AXUIElement).compactMap { frame(of: $0) }.filter { $0.width > 20 }.map { $0.insetBy(dx: 8, dy: 0) }
    }

    private static func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }
}
