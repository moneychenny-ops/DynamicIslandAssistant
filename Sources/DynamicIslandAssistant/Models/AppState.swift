import Foundation
import SwiftUI
import AppKit

/// 灵动岛主标签页（左侧刘海边导航 + 右侧设置/镜子）
enum IslandTab: String, CaseIterable, Identifiable {
    case dashboard = "灵动岛助手"
    case launcher = "应用启动台"
    case shelf = "文件暂存"
    case tasks = "待办剪贴"
    case audio = "音频控制"
    case recorder = "屏幕录制"
    case tools = "镜子设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard: return "sparkles"
        case .launcher: return "square.grid.3x3.fill"
        case .shelf: return "folder.fill"
        case .tasks: return "checklist"
        case .audio: return "speaker.wave.2.fill"
        case .recorder: return "record.circle"
        case .tools: return "gearshape.fill"
        }
    }

    /// 展开高度（应用启动台自动增高以容纳应用网格）
    var expandedHeight: CGFloat {
        switch self {
        case .launcher: return 460
        default: return 224
        }
    }
}

/// 主页中间卡片子页（速记 / 待办 / 剪贴板）
enum HomeCenterCardMode: Int, CaseIterable, Identifiable {
    case note = 0
    case todo = 1
    case clipboard = 2

    var id: Int { rawValue }
}

/// 待办条目
struct TodoItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var isCompleted: Bool = false
    var createdAt: Date = Date()
    /// 勾选完成时间（用于 24 小时后自动清理）
    var completedAt: Date? = nil
}

/// 剪贴板记录
struct ClipboardItem: Identifiable, Equatable {
    let id: UUID = UUID()
    let text: String
    let copiedAt: Date
}

/// 暂存箱文件条目
struct ShelfFileItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var path: String
    var addedAt: Date = Date()

    var url: URL { URL(fileURLWithPath: path) }
    var fileName: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

/// 快捷启动项
struct QuickAppItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var bundlePath: String
    var sfSymbol: String
}

/// 持久化数据结构
private struct PersistedData: Codable {
    var todos: [TodoItem]
    var quickNote: String
    var shelfFiles: [ShelfFileItem]
    var weatherCity: String
    var waterReminderEnabled: Bool
    var waterReminderMinutes: Int
    var stealthCollapsedMode: Bool?
}

/// 全局应用状态
@MainActor
final class AppState: ObservableObject {
    // MARK: - 灵动岛展开/交互状态
    @Published var isExpanded: Bool = false
    @Published var isPinned: Bool = false
    @Published var isDraggingOver: Bool = false
    @Published var selectedTab: IslandTab = .dashboard
    @Published var hoveredTopItem: String? = nil
    @Published var homeCenterMode: HomeCenterCardMode = .note
    @Published var bannerToast: String? = nil

    // MARK: - 业务数据
    @Published var todos: [TodoItem] = [] { didSet { scheduleSave() } }
    @Published var newTodoText: String = ""
    @Published var quickNote: String = "" { didSet { scheduleSave() } }
    @Published var shelfFiles: [ShelfFileItem] = [] { didSet { scheduleSave() } }
    @Published var weatherCity: String = "Shanghai" { didSet { scheduleSave() } }
    @Published var cityInput: String = "Shanghai"
    @Published var waterReminderEnabled: Bool = false { didSet { scheduleSave() } }
    @Published var waterReminderMinutes: Int = 45 { didSet { scheduleSave(); resetWellnessTimer() } }
    /// 收起态极简无痕模式（默认开启：收起时完全贴合硬件刘海，不与其他菜单栏图标重叠）
    @Published var stealthCollapsedMode: Bool = true { didSet { scheduleSave() } }

    // MARK: - 快捷应用预设
    @Published var quickApps: [QuickAppItem] = [
        QuickAppItem(name: "访达", bundlePath: "/System/Library/CoreServices/Finder.app", sfSymbol: "folder.fill"),
        QuickAppItem(name: "Safari", bundlePath: "/Applications/Safari.app", sfSymbol: "safari.fill"),
        QuickAppItem(name: "终端", bundlePath: "/System/Applications/Utilities/Terminal.app", sfSymbol: "terminal.fill"),
        QuickAppItem(name: "备忘录", bundlePath: "/System/Applications/Notes.app", sfSymbol: "note.text"),
        QuickAppItem(name: "日历", bundlePath: "/System/Applications/Calendar.app", sfSymbol: "calendar"),
        QuickAppItem(name: "计算器", bundlePath: "/System/Applications/Calculator.app", sfSymbol: "plus.forwardslash.minus")
    ]

    // MARK: - 核心服务
    let mediaService = MediaService()
    let pomodoroService = PomodoroService()
    let clipboardService = ClipboardService()
    let weatherService = WeatherService()
    let cameraService = CameraService()
    let launcherService = AppLauncherService()
    let audioService = AudioService()
    let localSendService = LocalSendService()
    let bluesnoozeService = BluesnoozeService()

    private var saveWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?
    private var wellnessTimer: Timer?
    private var todoCleanupTimer: Timer?

