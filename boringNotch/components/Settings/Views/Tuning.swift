//
//  Tuning.swift
//  boringNotch
//
//  公开版设置最下面的「更多调整」。自己用的那版不显示，全按默认值走。
//

import Defaults
import SwiftUI

/// 打包时带上 BN_PERSONAL=YES 就是自己用的那版，不带就是公开版。
enum Edition {
    static let isPersonal = Bundle.main.object(forInfoDictionaryKey: "BNPersonal") as? String == "YES"
}

extension Defaults.Keys {
    /// 提醒弹出后停留几秒，0 是一直留到处理。
    static let reminderStay = Key<Double>("reminderStay", default: 20)
    /// 要动身的日程提前几分钟提醒。
    static let eventLeadMinutes = Key<Int>("eventLeadMinutes", default: 10)
    static let snoozeChoice = Key<SnoozeChoice>("snoozeChoice", default: .short)
    /// 日程圆圈最多提前几分钟出现，0 是不出现。
    static let ringMinutes = Key<Int>("ringMinutes", default: 60)
    /// 几分钟没用就把星尘收起，0 是不收。
    static let tuckMinutes = Key<Int>("tuckMinutes", default: 10)
    /// 音量和亮度提示停留几秒。
    static let levelStay = Key<Double>("levelStay", default: 1.5)
    static let simplifiesChinese = Key<Bool>("simplifiesChinese", default: true)
    /// 会改整台电脑的外观，公开版默认不动。
    static let followsDaylight = Key<Bool>("followsDaylight", default: Edition.isPersonal)
}

/// 推迟提醒的三个档位。
enum SnoozeChoice: String, CaseIterable, Defaults.Serializable {
    case short, medium, long

    /// 第一格是不推迟。
    var minutes: [Int] {
        switch self {
        case .short: [0, 5, 10, 20]
        case .medium: [0, 10, 30, 60]
        case .long: [0, 15, 30, 60]
        }
    }

    var title: String { minutes.dropFirst().map(String.init).joined(separator: "、") + " 分钟" }
}

struct TuningSection: View {
    @State var isExpanded = false
    @Default(.reminderStay) private var reminderStay
    @Default(.eventLeadMinutes) private var eventLeadMinutes
    @Default(.snoozeChoice) private var snoozeChoice
    @Default(.ringMinutes) private var ringMinutes
    @Default(.tuckMinutes) private var tuckMinutes
    @Default(.levelStay) private var levelStay
    @Default(.minimumHoverDuration) private var hoverDelay
    @Default(.hideNotchOption) private var hideNotchOption

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                heading("停留和提前")
                choice("提醒弹出后停留", $reminderStay, [(10, "10 秒"), (20, "20 秒"), (30, "30 秒"), (60, "1 分钟"), (0, "一直留到处理")],
                       note: reminderStay == 0 ? "提醒事项会留到勾掉或推迟；日程最多留 1 分钟。" : nil)
                choice("要出门的日程提前提醒", $eventLeadMinutes, [5, 10, 15, 30].map { ($0, "\($0) 分钟") },
                       note: "写了地点或带会议链接的才提前，其他只到点提醒。")
                choice("推迟提醒的档位", $snoozeChoice, SnoozeChoice.allCases.map { ($0, $0.title) })
                choice("日程圆圈提前出现", $ringMinutes, [(30, "30 分钟"), (60, "1 小时"), (0, "不出现")],
                       note: "每周重复的日程只在最后 10 分钟出现。")
                choice("星尘多久不用就收起", $tuckMinutes, [(5, "5 分钟"), (10, "10 分钟"), (30, "30 分钟"), (0, "不收起")])
                choice("音量和亮度提示停留", $levelStay, [(1, "1 秒"), (1.5, "1.5 秒"), (3, "3 秒")])
                choice("鼠标移上去多久展开", Binding(get: { Self.nearestHoverDelay(to: hoverDelay) }, set: { hoverDelay = $0 }), [(0, "马上"), (0.3, "0.3 秒"), (0.6, "0.6 秒")])

                heading("显示什么")
                toggle(.showNotHumanFace, "没播放时显示星尘", note: "跟着当地天气变，要用到定位。")
                toggle(.showCalendar, "没播放时翻开显示日历")
                toggle(.enableLyrics, "显示歌词", note: "从下一首开始生效。")
                toggle(.simplifiesChinese, "歌名和歌词转成简体", note: "从下一首开始生效，日文歌不转。")
                toggle(.boringShelf, "拖文件到刘海时用暂存区")

                heading("其他")
                choice("全屏时隐藏刘海", $hideNotchOption, [(.nowPlayingOnly, "只在看视频时"), (.always, "总是"), (.never, "不隐藏")])
                toggle(.hideFromScreenRecording, "截屏和录屏时隐藏刘海")
                toggle(.followsDaylight, "日出日落时切换系统深浅色",
                       note: "会改整台电脑的外观。系统外观要先设成「自动」，还要用到定位和星尘。")
            } label: {
                Text(verbatim: "更多调整")
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { isExpanded.toggle() } }
            }
        }
    }

    /// 从原版换过来的人可能是别的数值，显示最接近的那一档，不改原来的设置。
    static func nearestHoverDelay(to value: Double) -> Double {
        [0, 0.3, 0.6].min { abs($0 - value) < abs($1 - value) } ?? 0.3
    }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func label(_ title: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
            if let note { Text(verbatim: note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func choice<Value: Hashable>(
        _ title: String, _ value: Binding<Value>, _ options: [(Value, String)], note: String? = nil
    ) -> some View {
        Picker(selection: value) {
            ForEach(options, id: \.0) { Text(verbatim: $0.1).tag($0.0) }
        } label: { label(title, note) }
    }

    private func toggle(_ key: Defaults.Key<Bool>, _ title: String, note: String? = nil) -> some View {
        Defaults.Toggle(key: key) { label(title, note) }
    }
}
