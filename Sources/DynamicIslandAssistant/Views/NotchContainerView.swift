import SwiftUI
import UniformTypeIdentifiers

/// 灵动岛主容器视图（纯黑液态刘海轮廓，丝滑弹簧形变 + 外部悬浮提示气泡）
struct NotchContainerView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var media: MediaService
    @ObservedObject var pomodoro: PomodoroService
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var weather: WeatherService
    @ObservedObject var camera: CameraService
    @ObservedObject var launcher: AppLauncherService
    @ObservedObject var audio: AudioService
    @ObservedObject var localSend: LocalSendService
    @ObservedObject var bluesnooze: BluesnoozeService
    @ObservedObject var recorder: QuickRecorderBridge

    var onCollapse: () -> Void
    var onExpand: () -> Void
    var onOpenSettings: () -> Void
    var onStartScreenshot: () -> Void
    var onToggleRecorder: () -> Void

    private var mainScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    private var hasCollapsedSideIndicators: Bool {
        !appState.stealthCollapsedMode || media.nowPlaying.isPlaying
    }

    private var bodyWidth: CGFloat {
        appState.isExpanded
            ? NotchMetrics.expandedWidth
            : NotchMetrics.collapsedWidth(hasSideIndicators: hasCollapsedSideIndicators, screen: mainScreen)
    }

    private var bodyHeight: CGFloat {
        appState.isExpanded
            ? appState.selectedTab.expandedHeight
            : NotchMetrics.collapsedHeight(screen: mainScreen)
    }

    private var activeShoulderRadius: CGFloat {
        (appState.isExpanded || hasCollapsedSideIndicators) ? NotchMetrics.shoulderRadius : 0
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    if appState.isExpanded {
                        expandedContent
                            .frame(width: NotchMetrics.expandedWidth, height: appState.selectedTab.expandedHeight, alignment: .top)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                    } else {
                        collapsedContent
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, activeShoulderRadius)
                .frame(
                    width: bodyWidth + activeShoulderRadius * 2,
                    height: bodyHeight,
                    alignment: .top
                )
                .clipped()
                .background(Color.black)
                .clipShape(
                    LiquidNotchShape(
                        shoulderRadius: activeShoulderRadius,
                        bottomRadius: appState.isExpanded ? 26 : 10
                    )
                )
                .overlay(
                    // 收起态不画描边，与硬件刘海 100% 无痕融合；仅在拖拽文件悬停时亮起橙色引导边
                    LiquidNotchShape(
                        shoulderRadius: activeShoulderRadius,
                        bottomRadius: appState.isExpanded ? 26 : 10
                    )
                    .stroke(
                        appState.isDraggingOver
                            ? Color.orange.opacity(0.95)
                            : (appState.isExpanded ? Color.white.opacity(0.08) : Color.clear),
                        lineWidth: appState.isDraggingOver ? 2 : 0.8
                    )
                )
                .shadow(
                    color: Color.black.opacity(appState.isExpanded ? 0.52 : 0),
                    radius: appState.isExpanded ? 18 : 0,
                    y: appState.isExpanded ? 6 : 0
                )
                .animation(.spring(response: 0.34, dampingFraction: 0.88), value: appState.isExpanded)
                .animation(.spring(response: 0.34, dampingFraction: 0.86), value: appState.selectedTab)

                // 右下角悬浮锁定按钮（对标参考图 1~4）
                if appState.isExpanded {
                    Button {
                        appState.isPinned.toggle()
                        appState.showToast(appState.isPinned ? "已锁定展开状态" : "已解锁，点击外部空白处自动收起")
                    } label: {
                        Image(systemName: appState.isPinned ? "lock.fill" : "lock.open.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(appState.isPinned ? .orange : .white.opacity(0.88))
                            .frame(width: 30, height: 30)
                            .background(Color(white: 0.24), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                            .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .offset(x: -10, y: 10)
                    .help(appState.isPinned ? "解锁自动收起" : "锁定展开")
                }
            }
            // 外部底部悬浮提示气泡（对标参考视频 00:03 / 00:15，绝不挤压灵动岛内部布局）
            .overlay(alignment: .bottom) {
                if appState.isExpanded, let toast = appState.bannerToast {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text(toast)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(white: 0.18).opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                    .offset(y: 40)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }

    // MARK: - 收起态（严格按硬件刘海像素尺寸贴合，零重叠）
    private var collapsedContent: some View {
        let notchW = NotchMetrics.hardwareNotchWidth(for: mainScreen)
        let notchH = NotchMetrics.collapsedHeight(screen: mainScreen)

        return HStack(spacing: 0) {
            if hasCollapsedSideIndicators {
                // 左侧微耳翼：播放音乐时显示实时圆角小专辑封面，否则显示天气图标
                HStack(spacing: 4) {
                    if media.nowPlaying.isPlaying {
                        if let art = media.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        } else {
                            Image(systemName: "music.note")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.pink)
                        }
                    } else if let w = weather.weather, !appState.stealthCollapsedMode {
                        Image(systemName: w.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.pink.opacity(0.9))
                    }
                }
                .frame(width: 34, alignment: .center)
                .padding(.leading, 8)

                // 精确留空给硬件刘海
                Spacer(minLength: notchW)

                // 右侧微耳翼：播放音乐时显示动态音律条，否则显示时间
                Group {
                    if media.nowPlaying.isPlaying {
                        MusicBarsView(isAnimating: true)
                            .frame(width: 14, height: 12)
                    } else if !appState.stealthCollapsedMode {
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            Text(context.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                    }
                }
                .frame(width: 36, alignment: .center)
                .padding(.trailing, 6)
            }
        }
        .frame(width: bodyWidth, height: notchH)
        .contentShape(Rectangle())
        .onTapGesture {
            onExpand()
        }
        .onDrop(of: [.fileURL], isTargeted: $appState.isDraggingOver) { providers in
            handleFileDrop(providers: providers)
        }
        .onChange(of: appState.isDraggingOver) { _, dragging in
            if dragging && !appState.isExpanded {
                appState.selectedTab = .shelf
                onExpand()
            }
        }
    }

    // MARK: - 展开态（顶栏严格左/中空/右，绝不被 Mac 刘海遮挡）
    private var expandedContent: some View {
        VStack(spacing: 8) {
            topNavigationBar
                .frame(height: NotchMetrics.topBarHeight)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            Group {
                switch appState.selectedTab {
                case .dashboard:
                    DashboardTabView(appState: appState, media: media, pomodoro: pomodoro, clipboard: clipboard, weather: weather, audio: audio)
                case .launcher:
                    LauncherTabView(launcher: launcher, onLaunched: { onCollapse() })
                case .shelf:
                    ShelfClipboardTabView(appState: appState, clipboard: clipboard, localSend: localSend)
                case .tasks:
                    TodoNoteTabView(appState: appState)
                case .audio:
                    AudioTabView(appState: appState, media: media, audio: audio)
                case .recorder:
                    RecorderTabView(appState: appState, recorder: recorder, onCollapse: onCollapse)
                case .tools:
                    ToolsTabView(appState: appState, weather: weather, camera: camera)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
    }

    // MARK: - 顶栏（严格避开硬件刘海：左侧导航 + 中间留空210pt + 右侧专注胶囊/镜子/设置）
    private var topNavigationBar: some View {
        HStack(spacing: 0) {
            // 刘海左侧导航组（放大点击热区 + 鼠标悬停浅灰点亮）
            HStack(spacing: 4) {
                let homeSelected = appState.selectedTab == .dashboard
                let homeHovered = appState.hoveredTopItem == "home"
                Button {
                    appState.selectedTab = .dashboard
                } label: {
                    Text("灵动岛助手")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(homeSelected ? .white : (homeHovered ? .white.opacity(0.92) : .white.opacity(0.65)))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            homeSelected
                                ? Color.white.opacity(0.2)
                                : (homeHovered ? Color.white.opacity(0.12) : Color.clear),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                        .animation(.easeInOut(duration: 0.14), value: homeHovered)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    appState.hoveredTopItem = hovering ? "home" : (appState.hoveredTopItem == "home" ? nil : appState.hoveredTopItem)
                }

                topIconButton(tab: .launcher, symbol: "square.grid.3x3.fill", tip: "应用启动台")
                topIconButton(tab: .shelf, symbol: "folder.fill", tip: "文件暂存箱")
                topIconButton(tab: .tasks, symbol: "checklist", tip: "待办与速记")
                topIconButton(tab: .audio, symbol: "speaker.wave.2.fill", tip: "音频与设备切换")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 中间硬件刘海安全避让区（210pt 绝不放置任何控件）
            Color.clear
                .frame(width: NotchMetrics.hardwareNotchSafeWidth)

            // 刘海右侧快捷工具与设置组（红框位置紧贴刘海右侧放截图入口）
            HStack(spacing: 8) {
                let shotHovered = appState.hoveredTopItem == "screenshot"
                Button {
                    onStartScreenshot()
                } label: {
                    Image(systemName: "scissors")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(shotHovered ? .white : .white.opacity(0.65))
                        .frame(width: 34, height: 32)
                        .background(
                            shotHovered ? Color.white.opacity(0.14) : Color.clear,
                            in: Circle()
                        )
                        .contentShape(Circle())
                        .animation(.easeInOut(duration: 0.14), value: shotHovered)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    appState.hoveredTopItem = hovering ? "screenshot" : (appState.hoveredTopItem == "screenshot" ? nil : appState.hoveredTopItem)
                }
                .help("区域截图 (⌥A)")

                // 休眠自动关蓝牙（Bluesnooze 原生融合）
                let snoozeHovered = appState.hoveredTopItem == "bluesnooze"
                Button {
                    bluesnooze.toggle()
                } label: {
                    Image(systemName: bluesnooze.isEnabled ? "moon.zzz.fill" : "moon.zzz")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            bluesnooze.isEnabled
                                ? Color(red: 0.38, green: 0.68, blue: 1.0)
                                : (snoozeHovered ? .white : .white.opacity(0.5))
                        )
                        .frame(width: 34, height: 32)
                        .background(
                            snoozeHovered
                                ? Color.white.opacity(0.14)
                                : (bluesnooze.isEnabled ? Color(red: 0.25, green: 0.55, blue: 1.0).opacity(0.18) : Color.clear),
                            in: Circle()
                        )
                        .contentShape(Circle())
                        .animation(.easeInOut(duration: 0.14), value: snoozeHovered)
                        .animation(.easeInOut(duration: 0.16), value: bluesnooze.isEnabled)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    appState.hoveredTopItem = hovering ? "bluesnooze" : (appState.hoveredTopItem == "bluesnooze" ? nil : appState.hoveredTopItem)
                }
                .help(bluesnooze.isEnabled ? "休眠自动关蓝牙：已开启（点击关闭）" : "休眠自动关蓝牙：已关闭（点击开启）")

                // 屏幕录制（QuickRecorder 100% 原生融合：未录制时切到灵动岛内嵌录屏面板，录制中点击直接停止）
                let recSelected = appState.selectedTab == .recorder
                let recHovered = appState.hoveredTopItem == "recorder"
                Button {
                    if recorder.isRecording {
                        onToggleRecorder()
                    } else {
                        appState.selectedTab = .recorder
                    }
                } label: {
                    Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(
                            recorder.isRecording
                                ? Color(red: 0.96, green: 0.28, blue: 0.28)
                                : (recSelected ? .white : (recHovered ? .white : .white.opacity(0.65)))
                        )
                        .frame(width: 34, height: 32)
                        .background(
                            recorder.isRecording
                                ? Color.red.opacity(0.22)
                                : (recSelected ? Color.white.opacity(0.2) : (recHovered ? Color.white.opacity(0.14) : Color.clear)),
                            in: Circle()
                        )
                        .contentShape(Circle())
                        .animation(.easeInOut(duration: 0.14), value: recHovered)
                        .animation(.easeInOut(duration: 0.16), value: recorder.isRecording)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    appState.hoveredTopItem = hovering ? "recorder" : (appState.hoveredTopItem == "recorder" ? nil : appState.hoveredTopItem)
                }
                .help(recorder.isRecording ? "正在录屏（点击停止录制）" : "屏幕录制 (QuickRecorder)")

                Spacer(minLength: 0)

                topIconButton(tab: .tools, symbol: "camera.viewfinder", tip: "前置镜子与快捷工具")

                let settingsHovered = appState.hoveredTopItem == "settings"
                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(settingsHovered ? .white : .white.opacity(0.65))
                        .frame(width: 34, height: 32)
                        .background(
                            settingsHovered ? Color.white.opacity(0.14) : Color.white.opacity(0.06),
                            in: Circle()
                        )
                        .contentShape(Circle())
                        .animation(.easeInOut(duration: 0.14), value: settingsHovered)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    appState.hoveredTopItem = hovering ? "settings" : (appState.hoveredTopItem == "settings" ? nil : appState.hoveredTopItem)
                }
                .help("打开偏好设置窗口")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func topIconButton(tab: IslandTab, symbol: String, tip: String) -> some View {
        let isSelected = appState.selectedTab == tab
        let isHovered = appState.hoveredTopItem == tab.id
        return Button {
            appState.selectedTab = tab
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isSelected ? .white : (isHovered ? .white.opacity(0.92) : .white.opacity(0.58)))
                .frame(width: 34, height: 32)
                .background(
                    isSelected
                        ? Color.white.opacity(0.2)
                        : (isHovered ? Color.white.opacity(0.12) : Color.clear),
                    in: Circle()
                )
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            appState.hoveredTopItem = hovering ? tab.id : (appState.hoveredTopItem == tab.id ? nil : appState.hoveredTopItem)
        }
        .help(tip)
    }

    // MARK: - 拖拽文件处理
    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    }
                    if let url = resolvedURL {
                        Task { @MainActor in
                            appState.addShelfURLs([url])
                            appState.selectedTab = .shelf
                            if !appState.isExpanded {
                                onExpand()
                            }
                        }
                    }
                }
            }
        }
        return matched
    }
}

/// 顶部带液态凹弧耳朵、底部大圆角的经典刘海外轮廓
struct LiquidNotchShape: Shape {
    var shoulderRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shoulderRadius, bottomRadius) }
        set {
            shoulderRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let s = min(shoulderRadius, rect.width / 6, rect.height / 2)
        let b = min(bottomRadius, (rect.width - s * 2) / 2, rect.height - s)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + s, y: rect.minY + s),
            control: CGPoint(x: rect.minX + s, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + s, y: rect.maxY - b))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + s + b, y: rect.maxY),
            control: CGPoint(x: rect.minX + s, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - s - b, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - s, y: rect.maxY - b),
            control: CGPoint(x: rect.maxX - s, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - s, y: rect.minY + s))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - s, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

/// 音乐播放动态音律条
struct MusicBarsView: View {
    var isAnimating: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let tick = Int(context.date.timeIntervalSince1970 * 3)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(LinearGradient(colors: [.pink, .orange], startPoint: .bottom, endPoint: .top))
                        .frame(width: 2.5, height: barHeight(for: index, tick: tick))
                        .animation(.easeInOut(duration: 0.3), value: tick)
                }
            }
        }
    }

    private func barHeight(for index: Int, tick: Int) -> CGFloat {
        guard isAnimating else { return 4 }
        let phase = (tick + index) % 3
        switch phase {
        case 0: return 12
        case 1: return 6
        default: return 10
        }
    }
}
