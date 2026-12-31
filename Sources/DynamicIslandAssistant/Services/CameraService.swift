import Foundation
import AppKit
@preconcurrency import AVFoundation
import CoreImage

/// 前置摄像头镜子服务（强制使用 MacBook 内置前置镜头，基于 VideoDataOutput 实时输出镜像帧，彻底避免透明 NSPanel 下预览层黑屏）
@MainActor
final class CameraService: NSObject, ObservableObject {
    @Published var isRunning: Bool = false
    @Published var currentFrame: NSImage? = nil
    @Published var statusMessage: String = "点击上方「开启」使用前置镜子"

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.chenny.dynamic-island-assistant.camera.session")
    private let frameQueue = DispatchQueue(label: "com.chenny.dynamic-island-assistant.camera.frames", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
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
        currentFrame = nil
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
            guard let self else { return }
            if !alreadyConfigured {
                let discovery = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera],
                    mediaType: .video,
                    position: .unspecified
                )
                guard let device = discovery.devices.first,
                      let input = try? AVCaptureDeviceInput(device: device) else {
                    Task { @MainActor in
                        self.isRunning = false
                        self.statusMessage = "未检测到 MacBook 内置前置摄像头"
                    }
                    return
                }

                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                output.setSampleBufferDelegate(self, queue: self.frameQueue)

                capSession.beginConfiguration()
                capSession.sessionPreset = .medium
                if capSession.canAddInput(input) {
                    capSession.addInput(input)
                }
                if capSession.canAddOutput(output) {
                    capSession.addOutput(output)
                }
                capSession.commitConfiguration()

                Task { @MainActor in
                    self.isConfigured = true
                }
            }

            if !capSession.isRunning {
                capSession.startRunning()
            }

            Task { @MainActor in
                self.isRunning = true
                self.statusMessage = "正在接收画面..."
            }
        }
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // 水平镜像翻转，模拟真实照镜子体验
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer).oriented(.upMirrored)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))

        Task { @MainActor [weak self] in
            guard let self, self.isRunning else { return }
            self.currentFrame = nsImage
            if !self.statusMessage.isEmpty {
                self.statusMessage = ""
            }
        }
    }
}
