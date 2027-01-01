import AppKit

// MARK: - 标注工具类型与数据模型
enum AnnotationTool: Int, CaseIterable {
    case rect = 1
    case ellipse = 2
    case line = 3
    case arrow = 4
    case pen = 5
    case mosaic = 6
    case text = 7
    case number = 8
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

// MARK: - 全屏截图遮罩窗口
@MainActor
final class ScreenshotOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onCopy: ((NSImage) -> Void)?
    var onSave: ((NSImage) -> Void)?
    var onPin: ((NSImage, NSRect) -> Void)?
    var onOCR: ((CGImage) -> Void)?

    private var canvasView: ScreenshotCanvasView!

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screen: NSScreen, cgImage: CGImage) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = true
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false

        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), cgImage: cgImage, screenFrame: screen.frame)
        canvas.onCancel = { [weak self] in self?.onCancel?() }
        canvas.onCopy = { [weak self] img in self?.onCopy?(img) }
        canvas.onSave = { [weak self] img in self?.onSave?(img) }
        canvas.onPin = { [weak self] img, rect in self?.onPin?(img, rect) }
        canvas.onOCR = { [weak self] cgImg in self?.onOCR?(cgImg) }

        self.canvasView = canvas
        self.contentView = canvas
        makeFirstResponder(canvas)
    }
}