    private var storageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("DynamicIslandAssistant", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    init() {
        loadData()
        // 启动后台服务
        mediaService.startPolling()
        clipboardService.startMonitoring()
        weatherService.fetchWeather(for: weatherCity)
        launcherService.scanApps()
        audioService.refresh()
        startTodoAutoCleanup()

        localSendService.onStatusToast = { [weak self] message in
            self?.showToast(message)
        }

        bluesnoozeService.onStatusToast = { [weak self] message in
            self?.showToast(message)
        }

        // 番茄钟结束时弹出岛内提示
        pomodoroService.onSessionFinished = { [weak self] message in
            self?.showToast(message, autoExpand: true)
        }
    }

    // MARK: - Toast 提示
    func showToast(_ message: String, autoExpand: Bool = false) {
        toastWorkItem?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            bannerToast = message
            if autoExpand {
                isExpanded = true
            }
        }
        let item = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.bannerToast = nil
            }
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
    }

    // MARK: - 待办操作
    func addTodo(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        todos.insert(TodoItem(title: trimmed), at: 0)
    }

    func toggleTodo(_ item: TodoItem) {
        if let idx = todos.firstIndex(where: { $0.id == item.id }) {
            todos[idx].isCompleted.toggle()
            todos[idx].completedAt = todos[idx].isCompleted ? Date() : nil
        }
    }

    /// 清理勾选已完成超过 24 小时的待办事项
    func pruneExpiredCompletedTodos() {
        let expiration: TimeInterval = 24 * 3600
        let now = Date()
        let filtered = todos.filter { item in
            guard item.isCompleted, let doneAt = item.completedAt else { return true }
            return now.timeIntervalSince(doneAt) < expiration
        }
        if filtered.count != todos.count {
            todos = filtered
        }
    }

    private func startTodoAutoCleanup() {
        pruneExpiredCompletedTodos()
        todoCleanupTimer?.invalidate()
        todoCleanupTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruneExpiredCompletedTodos()
            }
        }
    }

    func deleteTodo(_ item: TodoItem) {
        todos.removeAll { $0.id == item.id }
    }

    func clearCompletedTodos() {
        todos.removeAll { $0.isCompleted }
    }

    // MARK: - 暂存箱操作
    func addShelfURLs(_ urls: [URL]) {
        var addedCount = 0
        for url in urls {
            let path = url.path
            if !shelfFiles.contains(where: { $0.path == path }) {
                shelfFiles.insert(ShelfFileItem(path: path), at: 0)
                addedCount += 1
            }
        }
        if addedCount > 0 {
            showToast("已暂存 \(addedCount) 个文件")
        }
    }

    func removeShelfFile(_ item: ShelfFileItem) {
        shelfFiles.removeAll { $0.id == item.id }
    }

    func clearShelf() {
        shelfFiles.removeAll()
        showToast("已清空文件暂存箱")
    }

    // MARK: - 快捷启动
    func launchApp(_ app: QuickAppItem) {
        let url = URL(fileURLWithPath: app.bundlePath)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            Task { @MainActor in
                if let error {
                    self?.showToast("无法打开 \(app.name): \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - 喝水/久坐提醒
    func resetWellnessTimer() {
        wellnessTimer?.invalidate()
        wellnessTimer = nil
        guard waterReminderEnabled, waterReminderMinutes > 0 else { return }
        let interval = TimeInterval(waterReminderMinutes * 60)
        wellnessTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.showToast("💧 该喝口水、起身活动一下啦！", autoExpand: true)
            }
        }
    }

    // MARK: - 持久化
    private func scheduleSave() {
        saveWorkItem?.cancel()
        let data = PersistedData(
            todos: todos,
            quickNote: quickNote,
            shelfFiles: shelfFiles,
            weatherCity: weatherCity,
            waterReminderEnabled: waterReminderEnabled,
            waterReminderMinutes: waterReminderMinutes,
            stealthCollapsedMode: stealthCollapsedMode
        )
        let url = storageURL
        let item = DispatchWorkItem {
            if let encoded = try? JSONEncoder().encode(data) {
                try? encoded.write(to: url, options: .atomic)
            }
        }
        saveWorkItem = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func loadData() {
        guard let raw = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(PersistedData.self, from: raw) else {
            // 首次启动给出 2 条示例待办，方便预览体验
            todos = [
                TodoItem(title: "试试把文件拖到顶部灵动岛暂存"),
                TodoItem(title: "开启一个 25 分钟番茄钟专注工作")
            ]
            quickNote = "这里可以随时记录灵感与临时备忘，自动本地保存。"
            return
        }
        // 兼容旧数据：已勾选但缺少 completedAt 的条目，以当前时间作为 24 小时起点
        todos = decoded.todos.map { item in
            var copy = item
            if copy.isCompleted && copy.completedAt == nil {
                copy.completedAt = Date()
            }
            return copy
        }
        pruneExpiredCompletedTodos()
        quickNote = decoded.quickNote
        shelfFiles = decoded.shelfFiles.filter { $0.exists }
        weatherCity = decoded.weatherCity
        cityInput = decoded.weatherCity
        waterReminderEnabled = decoded.waterReminderEnabled
        waterReminderMinutes = decoded.waterReminderMinutes
        stealthCollapsedMode = decoded.stealthCollapsedMode ?? true
    }
}
