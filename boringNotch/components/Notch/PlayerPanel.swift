//
//  PlayerPanel.swift
//  boringNotch
//
//  放歌界面封面右侧的部分：
//  上面是歌名歌手（左）和歌词（右），中间是进度条，下面是三个播放按钮。
//

import AppKit
import Defaults
import SwiftUI

struct PlayerPanel: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var lyricsService = LyricsService.shared
    @Default(.enableLyrics) private var enableLyrics
    let horizontalMediaGestureFeedback: CGFloat

    /// 只有带时间的歌词才能跟着歌走，其余情况按没有歌词处理。
    private var hasLyrics: Bool {
        enableLyrics && !lyricsService.syncedLyrics.isEmpty
    }

    var body: some View {
        // 按整首歌算一次，唱到哪句宽度都不变，不会左右晃。
        let lyricWidth = hasLyrics ? HeaderLayout.typicalWidth(of: lyricsService.syncedLyrics.map(\.text)) : 0
        VStack(spacing: 0) {
            Group {
                if hasLyrics {
                    TimelineView(.animation(minimumInterval: 0.2, paused: !musicManager.isPlaying)) { context in
                        header(lyrics: lyricsService.lyricWindow(
                            at: musicManager.estimatedPlaybackPosition(at: context.date)), lyricWidth: lyricWidth)
                    }
                } else {
                    header(lyrics: nil, lyricWidth: 0)
                }
            }
            .frame(height: 64)
            .animation(.smooth(duration: 0.3), value: hasLyrics)

            PlayerProgressBar()
                .frame(height: 16)
                .padding(.top, 8)

            HStack(spacing: 26) {
                ForEach([MusicControlButton.previous, .playPause, .next]) { slot in
                    MusicControlSlotButton(
                        slot: slot, horizontalMediaGestureFeedback: horizontalMediaGestureFeedback)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .padding(.leading, 12)
        .padding(.trailing, 6)
    }

    private func header(lyrics: LyricsService.LyricWindow?, lyricWidth: CGFloat) -> some View {
        PlayerHeader(
            title: musicManager.displayTitle,
            artist: musicManager.displayArtist,
            artistColor: Defaults[.playerColorTinting]
                ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6) : .gray,
            lyrics: lyrics,
            typicalLyricWidth: lyricWidth)
    }
}

/// 在歌名歌手和歌词之间分配宽度，并决定歌词字号。
struct HeaderLayout: Equatable {
    let titleWidth: CGFloat
    let lyricWidth: CGFloat
    let lyricFontSize: CGFloat

    static let referenceSize: CGFloat = 17
    private static let fontSizes: [CGFloat] = [24, 22, 20, 18]
    /// 细线和它两边的间距。
    static let gap: CGFloat = 37

    /// 先保证歌名完整，剩下的全给歌词。歌名超过一半宽时分两行写，不滚动也不截断。
    init(total: CGFloat, titleNeeds: CGFloat, artistNeeds: CGFloat = 0, lyricNeeds: CGFloat) {
        let available = max(total - Self.gap, 0)
        let half = available * 0.5
        // 两行时按一半多一点留，换行处难免参差。
        let title = titleNeeds <= half ? titleNeeds : min(titleNeeds * 0.6, half)
        titleWidth = max(title, min(artistNeeds, half)).rounded(.up)
        let lyricWidth = available - titleWidth
        self.lyricWidth = lyricWidth
        // 用能让大多数歌词一行放下的最大字号。
        lyricFontSize = Self.fontSizes.first { lyricNeeds * $0 / Self.referenceSize <= lyricWidth }
            ?? Self.referenceSize
    }

    static func width(of text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width
    }

    /// 九成歌词都放得下的宽度，忽略个别特别长的句子。
    static func typicalWidth(of lines: [String]) -> CGFloat {
        let widths = lines.map { width(of: $0, size: referenceSize, weight: .semibold) }.sorted()
        guard !widths.isEmpty else { return 0 }
        return widths[Int(Double(widths.count - 1) * 0.9)]
    }
}

/// 歌名歌手在左、歌词在右，中间一条细线；没有歌词时歌名放大、占满整行。
struct PlayerHeader: View {
    let title: String
    let artist: String
    let artistColor: Color
    let lyrics: LyricsService.LyricWindow?
    var typicalLyricWidth: CGFloat = 0

    /// 多留 4 点，避免刚好放下时被挤成两行。
    private func needs(_ text: String, _ style: NSFont.TextStyle, _ weight: NSFont.Weight) -> CGFloat {
        HeaderLayout.width(of: text, size: NSFont.preferredFont(forTextStyle: style).pointSize, weight: weight) + 4
    }

    var body: some View {
        GeometryReader { geo in
            let layout = HeaderLayout(
                total: geo.size.width, titleNeeds: needs(title, .title3, .semibold),
                artistNeeds: needs(artist, .callout, .medium), lyricNeeds: typicalLyricWidth)
            HStack(spacing: 18) {
                titleBlock(width: lyrics == nil ? geo.size.width : layout.titleWidth)
                if let lyrics {
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 1, height: 50)
                    LyricLines(window: lyrics, width: layout.lyricWidth, preferredSize: layout.lyricFontSize)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
    }

    private func titleBlock(width: CGFloat) -> some View {
        let large = lyrics == nil
        return VStack(alignment: .leading, spacing: large ? 4 : 3) {
            // 特别长的才会缩小一点，总要写完整。
            Text(title)
                .font((large ? Font.title : .title3).weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.55)
            if !artist.isEmpty {
                Text(artist)
                    .font((large ? Font.title3 : .callout).weight(.medium))
                    .foregroundColor(artistColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
            }
        }
        .frame(width: width, height: 64, alignment: .leading)
    }
}

private struct LyricLines: View {
    let window: LyricsService.LyricWindow
    let width: CGFloat
    let preferredSize: CGFloat

    /// 一行放不下就占两行，这时不再显示下一句。
    private var wraps: Bool {
        HeaderLayout.width(of: window.current, size: preferredSize, weight: .semibold) > width
    }

    /// 两行时字号要收一点，才不会超出高度。
    private var fontSize: CGFloat { wraps ? min(preferredSize, 20) : preferredSize }

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(alignment: .leading, spacing: 5) {
                Text(window.current)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if !wraps, let next = window.next {
                    Text(next)
                        .font(.callout)
                        .foregroundColor(Color(white: 0.5))
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .id(window.startTime)
            .transition(.push(from: .bottom).combined(with: .opacity))
        }
        .frame(width: width, height: 64, alignment: .leading)
        .clipped()
        .animation(.smooth(duration: 0.35), value: window.startTime)
    }
}

/// 进度条单独成块，之后想改样式只动这里。
struct PlayerProgressBar: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.showRemainingTime) private var showRemainingTime
    @Default(.progressStyle) private var musicStyle
    @Default(.videoProgressStyle) private var videoStyle
    @State private var position: Double = 0
    @State private var dragging = false
    @State private var lastDragged: Date = .distantPast

    private var tint: Color {
        RGB.readable(musicManager.avgColor).color()
    }

    var body: some View {
        // 直播或部分网页视频没有时长，这时不显示进度条。
        if musicManager.songDuration > 0 {
            MusicPlaybackTimeline(playbackRate: musicManager.playbackRate) { date in
                HStack(spacing: 10) {
                    timeLabel(position, alignment: .leading)
                    CustomSlider(
                        value: $position,
                        range: 0...musicManager.songDuration,
                        color: tint,
                        dragging: $dragging,
                        lastDragged: $lastDragged,
                        onValueChange: { MusicManager.shared.seek(to: $0) },
                        art: art)
                    .frame(height: 10)
                    if showRemainingTime {
                        timeLabel(
                            max(musicManager.songDuration - position, 0), prefix: "-", alignment: .trailing)
                    } else {
                        timeLabel(musicManager.songDuration, alignment: .trailing)
                    }
                }
                .onAppear { position = musicManager.estimatedPlaybackPosition(at: date) }
                .onChange(of: date) { _, date in
                    // 拖动后等播放器确认新位置，再继续跟随，避免跳回旧位置。
                    guard !dragging, musicManager.timestampDate.timeIntervalSince(lastDragged) > -1 else { return }
                    position = musicManager.estimatedPlaybackPosition(at: date)
                }
            }
        } else {
            Color.clear
        }
    }

    private var style: ProgressStyle { musicManager.isBrowserVideo ? videoStyle : musicStyle }

    private var art: ((Double) -> ProgressArt)? {
        guard style != .plain else { return nil }
        return { progress in
            ProgressArt(
                style: style,
                input: ProgressInput(
                    progress: progress, isPlaying: musicManager.isPlaying, isDragging: dragging, tint: RGB(tint),
                    track: musicManager.displayTitle + "\n" + musicManager.displayArtist))
        }
    }

    private func timeLabel(_ seconds: Double, prefix: String = "", alignment: Alignment) -> some View {
        Text(verbatim: prefix + Self.format(seconds))
            .font(.caption)
            .fontWeight(.medium)
            .monospacedDigit()
            .foregroundColor(Color(white: 0.7))
            .fixedSize()
            .frame(minWidth: 30, alignment: alignment)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
