import AppKit

// MARK: - 标注工具类型与数据模型（1~9 对应工具栏前 9 个绘制图标）
enum AnnotationTool: Int, CaseIterable {
    case rect = 1
    case ellipse = 2
    case line = 3
    case arrow = 4
    case pen = 5
    case mosaic = 6
    case text = 7
    case number = 8
    case highlighter = 9
}

struct AnnotationItem {
    var tool: AnnotationTool
    var color: NSColor
    var lineWidth: CGFloat
    var startPoint: NSPoint
    var endPoint: NSPoint
    var points: [NSPoint] = []
    var text: String = ""
    var numberIndex: Int = 1
}

// MARK: - 全屏截图遮罩窗口（使用 CGShieldingWindowLevel 最高屏蔽层 + 全局顶边鼠标兜底，确保屏幕最顶边 0pt 起即可框选）
@MainActor
final class ScreenshotOverlayWindow: NSPanel {
    var onCancel: (() -> Void)?
    var onCopy: ((NSImage) -> Void)?
    var onSave: ((NSImage) -> Void)?
    var onOCR: ((CGImage) -> Void)?
    var onScrollCapture: ((CGImage, NSRect) -> Void)?

    private let targetScreenFrame: NSRect
    private var canvasView: ScreenshotCanvasView!
    private var globalMonitor: Any?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// 禁止 macOS 自动把无边框全屏遮罩窗口下压避让菜单栏/刘海，确保屏幕最顶边 0pt 起即可框选截图
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    init(screen: NSScreen, cgImage: CGImage) {
        self.targetScreenFrame = screen.frame
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false

        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), cgImage: cgImage, screenFrame: screen.frame)
        canvas.autoresizingMask = [.width, .height]
        canvas.onCancel = { [weak self] in self?.onCancel?() }
        canvas.onCopy = { [weak self] img in self?.onCopy?(img) }
        canvas.onSave = { [weak self] img in self?.onSave?(img) }
        canvas.onOCR = { [weak self] cgImg in self?.onOCR?(cgImg) }
        canvas.onScrollCapture = { [weak self] cgImg, rect in self?.onScrollCapture?(cgImg, rect) }

        self.canvasView = canvas
        self.contentView = canvas
        setFrame(screen.frame, display: true)
        makeFirstResponder(canvas)
    }

    func presentFullScreen() {
        setFrame(targetScreenFrame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        setFrame(targetScreenFrame, display: true)
        makeFirstResponder(canvasView)
        installGlobalTopEdgeFallback()
    }

    override func orderOut(_ sender: Any?) {
        if let m = globalMonitor {
            NSEvent.removeMonitor(m)
            globalMonitor = nil
        }
        super.orderOut(sender)
    }

    /// 兜底：若鼠标贴在屏幕最顶边菜单栏/刘海切口处按下被 WindowServer 拦截，通过全局事件无缝接管框选
    private func installGlobalTopEdgeFallback() {
        if let m = globalMonitor {
            NSEvent.removeMonitor(m)
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .mouseMoved]
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.canvasView.handleGlobalFallbackMouseEvent(event)
            }
        }
    }
}

