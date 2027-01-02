import AppKit
import SwiftUI

/// 兼容 macOS 27 CommandLineTools（无 SwiftUIMacros 插件）的 State 属性包装器，100% 等价 SwiftUI.State
@propertyWrapper
struct QRState<Value>: DynamicProperty {
    private var storage: SwiftUI.State<Value>

    init(wrappedValue: Value) {
        self.storage = SwiftUI.State(wrappedValue: wrappedValue)
    }

    init(initialValue: Value) {
        self.storage = SwiftUI.State(initialValue: initialValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> {
        storage.projectedValue
    }
}

/// QuickRecorder 宿主桥接层：向灵动岛 UI 暴露录屏开关与实时录制状态，并提供原版颜色与资源加载适配
@MainActor
final class QuickRecorderBridge: ObservableObject {
    static let shared = QuickRecorderBridge()

    @Published var isRecording: Bool = false

    private var didBootstrap = false
    private var stateTimer: Timer?

    private init() {}

    /// 在灵动岛启动时初始化 QuickRecorder 默认配置、窗口属性和全局快捷键（不抢占 Dock 和顶部菜单栏）
    func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true
        QuickRecorderController.shared.bootstrapForHost()
        startStateSyncTimer()
    }

    /// 供灵动岛顶栏按钮点击调用：录制中则直接停止，未录制则呼出原版 QuickRecorder 主面板
    func handleTopBarTap() {
        bootstrapIfNeeded()
        if SCContext.stream != nil {
            SCContext.stopRecording()
            syncRecordingState()
        } else {
            QuickRecorderController.shared.openRecorderPanel()
        }
    }

    func syncRecordingState() {
        let recording = (SCContext.stream != nil)
        if isRecording != recording {
            isRecording = recording
        }
    }

    private func startStateSyncTimer() {
        stateTimer?.invalidate()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncRecordingState()
            }
        }
    }
}

// MARK: - 原版 QuickRecorder 资源图片加载（兼容 SPM Bundle.module）
extension NSImage {
    static var unknowScreen: NSImage {
        qrNSImage("unknowScreen", fallbackSymbol: "display")
    }
}

func qrNSImage(_ name: String, fallbackSymbol: String) -> NSImage {
    if let url = Bundle.module.url(forResource: name, withExtension: "png"),
       let img = NSImage(contentsOf: url) {
        return img
    }
    if let img = NSImage(named: name) {
        return img
    }
    return NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: name) ?? NSImage()
}

func qrSwiftUIImage(_ name: String, fallbackSymbol: String) -> Image {
    if let url = Bundle.module.url(forResource: name, withExtension: "png"),
       let img = NSImage(contentsOf: url) {
        return Image(nsImage: img)
    }
    return Image(systemName: fallbackSymbol)
}

// MARK: - 原版 QuickRecorder Assets.xcassets 自定义色值 100% 还原
extension Color {
    static var black_white: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
        })
    }

    static var buttonRed: Color {
        Color(.displayP3, red: 0xEC / 255.0, green: 0x6A / 255.0, blue: 0x5E / 255.0, opacity: 1.0)
    }

    static var buttonRedDark: Color {
        Color(.displayP3, red: 0xCD / 255.0, green: 0x3A / 255.0, blue: 0x2B / 255.0, opacity: 1.0)
    }

    static var dark_my_red: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(displayP3Red: 0xEC / 255.0, green: 0x6A / 255.0, blue: 0x5D / 255.0, alpha: 1.0)
            }
            return NSColor(displayP3Red: 0xAA / 255.0, green: 0x1B / 255.0, blue: 0x0C / 255.0, alpha: 1.0)
        })
    }

    static var myblue: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0x51 / 255.0, green: 0xBB / 255.0, blue: 0xF6 / 255.0, alpha: 1.0)
            }
            return NSColor(srgbRed: 0x3D / 255.0, green: 0xA7 / 255.0, blue: 0xE1 / 255.0, alpha: 1.0)
        })
    }

    static var mygreen: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0x3D / 255.0, green: 0xE1 / 255.0, blue: 0x55 / 255.0, alpha: 1.0)
            }
            return NSColor(srgbRed: 0x21 / 255.0, green: 0xC3 / 255.0, blue: 0x37 / 255.0, alpha: 1.0)
        })
    }

    static var darkMyRed: Color { dark_my_red }
    static var blackWhite: Color { black_white }

    static var mypurple: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(displayP3Red: 0x62 / 255.0, green: 0x61 / 255.0, blue: 0xEA / 255.0, alpha: 1.0)
            }
            return NSColor(displayP3Red: 0x57 / 255.0, green: 0x56 / 255.0, blue: 0xCF / 255.0, alpha: 1.0)
        })
    }
}

extension ShapeStyle where Self == Color {
    static var black_white: Color { Color.black_white }
    static var blackWhite: Color { Color.black_white }
    static var buttonRed: Color { Color.buttonRed }
    static var buttonRedDark: Color { Color.buttonRedDark }
    static var dark_my_red: Color { Color.dark_my_red }
    static var darkMyRed: Color { Color.dark_my_red }
    static var myblue: Color { Color.myblue }
    static var mygreen: Color { Color.mygreen }
    static var mypurple: Color { Color.mypurple }
}
