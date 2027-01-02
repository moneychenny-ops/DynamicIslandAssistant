import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// 灵动岛尺寸常量（自动读取 MacBook 真实硬件刘海宽高，零误差贴合）
enum NotchMetrics {
    static let topBarHeight: CGFloat = 38
    static let shoulderRadius: CGFloat = 16
    /// 底部预留空间（容纳右下角悬浮锁定按钮与外部悬浮 Toast 气泡）
    static let bottomOverlayAllowance: CGFloat = 54
    static let expandedWidth: CGFloat = 780

    /// 动态读取当前主屏真实硬件刘海宽度（无刘海屏回退 180pt）
    @MainActor
    static func hardwareNotchWidth(for screen: NSScreen?) -> CGFloat {
        guard let screen,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else {
            return 180
        }
        let notchW = screen.frame.width - left.width - right.width
        return notchW > 40 ? notchW : 180
    }

    /// 动态读取当前主屏真实硬件刘海高度（无刘海屏回退 30pt）
    @MainActor
    static func hardwareNotchHeight(for screen: NSScreen?) -> CGFloat {
        guard let screen else { return 30 }
        let inset = screen.safeAreaInsets.top
        if inset > 0 { return inset }
        let menuBarH = screen.frame.maxY - screen.visibleFrame.maxY
        return menuBarH > 0 ? min(menuBarH, 32) : 30
    }

    @MainActor
    static var hardwareNotchSafeWidth: CGFloat {
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main ?? NSScreen.screens.first
        return max(hardwareNotchWidth(for: screen) + 12, 200)
    }

    @MainActor
    static func collapsedWidth(hasSideIndicators: Bool, screen: NSScreen?) -> CGFloat {
        let base = hardwareNotchWidth(for: screen)
        return hasSideIndicators ? (base + 84) : base
    }

    @MainActor
    static func collapsedHeight(screen: NSScreen?) -> CGFloat {
        hardwareNotchHeight(for: screen)
    }
}

/// 顶层无边框悬浮窗（浮在菜单栏之上，支持文本输入且不抢占无关窗口）
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
    }
}

