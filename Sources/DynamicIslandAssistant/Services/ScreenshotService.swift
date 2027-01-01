import AppKit
import Carbon
import Vision
import ImageIO

/// 区域截图核心服务：管理 Option+W 全局热键、无声高清抓屏、离线 Vision OCR、剪贴板/桌面导出与贴图窗口
@MainActor
final class ScreenshotService {
    private static weak var sharedForHotKey: ScreenshotService?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private var overlayWindow: ScreenshotOverlayWindow?
    private var pinnedWindows: [PinImageWindow] = []
    private var hudWindow: FloatingHUDWindow?

    /// 当前是否处于全屏截图选区状态
    private(set) var isCapturing: Bool = false

    /// 热键触发回调（由 AppDelegate 接管，便于先收起灵动岛再抓屏）
    var onHotKeyTriggered: (() -> Void)?

    // MARK: - Carbon 全局热键（Option + W，免辅助功能权限）
    func registerHotKey() {
        unregisterHotKey()
        Self.sharedForHotKey = self

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, _, _ -> OSStatus in
            DispatchQueue.main.async {
                ScreenshotService.sharedForHotKey?.handleHotKeyPressed()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )

        // 'DIA1' 签名 + ID 1，快捷键 Option + W (kVK_ANSI_W = 0x0D)
        let hotKeyID = EventHotKeyID(signature: OSType(0x44494131), id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_W),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func handleHotKeyPressed() {
        if isCapturing {
            cancelCapture()
            return
        }
        if let onHotKeyTriggered {
            onHotKeyTriggered()
        } else {
            startCapture()
        }
    }

    // MARK: - 启动全屏冻结截图
    func startCapture() {
        guard !isCapturing else { return }
        isCapturing = true

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let targetScreen = screen else {
            isCapturing = false
            return
        }

        let displayIndex = activeDisplayIndex(for: targetScreen)
        let targetFrame = targetScreen.frame
        let tmpPath = NSTemporaryDirectory() + "dia_capture_\(UUID().uuidString).png"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            var args = ["-x", "-t", "png"]
            if let displayIndex, NSScreen.screens.count > 1 {
                args.append(contentsOf: ["-D", "\(displayIndex)"])
            }
            args.append(tmpPath)
            process.arguments = args

            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    self?.isCapturing = false
                    self?.showHUD("截图失败，请检查屏幕录制权限")
                }
                return
            }

            let fileURL = URL(fileURLWithPath: tmpPath)
            defer { try? FileManager.default.removeItem(at: fileURL) }

