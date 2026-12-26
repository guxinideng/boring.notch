//
//  String+SimplifiedChinese.swift
//  boringNotch
//
//  只用于显示：把繁体中文转成简体。查歌词、核对歌名仍用原文。
//

import Defaults
import Foundation

extension String {
    private static let simplifiedCache = NSCache<NSString, NSString>()

    /// 系统转换没有覆盖或转错的字词。
    private static let simplifiedFixes = [
        ("妳", "你"), ("牠", "它"), ("慰借", "慰藉"), ("狼借", "狼藉"),
    ]

    /// 含假名就当作日文。
    var containsKana: Bool {
        unicodeScalars.contains { (0x3041...0x30FA).contains($0.value) || (0x31F0...0x31FF).contains($0.value) }
    }

    /// 繁体转简体；日文原样返回，避免改坏日文汉字。
    var simplifiedChinese: String {
        guard Defaults[.simplifiesChinese] else { return self }
        if let cached = Self.simplifiedCache.object(forKey: self as NSString) { return cached as String }
        var result = self
        if !containsKana, let converted = applyingTransform(StringTransform("Hant-Hans"), reverse: false) {
            result = Self.simplifiedFixes.reduce(converted) {
                $0.replacingOccurrences(of: $1.0, with: $1.1)
            }
        }
        Self.simplifiedCache.setObject(result as NSString, forKey: self as NSString)
        return result
    }
}
