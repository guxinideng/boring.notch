//
//  SimpleSettingsView.swift
//  boringNotch
//
//  设置就这一页，只放用得到的。
//

import Defaults
import KeyboardShortcuts
import SwiftUI

struct SimpleSettingsView: View {
    @Default(.osdReplacement) private var osdReplacement

    var body: some View {
        Form {
            Section {
                ProgressStylePicker()
            } header: {
                Text(verbatim: "播放")
            } footer: {
                Text(verbatim: "进度条听歌和看视频分开选，颜色跟着封面走。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LevelReplacementToggle()
                if osdReplacement {
                    LevelStylePicker()
                }
            } header: {
                Text(verbatim: "音量和亮度")
            }

            Section {
                EventReminderToggle()
                TaskReminderToggle()
                Defaults.Toggle(key: .hideCompletedReminders) {
                    Text(verbatim: "隐藏已完成的提醒事项")
                }
                CalendarChoices()
            } header: {
                Text(verbatim: "日程和提醒事项")
            }

            Section {
                CountdownShortcutRecorder()
                CountdownPagePicker()
                CountdownStylePicker()
            } header: {
                Text(verbatim: "倒计时")
            } footer: {
                Text(verbatim: "按快捷键打开，← → 或左右滑选时间，回车开始，Esc 收起。暂停后重新选时间等于重来。放歌时月亮样式会换成描边。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ShelfTrashStylePicker()
            } header: {
                Text(verbatim: "暂存区")
            } footer: {
                Text(verbatim: "按住文件往右拖，到位后松手即删除。只从暂存区删，原文件不动。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Defaults.Toggle(key: .dayPickerHaptics) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "滑动时震动")
                        Text(verbatim: "换日期、选倒计时、推迟提醒、暂存区拖动删除")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                LaunchAtLoginToggle()
            } header: {
                Text(verbatim: "通用")
            }

            if !Edition.isPersonal { TuningSection() }

            Section {
                HStack {
                    Text(verbatim: "版本 " + (Bundle.main.releaseVersionNumber ?? "—"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit app") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
        .accentColor(.effectiveAccent)
    }
}

/// 开关以实际结果为准：没改成就弹回去，并说明一声。
struct LaunchAtLoginToggle: View {
    @State private var isOn = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { isOn }, set: update)) {
                Text("Launch at login")
            }
            if failed {
                Text(verbatim: "没有改成功，请再试一次。")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .task { isOn = await XPCHelperClient.shared.launchesAtLogin() }
    }

    private func update(_ wanted: Bool) {
        isOn = wanted
        Task {
            isOn = await XPCHelperClient.shared.setLaunchAtLogin(wanted)
            failed = isOn != wanted
        }
    }
}

struct CountdownShortcutRecorder: View {
    var body: some View {
        KeyboardShortcuts.Recorder(for: .toggleCountdown) { Text(verbatim: "打开倒计时") }
        KeyboardShortcuts.Recorder(for: .pauseCountdown) { Text(verbatim: "暂停或继续倒计时") }
    }
}
