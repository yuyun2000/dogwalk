import CoreLocation
import DogWalkCore
import Foundation
import Observation
import OSLog
import WeatherKit

/// 出门气象与地面防烫爪 / 防冻爪建议服务（使用 Apple WeatherKit 实时天气，30 分钟本地缓存，可随时关闭）。
@MainActor
@Observable
final class WeatherService {
    static let shared = WeatherService()

    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "WeatherKit")

    var snapshot: WalkWeatherSnapshot?
    var advice: PawHeatAdvice?
    var attributionLegalURL: URL?
    var attributionMarkLightURL: URL?
    var attributionMarkDarkURL: URL?
    /// 卡片内展示的精简官方署名（严禁把 `legalAttributionText` 整篇数据源声明直接塞进首页卡片）。
    var attributionText: String = " Weather"
    var isLoading = false
    var lastError: String?

    private var lastCoordinate: GeoCoordinate?
    private var inFlightTask: Task<Void, Never>?

    func refreshIfNeeded(coordinate: GeoCoordinate?, label: String? = nil, force: Bool = false) async {
        if DogWalkModelContainer.isStoreDemoMode, snapshot != nil {
            return
        }
        guard AppSettingsStore.shared.weatherTipEnabled else {
            inFlightTask?.cancel()
            inFlightTask = nil
            snapshot = nil
            advice = nil
            lastError = nil
            return
        }
        guard let coordinate, coordinate.isValid else { return }

        // 粗化坐标至小数点后 2 位（约 1.1 km 精度），满足天气查询同时减少位置暴露
        let coarse = GeoCoordinate(
            latitude: (coordinate.latitude * 100).rounded() / 100,
            longitude: (coordinate.longitude * 100).rounded() / 100
        )

        if !force, let existing = snapshot,
           Date().timeIntervalSince(existing.fetchedAt) < 1800,
           let prev = lastCoordinate,
           GeoMath.distanceMeters(from: prev, to: coarse) < 3000 {
            return
        }

        inFlightTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performWeatherKitFetch(coarse: coarse, label: label)
        }
        inFlightTask = task
        await task.value
    }

    private func performWeatherKitFetch(coarse: GeoCoordinate, label: String?) async {
        isLoading = true
        defer { isLoading = false }

        let location = CLLocation(latitude: coarse.latitude, longitude: coarse.longitude)
        do {
            let current = try await WeatherKit.WeatherService.shared.weather(for: location, including: .current)
            // Keep a live observation and its required data-source link together.
            if attributionLegalURL == nil {
                let attr = try await WeatherKit.WeatherService.shared.attribution
                attributionLegalURL = attr.legalPageURL
                attributionMarkLightURL = attr.combinedMarkLightURL
                attributionMarkDarkURL = attr.combinedMarkDarkURL
            }

            guard !Task.isCancelled, AppSettingsStore.shared.weatherTipEnabled else { return }

            let mappedCondition = Self.mapCondition(current.condition)
            let snap = WalkWeatherSnapshot(
                temperatureC: current.temperature.converted(to: .celsius).value,
                apparentTemperatureC: current.apparentTemperature.converted(to: .celsius).value,
                relativeHumidity: Int((current.humidity * 100).rounded()),
                condition: mappedCondition,
                weatherCode: Self.legacyWMOCode(for: mappedCondition),
                isDaylight: current.isDaylight,
                uvIndex: current.uvIndex.value,
                conditionDescription: current.condition.description,
                symbolName: current.symbolName,
                fetchedAt: .now,
                locationLabel: label
            )
            snapshot = snap
            advice = PawHeatAdvisor.evaluate(snap)
            lastCoordinate = coarse
            lastError = nil
        } catch is CancellationError {
            return
        } catch {
            guard AppSettingsStore.shared.weatherTipEnabled else { return }
            logger.notice("Apple WeatherKit fetch unavailable: \(error.localizedDescription, privacy: .public)")
            lastError = "暂时无法获取天气，请稍后再试。"
        }
    }

    private static func mapCondition(_ condition: WeatherCondition) -> WalkWeatherCondition {
        switch condition {
        case .clear:
            return .clear
        case .mostlyClear, .hot:
            return .mostlyClear
        case .partlyCloudy:
            return .partlyCloudy
        case .cloudy, .mostlyCloudy, .breezy, .windy:
            return .cloudy
        case .foggy, .haze, .smoky, .blowingDust:
            return .fog
        case .drizzle, .rain, .sunShowers, .hail:
            return .rain
        case .heavyRain:
            return .heavyRain
        case .thunderstorms, .isolatedThunderstorms, .scatteredThunderstorms, .strongStorms, .hurricane, .tropicalStorm:
            return .thunderstorm
        case .snow, .heavySnow, .flurries, .blowingSnow, .blizzard, .sunFlurries, .wintryMix, .sleet:
            return .snow
        case .freezingDrizzle, .freezingRain, .frigid:
            return .freezing
        @unknown default:
            return .cloudy
        }
    }

    private static func legacyWMOCode(for condition: WalkWeatherCondition) -> Int {
        switch condition {
        case .clear: 0
        case .mostlyClear: 1
        case .partlyCloudy: 2
        case .cloudy: 3
        case .fog: 45
        case .rain: 61
        case .heavyRain: 65
        case .thunderstorm: 95
        case .snow: 73
        case .freezing: 66
        }
    }
}
