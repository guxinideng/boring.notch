//
//  LoginAgentWriter.swift
//  BoringNotchXPCHelper
//

import Foundation

extension BoringNotchXPCHelper {
    /// 主应用在沙盒里，读写不了登录启动文件，由这里代劳。只启动自己所在的那个应用。
    @objc func setLaunchAtLogin(_ enabled: Bool, with reply: @escaping (Bool) -> Void) {
        let app = Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let agent = LoginAgent()
        do {
            if enabled {
                guard app.pathExtension == "app" else { return reply(agent.isEnabled) }
                try agent.enable(app: app)
            } else {
                try agent.disable()
            }
        } catch {
            NSLog("Failed to update login agent: %@", error.localizedDescription)
        }
        reply(agent.isEnabled)
    }

    @objc func launchesAtLogin(with reply: @escaping (Bool) -> Void) {
        reply(LoginAgent().isEnabled)
    }
}
