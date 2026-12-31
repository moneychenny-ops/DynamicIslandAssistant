import AppKit

// 应用主入口（在主线程隔离上下文中初始化并启动）
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
