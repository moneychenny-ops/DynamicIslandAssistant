import SwiftUI
import AVFoundation

/// 工具箱页：前置摄像头镜子 + 快捷启动应用 + 天气与喝水提醒设置
struct ToolsTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var weather: WeatherService
    @ObservedObject var camera: CameraService

    var body: some View {
        HStack(spacing: 12) {
            mirrorSection
            quickAppsAndSettingsSection
        }
    }

    // MARK: - 左侧摄像头镜子
    private var mirrorSection: some View {
        VStack(spacing: 8) {
            HStack {
                Label("前置镜子", systemImage: "camera.viewfinder")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button {
                    camera.toggle()
                } label: {
                    Text(camera.isRunning ? "关闭" : "开启")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(camera.isRunning ? Color.red.opacity(0.8) : Color.cyan.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.6))

                if camera.isRunning {
                    CameraPreviewRepresentable(session: camera.session)
                        .scaleEffect(x: -1, y: 1)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "person.crop.rectangle")
                            .font(.system(size: 24))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(camera.statusMessage)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .frame(width: 210)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 右侧快捷启动 & 偏好设置
    private var quickAppsAndSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("快捷启动", systemImage: "bolt.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(appState.quickApps) { app in
                    Button {
                        appState.launchApp(app)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: app.sfSymbol)
                                .font(.system(size: 11))
                                .foregroundStyle(.cyan)
                            Text(app.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().overlay(Color.white.opacity(0.1))

            // 城市天气 & 喝水提醒
            HStack(spacing: 8) {
                Image(systemName: "location.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                TextField("城市名(如 Beijing)", text: $appState.cityInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .onSubmit {
                        applyCity()
                    }
                Button("更新天气") {
                    applyCity()
                }
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.14), in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func applyCity() {
        let trimmed = appState.cityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.weatherCity = trimmed
        weather.fetchWeather(for: trimmed)
        appState.showToast("正在刷新 \(trimmed) 天气...")
    }
}

/// AVFoundation 摄像头镜像预览包装器
struct CameraPreviewRepresentable: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewNSView {
        let view = CameraPreviewNSView()
        view.setSession(session)
        return view
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {}
}

final class CameraPreviewNSView: NSView {
    private let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer = previewLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSession(_ session: AVCaptureSession) {
        previewLayer.session = session
        previewLayer.frame = bounds
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}
