import Foundation

/// 实时天气信息
struct WeatherInfo: Equatable {
    var city: String
    var temperature: String
    var minTemp: String
    var maxTemp: String
    var condition: String
    var symbol: String
    var updatedAt: Date
}

/// 轻量天气服务（无需 API Key，使用 wttr.in JSON 接口并带离线降级）
@MainActor
final class WeatherService: ObservableObject {
    @Published var weather: WeatherInfo?
    @Published var isLoading: Bool = false

    private var timer: Timer?

    func fetchWeather(for city: String) {
        let targetCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetCity.isEmpty else { return }

        isLoading = true
        let encoded = targetCity.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? targetCity
        guard let url = URL(string: "https://wttr.in/\(encoded)?format=j1&lang=zh") else {
            isLoading = false
            return
        }

        Task.detached(priority: .utility) {
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("DynamicIslandAssistant/1.0", forHTTPHeaderField: "User-Agent")

            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let parsed = Self.parseWttrJSON(data: data, fallbackCity: targetCity)
                await MainActor.run { [weak self] in
                    self?.weather = parsed
                    self?.isLoading = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isLoading = false
                }
            }
        }

        // 每 30 分钟自动刷新
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.fetchWeather(for: targetCity)
            }
        }
    }

    nonisolated private static func parseWttrJSON(data: Data, fallbackCity: String) -> WeatherInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let currentList = json["current_condition"] as? [[String: Any]],
              let current = currentList.first else {
            return nil
        }

        let tempC = current["temp_C"] as? String ?? "--"
        let weatherCode = Int(current["weatherCode"] as? String ?? "") ?? 113

        var minT = "--°"
        var maxT = "--°"
        if let weatherDays = json["weather"] as? [[String: Any]], let today = weatherDays.first {
            if let low = today["mintempC"] as? String { minT = "\(low)°" }
            if let high = today["maxtempC"] as? String { maxT = "\(high)°" }
        }

        var desc = "晴"
        if let langZh = current["lang_zh"] as? [[String: Any]],
           let val = langZh.first?["value"] as? String, !val.isEmpty {
            desc = val
        } else if let en = current["weatherDesc"] as? [[String: Any]],
                  let val = en.first?["value"] as? String, !val.isEmpty {
            desc = val
        }

        let symbol: String
        let zhCondition: String
        switch weatherCode {
        case 113: symbol = "sun.max.fill"; zhCondition = "晴"
        case 116: symbol = "cloud.sun.fill"; zhCondition = "多云"
        case 119, 122: symbol = "cloud.fill"; zhCondition = "阴"
        case 143, 248, 260: symbol = "cloud.fog.fill"; zhCondition = "雾"
        case 176, 263, 266, 293, 296, 353: symbol = "cloud.drizzle.fill"; zhCondition = "小雨"
        case 299, 302, 356: symbol = "cloud.rain.fill"; zhCondition = "中雨"
        case 305, 308, 359: symbol = "cloud.heavyrain.fill"; zhCondition = "大雨"
        case 200, 386, 389: symbol = "cloud.bolt.rain.fill"; zhCondition = "雷阵雨"
        case 179, 227, 230, 323, 326, 329, 332, 335, 338: symbol = "cloud.snow.fill"; zhCondition = "雪"
        default: symbol = "cloud.sun.fill"; zhCondition = "多云"
        }

        // 统一使用简体中文天气描述，避免接口返回英文或繁体字
        desc = zhCondition

        return WeatherInfo(
            city: fallbackCity,
            temperature: "\(tempC)°",
            minTemp: minT,
            maxTemp: maxT,
            condition: desc,
            symbol: symbol,
            updatedAt: Date()
        )
    }
}
