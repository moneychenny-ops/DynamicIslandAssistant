import SwiftUI
import AVFoundation
import ScreenCaptureKit

/// 灵动岛内嵌 QuickRecorder 录屏面板（与原版主面板 100% 功能一致，融入灵动岛暗黑样式）
struct RecorderTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var recorder: QuickRecorderBridge
    var onCollapse: () -> Void

    @QRState private var micList = SCContext.getMicrophone()
    @QRState private var hoveredItem: String? = nil
    @QRState private var showIDevicePopover = false

    @AppStorage("enableAEC") private var enableAEC: Bool = false
    @AppStorage("recordMic") private var recordMic: Bool = false
    @AppStorage("micDevice") private var micDevice: String = "default"

    private let qr = QuickRecorderController.shared

    var body: some View {
        VStack(spacing: 10) {
            if recorder.isRecording {
                recordingBanner
            } else {
                // 7 项原版入口一字排开，完整复刻图 1 功能（融入灵动岛纯黑主题，去除多余的“退出程序”）
                HStack(spacing: 6) {
                    // 1. 录制系统声音 + 底部麦克风勾选与设备选择
                    systemAudioTile

                    tileDivider

                    // 2. 录制全屏画面
                    recorderTile(id: "screen", title: "Screen".local, symbol: "tv.inset.filled") {
                        onCollapse()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            qr.createNewWindow(view: ScreenSelector(), title: "Screen Selector".local)
                        }
                    }

                    tileDivider

                    // 3. 录制屏幕区域
                    recorderTile(id: "area", title: "Screen Area".local, symbol: "viewfinder") {
                        onCollapse()
                        SCContext.updateAvailableContent {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                qr.showAreaSelector(size: NSSize(width: 600, height: 450))
                                var currentDisplay = SCContext.getSCDisplayWithMouse()
                                mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .rightMouseDown, .leftMouseDown, .otherMouseDown]) { _ in
                                    let display = SCContext.getSCDisplayWithMouse()
                                    if display != currentDisplay {
                                        currentDisplay = display
                                        closeAllWindow()
                                        qr.showAreaSelector(size: NSSize(width: 600, height: 450))
                                    }
                                }
                            }
                        }
                    }

                    tileDivider

                    // 4. 录制应用程序
                    recorderTile(id: "app", title: "Application".local, symbol: "app", badgeText: "App") {
                        onCollapse()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            qr.createNewWindow(view: AppSelector(), title: "App Selector".local)
                        }
                    }

                    tileDivider

                    // 5. 录制窗口内容
                    recorderTile(id: "window", title: "Window".local, symbol: "macwindow") {
                        onCollapse()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            qr.createNewWindow(view: WinSelector(), title: "Window Selector".local)
                        }
                    }

                    tileDivider

                    // 6. 录制移动设备（原版 popover 弹出设备列表）
                    recorderTile(id: "idevice", title: "Mobile Device".local, symbol: "apps.iphone") {
                        showIDevicePopover = true
                    }
                    .popover(isPresented: $showIDevicePopover, arrowEdge: .bottom) {
                        iDevicePopoverView(closePopover: {
                            showIDevicePopover = false
                            onCollapse()
                        })
                    }

                    tileDivider

                    // 7. 偏好设置
                    recorderTile(id: "settings", title: "Preferences".local, symbol: "gearshape") {
                        onCollapse()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            qr.openSettingPanel()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            QuickRecorderBridge.shared.bootstrapIfNeeded()
            micList = SCContext.getMicrophone()
            let names = micList.map(\.localizedName)
            if !names.contains(micDevice) { micDevice = "default" }
            if micList.isEmpty { recordMic = false }
        }
    }

    // MARK: - 录制中状态提示条
    private var recordingBanner: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在录制中")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text("可直接使用悬浮控制条暂停/标注，或点击右侧按钮立即停止并保存")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
            }
            Spacer()
            Button {
                SCContext.pauseRecording()
            } label: {
                Label("暂停 / 继续", systemImage: "pause.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                SCContext.stopRecording()
                recorder.syncRecordingState()
            } label: {
                Label("停止录制", systemImage: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.88), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 录制系统声音 + 麦克风选择
    private var systemAudioTile: some View {
        let isHovered = hoveredItem == "audio"
        return VStack(spacing: 6) {
            Button {
                if let display = SCContext.getSCDisplayWithMouse() {
                    onCollapse()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        qr.createCountdownPanel(screen: display) {
                            QuickRecorderController.shared.prepRecord(
                                type: "audio",
                                screens: SCContext.getSCDisplayWithMouse(),
                                windows: nil,
                                applications: nil
                            )
                        }
                    }
                }
            } label: {
                VStack(spacing: 6) {
                    Text("System Audio".local)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.85))
                        .lineLimit(1)
                    Image(systemName: "waveform")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.9))
                        .frame(height: 36)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 底部麦克风开关 + 设备下拉框（100% 复刻原版）
            HStack(spacing: 3) {
                Button {
                    recordMic.toggle()
                } label: {
                    Image(systemName: recordMic ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(recordMic ? Color(red: 0.35, green: 0.72, blue: 1.0) : .white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .disabled(micList.isEmpty)
                .onChange(of: recordMic) { _, _ in
                    Task { await SCContext.performMicCheck() }
                }

                if micDevice != "default" && enableAEC && recordMic {
                    Button {
                        let alert = createAlert(
                            title: "Compatibility Warning".local,
                            message: "The \"Acoustic Echo Cancellation\" is enabled, but it won't work on now.\n\nIf you need to use a specific input with AEC, set it to \"Default\" and select the device you want in System Preferences.\n\nOr you can start recording without AEC.".local,
                            button1: "OK".local,
                            button2: "System Preferences".local
                        )
                        if alert.runModal() == .alertSecondButtonReturn {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.sound?input")!)
                        }
                    } label: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.yellow)
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(recordMic ? .white.opacity(0.9) : .white.opacity(0.4))
                }

                Menu {
                    Button("Default".local) { micDevice = "default" }
                    ForEach(micList, id: \.uniqueID) { device in
                        Button(device.localizedName) { micDevice = device.localizedName }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(micDevice == "default" ? "Default".local : micDevice)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8))
                    }
                    .foregroundStyle(recordMic ? .white.opacity(0.85) : .white.opacity(0.4))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(recordMic ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .disabled(!recordMic)
                .frame(maxWidth: 68)
            }
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .onHover { hovering in
            hoveredItem = hovering ? "audio" : (hoveredItem == "audio" ? nil : hoveredItem)
        }
    }

    // MARK: - 通用录屏入口磁贴
    private func recorderTile(
        id: String,
        title: String,
        symbol: String,
        badgeText: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredItem == id
        return Button(action: action) {
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.85))
                    .lineLimit(1)

                ZStack {
                    Image(systemName: symbol)
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.9))
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.9))
                    }
                }
                .frame(height: 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .background(
                isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItem = hovering ? id : (hoveredItem == id ? nil : hoveredItem)
        }
    }

    private var tileDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1, height: 72)
    }
}