// MARK: - 核心交互画布（全屏浅灰遮罩 + 十字准星 + 8点缩放选框 + 9种标注 + 完整16项底部白色工具栏）
@MainActor
private final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    let cgImage: CGImage
    let screenImage: NSImage
    let screenFrame: NSRect

    var onCancel: (() -> Void)?
    var onCopy: ((NSImage) -> Void)?
    var onSave: ((NSImage) -> Void)?
    var onOCR: ((CGImage) -> Void)?
    var onScrollCapture: ((CGImage, NSRect) -> Void)?

    private enum DragMode {
        case none
        case creating(anchor: NSPoint)
        case moving(lastPoint: NSPoint)
        case resizing(handle: ResizeHandle, originalRect: NSRect, anchor: NSPoint)
        case drawing
    }

    private enum ResizeHandle: Int, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private var selectionRect: NSRect = .zero
    private var hasSelection: Bool = false
    private var isSelectionFinalized: Bool = false
    private var dragMode: DragMode = .none
    private var mouseLocation: NSPoint = .zero
    private var showCrosshair: Bool = true

    // 标注状态
    private var selectedTool: AnnotationTool? = nil
    private var selectedColor: NSColor = NSColor(calibratedRed: 0.96, green: 0.26, blue: 0.24, alpha: 1)
    private var selectedLineWidth: CGFloat = 3.5
    private var annotations: [AnnotationItem] = []
    private var activeAnnotation: AnnotationItem? = nil
    private var activeTextField: NSTextField? = nil
    private var activeTextPoint: NSPoint = .zero

    // 底部浮动工具栏 + 属性子栏
    private var toolbarView: NSView!
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var styleBarView: NSView!
    private var colorButtons: [(NSButton, NSColor)] = []
    private var widthButtons: [(NSButton, CGFloat)] = []

    // 马赛克像素采样缓存
    private lazy var bitmapRep: NSBitmapImageRep = NSBitmapImageRep(cgImage: cgImage)

    private let accentBlue = NSColor(calibratedRed: 0.16, green: 0.54, blue: 0.98, alpha: 1)
    private let paletteColors: [NSColor] = [
        NSColor(calibratedRed: 0.96, green: 0.26, blue: 0.24, alpha: 1), // 红
        NSColor(calibratedRed: 1.00, green: 0.58, blue: 0.12, alpha: 1), // 橙
        NSColor(calibratedRed: 0.98, green: 0.82, blue: 0.14, alpha: 1), // 黄
        NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1), // 绿
        NSColor(calibratedRed: 0.16, green: 0.54, blue: 0.98, alpha: 1), // 蓝
        NSColor.white                                                   // 白
    ]
    private let strokeWidths: [CGFloat] = [2.0, 3.5, 6.0]

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, cgImage: CGImage, screenFrame: NSRect) {
        self.cgImage = cgImage
        self.screenImage = NSImage(cgImage: cgImage, size: frame.size)
        self.screenFrame = screenFrame
        super.init(frame: frame)

        let globalMouse = NSEvent.mouseLocation
        self.mouseLocation = NSPoint(
            x: globalMouse.x - screenFrame.minX,
            y: screenFrame.maxY - globalMouse.y
        )

        setupToolbar()
        setupStyleBar()
        updateTrackingAreas()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: - 底部白色浮动工具栏（完整 16 项，严格对标参考图顺序）
    private func setupToolbar() {
        let bar = NSView(frame: .zero)
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.98, alpha: 0.98).cgColor
        bar.layer?.cornerRadius = 8
        bar.layer?.borderWidth = 0.5
        bar.layer?.borderColor = NSColor.black.withAlphaComponent(0.12).cgColor
        bar.shadow = NSShadow()
        bar.shadow?.shadowColor = NSColor.black.withAlphaComponent(0.28)
        bar.shadow?.shadowBlurRadius = 12
        bar.shadow?.shadowOffset = NSSize(width: 0, height: -3)
        bar.isHidden = true

        let btnSize: CGFloat = 28
        let gap: CGFloat = 3
        var x: CGFloat = 8

        func addToolButton(_ tool: AnnotationTool, symbol: String, tip: String) {
            let btn = makeIconButton(symbol: symbol, tip: tip, tint: NSColor(white: 0.22, alpha: 1))
            btn.frame = NSRect(x: x, y: 5, width: btnSize, height: btnSize)
            btn.tag = tool.rawValue
            btn.target = self
            btn.action = #selector(toolButtonClicked(_:))
            bar.addSubview(btn)
            toolButtons[tool] = btn
            x += btnSize + gap
        }

        func addActionButton(symbol: String, tip: String, tint: NSColor, action: Selector) {
            let btn = makeIconButton(symbol: symbol, tip: tip, tint: tint)
            btn.frame = NSRect(x: x, y: 5, width: btnSize, height: btnSize)
            btn.target = self
            btn.action = action
            bar.addSubview(btn)
            x += btnSize + gap
        }

        func addSeparator() {
            let sep = NSView(frame: NSRect(x: x + 2, y: 9, width: 1, height: 20))
            sep.wantsLayer = true
            sep.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
            bar.addSubview(sep)
            x += 7
        }

        // 1~9：标注绘制工具
        addToolButton(.rect, symbol: "rectangle", tip: "1. 矩形框")
        addToolButton(.ellipse, symbol: "circle", tip: "2. 椭圆")
        addToolButton(.line, symbol: "line.diagonal", tip: "3. 直线")
        addToolButton(.arrow, symbol: "arrow.up.right", tip: "4. 箭头")
        addToolButton(.pen, symbol: "pencil.tip", tip: "5. 画笔涂鸦")
        addToolButton(.mosaic, symbol: "checkerboard.rectangle", tip: "6. 马赛克")
        addToolButton(.text, symbol: "textformat", tip: "7. 文字标注")
        addToolButton(.number, symbol: "1.circle", tip: "8. 序号标记")
        addToolButton(.highlighter, symbol: "highlighter", tip: "9. 荧光笔高亮")

        addSeparator()

        // 10~11：撤销 / OCR
        addActionButton(symbol: "arrow.uturn.backward", tip: "撤销标注 (⌘Z)", tint: NSColor(white: 0.22, alpha: 1), action: #selector(undoClicked))
        addActionButton(symbol: "text.viewfinder", tip: "OCR 离线识字", tint: NSColor(white: 0.22, alpha: 1), action: #selector(ocrClicked))

        addSeparator()

        // 13~16：取消 / 滚动长截图 / 保存到桌面 / 完成复制
        addActionButton(symbol: "xmark", tip: "13. 取消 (Esc)", tint: NSColor(calibratedRed: 0.85, green: 0.22, blue: 0.22, alpha: 1), action: #selector(cancelClicked))
        addActionButton(symbol: "arrow.up.and.down.square", tip: "14. 滚动长截图", tint: NSColor(white: 0.22, alpha: 1), action: #selector(scrollCaptureClicked))
        addActionButton(symbol: "arrow.down.to.line", tip: "15. 保存 PNG 到桌面", tint: NSColor(white: 0.22, alpha: 1), action: #selector(saveClicked))
        addActionButton(symbol: "checkmark", tip: "16. 完成并复制 (Enter)", tint: NSColor(calibratedRed: 0.14, green: 0.68, blue: 0.32, alpha: 1), action: #selector(copyClicked))

        bar.frame = NSRect(x: 0, y: 0, width: x + 5, height: 38)
        addSubview(bar)
        toolbarView = bar
    }

    // MARK: - 颜色与线宽属性子栏
    private func setupStyleBar() {
        let bar = NSView(frame: .zero)
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.98, alpha: 0.96).cgColor
        bar.layer?.cornerRadius = 7
        bar.layer?.borderWidth = 0.5
        bar.layer?.borderColor = NSColor.black.withAlphaComponent(0.12).cgColor
        bar.shadow = NSShadow()
        bar.shadow?.shadowColor = NSColor.black.withAlphaComponent(0.2)
        bar.shadow?.shadowBlurRadius = 8
        bar.shadow?.shadowOffset = NSSize(width: 0, height: -2)
        bar.isHidden = true

        var x: CGFloat = 10

        for (idx, w) in strokeWidths.enumerated() {
            let btn = NSButton(frame: NSRect(x: x, y: 4, width: 22, height: 22))
            btn.title = ""
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.tag = idx
            btn.target = self
            btn.action = #selector(widthButtonClicked(_:))

            let dotSize: CGFloat = CGFloat(5 + idx * 3)
            let dot = NSView(frame: NSRect(x: (22 - dotSize) / 2, y: (22 - dotSize) / 2, width: dotSize, height: dotSize))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = dotSize / 2
            dot.layer?.backgroundColor = NSColor(white: 0.25, alpha: 1).cgColor
            btn.addSubview(dot)

            bar.addSubview(btn)
            widthButtons.append((btn, w))
            x += 24
        }

        let sep = NSView(frame: NSRect(x: x + 2, y: 6, width: 1, height: 18))
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        bar.addSubview(sep)
        x += 9

        for (idx, color) in paletteColors.enumerated() {
            let btn = NSButton(frame: NSRect(x: x, y: 4, width: 22, height: 22))
            btn.title = ""
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 11
            btn.tag = idx
            btn.target = self
            btn.action = #selector(colorButtonClicked(_:))

            let swatch = NSView(frame: NSRect(x: 4, y: 4, width: 14, height: 14))
            swatch.wantsLayer = true
            swatch.layer?.cornerRadius = 7
            swatch.layer?.backgroundColor = color.cgColor
            swatch.layer?.borderWidth = 0.8
            swatch.layer?.borderColor = NSColor.black.withAlphaComponent(0.25).cgColor
            btn.addSubview(swatch)

            bar.addSubview(btn)
            colorButtons.append((btn, color))
            x += 24
        }

        bar.frame = NSRect(x: 0, y: 0, width: x + 6, height: 30)
        addSubview(bar)
        styleBarView = bar
        refreshStyleButtons()
    }

    private func makeIconButton(symbol: String, tip: String, tint: NSColor) -> NSButton {
        let btn = HoverIconButton(frame: .zero)
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.toolTip = tip
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(cfg)
        btn.image = img
        btn.contentTintColor = tint
        btn.imagePosition = .imageOnly
        return btn
    }

    private func refreshToolButtons() {
        for (tool, btn) in toolButtons {
            let isSelected = (tool == selectedTool)
            if let hoverBtn = btn as? HoverIconButton {
                hoverBtn.isActiveTool = isSelected
            }
            btn.layer?.backgroundColor = isSelected ? accentBlue.withAlphaComponent(0.16).cgColor : NSColor.clear.cgColor
            btn.contentTintColor = isSelected ? accentBlue : NSColor(white: 0.22, alpha: 1)
        }
        styleBarView.isHidden = (selectedTool == nil || !isSelectionFinalized)
        layoutToolbar()
    }

    private func refreshStyleButtons() {
        for (btn, w) in widthButtons {
            let isSelected = abs(w - selectedLineWidth) < 0.1
            btn.layer?.backgroundColor = isSelected ? accentBlue.withAlphaComponent(0.18).cgColor : NSColor.clear.cgColor
        }
        for (btn, color) in colorButtons {
            let isSelected = (color == selectedColor)
            btn.layer?.borderWidth = isSelected ? 1.8 : 0
            btn.layer?.borderColor = accentBlue.cgColor
        }
    }

    private func layoutToolbar() {
        guard hasSelection, isSelectionFinalized, selectionRect.width >= 4, selectionRect.height >= 4 else {
            toolbarView.isHidden = true
            styleBarView.isHidden = true
            return
        }

        toolbarView.isHidden = false
        let barW = toolbarView.frame.width
        let barH = toolbarView.frame.height
        let styleH = styleBarView.isHidden ? 0 : (styleBarView.frame.height + 6)
        let margin: CGFloat = 10

        var barX = selectionRect.midX - barW / 2
        barX = max(12, min(bounds.width - barW - 12, barX))

        var barY = selectionRect.maxY + margin
        var styleBelow = true
        if barY + barH + styleH + 10 > bounds.height {
            let aboveY = selectionRect.minY - barH - margin
            if aboveY - styleH > 32 {
                barY = aboveY
                styleBelow = false
            } else {
                barY = max(12, selectionRect.maxY - barH - 10)
                styleBelow = false
            }
        }

        toolbarView.frame.origin = NSPoint(x: barX, y: barY)

        if !styleBarView.isHidden {
            let styleW = styleBarView.frame.width
            var styleX = barX
            styleX = max(12, min(bounds.width - styleW - 12, styleX))
            let styleY = styleBelow ? (barY + barH + 6) : (barY - styleBarView.frame.height - 6)
            styleBarView.frame.origin = NSPoint(x: styleX, y: styleY)
        }
    }

    // MARK: - 工具栏事件
    @objc private func toolButtonClicked(_ sender: NSButton) {
        commitActiveTextField()
        guard let tool = AnnotationTool(rawValue: sender.tag) else { return }
        selectedTool = (selectedTool == tool) ? nil : tool
        refreshToolButtons()
    }

    @objc private func widthButtonClicked(_ sender: NSButton) {
        guard sender.tag >= 0 && sender.tag < strokeWidths.count else { return }
        selectedLineWidth = strokeWidths[sender.tag]
        refreshStyleButtons()
    }

    @objc private func colorButtonClicked(_ sender: NSButton) {
        guard sender.tag >= 0 && sender.tag < paletteColors.count else { return }
        selectedColor = paletteColors[sender.tag]
        activeTextField?.textColor = selectedColor
        refreshStyleButtons()
    }

    @objc private func undoClicked() {
        commitActiveTextField()
        if !annotations.isEmpty {
            annotations.removeLast()
            needsDisplay = true
        }
    }

    @objc private func cancelClicked() {
        commitActiveTextField()
        onCancel?()
    }

    @objc private func copyClicked() {
        commitActiveTextField()
        guard let image = renderSelectionImage() else { return }
        onCopy?(image)
    }

    @objc private func saveClicked() {
        commitActiveTextField()
        guard let image = renderSelectionImage() else { return }
        onSave?(image)
    }

    @objc private func ocrClicked() {
        commitActiveTextField()
        guard let cgImg = renderSelectionCGImage() else { return }
        onOCR?(cgImg)
    }

    @objc private func scrollCaptureClicked() {
        commitActiveTextField()
        guard let cgImg = renderSelectionCGImage() else { return }
        let globalRect = NSRect(
            x: screenFrame.minX + selectionRect.minX,
            y: screenFrame.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )
        onScrollCapture?(cgImg, globalRect)
    }

    // MARK: - 键盘快捷键
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if activeTextField != nil {
                activeTextField?.removeFromSuperview()
                activeTextField = nil
                window?.makeFirstResponder(self)
                return
            }
            onCancel?()
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76), hasSelection, activeTextField == nil {
            copyClicked()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            undoClicked()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - 鼠标交互
    private var isDrivenByGlobalFallback: Bool = false

    func handleGlobalFallbackMouseEvent(_ event: NSEvent) {
        let global = NSEvent.mouseLocation
        guard global.x >= screenFrame.minX && global.x <= screenFrame.maxX,
              global.y >= screenFrame.minY && global.y <= screenFrame.maxY + 4 else { return }
        let flippedPt = clampedPoint(NSPoint(
            x: global.x - screenFrame.minX,
            y: screenFrame.maxY - global.y
        ))

        switch event.type {
        case .mouseMoved:
            mouseLocation = flippedPt
            if !hasSelection { needsDisplay = true }
        case .rightMouseDown:
            onCancel?()
        case .leftMouseDown:
            guard case .none = dragMode else { return }
            isDrivenByGlobalFallback = true
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            processPointerDown(at: flippedPt, clickCount: event.clickCount)
        case .leftMouseDragged:
            guard isDrivenByGlobalFallback || {
                if case .none = dragMode { return false }
                return true
            }() else { return }
            processPointerDragged(to: flippedPt)
        case .leftMouseUp:
            guard isDrivenByGlobalFallback else { return }
            isDrivenByGlobalFallback = false
            processPointerUp()
        default:
            break
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt
        updateCursor(at: pt)
        if !hasSelection {
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func mouseDown(with event: NSEvent) {
        isDrivenByGlobalFallback = false
        let pt = convert(event.locationInWindow, from: nil)
        processPointerDown(at: pt, clickCount: event.clickCount)
    }

    private func processPointerDown(at pt: NSPoint, clickCount: Int) {
        mouseLocation = pt

        if !toolbarView.isHidden && toolbarView.frame.contains(pt) { return }
        if !styleBarView.isHidden && styleBarView.frame.contains(pt) { return }

        if activeTextField != nil {
            commitActiveTextField()
            return
        }

        if clickCount == 2, hasSelection, isSelectionFinalized, selectedTool == nil, selectionRect.contains(pt) {
            copyClicked()
            return
        }

        if hasSelection, isSelectionFinalized, let tool = selectedTool {
            guard selectionRect.contains(pt) else { return }
            if tool == .text {
                beginTextAnnotation(at: pt)
                return
            }
            if tool == .number {
                let nextNum = annotations.filter { $0.tool == .number }.count + 1
                let item = AnnotationItem(
                    tool: .number,
                    color: selectedColor,
                    lineWidth: selectedLineWidth,
                    startPoint: pt,
                    endPoint: pt,
                    numberIndex: nextNum
                )
                annotations.append(item)
                needsDisplay = true
                return
            }
            var item = AnnotationItem(
                tool: tool,
                color: selectedColor,
                lineWidth: selectedLineWidth,
                startPoint: pt,
                endPoint: pt
            )
            if tool == .pen || tool == .mosaic || tool == .highlighter {
                item.points = [pt]
            }
            activeAnnotation = item
            dragMode = .drawing
            needsDisplay = true
            return
        }

        if hasSelection, isSelectionFinalized {
            if let handle = hitTestHandle(at: pt) {
                dragMode = .resizing(handle: handle, originalRect: selectionRect, anchor: pt)
                toolbarView.isHidden = true
                styleBarView.isHidden = true
                return
            }
            if selectionRect.contains(pt) {
                dragMode = .moving(lastPoint: pt)
                toolbarView.isHidden = true
                styleBarView.isHidden = true
                return
            }
        }

        annotations.removeAll()
        selectedTool = nil
        refreshToolButtons()
        hasSelection = true
        isSelectionFinalized = false
        showCrosshair = true
        selectionRect = NSRect(origin: pt, size: .zero)
        dragMode = .creating(anchor: pt)
        toolbarView.isHidden = true
        styleBarView.isHidden = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        processPointerDragged(to: pt)
    }

    private func processPointerDragged(to pt: NSPoint) {
        mouseLocation = pt

        switch dragMode {
        case .creating(let anchor):
            selectionRect = normalizedRect(from: anchor, to: pt)
            needsDisplay = true

        case .moving(let lastPoint):
            let dx = pt.x - lastPoint.x
            let dy = pt.y - lastPoint.y
            var next = selectionRect.offsetBy(dx: dx, dy: dy)
            next.origin.x = max(0, min(bounds.width - next.width, next.origin.x))
            next.origin.y = max(0, min(bounds.height - next.height, next.origin.y))
            let actualDx = next.origin.x - selectionRect.origin.x
            let actualDy = next.origin.y - selectionRect.origin.y
            selectionRect = next
            shiftAnnotations(dx: actualDx, dy: actualDy)
            dragMode = .moving(lastPoint: pt)
            needsDisplay = true

        case .resizing(let handle, let original, let anchor):
            selectionRect = resizedRect(original: original, handle: handle, dx: pt.x - anchor.x, dy: pt.y - anchor.y)
            needsDisplay = true

        case .drawing:
            guard var item = activeAnnotation else { return }
            let clamped = clampToSelection(pt)
            item.endPoint = clamped
            if item.tool == .pen || item.tool == .mosaic || item.tool == .highlighter {
                if let last = item.points.last, hypot(clamped.x - last.x, clamped.y - last.y) >= 2.5 {
                    item.points.append(clamped)
                }
            }
            activeAnnotation = item
            needsDisplay = true

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        isDrivenByGlobalFallback = false
        processPointerUp()
    }

    private func processPointerUp() {
        switch dragMode {
        case .creating:
            if selectionRect.width < 6 || selectionRect.height < 6 {
                hasSelection = false
                isSelectionFinalized = false
                selectionRect = .zero
            } else {
                isSelectionFinalized = true
                showCrosshair = false
                layoutToolbar()
            }
        case .moving, .resizing:
            isSelectionFinalized = true
            layoutToolbar()
        case .drawing:
            if let item = activeAnnotation {
                annotations.append(item)
                activeAnnotation = nil
            }
        case .none:
            break
        }

        dragMode = .none
        needsDisplay = true
    }

    // MARK: - 文字标注输入
    private func beginTextAnnotation(at pt: NSPoint) {
        commitActiveTextField()
        let tf = NSTextField(frame: NSRect(x: pt.x, y: pt.y - 12, width: max(120, selectionRect.maxX - pt.x - 8), height: 28))
        tf.isBezeled = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = .systemFont(ofSize: fontSizeForLineWidth(selectedLineWidth), weight: .semibold)
        tf.textColor = selectedColor
        tf.placeholderString = "输入文字，回车确认"
        tf.delegate = self
        tf.wantsLayer = true
        tf.layer?.borderWidth = 1
        tf.layer?.borderColor = accentBlue.withAlphaComponent(0.75).cgColor
        tf.layer?.cornerRadius = 3
        addSubview(tf)
        window?.makeFirstResponder(tf)
        activeTextField = tf
        activeTextPoint = pt
    }

    private func commitActiveTextField() {
        guard let tf = activeTextField else { return }
        let content = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !content.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                color: selectedColor,
                lineWidth: selectedLineWidth,
                startPoint: activeTextPoint,
                endPoint: activeTextPoint,
                text: content
            )
            annotations.append(item)
        }
        tf.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            commitActiveTextField()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            activeTextField?.removeFromSuperview()
            activeTextField = nil
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    // MARK: - 绘制
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        screenImage.draw(in: bounds)

        let maskPath = NSBezierPath(rect: bounds)
        if hasSelection && selectionRect.width > 0 && selectionRect.height > 0 {
            maskPath.appendRect(selectionRect)
            maskPath.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        maskPath.fill()

        if hasSelection && selectionRect.width > 1 && selectionRect.height > 1 {
            ctx.saveGState()
            ctx.clip(to: selectionRect)
            for item in annotations {
                drawAnnotation(item, in: ctx)
            }
            if let current = activeAnnotation {
                drawAnnotation(current, in: ctx)
            }
            ctx.restoreGState()
        }

        if showCrosshair {
            accentBlue.withAlphaComponent(0.65).setStroke()
            let vLine = NSBezierPath()
            vLine.lineWidth = 1
            vLine.move(to: NSPoint(x: mouseLocation.x, y: 0))
            vLine.line(to: NSPoint(x: mouseLocation.x, y: bounds.height))
            vLine.stroke()

            let hLine = NSBezierPath()
            hLine.lineWidth = 1
            hLine.move(to: NSPoint(x: 0, y: mouseLocation.y))
            hLine.line(to: NSPoint(x: bounds.width, y: mouseLocation.y))
            hLine.stroke()
        }

        if hasSelection && selectionRect.width > 1 && selectionRect.height > 1 {
            let border = NSBezierPath(rect: selectionRect)
            border.lineWidth = 1.5
            accentBlue.setStroke()
            border.stroke()

            for handle in ResizeHandle.allCases {
                let pt = handlePoint(handle, in: selectionRect)
                let dotRect = NSRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                let dot = NSBezierPath(ovalIn: dotRect)
                NSColor.white.setFill()
                dot.fill()
                accentBlue.setStroke()
                dot.lineWidth = 1.5
                dot.stroke()
            }

            drawSizeBadge()
        }
    }

    private func drawSizeBadge() {
        let w = Int(round(selectionRect.width))
        let h = Int(round(selectionRect.height))
        let text = "\(w) × \(h)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let badgeW = size.width + 16
        let badgeH: CGFloat = 22

        let badgeX = max(6, min(bounds.width - badgeW - 6, selectionRect.minX))
        let badgeY = selectionRect.minY >= badgeH + 8 ? (selectionRect.minY - badgeH - 6) : (selectionRect.minY + 6)
        let badgeRect = NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        let bg = NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5)
        accentBlue.withAlphaComponent(0.92).setFill()
        bg.fill()

        str.draw(at: NSPoint(x: badgeRect.minX + 8, y: badgeRect.minY + (badgeH - size.height) / 2))
    }

    // MARK: - 绘制单个标注（支持全部 9 种标注工具）
    private func drawAnnotation(_ item: AnnotationItem, in ctx: CGContext, offset: NSPoint = .zero) {
        let s = NSPoint(x: item.startPoint.x - offset.x, y: item.startPoint.y - offset.y)
        let e = NSPoint(x: item.endPoint.x - offset.x, y: item.endPoint.y - offset.y)

        ctx.saveGState()
        switch item.tool {
        case .rect:
            let rect = normalizedRect(from: s, to: e)
            let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            path.lineWidth = item.lineWidth
            item.color.setStroke()
            path.stroke()

        case .ellipse:
            let rect = normalizedRect(from: s, to: e)
            let path = NSBezierPath(ovalIn: rect)
            path.lineWidth = item.lineWidth
            item.color.setStroke()
            path.stroke()

        case .line:
            let path = NSBezierPath()
            path.lineWidth = item.lineWidth
            path.lineCapStyle = .round
            path.move(to: s)
            path.line(to: e)
            item.color.setStroke()
            path.stroke()

        case .arrow:
            drawArrow(from: s, to: e, color: item.color, lineWidth: item.lineWidth)

        case .pen:
            guard item.points.count >= 2 else { break }
            let path = NSBezierPath()
            path.lineWidth = item.lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let first = NSPoint(x: item.points[0].x - offset.x, y: item.points[0].y - offset.y)
            path.move(to: first)
            for p in item.points.dropFirst() {
                path.line(to: NSPoint(x: p.x - offset.x, y: p.y - offset.y))
            }
            item.color.setStroke()
            path.stroke()

        case .highlighter:
            guard item.points.count >= 2 else { break }
            let path = NSBezierPath()
            path.lineWidth = max(12, item.lineWidth * 4.2)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let first = NSPoint(x: item.points[0].x - offset.x, y: item.points[0].y - offset.y)
            path.move(to: first)
            for p in item.points.dropFirst() {
                path.line(to: NSPoint(x: p.x - offset.x, y: p.y - offset.y))
            }
            item.color.withAlphaComponent(0.36).setStroke()
            path.stroke()

        case .mosaic:
            let blockSize = max(8, item.lineWidth * 3.2)
            var visited = Set<String>()
            let scaleX = CGFloat(cgImage.width) / bounds.width
            let scaleY = CGFloat(cgImage.height) / bounds.height
            for p in item.points {
                let gx = Int(floor(p.x / blockSize))
                let gy = Int(floor(p.y / blockSize))
                for dx in -1...1 {
                    for dy in -1...1 {
                        let bx = gx + dx
                        let by = gy + dy
                        let key = "\(bx),\(by)"
                        if visited.contains(key) { continue }
                        visited.insert(key)

                        let blockOriginX = CGFloat(bx) * blockSize
                        let blockOriginY = CGFloat(by) * blockSize
                        let sampleX = max(0, min(cgImage.width - 1, Int((blockOriginX + blockSize * 0.5) * scaleX)))
                        let sampleY = max(0, min(cgImage.height - 1, Int((blockOriginY + blockSize * 0.5) * scaleY)))

                        if let color = bitmapRep.colorAt(x: sampleX, y: sampleY) {
                            color.setFill()
                            let rect = NSRect(
                                x: blockOriginX - offset.x,
                                y: blockOriginY - offset.y,
                                width: blockSize + 0.5,
                                height: blockSize + 0.5
                            )
                            NSBezierPath(rect: rect).fill()
                        }
                    }
                }
            }

        case .text:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSizeForLineWidth(item.lineWidth), weight: .semibold),
                .foregroundColor: item.color,
                .shadow: shadow
            ]
            NSAttributedString(string: item.text, attributes: attrs).draw(at: NSPoint(x: s.x, y: s.y - 10))

        case .number:
            let radius: CGFloat = 11 + item.lineWidth * 0.8
            let circleRect = NSRect(x: s.x - radius, y: s.y - radius, width: radius * 2, height: radius * 2)
            let circle = NSBezierPath(ovalIn: circleRect)
            item.color.setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 1.5
            circle.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: radius * 1.15, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let numStr = NSAttributedString(string: "\(item.numberIndex)", attributes: attrs)
            let sz = numStr.size()
            numStr.draw(at: NSPoint(x: s.x - sz.width / 2, y: s.y - sz.height / 2))
        }
        ctx.restoreGState()
    }

    private func drawArrow(from s: NSPoint, to e: NSPoint, color: NSColor, lineWidth: CGFloat) {
        let dx = e.x - s.x
        let dy = e.y - s.y
        let dist = hypot(dx, dy)
        guard dist > 2 else { return }

        let angle = atan2(dy, dx)
        let headLen = max(12, lineWidth * 4.2)
        let headAngle: CGFloat = .pi / 6.5

        let lineEnd = NSPoint(
            x: e.x - cos(angle) * (headLen * 0.72),
            y: e.y - sin(angle) * (headLen * 0.72)
        )

        let shaft = NSBezierPath()
        shaft.lineWidth = lineWidth
        shaft.lineCapStyle = .round
        shaft.move(to: s)
        shaft.line(to: lineEnd)
        color.setStroke()
        shaft.stroke()

        let p1 = NSPoint(
            x: e.x - cos(angle - headAngle) * headLen,
            y: e.y - sin(angle - headAngle) * headLen
        )
        let p2 = NSPoint(
            x: e.x - cos(angle + headAngle) * headLen,
            y: e.y - sin(angle + headAngle) * headLen
        )

        let head = NSBezierPath()
        head.move(to: e)
        head.line(to: p1)
        head.line(to: p2)
        head.close()
        color.setFill()
        head.fill()
    }

    // MARK: - 高清 Retina 合成输出
    private func renderSelectionCGImage() -> CGImage? {
        guard hasSelection, selectionRect.width >= 2, selectionRect.height >= 2 else { return nil }
        let scaleX = CGFloat(cgImage.width) / bounds.width
        let scaleY = CGFloat(cgImage.height) / bounds.height

        let cropRect = CGRect(
            x: round(selectionRect.minX * scaleX),
            y: round(selectionRect.minY * scaleY),
            width: max(1, round(selectionRect.width * scaleX)),
            height: max(1, round(selectionRect.height * scaleY))
        )

        guard let cropped = cgImage.cropping(to: cropRect) else { return nil }
        if annotations.isEmpty { return cropped }

        let pixelW = Int(cropRect.width)
        let pixelH = Int(cropRect.height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return cropped
        }
        rep.size = selectionRect.size

        NSGraphicsContext.saveGraphicsState()
        if let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = nsCtx
            let cgCtx = nsCtx.cgContext
            let baseImg = NSImage(cgImage: cropped, size: selectionRect.size)
            baseImg.draw(in: NSRect(origin: .zero, size: selectionRect.size))

            cgCtx.saveGState()
            cgCtx.translateBy(x: 0, y: selectionRect.height)
            cgCtx.scaleBy(x: 1, y: -1)
            for item in annotations {
                drawAnnotation(item, in: cgCtx, offset: selectionRect.origin)
            }
            cgCtx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()

        return rep.cgImage ?? cropped
    }

    private func renderSelectionImage() -> NSImage? {
        guard let cg = renderSelectionCGImage() else { return nil }
        return NSImage(cgImage: cg, size: selectionRect.size)
    }

    // MARK: - 几何与光标辅助
    private func fontSizeForLineWidth(_ w: CGFloat) -> CGFloat {
        if w <= 2.2 { return 15 }
        if w <= 4.0 { return 19 }
        return 25
    }

    private func normalizedRect(from p1: NSPoint, to p2: NSPoint) -> NSRect {
        NSRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private func clampedPoint(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: max(0, min(bounds.width, pt.x)),
            y: max(0, min(bounds.height, pt.y))
        )
    }

    private func clampToSelection(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: max(selectionRect.minX, min(selectionRect.maxX, pt.x)),
            y: max(selectionRect.minY, min(selectionRect.maxY, pt.y))
        )
    }

    private func shiftAnnotations(dx: CGFloat, dy: CGFloat) {
        for i in annotations.indices {
            annotations[i].startPoint.x += dx
            annotations[i].startPoint.y += dy
            annotations[i].endPoint.x += dx
            annotations[i].endPoint.y += dy
            for j in annotations[i].points.indices {
                annotations[i].points[j].x += dx
                annotations[i].points[j].y += dy
            }
        }
    }

    private func handlePoint(_ handle: ResizeHandle, in r: NSRect) -> NSPoint {
        switch handle {
        case .topLeft: return NSPoint(x: r.minX, y: r.minY)
        case .top: return NSPoint(x: r.midX, y: r.minY)
        case .topRight: return NSPoint(x: r.maxX, y: r.minY)
        case .right: return NSPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return NSPoint(x: r.maxX, y: r.maxY)
        case .bottom: return NSPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return NSPoint(x: r.minX, y: r.maxY)
        case .left: return NSPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitTestHandle(at pt: NSPoint) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let hp = handlePoint(handle, in: selectionRect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(original: NSRect, handle: ResizeHandle, dx: CGFloat, dy: CGFloat) -> NSRect {
        var minX = original.minX
        var maxX = original.maxX
        var minY = original.minY
        var maxY = original.maxY

        switch handle {
        case .topLeft:
            minX += dx; minY += dy
        case .top:
            minY += dy
        case .topRight:
            maxX += dx; minY += dy
        case .right:
            maxX += dx
        case .bottomRight:
            maxX += dx; maxY += dy
        case .bottom:
            maxY += dy
        case .bottomLeft:
            minX += dx; maxY += dy
        case .left:
            minX += dx
        }

        let x = max(0, min(minX, maxX))
        let y = max(0, min(minY, maxY))
        let w = max(12, min(bounds.width - x, abs(maxX - minX)))
        let h = max(12, min(bounds.height - y, abs(maxY - minY)))
        return NSRect(x: x, y: y, width: w, height: h)
    }

    private func updateCursor(at pt: NSPoint) {
        if (!toolbarView.isHidden && toolbarView.frame.contains(pt))
            || (!styleBarView.isHidden && styleBarView.frame.contains(pt)) {
            NSCursor.arrow.set()
            return
        }
        if !hasSelection || !isSelectionFinalized || selectedTool != nil {
            NSCursor.crosshair.set()
            return
        }
        if hitTestHandle(at: pt) != nil {
            NSCursor.crosshair.set()
            return
        }
        if selectionRect.contains(pt) {
            NSCursor.openHand.set()
            return
        }
        NSCursor.crosshair.set()
    }
}

/// 带鼠标悬停浅灰点亮效果的工具栏按钮
private final class HoverIconButton: NSButton {
    var isActiveTool: Bool = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        if !isActiveTool {
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        if !isActiveTool {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - 滚动长截图引导框（镂空透传滚轮 + 底部操作条）
@MainActor
final class ScrollCaptureGuideWindow {
    private let borderWindow: NSPanel
    private let controlWindow: NSPanel
    private let statusLabel: NSTextField

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    init(selectionGlobalRect: NSRect, screenFrame: NSRect) {
        // 1. 选区蓝色引导框（点击/滚轮完全透传给下层页面）
        let padded = selectionGlobalRect.insetBy(dx: -3, dy: -3)
        borderWindow = NSPanel(
            contentRect: padded,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        borderWindow.isFloatingPanel = true
        borderWindow.level = .statusBar
        borderWindow.isOpaque = false
        borderWindow.backgroundColor = .clear
        borderWindow.hasShadow = false
        borderWindow.ignoresMouseEvents = true
        borderWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let borderView = NSView(frame: NSRect(origin: .zero, size: padded.size))
        borderView.wantsLayer = true
        borderView.layer?.borderWidth = 2.5
        borderView.layer?.borderColor = NSColor(calibratedRed: 0.16, green: 0.54, blue: 0.98, alpha: 0.95).cgColor
        borderView.layer?.cornerRadius = 3
        borderWindow.contentView = borderView

        // 2. 底部悬浮控制条
        let barW: CGFloat = 430
        let barH: CGFloat = 40
        let barX = max(screenFrame.minX + 12, min(screenFrame.maxX - barW - 12, selectionGlobalRect.midX - barW / 2))
        let barY = max(screenFrame.minY + 16, selectionGlobalRect.minY - barH - 12)

        controlWindow = NSPanel(
            contentRect: NSRect(x: barX, y: barY, width: barW, height: barH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        controlWindow.isFloatingPanel = true
        controlWindow.level = .statusBar
        controlWindow.isOpaque = false
        controlWindow.backgroundColor = .clear
        controlWindow.hasShadow = true
        controlWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: barW, height: barH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.94).cgColor
        container.layer?.cornerRadius = 10
        container.layer?.borderWidth = 0.8
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        statusLabel = NSTextField(labelWithString: "请向下滚动页面…")
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.frame = NSRect(x: 14, y: 11, width: 225, height: 18)
        container.addSubview(statusLabel)

        let cancelBtn = NSButton(title: "取消", target: nil, action: nil)
        cancelBtn.bezelStyle = .rounded
        cancelBtn.frame = NSRect(x: 245, y: 6, width: 52, height: 28)

        let saveBtn = NSButton(title: "保存", target: nil, action: nil)
        saveBtn.bezelStyle = .rounded
        saveBtn.frame = NSRect(x: 302, y: 6, width: 52, height: 28)

        let copyBtn = NSButton(title: "复制", target: nil, action: nil)
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.frame = NSRect(x: 359, y: 6, width: 58, height: 28)

        container.addSubview(cancelBtn)
        container.addSubview(saveBtn)
        container.addSubview(copyBtn)
        controlWindow.contentView = container

        cancelBtn.target = self
        cancelBtn.action = #selector(handleCancel)
        saveBtn.target = self
        saveBtn.action = #selector(handleSave)
        copyBtn.target = self
        copyBtn.action = #selector(handleCopy)
    }

    func show() {
        borderWindow.orderFrontRegardless()
        controlWindow.orderFrontRegardless()
    }

    func updateStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    func closeGuide() {
        borderWindow.orderOut(nil)
        controlWindow.orderOut(nil)
    }

    @objc private func handleCancel() { onCancel?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleCopy() { onCopy?() }
}

// MARK: - OCR 识别结果展示窗口（可滚动、可编辑、可局部选字复制，按 Esc / ⌘W 关闭）
@MainActor
final class OCRResultWindow: NSWindow {
    private let textView: NSTextView
    var onCopyText: ((String) -> Void)?

    init(text: String) {
        let winW: CGFloat = 460
        let winH: CGFloat = 320
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: winW - 44, height: winH - 96))

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        title = "OCR 文字识别结果"
        level = .floating
        isReleasedWhenClosed = false
        minSize = NSSize(width: 340, height: 220)
        center()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: winW, height: winH))
        root.autoresizingMask = [.width, .height]

        // 顶部可滚动编辑文本区
        let scrollView = NSScrollView(frame: NSRect(x: 16, y: 54, width: winW - 32, height: winH - 70))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        textView.string = text
        textView.font = .systemFont(ofSize: 14)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        root.addSubview(scrollView)

        // 底部状态与按钮栏
        let count = text.replacingOccurrences(of: "\n", with: "").count
        let tipLabel = NSTextField(labelWithString: "已自动复制到剪贴板 · 共 \(count) 字")
        tipLabel.font = .systemFont(ofSize: 12)
        tipLabel.textColor = .secondaryLabelColor
        tipLabel.frame = NSRect(x: 16, y: 18, width: 250, height: 18)
        tipLabel.autoresizingMask = [.maxXMargin, .maxYMargin]
        root.addSubview(tipLabel)

        let closeBtn = NSButton(title: "关闭", target: nil, action: nil)
        closeBtn.bezelStyle = .rounded
        closeBtn.keyEquivalent = "\u{1b}"
        closeBtn.frame = NSRect(x: winW - 82, y: 12, width: 66, height: 28)
        closeBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        root.addSubview(closeBtn)

        let copyBtn = NSButton(title: "复制全部", target: nil, action: nil)
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.frame = NSRect(x: winW - 174, y: 12, width: 84, height: 28)
        copyBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        root.addSubview(copyBtn)

        contentView = root

        closeBtn.target = self
        closeBtn.action = #selector(dismissWindow)
        copyBtn.target = self
        copyBtn.action = #selector(handleCopyAll)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func handleCopyAll() {
        onCopyText?(textView.string)
    }

    @objc private func dismissWindow() {
        close()
    }
}
