import SwiftUI

/// 独立 macOS 偏好设置窗口（对标参考视频 00:53）
struct SettingsWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var weather: WeatherService

    var body: some View {
        Form {
            Section("灵动岛外观与交互") {
                Toggle("收起态极简无痕模式（隐藏时间/天气，完全融入硬件刘海）", isOn: $appState.stealthCollapsedMode)
                Toggle("固定展开（点击外部空白处不自动收起）", isOn: $appState.isPinned)
            }

            Section("天气与定位") {
                HStack {
                    TextField("城市名称（支持拼音或英文，如 Shanghai / Beijing）", text: $appState.cityInput)
                    Button("更新天气") {
                        let trimmed = appState.cityInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        appState.weatherCity = trimmed
                        weather.fetchWeather(for: trimmed)
                        appState.showToast("已刷新 \(trimmed) 天气")
                    }
                }
                if let w = weather.weather {
                    Text("当前：\(w.city) · \(w.condition) \(w.temperature)（\(w.minTemp) ~ \(w.maxTemp)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("关于 灵动岛助手") {
                LabeledContent("当前版本", value: "v1.0（原生 SwiftUI + CoreAudio）")
                LabeledContent("本地数据目录", value: "~/Library/Application Support/DynamicIslandAssistant")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 320)
    }
}
