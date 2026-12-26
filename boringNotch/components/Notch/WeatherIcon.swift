//
//  WeatherIcon.swift
//  boringNotch
//
//  应用图标跟着天气变：图案就是刘海里的那团细尘，只加上底色和一块黑色的刘海。
//

import AppKit

enum WeatherIcon {
    static let size = 1024

    /// 图标底板，和系统其他图标一样四周留边。
    private static let body = CGRect(x: 100, y: 100, width: 824, height: 824)

    private static func background(for kind: DustField.Kind) -> (top: SIMD3<Float>, bottom: SIMD3<Float>) {
        switch kind {
        case .sky(.sunny): (SIMD3(70, 160, 240), SIMD3(24, 92, 190))
        case .sky(.hot): (SIMD3(112, 26, 52), SIMD3(48, 10, 30))
        case .sky(.cloudy): (SIMD3(66, 80, 104), SIMD3(34, 43, 60))
        case .sky(.rain): (SIMD3(28, 66, 106), SIMD3(12, 30, 58))
        case .sky(.snow): (SIMD3(66, 140, 206), SIMD3(28, 82, 152))
        case .sky(.fog): (SIMD3(82, 94, 110), SIMD3(44, 52, 64))
        case .sky(.storm): (SIMD3(56, 42, 104), SIMD3(20, 14, 46))
        default: (SIMD3(43, 58, 140), SIMD3(13, 19, 56))
        }
    }

    private static func color(_ value: SIMD3<Float>, _ opacity: Float = 1) -> CGColor {
        CGColor(
            colorSpace: CoverPixels.colorSpace,
            components: [value.x / 255, value.y / 255, value.z / 255, opacity].map { CGFloat($0) })
            ?? CGColor(gray: 1, alpha: CGFloat(opacity))
    }

    static func image(for kind: DustField.Kind) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CoverPixels.colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // 原点放到左上角，和刘海里一致。
        context.translateBy(x: 0, y: CGFloat(size))
        context.scaleBy(x: 1, y: -1)
        context.addPath(CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil))
        context.clip()

        let background = background(for: kind)
        if let gradient = CGGradient(
            colorsSpace: CoverPixels.colorSpace, colors: [color(background.top), color(background.bottom)] as CFArray,
            locations: nil) {
            context.drawLinearGradient(
                gradient, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
        }

        // 刘海里一粒是 2 像素，这里按同样的比例放大。
        // 月亮本来就小一圈，放大些才和别的一样满。
        let radius: CGFloat = 12.4, scale = kind == .moon ? radius * 1.35 : radius
        // 暖色的不能透出底色，否则会发灰。
        let isSolid = [.moon, .sky(.sunny), .sky(.hot)].contains(kind)
        let center = CGPoint(x: body.midX + (kind == .moon ? 36 : 0), y: 580)
        for look in DustField.still(kind) where look.opacity > 0.01 {
            context.setFillColor(color(look.color, isSolid ? 1 : min(look.opacity, 1)))
            context.fillEllipse(in: CGRect(
                x: center.x + CGFloat(look.x) * scale - radius, y: center.y + CGFloat(look.y) * scale - radius,
                width: radius * 2, height: radius * 2))
        }
        drawNotch(in: context)
        return context.makeImage()
    }

    private static func drawNotch(in context: CGContext) {
        let (left, right, top, bottom) = (body.midX - 235, body.midX + 235, body.minY, body.minY + 140)
        let (flare, corner): (CGFloat, CGFloat) = (34, 56)
        context.move(to: CGPoint(x: left - flare, y: top))
        context.addQuadCurve(to: CGPoint(x: left, y: top + flare), control: CGPoint(x: left, y: top))
        context.addLine(to: CGPoint(x: left, y: bottom - corner))
        context.addQuadCurve(to: CGPoint(x: left + corner, y: bottom), control: CGPoint(x: left, y: bottom))
        context.addLine(to: CGPoint(x: right - corner, y: bottom))
        context.addQuadCurve(to: CGPoint(x: right, y: bottom - corner), control: CGPoint(x: right, y: bottom))
        context.addLine(to: CGPoint(x: right, y: top + flare))
        context.addQuadCurve(to: CGPoint(x: right + flare, y: top), control: CGPoint(x: right, y: top))
        context.closePath()
        context.setFillColor(gray: 0, alpha: 1)
        context.fillPath()
    }

    static func png(for kind: DustField.Kind) -> Data? {
        image(for: kind).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}

/// 天气变了就换图标。应用自己在沙盒里，改不了自己的图标，由辅助程序来换。
@MainActor
final class AppIconSwitcher {
    private var current: DustField.Kind?
    private var failures = 0
    private var isApplying = false

    func show(_ kind: DustField.Kind) {
        if kind != current, !isApplying { failures = 0 }
        guard kind != current, !isApplying, failures < 3, let png = WeatherIcon.png(for: kind) else { return }
        isApplying = true
        // 设置窗口打开时程序坞里的图标，马上就能变。
        NSApp.applicationIconImage = NSImage(data: png)
        Task {
            let isDone = await XPCHelperClient.shared.setAppIcon(png)
            isApplying = false
            if isDone { current = kind } else { failures += 1 }
        }
    }
}
