//
//  AppIconWriter.swift
//  BoringNotchXPCHelper
//

import AppKit

extension BoringNotchXPCHelper {
    /// 只换自己所在的那个应用的图标，不接受别的路径。
    @objc func setAppIcon(_ png: Data, with reply: @escaping (Bool) -> Void) {
        let app = Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let image = NSImage(data: png) else { return reply(false) }
        DispatchQueue.main.async {
            reply(NSWorkspace.shared.setIcon(image, forFile: app.path))
        }
    }
}
