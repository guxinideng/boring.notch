//
//  LoginAgent.swift
//  Shared
//
//  开机自启。系统的登录项记录还绑着官方版的签名，会拒绝自己编译的版本，
//  所以改用用户目录里的登录启动文件（~/Library/LaunchAgents）。
//

import Foundation

struct LoginAgent {
    static let label = "theboringteam.boringnotch.login"

    var folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents")

    var file: URL { folder.appending(path: Self.label + ".plist") }

    var isEnabled: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func contents(app: URL) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", app.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
    }

    func enable(app: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListSerialization
            .data(fromPropertyList: Self.contents(app: app), format: .xml, options: 0)
            .write(to: file, options: .atomic)
    }

    func disable() throws {
        if isEnabled { try FileManager.default.removeItem(at: file) }
    }
}
