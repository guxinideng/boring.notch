//
//  NotchShape.swift
//  boringNotch
//
// Created by Kai Azim on 2023-08-24.
// Original source: https://github.com/MrKai77/DynamicNotchKit
// Modified by Alexander on 2025-05-18.

import SwiftUI

struct NotchShape: Shape {
    private(set) var topCornerRadius: CGFloat
    private(set) var bottomCornerRadius: CGFloat

    init(
        topCornerRadius: CGFloat? = nil,
        bottomCornerRadius: CGFloat? = nil
    ) {
        self.topCornerRadius = topCornerRadius ?? 6
        self.bottomCornerRadius = bottomCornerRadius ?? 14
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get {
            .init(
                topCornerRadius,
                bottomCornerRadius
            )
        }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()

        path.move(
            to: CGPoint(
                x: rect.minX,
                y: rect.minY
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rect.minX + topCornerRadius,
                y: rect.minY + topCornerRadius
            ),
            control: CGPoint(
                x: rect.minX + topCornerRadius,
                y: rect.minY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rect.minX + topCornerRadius,
                y: rect.maxY - bottomCornerRadius
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rect.minX + topCornerRadius + bottomCornerRadius,
                y: rect.maxY
            ),
            control: CGPoint(
                x: rect.minX + topCornerRadius,
                y: rect.maxY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rect.maxX - topCornerRadius - bottomCornerRadius,
                y: rect.maxY
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rect.maxX - topCornerRadius,
                y: rect.maxY - bottomCornerRadius
            ),
            control: CGPoint(
                x: rect.maxX - topCornerRadius,
                y: rect.maxY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rect.maxX - topCornerRadius,
                y: rect.minY + topCornerRadius
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rect.maxX,
                y: rect.minY
            ),
            control: CGPoint(
                x: rect.maxX - topCornerRadius,
                y: rect.minY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rect.minX,
                y: rect.minY
            )
        )

        return path
    }
}

/// 全屏时屏幕顶上多一条黑边，刘海原来的弧藏在里面看不见。在黑边下沿补一对，接得才顺。
struct FullscreenFillets: Shape {
    /// 黑边有多高。
    let strip: CGFloat
    /// 黑边左右两端离正中多远。切换桌面时它会滑走，弧要跟着收掉。
    let span: ClosedRange<CGFloat>
    var radius: CGFloat
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(radius, .init(topCornerRadius, bottomCornerRadius)) }
        set { (radius, topCornerRadius, bottomCornerRadius) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    /// 露出来的部分很矮时，弧也跟着变小。
    static func fitted(_ radius: CGFloat, height: CGFloat, strip: CGFloat) -> CGFloat {
        max(min(radius, (height - strip) / 2), 0)
    }

    /// 黑边的边缘滑到离这个角 160 点以内就开始收，滑过去时正好收完。
    static func cover(_ edge: CGFloat, by span: ClosedRange<CGFloat>) -> CGFloat {
        min(max(min(edge - span.lowerBound, span.upperBound - edge) / 160, 0), 1)
    }

    func path(in rect: CGRect) -> Path {
        let full = Self.fitted(radius, height: rect.height, strip: strip)
        let bottom = max(bottomCornerRadius, 0.01)

        var path = Path()
        for side in [1.0, -1.0] {
            let radius = full * Self.cover(-side * (rect.width / 2 - topCornerRadius), by: span)
            guard radius > 0.5 else { continue }
            // 下面的圆角可能已经开始往里收了，弧要接到收进去以后的边上。
            let into = min(max((strip + radius - (rect.height - bottom)) / bottom, 0), 1)
            let inset = bottom * pow(1 - (1 - into).squareRoot(), 2)
            let edge = side > 0 ? rect.minX + topCornerRadius : rect.maxX - topCornerRadius
            let y = rect.minY + strip
            path.move(to: CGPoint(x: edge - side * radius, y: y))
            path.addQuadCurve(to: CGPoint(x: edge + side * inset, y: y + radius), control: CGPoint(x: edge, y: y))
            path.addLine(to: CGPoint(x: edge + side * (inset + 2), y: y + radius))
            path.addLine(to: CGPoint(x: edge + side * (inset + 2), y: y))
            path.closeSubpath()
        }
        return path
    }
}

#Preview {
    NotchShape(topCornerRadius: 6, bottomCornerRadius: 14)
        .frame(width: 200, height: 32)
        .padding(10)
}
