import AppKit
import Carbon
import Vision
import ScreenCaptureKit

/// 区域截图核心服务：管理 Option+A 全局热键、原生 ScreenCaptureKit 高清抓屏、滚动长截图拼接、离线 Vision OCR、剪贴板/桌面导出与贴图窗口
@MainActor
final class ScreenshotService {
    private static weak var sharedForHotKey: ScreenshotService?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private var overlayWindow: ScreenshotOverlayWindow?
    private var scrollGuideWindow: ScrollCaptureGuideWindow?
    private var scrollTimer: Timer?
    private var stitchedCGImage: CGImage?
    private var lastScrollFrame: CGImage?
    private var scrollCaptureCount: Int = 0
    private var isScrollCapturingFrame: Bool = false

    private var ocrResultWindow: OCRResultWindow?
    private var hudWindow: FloatingHUDWindow?

    /// 当前是否处于全屏截图选区或长截图状态
    private(set) var isCapturing: Bool = false {
        didSet {
            if oldValue != isCapturing {
                onCaptureStateChanged?(isCapturing)
            }
        }
    }

    /// 热键触发回调（由 AppDelegate 接管，便于先收起灵动岛再抓屏）
    var onHotKeyTriggered: (() -> Void)?
    /// 截图状态变更回调（用于在遮罩显示期间临时让灵动岛窗口透传鼠标事件，退出时恢复）
    var onCaptureStateChanged: ((Bool) -> Void)?

    // MARK: - Carbon 全局热键（Option + A，免辅助功能权限）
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

        // 'DIA1' 签名 + ID 1，快捷键 Option + A (kVK_ANSI_A = 0x00)
        let hotKeyID = EventHotKeyID(signature: OSType(0x44494131), id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_A),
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

    // MARK: - 启动原生 ScreenCaptureKit 全屏冻结截图
    /// - Parameter includeSelfWindows: true 时所见即所得保留灵动岛本身（适用于 Option+A 热键）；false 时排除灵动岛自身（适用于点击顶栏剪刀图标）
    func startCapture(includeSelfWindows: Bool = true) {
        guard !isCapturing else { return }
        isCapturing = true

        let mouse = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let targetScreen else {
            isCapturing = false
            return
        }

        let targetFrame = targetScreen.frame
        let targetDisplayID = displayID(for: targetScreen)
        let scale = targetScreen.backingScaleFactor
        let excludedBundleID = includeSelfWindows ? nil : Bundle.main.bundleIdentifier

        Task { [weak self] in
            do {
                let cgImage = try await Self.captureDisplayImage(
                    displayID: targetDisplayID,
                    scale: scale,
                    excludingBundleID: excludedBundleID
                )
                await MainActor.run {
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
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.isCapturing = false
                    self.showHUD("请先在「系统设置 → 录屏与系统录音」开启灵动岛助手权限", duration: 2.8)
                }
            }
        }
    }

    /// 调用 macOS 14+ 原生 ScreenCaptureKit 抓取指定显示器的全分辨率 Retina 图像
    private static func captureDisplayImage(
        displayID: CGDirectDisplayID?,
        scale: CGFloat,
        excludingBundleID: String?
    ) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        guard let display else {
            throw NSError(domain: "ScreenshotService", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到可用显示器"])
        }

        let excludedApps: [SCRunningApplication]
        if let bid = excludingBundleID {
            excludedApps = content.applications.filter { $0.bundleIdentifier == bid }
        } else {
            excludedApps = []
        }

        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.scalesToFit = false
        config.showsCursor = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func cancelCapture() {
        stopScrollCapture()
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
        overlay.onOCR = { [weak self] cgImg in
            guard let self else { return }
            self.cancelCapture()
            self.showHUD("正在识别文字…", duration: 1.0)
            self.recognizeText(in: cgImg) { text in
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    self.showOCRResultWindow(text: text)
                } else {
                    self.showHUD("未识别到文字内容")
                }
            }
        }
        overlay.onScrollCapture = { [weak self] initialCG, globalRect in
            guard let self else { return }
            self.beginScrollCapture(initialCG: initialCG, globalRect: globalRect, screen: screen)
        }

        overlayWindow = overlay
        overlay.presentFullScreen()
    }