/// 应用主代理：管理菜单栏图标、灵动岛悬浮窗、独立设置窗口与鼠标悬停/拖拽唤醒
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState()
    private let screenshotService = ScreenshotService()
    private var panel: NotchPanel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var fileDragWakeTimer: Timer?
    private var lastIdleDragPasteboardCount: Int = NSPasteboard(name: .drag).changeCount
    private var dragStartMouseLocation: NSPoint? = nil
    private var collapseWorkItem: DispatchWorkItem?
    private var resizeWorkItem: DispatchWorkItem?
    private var lastExpandTime: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupNotchPanel()
        setupMouseMonitors()
        setupFileDragWakeMonitor()
        setupKeyMonitor()
        setupScreenshotHotKey()
        QuickRecorderBridge.shared.bootstrapIfNeeded()

        // 监听标签页切换：变高时立刻扩画布，变矮时等弹簧动画结束后再收画布，保证全程丝滑不裁切
        appState.$selectedTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTab in
                guard let self, self.appState.isExpanded, let panel = self.panel else { return }
                let targetFrame = self.frameForState(expanded: true, tab: newTab)
                self.resizeWorkItem?.cancel()
                if targetFrame.height >= panel.frame.height {
                    panel.setFrame(targetFrame, display: true, animate: false)
                } else {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.appState.isExpanded else { return }
                        self.panel?.setFrame(self.frameForState(expanded: true, tab: self.appState.selectedTab), display: true, animate: false)
                    }
                    self.resizeWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: work)
                }
            }
            .store(in: &cancellables)

        // 监听无痕模式/播放/番茄钟变化，在收起态时自动同步贴合刘海尺寸
        Publishers.CombineLatest3(
            appState.$stealthCollapsedMode,
            appState.mediaService.$nowPlaying,
            appState.pomodoroService.$isRunning
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in
            guard let self, !self.appState.isExpanded else { return }
            self.panel?.setFrame(self.frameForState(expanded: false), display: true, animate: false)
        }
        .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        // 启动后延迟 0.15s 做一次完整液态展开，方便直接看到动画效果
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.expandIsland()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        fileDragWakeTimer?.invalidate()
        screenshotService.unregisterHotKey()
        appState.cameraService.stop()
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
    }

    // MARK: - 主菜单（支持 ⌘Q 完全退出与输入框标准编辑快捷键）
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "偏好设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(closeSettingsAction), keyEquivalent: "w")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出灵动岛助手", action: #selector(quitAction), keyEquivalent: "q")
        appMenu.items.forEach { $0.target = self }
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupKeyMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command, key == "q" {
                NSApp.terminate(nil)
                return nil
            }
            if flags == .command, key == "w" {
                if let win = self?.settingsWindow, win.isKeyWindow || win.isVisible {
                    win.close()
                    return nil
                }
            }
            return event
        }
    }

    // MARK: - 菜单栏图标
    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "灵动岛助手")
            button.toolTip = "灵动岛助手"
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "展开 / 收起灵动岛", action: #selector(toggleIslandAction), keyEquivalent: "i")
        menu.addItem(withTitle: "锁定 / 解锁展开", action: #selector(togglePinAction), keyEquivalent: "p")
        menu.addItem(withTitle: "偏好设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出灵动岛助手", action: #selector(quitAction), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
    }

    // MARK: - 创建灵动岛悬浮窗
    private func setupNotchPanel() {
        let initialFrame = frameForState(expanded: false)
        let notchPanel = NotchPanel(contentRect: initialFrame)

        let rootView = NotchContainerView(
            appState: appState,
            media: appState.mediaService,
            pomodoro: appState.pomodoroService,
            clipboard: appState.clipboardService,
            weather: appState.weatherService,
            camera: appState.cameraService,
            launcher: appState.launcherService,
            audio: appState.audioService,
            localSend: appState.localSendService,
            bluesnooze: appState.bluesnoozeService,
            recorder: QuickRecorderBridge.shared,
            onCollapse: { [weak self] in self?.collapseIsland(force: true) },
            onExpand: { [weak self] in self?.expandIsland() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onStartScreenshot: { [weak self] in self?.triggerScreenshot(fromTopBar: true) },
            onToggleRecorder: { [weak self] in
                self?.collapseIsland(force: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    QuickRecorderBridge.shared.handleTopBarTap()
                }
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: initialFrame.size)
        hosting.autoresizingMask = [.width, .height]
        notchPanel.contentView = hosting
        notchPanel.orderFrontRegardless()

        panel = notchPanel
    }

    // MARK: - 独立原生设置窗口（对标参考视频 00:53）
    func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 430),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "灵动岛助手 · 偏好设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: SettingsWindowView(appState: appState, weather: appState.weatherService)
        )
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }

    // MARK: - 鼠标悬停唤醒 + 点击外部空白处收起
    private func setupMouseMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleMouseEvent(event)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handleMouseEvent(event)
            }
            return event
        }
    }

    /// 监听跨应用拖拽文件（Finder / 桌面拖文件移向刘海区）：自动弹开「文件暂存 + LocalSend」页面，松手前不收起
    private func setupFileDragWakeMonitor() {
        lastIdleDragPasteboardCount = NSPasteboard(name: .drag).changeCount
        fileDragWakeTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkExternalFileDragNearNotch()
            }
        }
    }

    private func checkExternalFileDragNearNotch() {
        guard !screenshotService.isCapturing else { return }
        let dragPB = NSPasteboard(name: .drag)

        // 未按下鼠标左键时刷新基线计数与起点，零开销返回
        guard (NSEvent.pressedMouseButtons & 1) != 0 else {
            lastIdleDragPasteboardCount = dragPB.changeCount
            dragStartMouseLocation = nil
            return
        }

        let mouse = NSEvent.mouseLocation
        if dragStartMouseLocation == nil {
            dragStartMouseLocation = mouse
        }

        guard let screen = targetScreen() else { return }
        let startPt = dragStartMouseLocation ?? mouse
        let movedDist = hypot(mouse.x - startPt.x, mouse.y - startPt.y)
        let startedBelowMenuBar = startPt.y < (screen.frame.maxY - 56)
        let pasteboardChanged = dragPB.changeCount != lastIdleDragPasteboardCount

        // 只要系统拖拽粘贴板变化，或从菜单栏下方按住左键拖拽超过 20pt，即判定正在拖拽文件/内容
        guard pasteboardChanged || (startedBelowMenuBar && movedDist >= 20) else {
            return
        }

        // 正在拖拽文件期间绝不自动收起灵动岛，方便从容拖向右侧设备名字
        collapseWorkItem?.cancel()

        if !appState.isExpanded {
            let wakeWidth: CGFloat = 360
            let wakeHeight: CGFloat = 56
            let wakeRect = NSRect(
                x: screen.frame.midX - wakeWidth / 2,
                y: screen.frame.maxY - wakeHeight,
                width: wakeWidth,
                height: wakeHeight + 24
            )
            if wakeRect.contains(mouse) && !isMissionControlActive(on: screen) {
                appState.selectedTab = .shelf
                expandIsland(forFileDrag: true)
            }
        } else {
            // 若灵动岛已展开但在其他标签页，拖着文件移入灵动岛时自动切到传文件界面
            let visibleHeight = appState.selectedTab.expandedHeight + 18
            let visibleWidth = NotchMetrics.expandedWidth + NotchMetrics.shoulderRadius * 2 + 24
            let activeRect = NSRect(
                x: screen.frame.midX - visibleWidth / 2,
                y: screen.frame.maxY - visibleHeight,
                width: visibleWidth,
                height: visibleHeight + 20
            )
            if activeRect.contains(mouse) && appState.selectedTab != .shelf {
                appState.selectedTab = .shelf
            }
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        if screenshotService.isCapturing { return }
        guard let screen = targetScreen() else { return }
        let mouse = NSEvent.mouseLocation

        if appState.isExpanded {
            let visibleHeight = appState.selectedTab.expandedHeight + 18
            let visibleWidth = NotchMetrics.expandedWidth + NotchMetrics.shoulderRadius * 2 + 24
            // 上边缘向上多扩 20pt，确保鼠标贴紧屏幕最顶边（y == maxY）时仍判定在热区内
            let activeRect = NSRect(
                x: screen.frame.midX - visibleWidth / 2,
                y: screen.frame.maxY - visibleHeight,
                width: visibleWidth,
                height: visibleHeight + 20
            )

            // 点击外部空白处：立即收起（锁定状态除外）
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if !appState.isPinned && !activeRect.contains(mouse) {
                    collapseIsland(force: false)
                }
                return
            }

            // 鼠标移动：在灵动岛内或正在按住鼠标拖拽文件时取消收起计时；离开灵动岛 0.2 秒后自动平滑收起
            if activeRect.contains(mouse) || NSEvent.pressedMouseButtons != 0 {
                collapseWorkItem?.cancel()
            } else if Date().timeIntervalSince(lastExpandTime) > 0.35 && !appState.isPinned && !isEditingText() && !hasActivePopupMenu() {
                scheduleCollapse(after: 0.2)
            }
            return
        }

        // 收起态：鼠标移入顶部刘海区域或拖文件靠近顶部自动唤醒（上边缘多扩 20pt 覆盖最顶边）
        guard event.type == .mouseMoved || event.type == .leftMouseDragged else { return }
        let hasIndicators = !appState.stealthCollapsedMode || appState.mediaService.nowPlaying.isPlaying || appState.pomodoroService.isRunning
        let triggerWidth = NotchMetrics.collapsedWidth(hasSideIndicators: hasIndicators, screen: screen) + 12
        let triggerHeight = NotchMetrics.collapsedHeight(screen: screen) + 4
        let triggerRect = NSRect(
            x: screen.frame.midX - triggerWidth / 2,
            y: screen.frame.maxY - triggerHeight,
            width: triggerWidth,
            height: triggerHeight + 20
        )

        if triggerRect.contains(mouse) {
            // 四指上推进入 Mission Control（调度中心）切换桌面/窗口时，移到刘海区不激活展开
            if isMissionControlActive(on: screen) { return }
            if event.type == .leftMouseDragged {
                appState.selectedTab = .shelf
            }
            expandIsland()
        }
    }

    private func isEditingText() -> Bool {
        guard let panel, panel.isKeyWindow else { return false }
        return panel.firstResponder is NSTextView
    }

    private func hasActivePopupMenu() -> Bool {
        // 若当前有下拉菜单（歌单/输出设备）弹出，暂不自动收起
        NSApp.windows.contains { $0.className.contains("Menu") && $0.isVisible }
    }

    /// 检测当前是否处于 macOS 调度中心（Mission Control / 四指上推切换窗口与桌面状态）
    private func isMissionControlActive(on screen: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        var dockWindowCount = 0
        for info in list {
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let name = info[kCGWindowName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            // 1. 任意进程出现 Mission Control / Exposé / 调度中心窗口
            if name.localizedCaseInsensitiveContains("Mission Control")
                || name.localizedCaseInsensitiveContains("Exposé")
                || name.contains("调度中心") {
                return true
            }

            let boundsDict = info[kCGWindowBounds as String] as? [String: Any]
            let w = (boundsDict?["Width"] as? CGFloat) ?? CGFloat((boundsDict?["Width"] as? Double) ?? 0)
            let h = (boundsDict?["Height"] as? CGFloat) ?? CGFloat((boundsDict?["Height"] as? Double) ?? 0)

            // 2. Dock / 程序坞进程：正常桌面仅存在单个 layer==20 && name=="Dock" 的常驻层；
            //    进入调度中心时会出现非 layer==20 的覆盖层或新增桌面空间栏/缩略图窗口
            if owner == "Dock" || owner == "程序坞" {
                dockWindowCount += 1
                if dockWindowCount >= 2 {
                    return true
                }
                if layer != 20 && w >= 100 && h >= 40 {
                    return true
                }
                if name != "Dock" && !name.isEmpty {
                    return true
                }
            }

            // 3. WindowManager 进程：正常桌面仅有 layer < 0 的 Wallpaper；
            //    若出现 layer >= 0 的大面积覆盖窗或顶部空间条，即处于调度中心/台前调度覆盖状态
            if owner == "WindowManager" && layer >= 0 && w >= 300 && h >= 60 {
                return true
            }
        }
        return false
    }

    private func scheduleCollapse(after delay: TimeInterval) {
        collapseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.collapseIsland(force: false)
        }
        collapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func expandIsland(forFileDrag: Bool = false) {
        collapseWorkItem?.cancel()
        resizeWorkItem?.cancel()
        lastExpandTime = Date()
        guard let panel else { return }

        // 先把画布展开到位；文件拖拽唤起时不抢占 Finder 前台焦点，防止打断系统拖拽会话
        let targetFrame = frameForState(expanded: true)
        panel.setFrame(targetFrame, display: true, animate: false)
        if forFileDrag {
            panel.orderFrontRegardless()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                self.appState.isExpanded = true
            }
        }
    }

    func collapseIsland(force: Bool) {
        collapseWorkItem?.cancel()
        resizeWorkItem?.cancel()
        if !force && appState.isPinned { return }
        guard panel != nil else { return }

        if appState.cameraService.isRunning {
            appState.cameraService.stop()
        }

        // 先执行柔和无抖动的液态收缩动画，彻底收稳后再静默缩小窗口热区
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
            appState.isExpanded = false
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.appState.isExpanded else { return }
            self.panel?.setFrame(self.frameForState(expanded: false), display: true, animate: false)
        }
        resizeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
    }

    private func targetScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func frameForState(expanded: Bool, tab: IslandTab? = nil) -> NSRect {
        guard let screen = targetScreen() else {
            return NSRect(x: 0, y: 0, width: 200, height: 32)
        }
        let activeTab = tab ?? appState.selectedTab
        if expanded {
            let width = NotchMetrics.expandedWidth + NotchMetrics.shoulderRadius * 2 + 28
            let height = activeTab.expandedHeight + NotchMetrics.bottomOverlayAllowance
            let x = screen.frame.midX - width / 2
            let y = screen.frame.maxY - height
            return NSRect(x: x, y: y, width: width, height: height)
        } else {
            let hasIndicators = !appState.stealthCollapsedMode || appState.mediaService.nowPlaying.isPlaying || appState.pomodoroService.isRunning
            let bodyW = NotchMetrics.collapsedWidth(hasSideIndicators: hasIndicators, screen: screen)
            let width = hasIndicators ? (bodyW + NotchMetrics.shoulderRadius * 2) : bodyW
            let height = NotchMetrics.collapsedHeight(screen: screen)
            let x = screen.frame.midX - width / 2
            let y = screen.frame.maxY - height
            return NSRect(x: x, y: y, width: width, height: height)
        }
    }

    @objc private func screenParametersDidChange() {
        panel?.setFrame(frameForState(expanded: appState.isExpanded), display: true, animate: false)
    }

    @objc private func toggleIslandAction() {
        if appState.isExpanded {
            collapseIsland(force: true)
        } else {
            expandIsland()
        }
    }

    @objc private func togglePinAction() {
        appState.isPinned.toggle()
        if appState.isPinned && !appState.isExpanded {
            expandIsland()
        }
    }

    @objc private func openSettingsAction() {
        openSettingsWindow()
    }

    @objc private func closeSettingsAction() {
        settingsWindow?.close()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    // MARK: - 区域截图入口与全局热键 (Option + A)
    private func setupScreenshotHotKey() {
        screenshotService.onHotKeyTriggered = { [weak self] in
            // 快捷键 Option+A：所见即所得，保留当前屏幕所有内容（含展开中的灵动岛）
            self?.triggerScreenshot(fromTopBar: false)
        }
        screenshotService.onCaptureStateChanged = { [weak self] capturing in
            // 截图遮罩期间临时让灵动岛窗口透传鼠标事件，确保从顶部灵动岛区域也能直接按下拖框
            self?.panel?.ignoresMouseEvents = capturing
        }
        screenshotService.registerHotKey()
    }

    func triggerScreenshot(fromTopBar: Bool) {
        if fromTopBar && appState.isExpanded {
            // 点击顶栏剪刀图标时，先自动收起灵动岛再抓屏，避免挡住桌面
            collapseIsland(force: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
                self?.screenshotService.startCapture(includeSelfWindows: false)
            }
        } else {
            screenshotService.startCapture(includeSelfWindows: !fromTopBar)
        }
    }
}
