//
//  LocalWeather.swift
//  boringNotch
//
//  当地天气，只给没放歌时的那团细尘用。
//  来源（Open-Meteo，不需要密钥）和天气归类都和桌面的时钟小组件一致。
//  日出日落自己算，和系统的自动深浅色一致，见 SunTimes.swift。
//

import Combine
import CoreLocation
import Foundation

/// 白天的样子，按 WMO 天气代码归类。
enum Sky: Equatable, CaseIterable {
    case sunny, hot, cloudy, rain, snow, fog, storm

    init(code: Int, temperature: Double) {
        switch code {
        case 71...77, 85, 86: self = .snow
        case 95...: self = .storm
        case 45, 48: self = .fog
        case 51...67, 80...82: self = .rain
        case ...3 where temperature >= 30: self = .hot
        case 2...: self = .cloudy
        default: self = .sunny
        }
    }
}

struct WeatherReport: Equatable {
    /// 取不到新天气时，旧的最多再用这么久。
    static let shelfLife: TimeInterval = 3 * 60 * 60

    let fetchedAt: Date
    let temperature: Double
    let code: Int
    /// 每天日出到日落。
    let daylight: [Range<Date>]

    /// 太旧就当作不知道。
    func shape(at now: Date) -> IdleShape? {
        guard now.timeIntervalSince(fetchedAt) < Self.shelfLife, !daylight.isEmpty else { return nil }
        guard daylight.contains(where: { $0.contains(now) }) else { return .moon }
        return .sky(Sky(code: code, temperature: temperature))
    }
}

extension WeatherReport {
    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
        }

        let current: Current
    }

    init(data: Data, fetchedAt: Date, at coordinate: CLLocationCoordinate2D) throws {
        let response = try JSONDecoder().decode(Response.self, from: data)
        self.init(
            fetchedAt: fetchedAt, temperature: response.current.temperature_2m, code: response.current.weather_code,
            daylight: SunTimes.daylight(around: fetchedAt, at: coordinate))
    }

    /// 坐标只留两位小数（大约一公里），查天气够用，不把准确位置发出去。
    static func url(for coordinate: CLLocationCoordinate2D) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        let posix = Locale(identifier: "en_US_POSIX")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", locale: posix, coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", locale: posix, coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "temperature_unit", value: "celsius"),
        ]
        return components?.url
    }
}

@MainActor
final class LocalWeather: NSObject, ObservableObject {
    static let refreshInterval: TimeInterval = 15 * 60
    private static let retryInterval: TimeInterval = 2 * 60
    private static let locationInterval: TimeInterval = 60 * 60

    @Published private(set) var report: WeatherReport?

    private var manager: CLLocationManager?
    private var location: CLLocation?
    private var locatedAt = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var isLoading = false

    /// 经常调用没关系，没到时间不会真的去取。
    func refreshIfNeeded(now: Date = Date()) {
        guard !isLoading, now.timeIntervalSince(report?.fetchedAt ?? .distantPast) >= Self.refreshInterval,
              now.timeIntervalSince(lastAttempt) >= Self.retryInterval
        else { return }

        let manager = manager ?? makeManager()
        switch manager.authorizationStatus {
        case .notDetermined:
            // 由系统弹窗询问，同意后会走到下面的回调。
            lastAttempt = now
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            report = nil
            location = nil
        default:
            lastAttempt = now
            if let location, now.timeIntervalSince(locatedAt) < Self.locationInterval {
                load(at: location)
            } else {
                manager.requestLocation()
            }
        }
    }

    private func makeManager() -> CLLocationManager {
        let new = CLLocationManager()
        new.delegate = self
        new.desiredAccuracy = kCLLocationAccuracyKilometer
        manager = new
        return new
    }

    private func load(at location: CLLocation) {
        guard !isLoading, let url = WeatherReport.url(for: location.coordinate) else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = 15
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let new = try? WeatherReport(data: data, fetchedAt: Date(), at: location.coordinate)
            else { return }
            report = new
        }
    }

    private func found(_ new: CLLocation?) {
        if let new {
            location = new
            locatedAt = Date()
        }
        // 这次没定到位，就先用上一次的位置。
        if let location { load(at: location) }
    }

    private func authorizationChanged() {
        lastAttempt = .distantPast
        guard let manager, manager.authorizationStatus != .notDetermined else { return }
        refreshIfNeeded()
    }
}

extension LocalWeather: CLLocationManagerDelegate {
    // CLLocationManager 在创建它的线程（主线程）上回调。
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let latest = locations.last
        MainActor.assumeIsolated { found(latest) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { found(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { authorizationChanged() }
    }
}
