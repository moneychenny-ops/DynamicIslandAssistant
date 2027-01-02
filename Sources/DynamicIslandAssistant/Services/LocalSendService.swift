import Foundation
import AppKit

/// 官方 LocalSend 客户端桥接服务（灵动岛负责极速拖放与暂存，实际局域网传输交给本机官方 LocalSend）
@MainActor
final class LocalSendService: ObservableObject {
    @Published var isOfficialAppInstalled: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var lastSentSummary: String? = nil

    var onStatusToast: ((String) -> Void)?

    private let candidateAppPaths = [
        "/Applications/LocalSend.app",
        NSHomeDirectory() + "/Applications/LocalSend.app"
    ]

    init() {
        refreshInstalledStatus()
    }

    var officialAppURL: URL? {
        for path in candidateAppPaths where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.localsend.localsendApp")
    }

    var officialAppIcon: NSImage? {
        guard let url = officialAppURL else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func refreshInstalledStatus() {
        isOfficialAppInstalled = (officialAppURL != nil)
    }

    /// 直接唤起官方 LocalSend（用于接收手机文件或查看设备）
    func openOfficialApp() {
        refreshInstalledStatus()
        guard let appURL = officialAppURL else {
            onStatusToast?("未检测到官方 LocalSend，请先安装到「应用程序」")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }

    /// 将拖入或选中的文件/文件夹一键交给官方 LocalSend 发送
    func sendFilesViaOfficialApp(_ urls: [URL]) {
        refreshInstalledStatus()
        guard let appURL = officialAppURL else {
            onStatusToast?("未检测到官方 LocalSend，请先安装到「应用程序」")
            return
        }
        // 关键：将 Finder 拖入的 file:///.file/id=... 引用 URL 转为真实路径 URL，沙盒版 LocalSend 才能识别
        let validURLs = urls
            .map { $0.standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }

        guard !validURLs.isEmpty else {
            onStatusToast?("未找到有效文件路径")
            return
        }

        let isAlreadyRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "org.localsend.localsendApp")
            .isEmpty

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        // 说明：官方 LocalSend 1.17/1.19 的「打开方式」通道因 App Group 打包 Bug 会丢文件，
        // 这里改用它自带的「单实例转交」通道：再次执行其可执行文件并带上路径参数，
        // 新实例会把参数 POST 给已运行实例（/api/localsend/v2/show）后自行退出，文件即进入发送列表。
        // 沙盒版 LocalSend 只能读「下载」目录，因此先把文件克隆到 ~/Downloads/灵动岛快传。
        onStatusToast?("正在交给 LocalSend…")
        Task.detached(priority: .userInitiated) { [weak self] in
            let staged = Self.stageIntoDownloads(validURLs)
            guard !staged.isEmpty else {
                await MainActor.run { self?.onStatusToast?("复制文件到「下载/灵动岛快传」失败") }
                return
            }
            if !isAlreadyRunning {
                await MainActor.run { NSWorkspace.shared.openApplication(at: appURL, configuration: config) }
                // 等待 LocalSend 本地服务就绪，避免 CLI 实例抢先变成第二个完整实例
                _ = Self.waitForLocalServer(timeout: 12)
            }
            let ok = Self.handOffViaCLI(appURL: appURL, paths: staged.map(\.path))
            await MainActor.run {
                guard let self else { return }
                if ok {
                    NSWorkspace.shared.openApplication(at: appURL, configuration: config)
                    let msg = validURLs.count == 1
                        ? "已加入 LocalSend 发送列表：\(validURLs[0].lastPathComponent)"
                        : "已将 \(validURLs.count) 个项目加入 LocalSend 发送列表"
                    self.lastSentSummary = msg
                    self.onStatusToast?(msg)
                } else {
                    self.onStatusToast?("交给 LocalSend 失败，请确认 LocalSend 已启动")
                }
            }
        }
    }

    // MARK: - 转交实现细节

    nonisolated private static var stagingDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/灵动岛快传", isDirectory: true)
    }

    /// 把文件克隆（APFS 秒级、不额外占空间）到下载目录，并清理 24 小时前的旧暂存
    nonisolated private static func stageIntoDownloads(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        let dir = stagingDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let old = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) {
            let expire = Date().addingTimeInterval(-24 * 3600)
            for item in old {
                let created = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                if created < expire { try? fm.removeItem(at: item) }
            }
        }
        var result: [URL] = []
        for src in urls {
            // 本身就在下载目录下的文件无需复制
            if src.path.hasPrefix(fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path + "/") {
                result.append(src)
                continue
            }
            var dest = dir.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                let base = src.deletingPathExtension().lastPathComponent
                let ext = src.pathExtension
                var i = 2
                repeat {
                    dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
                    i += 1
                } while fm.fileExists(atPath: dest.path)
            }
            do {
                try fm.copyItem(at: src, to: dest)
                result.append(dest)
            } catch {
                NSLog("[LocalSend] 暂存失败 \(src.path): \(error)")
            }
        }
        return result
    }

    /// 轮询本机 53317 端口，直到 LocalSend 服务可连接
    nonisolated private static func waitForLocalServer(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd >= 0 {
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(53317).bigEndian
                addr.sin_addr.s_addr = inet_addr("127.0.0.1")
                let rc = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                close(fd)
                if rc == 0 {
                    Thread.sleep(forTimeInterval: 0.8) // 再给 Flutter 侧一点就绪时间
                    return true
                }
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return false
    }

    /// 以参数形式执行 LocalSend，可执行文件转交成功后会以 0 退出
    nonisolated private static func handOffViaCLI(appURL: URL, paths: [String]) -> Bool {
        let exe = appURL.appendingPathComponent("Contents/MacOS/LocalSend")
        let process = Process()
        process.executableURL = exe
        process.arguments = paths
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("[LocalSend] 启动转交进程失败: \(error)")
            return false
        }
        // 最多等 10 秒；超时说明没有已运行实例接收，终止以免残留第二个实例
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }

    /// 打开系统文件选择框，选中后直接交给官方 LocalSend 发送
    func pickAndSendFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "交给 LocalSend 发送"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            sendFilesViaOfficialApp(panel.urls)
        }
    }
}
