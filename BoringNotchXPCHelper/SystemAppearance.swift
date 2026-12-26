//
//  SystemAppearance.swift
//  BoringNotchXPCHelper
//

import Foundation

/// 系统深浅色。用的是 SkyLight 的私有接口，切换后「自动」仍然开着。
private enum SystemAppearance {
    typealias Get = @convention(c) () -> Bool
    typealias Set = @convention(c) (Bool) -> Void

    static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    static func load<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    static let isAutomatic = load("SLSGetAppearanceThemeSwitchesAutomatically", as: Get.self)
    static let isDark = load("SLSGetAppearanceThemeLegacy", as: Get.self)
    static let setDark = load("SLSSetAppearanceThemeLegacy", as: Set.self)
}

extension BoringNotchXPCHelper {
    /// 只在系统设为「自动」时才切。没开自动也算完成，不再重试。
    @objc func setDarkAppearance(_ dark: Bool, with reply: @escaping (Bool) -> Void) {
        guard let isAutomatic = SystemAppearance.isAutomatic, let isDark = SystemAppearance.isDark,
              let setDark = SystemAppearance.setDark else { return reply(false) }
        guard isAutomatic(), isDark() != dark else { return reply(true) }
        setDark(dark)
        reply(isDark() == dark)
    }
}
