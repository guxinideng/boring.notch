//
//  MarqueeTextView.swift
//  boringNotch
//
//  Created by Richard Kunkli on 08/08/2024.
//

import SwiftUI

struct SizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

struct MeasureSizeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background(GeometryReader { geometry in
            Color.clear.preference(key: SizePreferenceKey.self, value: geometry.size)
        })
    }
}

struct MarqueeText: View {
    let text: String
    let font: Font
    let nsFont: NSFont.TextStyle
    let color: Color
    let delayDuration: Double
    let frameWidth: CGFloat

    @State private var animate = false
    @State private var textSize: CGSize = .zero
    @State private var offset: CGFloat = 0

    init(_ text: String, font: Font = .body, nsFont: NSFont.TextStyle = .body, color: Color = .primary, delayDuration: Double = 3.0, frameWidth: CGFloat) {
        self.text = text
        self.font = font
        self.nsFont = nsFont
        self.color = color
        self.delayDuration = delayDuration
        self.frameWidth = frameWidth
    }

    /// 两份文字中间隔开的距离。
    static let gap: CGFloat = 20

    /// 量到的是两份文字加中间的间距，只拿一份字本身的宽度去比，刚好放得下的就不滚。
    static func overflows(pairWidth: CGFloat, frameWidth: CGFloat) -> Bool {
        (pairWidth - gap) / 2 > frameWidth + 0.5
    }

    private var needsScrolling: Bool {
        Self.overflows(pairWidth: textSize.width * 2, frameWidth: frameWidth)
    }

    private func restart() {
        animate = false
        offset = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            if needsScrolling {
                animate = true
                offset = -(textSize.width + Self.gap / 2)
            }
        }
    }

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .leading) {
                HStack(spacing: Self.gap) {
                    Text(text)
                    Text(text)
                        .opacity(needsScrolling ? 1 : 0)
                }
                .id(text)
                .font(font)
                .foregroundColor(color)
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: self.animate ? offset : 0)
                .animation(
                    self.animate ?
                        .linear(duration: Double(textSize.width / 30))
                        .delay(delayDuration)
                        .repeatForever(autoreverses: false) : .none,
                    value: self.animate
                )
                .modifier(MeasureSizeModifier())
                .onPreferenceChange(SizePreferenceKey.self) { size in
                    self.textSize = CGSize(width: size.width / 2, height: NSFont.preferredFont(forTextStyle: nsFont).pointSize)
                    restart()
                }
                // 展开时宽度从小变大，量完再变宽的要重新判断，不然会一直滚。
                .onChange(of: Self.overflows(pairWidth: textSize.width * 2, frameWidth: frameWidth)) { _, _ in restart() }
            }
            .frame(width: frameWidth, alignment: .leading)
            .clipped()
        }
        .frame(height: textSize.height * 1.3)
    }
}