    // MARK: - 滚动长截图（免辅助功能权限：用户自由滚动页面，后台自动比对重叠行无缝拼接）
    private func beginScrollCapture(initialCG: CGImage, globalRect: NSRect, screen: NSScreen) {
        overlayWindow?.orderOut(nil)
        overlayWindow = nil

        stitchedCGImage = initialCG
        lastScrollFrame = initialCG
        scrollCaptureCount = 1
        isScrollCapturingFrame = false

        let guide = ScrollCaptureGuideWindow(selectionGlobalRect: globalRect, screenFrame: screen.frame)
        guide.updateStatus("请向下滚动页面 · 已捕获 1 屏")
        guide.onCancel = { [weak self] in
            self?.cancelCapture()
        }
        guide.onCopy = { [weak self] in
            guard let self, let cg = self.stitchedCGImage else {
                self?.cancelCapture()
                return
            }
            let scale = screen.backingScaleFactor
            let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            self.copyImageToPasteboard(img)
            self.cancelCapture()
            self.showHUD("已复制长截图到剪贴板（共 \(self.scrollCaptureCount) 屏）")
        }
        guide.onSave = { [weak self] in
            guard let self, let cg = self.stitchedCGImage else {
                self?.cancelCapture()
                return
            }
            let scale = screen.backingScaleFactor
            let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            let url = self.saveImageToDesktop(img)
            self.cancelCapture()
            if let url {
                self.showHUD("长截图已保存到桌面：\(url.lastPathComponent)")
            } else {
                self.showHUD("保存长截图失败")
            }
        }
        scrollGuideWindow = guide
        guide.show()

        let targetDisplayID = displayID(for: screen)
        let scale = screen.backingScaleFactor
        let screenFrame = screen.frame

        // 每 0.35s 采样一次选区画面，发现画面向下滚动时自动无缝拼接
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing, !self.isScrollCapturingFrame else { return }
                self.isScrollCapturingFrame = true
                defer { self.isScrollCapturingFrame = false }

                do {
                    let fullCG = try await Self.captureDisplayImage(
                        displayID: targetDisplayID,
                        scale: scale,
                        excludingBundleID: Bundle.main.bundleIdentifier
                    )
                    let flippedY = screenFrame.maxY - globalRect.maxY
                    let cropRect = CGRect(
                        x: round((globalRect.minX - screenFrame.minX) * scale),
                        y: round(flippedY * scale),
                        width: max(1, round(globalRect.width * scale)),
                        height: max(1, round(globalRect.height * scale))
                    )
                    guard let frameCG = fullCG.cropping(to: cropRect),
                          let prevCG = self.lastScrollFrame,
                          let currentStitched = self.stitchedCGImage else {
                        return
                    }

                    if let newAppended = Self.stitchIfScrolledDown(stitched: currentStitched, previous: prevCG, next: frameCG) {
                        self.stitchedCGImage = newAppended
                        self.lastScrollFrame = frameCG
                        self.scrollCaptureCount += 1
                        let heightPx = newAppended.height
                        self.scrollGuideWindow?.updateStatus("向下滚动继续拼接 · 已捕获 \(self.scrollCaptureCount) 屏 (\(heightPx)px)")
                    }
                } catch {
                    // 单帧跳过，不中断拼接
                }
            }
        }
    }

    private func stopScrollCapture() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        scrollGuideWindow?.closeGuide()
        scrollGuideWindow = nil
        stitchedCGImage = nil
        lastScrollFrame = nil
        isScrollCapturingFrame = false
    }

    /// 检测新帧相对上一帧是否向下滚动，若找到重叠带则无缝拼接返回新长图
    private static func stitchIfScrolledDown(stitched: CGImage, previous: CGImage, next: CGImage) -> CGImage? {
        guard previous.width == next.width, previous.height == next.height else { return nil }
        let w = previous.width
        let h = previous.height
        guard w >= 20, h >= 40 else { return nil }

        guard let prevData = extractGrayscaleRows(from: previous),
              let nextData = extractGrayscaleRows(from: next) else {
            return nil
        }

        // 先检测两帧是否几乎没动（静止则跳过）
        var diffSum: Int = 0
        let sampleStride = max(1, (w * h) / 4000)
        var samples = 0
        var idx = 0
        while idx < prevData.count {
            diffSum += abs(Int(prevData[idx]) - Int(nextData[idx]))
            samples += 1
            idx += sampleStride
        }
        if samples > 0 && (diffSum / samples) < 2 {
            return nil
        }

        // 在 previous 下半部分找一段连续模板带，到 next 上半部分匹配它出现的新行号
        let bandHeight = min(24, h / 6)
        let prevAnchorRow = h - bandHeight - min(16, h / 10)
        guard prevAnchorRow > bandHeight else { return nil }

        var bestShift = 0
        var bestScore = Int.max
        let maxShift = h - bandHeight - 8

        for shift in 8..<maxShift {
            let nextRowStart = prevAnchorRow - shift
            if nextRowStart < 0 { break }

            var error = 0
            let colStep = max(1, w / 48)
            var count = 0
            for r in stride(from: 0, to: bandHeight, by: 2) {
                let pBase = (prevAnchorRow + r) * w
                let nBase = (nextRowStart + r) * w
                for c in stride(from: 0, to: w, by: colStep) {
                    error += abs(Int(prevData[pBase + c]) - Int(nextData[nBase + c]))
                    count += 1
                }
            }
            let avgErr = count > 0 ? error / count : Int.max
            if avgErr < bestScore {
                bestScore = avgErr
                bestShift = shift
            }
        }

        // 重叠匹配误差足够小才确认拼接（避免误拼闪烁内容）
        guard bestShift >= 8, bestScore <= 12 else { return nil }

        let appendHeight = bestShift
        let newTotalH = stitched.height + appendHeight
        guard newTotalH <= 24000 else { return nil }

        let appendCropRect = CGRect(x: 0, y: h - appendHeight, width: w, height: appendHeight)
        guard let appendSlice = next.cropping(to: appendCropRect) else { return nil }

        guard let colorSpace = stitched.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: w,
                height: newTotalH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // CGContext 原点在左下角：旧长图画在上方，新追加切片画在底部
        ctx.draw(stitched, in: CGRect(x: 0, y: appendHeight, width: w, height: stitched.height))
        ctx.draw(appendSlice, in: CGRect(x: 0, y: 0, width: w, height: appendHeight))
        return ctx.makeImage()
    }

    private static func extractGrayscaleRows(from image: CGImage) -> [UInt8]? {
        let w = image.width
        let h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buffer
    }

    // MARK: - OCR 识别结果弹窗
    private func showOCRResultWindow(text: String) {
        ocrResultWindow?.close()
        let win = OCRResultWindow(text: text)
        win.onCopyText = { [weak self] content in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(content, forType: .string)
            self?.showHUD("已复制全部识别文字")
        }
        ocrResultWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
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

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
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
