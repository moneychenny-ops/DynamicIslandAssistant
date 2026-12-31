import Foundation
@preconcurrency import AVFoundation

/// 前置摄像头镜子服务（强制使用 MacBook 内置前置镜头，串行队列管理避免闪退）
@MainActor
final class CameraService: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var statusMessage: String = "点击下方按钮开启前置镜子"

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.chenny.dynamic-island-assistant.camera")
    private var isConfigured = false

    func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard !isRunning else { return }

        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        switch authStatus {
        case .authorized:
            startSession()
        case .notDetermined:
            statusMessage = "正在请求摄像头权限..."
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.startSession()
                    } else {
                        self?.statusMessage = "未获得摄像头权限，请在系统设置-隐私与安全性中允许"
                    }
                }
            }
        case .denied, .restricted:
            statusMessage = "摄像头权限被拒绝，请在系统设置中开启"
        @unknown default:
            statusMessage = "当前环境不支持摄像头预览"
        }
    }

    func stop() {
        guard isRunning else { return }
        let capSession = session
        isRunning = false
        statusMessage = "镜子已关闭"
        sessionQueue.async {
            if capSession.isRunning {
                capSession.stopRunning()
            }
        }
    }

    private func startSession() {
        let capSession = session
        let alreadyConfigured = isConfigured
        statusMessage = "正在启动内置摄像头..."

        sessionQueue.async { [weak self] in
            if !alreadyConfigured {
                // 优先且强制查找 MacBook 内置前置摄像头，避免唤醒 iPhone 连续互通相机
                let discovery = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera],
                    mediaType: .video,
                    position: .unspecified
                )
                guard let device = discovery.devices.first,
                      let input = try? AVCaptureDeviceInput(device: device) else {
                    Task { @MainActor in
                        self?.isRunning = false
                        self?.statusMessage = "未检测到 MacBook 内置前置摄像头"
                    }
                    return
                }

                capSession.beginConfiguration()
                capSession.sessionPreset = .medium
                if capSession.canAddInput(input) {
                    capSession.addInput(input)
                }
                capSession.commitConfiguration()

                Task { @MainActor in
                    self?.isConfigured = true
                }
            }

            if !capSession.isRunning {
                capSession.startRunning()
            }

            Task { @MainActor in
                self?.isRunning = true
                self?.statusMessage = ""
            }
        }
    }
}
