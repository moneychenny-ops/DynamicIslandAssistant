import Foundation
import CoreAudio

/// 系统音频设备模型
struct AudioDeviceInfo: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let isOutput: Bool
    let isInput: Bool
}

/// 基于 CoreAudio 的原生系统音量与设备管理服务（零延迟，支持列出与切换真实扬声器/耳机）
@MainActor
final class AudioService: ObservableObject {
    @Published var outputDevices: [AudioDeviceInfo] = []
    @Published var inputDevices: [AudioDeviceInfo] = []
    @Published var currentOutputDeviceID: AudioDeviceID = 0
    @Published var currentInputDeviceID: AudioDeviceID = 0
    @Published var outputVolume: Int = 50
    @Published var isMuted: Bool = false

    private var syncTimer: Timer?
    private var lastUserWriteTime: Date = .distantPast

    func startMonitoring() {
        refresh()
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollVolumeOnly()
            }
        }
    }

    func stopMonitoring() {
        syncTimer?.invalidate()
        syncTimer = nil
    }

    /// 轻量轮询当前系统音量与静音状态（用户拖动滑块后 0.4s 内不回写，防止抖动）
    private func pollVolumeOnly() {
        guard Date().timeIntervalSince(lastUserWriteTime) > 0.4 else { return }
        let defaultOut = Self.getDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
        if defaultOut != currentOutputDeviceID {
            refresh()
            return
        }
        if let vol = Self.readVolume(deviceID: defaultOut) {
            let newVol = Int(round(vol * 100))
            if newVol != outputVolume {
                outputVolume = newVol
            }
        }
        let muted = Self.readMute(deviceID: defaultOut)
        if muted != isMuted {
            isMuted = muted
        }
    }

    var currentOutputName: String {
        outputDevices.first(where: { $0.id == currentOutputDeviceID })?.name ?? "系统扬声器"
    }

    var currentInputName: String {
        inputDevices.first(where: { $0.id == currentInputDeviceID })?.name ?? "内置麦克风"
    }

    func refresh() {
        let allDevices = Self.fetchAllDevices()
        outputDevices = allDevices.filter { $0.isOutput }
        inputDevices = allDevices.filter { $0.isInput }
        currentOutputDeviceID = Self.getDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
        currentInputDeviceID = Self.getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)

        if let vol = Self.readVolume(deviceID: currentOutputDeviceID) {
            outputVolume = Int(round(vol * 100))
        }
        isMuted = Self.readMute(deviceID: currentOutputDeviceID)
    }

    func setVolume(_ value: Int) {
        let clamped = min(max(value, 0), 100)
        lastUserWriteTime = Date()
        outputVolume = clamped
        if clamped > 0 && isMuted {
            isMuted = false
            _ = Self.writeMute(deviceID: currentOutputDeviceID, muted: false)
        }
        let scalar = Float32(clamped) / 100.0
        if !Self.writeVolume(deviceID: currentOutputDeviceID, volume: scalar) {
            // 某些蓝牙设备不支持直接写 CoreAudio 标量时，回退到 osascript
            Self.runOsascriptAsync("set volume output volume \(clamped)")
        }
    }

    func toggleMute() {
        lastUserWriteTime = Date()
        isMuted.toggle()
        if !Self.writeMute(deviceID: currentOutputDeviceID, muted: isMuted) {
            Self.runOsascriptAsync("set volume output muted \(isMuted ? "true" : "false")")
        }
    }

    func selectOutputDevice(_ device: AudioDeviceInfo) {
        if Self.setDefaultDevice(deviceID: device.id, selector: kAudioHardwarePropertyDefaultOutputDevice) {
            currentOutputDeviceID = device.id
            if let vol = Self.readVolume(deviceID: device.id) {
                outputVolume = Int(round(vol * 100))
            }
            isMuted = Self.readMute(deviceID: device.id)
        }
    }

    func selectInputDevice(_ device: AudioDeviceInfo) {
        if Self.setDefaultDevice(deviceID: device.id, selector: kAudioHardwarePropertyDefaultInputDevice) {
            currentInputDeviceID = device.id
        }
    }

    // MARK: - CoreAudio 底层封装
    private static func getDefaultDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    private static func setDefaultDevice(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> Bool {
        var id = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &id)
        return status == noErr
    }

    private static func fetchAllDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        return ids.compactMap { id -> AudioDeviceInfo? in
            let name = getDeviceName(deviceID: id)
            guard !name.isEmpty else { return nil }
            let hasOut = hasStreams(deviceID: id, scope: kAudioDevicePropertyScopeOutput)
            let hasIn = hasStreams(deviceID: id, scope: kAudioDevicePropertyScopeInput)
            guard hasOut || hasIn else { return nil }
            return AudioDeviceInfo(id: id, name: name, isOutput: hasOut, isInput: hasIn)
        }
    }

    private static func getDeviceName(deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nameRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &nameRef)
        guard status == noErr, let cfStr = nameRef?.takeRetainedValue() else { return "" }
        return cfStr as String
    }

    private static func hasStreams(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func readVolume(deviceID: AudioDeviceID) -> Float32? {
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &address) {
                var vol: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &vol) == noErr {
                    return vol
                }
            }
        }
        return nil
    }

    private static func writeVolume(deviceID: AudioDeviceID, volume: Float32) -> Bool {
        var success = false
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            var isSettable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &address),
               AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
               isSettable.boolValue {
                var v = volume
                let size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &v) == noErr {
                    success = true
                }
            }
        }
        return success
    }

    private static func readMute(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr {
            return muted != 0
        }
        return false
    }

    private static func writeMute(deviceID: AudioDeviceID, muted: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable: DarwinBoolean = false
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue else { return false }
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }

    nonisolated private static func runOsascriptAsync(_ script: String) {
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
        }
    }
}
