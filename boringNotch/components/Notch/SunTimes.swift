//
//  SunTimes.swift
//  boringNotch
//
//  按位置算日出日落，并在那一刻让系统的深浅色一起切换。
//

import CoreLocation
import Defaults
import Foundation

enum SunTimes {
    /// 比算出来的时刻晚半分钟，保证系统也认为天已经黑了（亮了），不会又切回去。
    static let margin: TimeInterval = 30

    /// 前后几天的白天。以太阳中心正好在地平线上为准，和 macOS 自动深浅色的算法一致；
    /// 常见的天气接口算的是太阳完全沉下去，冬天会晚四五分钟。
    static func daylight(around date: Date, at coordinate: CLLocationCoordinate2D) -> [Range<Date>] {
        let today = (date.timeIntervalSince1970 / 86400).rounded(.down)
        return (-1...2).compactMap { offset in
            // 当地太阳时的中午，不受时区影响。
            let noon = (today + Double(offset)) * 86400 + 43200 - coordinate.longitude * 240
            guard let rise = crossing(near: noon, latitude: coordinate.latitude, side: -1),
                  let set = crossing(near: noon, latitude: coordinate.latitude, side: 1), rise < set else { return nil }
            return Date(timeIntervalSince1970: rise + margin)..<Date(timeIntervalSince1970: set + margin)
        }
    }

    /// 极昼极夜时没有。
    private static func crossing(near noon: Double, latitude: Double, side: Double) -> Double? {
        var time = noon
        for _ in 0..<5 {
            let sun = position(at: time)
            let cosine = -tan(latitude * .pi / 180) * tan(sun.declination)
            guard abs(cosine) < 1 else { return nil }
            time = noon - sun.equationOfTime * 60 + side * acos(cosine) * 180 / .pi * 240
        }
        return time
    }

    /// NOAA 的太阳位置公式：赤纬（弧度）和时差（分钟）。
    private static func position(at time: Double) -> (declination: Double, equationOfTime: Double) {
        let century = (time / 86400 + 2440587.5 - 2451545) / 36525
        let radians = Double.pi / 180
        let longitude = (280.46646 + century * (36000.76983 + century * 0.0003032)) * radians
        let anomaly = (357.52911 + century * (35999.05029 - 0.0001537 * century)) * radians
        let eccentricity = 0.016708634 - century * 0.000042037
        let center = sin(anomaly) * (1.914602 - century * 0.004817) + sin(2 * anomaly) * 0.019993 + sin(3 * anomaly) * 0.000289
        let node = (125.04 - 1934.136 * century) * radians
        let apparent = longitude + (center - 0.00569 - 0.00478 * sin(node)) * radians
        let tilt = (23.439291 - century * 0.0130042 + 0.00256 * cos(node)) * radians
        let half = tan(tilt / 2) * tan(tilt / 2)
        var equation = half * sin(2 * longitude) - 2 * eccentricity * sin(anomaly)
        equation += 4 * eccentricity * half * sin(anomaly) * cos(2 * longitude)
        equation -= 0.5 * half * half * sin(4 * longitude) + 1.25 * eccentricity * eccentricity * sin(2 * anomaly)
        return (asin(sin(tilt) * sin(apparent)), 4 * equation / radians)
    }
}

extension Defaults.Keys {
    /// 上次带着系统切换时是白天还是夜里。
    fileprivate static let followedDaylight = Key<Bool?>("followedDaylight", default: nil)
}

/// macOS 的自动深浅色要等电脑闲置一分钟才切，常常晚很久。日出日落时由我们准点切。
/// 每次日出日落只切一回，之后手动改了不会被改回去；系统没开「自动」时什么也不做。
@MainActor
final class SystemAppearanceFollower {
    private let apply: (_ dark: Bool) async -> Bool
    private var last: Bool? { didSet { save(last) } }
    private let save: (Bool?) -> Void
    private var failures = 0
    private var isApplying = false

    convenience init() {
        self.init(last: Defaults[.followedDaylight], save: { Defaults[.followedDaylight] = $0 }) {
            await XPCHelperClient.shared.setDarkAppearance($0)
        }
    }

    init(last: Bool?, save: @escaping (Bool?) -> Void, apply: @escaping (_ dark: Bool) async -> Bool) {
        self.last = last
        self.save = save
        self.apply = apply
    }

    @discardableResult
    func follow(isDaylight: Bool) -> Task<Void, Never>? {
        guard isDaylight != last else {
            failures = 0
            return nil
        }
        guard !isApplying, failures < 3 else { return nil }
        isApplying = true
        return Task {
            if await apply(!isDaylight) {
                last = isDaylight
                failures = 0
            } else {
                failures += 1
            }
            isApplying = false
        }
    }
}
