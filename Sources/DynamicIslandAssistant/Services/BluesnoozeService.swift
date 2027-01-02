import Foundation
import AppKit
import CoreBluetooth
import Darwin

/// 严格按用户提供的 Bluesnooze 源码逻辑融合到灵动岛（去掉独立 LaunchAgent 与菜单栏图标，改由灵动岛顶栏按钮开关）
@MainActor
final class BluesnoozeService: NSObject, ObservableObject {
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: enabledKey)
        }
    }

    var onStatusToast: ((String) -> Void)?

    private let enabledKey = "com.chenny.dynamic-island-assistant.bluesnooze.enabled"
    private var centralManager: CBCentralManager?

    // 调用系统 IOBluetooth 私有 C 接口，与原版 Bluesnooze 保持一致
    private typealias GetPowerStateFunc = @convention(c) () -> Int32
    private typealias SetPowerStateFunc = @convention(c) (Int32) -> Void

    private static let ioBluetoothHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_NOW)
    }()

    private static let getPowerStateFn: GetPowerStateFunc? = {
        guard let handle = ioBluetoothHandle,
              let sym = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetPowerStateFunc.self)
    }()

    private static let setPowerStateFn: SetPowerStateFunc? = {
        guard let handle = ioBluetoothHandle,
              let sym = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") else {
            return nil
        }
        return unsafeBitCast(sym, to: SetPowerStateFunc.self)
    }()

    // 通过系统 MediaRemote 私有框架发送纯暂停指令 (kMRPause = 1)，幂等且不会误唤醒已暂停的媒体
    private static let mediaRemotePauseFunc: (@convention(c) (UInt32, CFDictionary?) -> Bool)? = {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_NOW),
              let sym = dlsym(handle, "MRMediaRemoteSendCommand") else {
            return nil
        }
        return unsafeBitCast(sym, to: (@convention(c) (UInt32, CFDictionary?) -> Bool).self)
    }()

    override init() {
        if UserDefaults.standard.object(forKey: enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
        }
        super.init()
        logMessage("Launched. enabled=\(isEnabled), BT power state = \(getBluetoothPowerState()), auth = \(CBManager.authorization.rawValue)")
        // 触发 macOS 蓝牙隐私权限授权（若尚未授权，系统会弹出授权提示）
        if isEnabled {
            ensureBluetoothPermission()
        }
        setupSleepWakeNotifications()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func toggle() {
        isEnabled.toggle()
        if isEnabled {
            ensureBluetoothPermission()
            onStatusToast?("已开启 Bluesnooze（休眠/锁屏自动暂停并关蓝牙）")
        } else {
            onStatusToast?("已关闭 Bluesnooze")
        }
        logMessage("Toggled enabled=\(isEnabled), BT power state = \(getBluetoothPowerState()), auth = \(CBManager.authorization.rawValue)")
    }

    private func ensureBluetoothPermission() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    private func getBluetoothPowerState() -> Int32 {
        Self.getPowerStateFn?() ?? -1
    }

    private func setBluetoothPowerState(_ state: Int32) {
        Self.setPowerStateFn?(state)
    }

    @discardableResult
    private func pauseMediaPlayback() -> Bool {
        guard let sendCommand = Self.mediaRemotePauseFunc else { return false }
        return sendCommand(1, nil) // kMRPause = 1
    }

    private func setupSleepWakeNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        let offNotifications: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.willPowerOffNotification,
        ]
        for name in offNotifications {
            center.addObserver(
                self,
                selector: #selector(onSleep(_:)),
                name: name,
                object: nil
            )
        }

        let onNotifications: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
        ]
        for name in onNotifications {
            center.addObserver(
                self,
                selector: #selector(onWake(_:)),
                name: name,
                object: nil
            )
        }

        // 监听锁屏/解锁分布式通知，确保合盖锁屏瞬间也能立即触发
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self,
            selector: #selector(onSleep(_:)),
            name: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        dnc.addObserver(
            self,
            selector: #selector(onWake(_:)),
            name: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    @objc private func onSleep(_ notification: Notification) {
        guard isEnabled else { return }
        let paused = pauseMediaPlayback()
        let before = getBluetoothPowerState()
        setBluetoothPowerState(0)
        let after = getBluetoothPowerState()
        logMessage("OFF triggered by \(notification.name.rawValue) (mediaPaused: \(paused), BT: \(before) -> \(after))")
    }

    @objc private func onWake(_ notification: Notification) {
        guard isEnabled else { return }
        let before = getBluetoothPowerState()
        setBluetoothPowerState(1)
        let after = getBluetoothPowerState()
        logMessage("ON triggered by \(notification.name.rawValue) (BT: \(before) -> \(after))")
    }

    private func logMessage(_ message: String) {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/dynamic-island-bluesnooze.log")
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logURL.path),
               let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: logURL, options: .atomic)
            }
        }
    }
}

extension BluesnoozeService: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state.rawValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.logMessage("CBCentralManager state = \(state), auth = \(CBManager.authorization.rawValue), BT power state = \(self.getBluetoothPowerState())")
        }
    }
}