// MARK: - 核心交互画布（全屏浅灰遮罩 + 十字准星 + 8点缩放选框 + 标注绘制 + 底部白色工具栏）
@MainActor
private final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    let cgImage: CGImage
    let screenImage: NSImage
    let screenFrame: NSRect

    var onCancel: (() -> Void)?
    var onCopy: ((NSImage) -> Void)?
    var onSave: ((NSImage) -> Void)?
    var onPin: ((NSImage, NSRect) -> Void)?
    var onOCR: ((CGImage) -> Void)?

    // 选区状态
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
    private var selectedLineWidth: CGFloat = 3.0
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

        // 初始化鼠标位置（转换为 flipped 坐标）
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

    // MARK: - 构建白色底部浮动工具栏（对标参考视频 00:06）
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
        let gap: CGFloat = 4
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

        // 8 个标注工具
        addToolButton(.rect, symbol: "rectangle", tip: "矩形框")
        addToolButton(.ellipse, symbol: "circle", tip: "椭圆")
        addToolButton(.line, symbol: "line.diagonal", tip: "直线")
        addToolButton(.arrow, symbol: "arrow.up.right", tip: "箭头")
        addToolButton(.pen, symbol: "pencil.tip", tip: "画笔")
        addToolButton(.mosaic, symbol: "checkerboard.rectangle", tip: "马赛克")
        addToolButton(.text, symbol: "textformat", tip: "文字标注")
        addToolButton(.number, symbol: "1.circle", tip: "序号标记")

        addSeparator()

        // 实用动作：贴图 / 撤销 / OCR
        addActionButton(symbol: "pin", tip: "贴图（钉在屏幕上）", tint: NSColor(white: 0.22, alpha: 1), action: #selector(pinClicked))
        addActionButton(symbol: "arrow.uturn.backward", tip: "撤销标注 (⌘Z)", tint: NSColor(white: 0.22, alpha: 1), action: #selector(undoClicked))
        addActionButton(symbol: "text.viewfinder", tip: "OCR 识别文字", tint: NSColor(white: 0.22, alpha: 1), action: #selector(ocrClicked))

        addSeparator()

        // 输出结束：取消 / 保存 / 完成复制
        addActionButton(symbol: "xmark", tip: "取消 (Esc)", tint: NSColor(calibratedRed: 0.85, green: 0.22, blue: 0.22, alpha: 1), action: #selector(cancelClicked))
        addActionButton(symbol: "arrow.down.to.line", tip: "保存 PNG 到桌面", tint: NSColor(white: 0.22, alpha: 1), action: #selector(saveClicked))
        addActionButton(symbol: "checkmark", tip: "完成并复制 (Enter)", tint: NSColor(calibratedRed: 0.14, green: 0.68, blue: 0.32, alpha: 1), action: #selector(copyClicked))

        bar.frame = NSRect(x: 0, y: 0, width: x + 4, height: 38)
        addSubview(bar)
        toolbarView = bar
    }

    // MARK: - 颜色与线宽属性子栏（选中标注工具时显示）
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

        // 3 档线宽圆点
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

        // 6 色圆点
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
        let btn = NSButton(frame: .zero)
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

        // 水平居中对齐选区（或右对齐），确保不超出屏幕左右边界
        var barX = selectionRect.midX - barW / 2
        barX = max(12, min(bounds.width - barW - 12, barX))

        // 优先放在选区下方；如果下方空间不够，放到选区上方；都不够则放在选区内部底端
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

    @objc private func pinClicked() {
        commitActiveTextField()
        guard let image = renderSelectionImage() else { return }
        // 把 flipped 选区坐标转回全局屏幕 AppKit 坐标系
        let globalRect = NSRect(
            x: screenFrame.minX + selectionRect.minX,
            y: screenFrame.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )
        onPin?(image, globalRect)
    }

    @objc private func ocrClicked() {
        commitActiveTextField()
        guard let cgImg = renderSelectionCGImage() else { return }
        onOCR?(cgImg)
    }

    // MARK: - 键盘快捷键
    override func keyDown(with event: NSEvent) {
        // Esc 取消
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
        // Enter / Return 完成复制
        if (event.keyCode == 36 || event.keyCode == 76), hasSelection, activeTextField == nil {
            copyClicked()
            return
        }
        // ⌘Z 撤销
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            undoClicked()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - 鼠标交互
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
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt

        // 点击工具栏/子栏区域交由子控件处理
        if !toolbarView.isHidden && toolbarView.frame.contains(pt) { return }
        if !styleBarView.isHidden && styleBarView.frame.contains(pt) { return }

        if activeTextField != nil {
            commitActiveTextField()
            return
        }

        // 双击选区直接完成复制
        if event.clickCount == 2, hasSelection, isSelectionFinalized, selectedTool == nil, selectionRect.contains(pt) {
            copyClicked()
            return
        }

        // 1. 若已选定且选中了标注工具 -> 在选区内绘制标注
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
            if tool == .pen || tool == .mosaic {
                item.points = [pt]
            }
            activeAnnotation = item
            dragMode = .drawing
            needsDisplay = true
            return
        }

        // 2. 若已选定且未选标注工具 -> 检查是否拖 8 个控制点或拖选区移动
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

        // 3. 重新开始拖拽框选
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
            // 同步平移已有标注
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
            if item.tool == .pen || item.tool == .mosaic {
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
        switch dragMode {
        case .creating:
            if selectionRect.width < 6 || selectionRect.height < 6 {
                // 点击未拖动时取消选区，保持等待再次框选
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

        // 1. 全屏冻结底图
        screenImage.draw(in: bounds)

        // 2. 浅灰半透明遮罩（选区内挖空保持原图高亮清晰）
        let maskPath = NSBezierPath(rect: bounds)
        if hasSelection && selectionRect.width > 0 && selectionRect.height > 0 {
            maskPath.appendRect(selectionRect)
            maskPath.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        maskPath.fill()

        // 3. 绘制所有标注（限制在选区内）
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

        // 4. 未完成选区时绘制全屏淡蓝十字辅助线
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

        // 5. 选区蓝色边框 + 8 控制点 + 左上角尺寸胶囊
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

    // MARK: - 绘制单个标注（画布实时预览 & 最终导出复用同一套逻辑）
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
            // 先绘制高清裁剪原图
            let baseImg = NSImage(cgImage: cropped, size: selectionRect.size)
            baseImg.draw(in: NSRect(origin: .zero, size: selectionRect.size))

            // 翻转坐标系以与 isFlipped = true 画布 100% 对齐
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

// MARK: - 置顶贴图悬浮窗（支持拖拽、滚轮缩放、右键菜单、双击/Esc 关闭）
@MainActor
final class PinImageWindow: NSPanel {
    private let image: NSImage
    private let baseSize: NSSize
    private var currentScale: CGFloat = 1.0

    var onCopy: ((NSImage) -> Void)?
    var onSave: ((NSImage) -> Void)?
    var onClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    init(image: NSImage, screenRect: NSRect) {
        self.image = image
        self.baseSize = screenRect.size
        super.init(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false

        let content = PinImageContentView(frame: NSRect(origin: .zero, size: screenRect.size), image: image)
        content.onDoubleClick = { [weak self] in self?.closePin() }
        content.onScrollZoom = { [weak self] delta in self?.zoom(by: delta) }
        content.onCopy = { [weak self] in
            guard let self else { return }
            self.onCopy?(self.image)
        }
        content.onSave = { [weak self] in
            guard let self else { return }
            self.onSave?(self.image)
        }
        content.onClose = { [weak self] in self?.closePin() }

        contentView = content
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            closePin()
            return
        }
        super.keyDown(with: event)
    }

    private func zoom(by deltaY: CGFloat) {
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        let nextScale = max(0.25, min(3.0, currentScale * factor))
        guard abs(nextScale - currentScale) > 0.001 else { return }
        currentScale = nextScale

        let newW = baseSize.width * currentScale
        let newH = baseSize.height * currentScale
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let newFrame = NSRect(x: center.x - newW / 2, y: center.y - newH / 2, width: newW, height: newH)
        setFrame(newFrame, display: true, animate: false)
    }

    func closePin() {
        orderOut(nil)
        onClose?()
    }
}

private final class PinImageContentView: NSView {
    private let imageView: NSImageView
    var onDoubleClick: (() -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?

    init(frame: NSRect, image: NSImage) {
        imageView = NSImageView(frame: frame)
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderWidth = 1.2
        layer?.borderColor = NSColor(calibratedRed: 0.16, green: 0.54, blue: 0.98, alpha: 0.7).cgColor
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollZoom?(event.scrollingDeltaY)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let copyItem = NSMenuItem(title: "复制图片", action: #selector(handleCopy), keyEquivalent: "")
        copyItem.target = self
        let saveItem = NSMenuItem(title: "保存到桌面", action: #selector(handleSave), keyEquivalent: "")
        saveItem.target = self
        let closeItem = NSMenuItem(title: "关闭贴图 (双击)", action: #selector(handleClose), keyEquivalent: "")
        closeItem.target = self
        m.addItem(copyItem)
        m.addItem(saveItem)
        m.addItem(NSMenuItem.separator())
        m.addItem(closeItem)
        return m
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleClose() { onClose?() }
}