            guard process.terminationStatus == 0,
                  let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                DispatchQueue.main.async {
                    self?.isCapturing = false
                    self?.showHUD("无法获取屏幕画面，请在系统设置开启屏幕录制权限")
                }
                return
            }

            DispatchQueue.main.async {
                guard let self, self.isCapturing else { return }
                let resolvedScreen = NSScreen.screens.first(where: { $0.frame == targetFrame })
                    ?? NSScreen.main
                    ?? NSScreen.screens.first
                guard let resolvedScreen else {
                    self.isCapturing = false
                    return
                }
                self.presentOverlay(screen: resolvedScreen, cgImage: cgImage)
            }
        }
    }

    func cancelCapture() {
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        isCapturing = false
    }

    private func presentOverlay(screen: NSScreen, cgImage: CGImage) {
        let overlay = ScreenshotOverlayWindow(screen: screen, cgImage: cgImage)
        overlay.onCancel = { [weak self] in
            self?.cancelCapture()
        }
        overlay.onCopy = { [weak self] image in
            guard let self else { return }
            self.copyImageToPasteboard(image)
            self.cancelCapture()
            self.showHUD("已复制截图到剪贴板")
        }
        overlay.onSave = { [weak self] image in
            guard let self else { return }
            let url = self.saveImageToDesktop(image)
            self.cancelCapture()
            if let url {
                self.showHUD("已保存到桌面：\(url.lastPathComponent)")
            } else {
                self.showHUD("保存截图失败")
            }
        }
        overlay.onPin = { [weak self] image, screenRect in
            guard let self else { return }
            self.cancelCapture()
            self.pinImage(image, at: screenRect)
        }
        overlay.onOCR = { [weak self] cgImg in
            guard let self else { return }
            self.cancelCapture()
            self.showHUD("正在识别文字…", duration: 1.0)
            self.recognizeText(in: cgImg) { text in
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    let count = text.replacingOccurrences(of: "\n", with: "").count
                    self.showHUD("OCR 已复制 \(count) 字到剪贴板")
                } else {
                    self.showHUD("未识别到文字内容")
                }
            }
        }

        overlayWindow = overlay
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
    }

    // MARK: - 贴图悬浮窗管理
    private func pinImage(_ image: NSImage, at screenRect: NSRect) {
        let pinWin = PinImageWindow(image: image, screenRect: screenRect)
        pinWin.onCopy = { [weak self] img in
            self?.copyImageToPasteboard(img)
            self?.showHUD("已复制贴图到剪贴板")
        }
        pinWin.onSave = { [weak self] img in
            if let url = self?.saveImageToDesktop(img) {
                self?.showHUD("已保存到桌面：\(url.lastPathComponent)")
            }
        }
        pinWin.onClose = { [weak self, weak pinWin] in
            guard let self, let pinWin else { return }
            self.pinnedWindows.removeAll { $0 === pinWin }
        }
        pinnedWindows.append(pinWin)
        pinWin.makeKeyAndOrderFront(nil)
    }

    // MARK: - 剪贴板 & 桌面导出
    func copyImageToPasteboard(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)
        } else {
            pb.writeObjects([image])
        }
    }

    func saveImageToDesktop(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "灵动岛截图_\(formatter.string(from: Date())).png"
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
        let url = desktop.appendingPathComponent(fileName)

        do {
            try png.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - macOS 原生 Vision 离线 OCR（中英文）
    func recognizeText(in cgImage: CGImage, completion: @escaping @MainActor (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let merged = lines.joined(separator: "\n")
                DispatchQueue.main.async {
                    completion(merged.isEmpty ? nil : merged)
                }
            } catch {
                DispatchQueue.main.async {
                    completion(nil)
                }
            }
        }
    }

    // MARK: - 独立轻量屏幕提示气泡
    func showHUD(_ text: String, duration: TimeInterval = 1.8) {
        hudWindow?.orderOut(nil)
        let hud = FloatingHUDWindow(text: text)
        hudWindow = hud
        hud.show(duration: duration) { [weak self, weak hud] in
            if self?.hudWindow === hud {
                self?.hudWindow = nil
            }
        }
    }

    // MARK: - 查找屏幕对应的 screencapture -D 索引（1-based）
    private func activeDisplayIndex(for screen: NSScreen) -> Int? {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let targetID = CGDirectDisplayID(screenNumber.uint32Value)
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)
        if let idx = displays.firstIndex(of: targetID) {
            return idx + 1
        }
        return nil
    }
}

/// 屏幕底部中央极简悬浮提示气泡（用于截图复制/保存/OCR 完成反馈）
@MainActor
private final class FloatingHUDWindow: NSPanel {
    private var dismissWorkItem: DispatchWorkItem?

    init(text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()

        let width = max(label.frame.width + 36, 140)
        let height: CGFloat = 38

        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let originX = (screen?.frame.midX ?? 500) - width / 2
        let originY = (screen?.frame.minY ?? 100) + 96

        super.init(
            contentRect: NSRect(x: originX, y: originY, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        container.layer?.cornerRadius = height / 2
        container.layer?.borderWidth = 0.8
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        label.frame = NSRect(
            x: 18,
            y: (height - label.frame.height) / 2,
            width: width - 36,
            height: label.frame.height
        )
        container.addSubview(label)
        contentView = container
    }

    func show(duration: TimeInterval, onDismiss: @escaping () -> Void) {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            animator().alphaValue = 1
        }

        dismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                self.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    self.orderOut(nil)
                    onDismiss()
                }
            })
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
