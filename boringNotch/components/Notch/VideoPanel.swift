//
//  VideoPanel.swift
//  boringNotch
//
//  浏览器放视频时的界面：封面在左上角，标题一次显示完，
//  进度条左右贯穿，三个按钮在正中。听歌仍用 PlayerPanel。
//

import AppKit
import Defaults
import SwiftUI

struct VideoPanel: View {
    @EnvironmentObject private var vm: BoringViewModel
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var coordinator = BoringViewCoordinator.shared
    @ObservedObject private var shelfState = ShelfStateViewModel.shared
    @Default(.boringShelf) private var boringShelf
    let albumArtNamespace: Namespace.ID
    let horizontalMediaGestureFeedback: CGFloat

    /// 封面伸进顶部那一行，刘海左边正好空着。
    private static let lift: CGFloat = 30

    /// 左上角有标签页时封面不能伸上去，否则会盖住它。
    private var hasTabs: Bool {
        boringShelf && !shelfState.isEmpty
    }

    var body: some View {
        let cover = hasTabs ? CGSize(width: 107, height: 60) : CGSize(width: 135, height: 76)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 17) {
                AlbumArtView(vm: vm, albumArtNamespace: albumArtNamespace)
                    .frame(width: cover.width, height: cover.height)
                VideoTitleBlock(
                    title: musicManager.displayTitle,
                    artist: musicManager.displayArtist,
                    artistColor: Defaults[.playerColorTinting]
                        ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6) : .gray)
                    .frame(height: 66)
                    // 标题比封面低，因为它有一部分在刘海正下方。
                    .padding(.top, hasTabs ? 0 : 16)
            }
            .padding(.top, hasTabs ? 0 : -Self.lift)

            PlayerProgressBar()
                .frame(height: 16)
                .padding(.top, hasTabs ? 4 : 13)

            HStack(spacing: 26) {
                ForEach([MusicControlButton.previous, .playPause, .next]) { slot in
                    MusicControlSlotButton(
                        slot: slot, horizontalMediaGestureFeedback: horizontalMediaGestureFeedback)
                }
            }
            .padding(.top, hasTabs ? 1 : 6)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }
}

/// 视频标题。不滚动也不截断，靠选字号和行数把整句放下。
struct VideoTitleBlock: View {
    let title: String
    let artist: String
    let artistColor: Color

    var body: some View {
        GeometryReader { geo in
            let shown = VideoTitle.mainPart(of: title)
            let fit = VideoTitle.fit(shown, width: geo.size.width)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: shown)
                    .font(.system(size: fit.fontSize, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(fit.lines)
                    // 实际排版和估算差一点时再缩一点，保证不出现省略号。
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(Text(verbatim: title))
                if !artist.isEmpty {
                    Text(verbatim: artist)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(artistColor)
                        .lineLimit(1)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
    }
}

enum VideoTitle {
    struct Fit: Equatable {
        let fontSize: CGFloat
        let lines: Int
    }

    /// 只留第一个竖线前的正题，后面多半是标签和频道名。
    /// 第一段太短时可能只是栏目名（“新闻 | 正题”），就接着往后留。
    static func mainPart(of title: String) -> String {
        let parts = title.split { $0 == "|" || $0 == "｜" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var result = parts.first else { return title }
        for part in parts.dropFirst() where result.count < 6 {
            result += " | " + part
        }
        return result
    }

    /// 先用一行大字，再用两行逐步缩小；缩到 12 还放不下才用三行。
    private static let choices: [Fit] = [Fit(fontSize: 22, lines: 1)]
        + stride(from: 17, through: 12, by: -1).map { Fit(fontSize: $0, lines: 2) }
        + stride(from: 12, through: 10, by: -1).map { Fit(fontSize: $0, lines: 3) }

    static func fit(_ title: String, width: CGFloat) -> Fit {
        choices.first { choice in
            let font = NSFont.systemFont(ofSize: choice.fontSize, weight: .semibold)
            let height = (title as NSString).boundingRect(
                with: CGSize(width: max(width - 2, 1), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
            let lineHeight = ("国" as NSString).size(withAttributes: [.font: font]).height
            return height < lineHeight * (CGFloat(choice.lines) + 0.5)
        } ?? Fit(fontSize: 10, lines: 3)
    }
}
