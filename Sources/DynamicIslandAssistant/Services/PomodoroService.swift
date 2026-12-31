import Foundation
import AppKit

/// 番茄钟模式
enum PomodoroMode: String, CaseIterable, Identifiable {
    case focus = "专注"
    case shortBreak = "短休"
    case longBreak = "长休"

    var id: String { rawValue }

    var defaultSeconds: Int {
        switch self {
        case .focus: return 25 * 60
        case .shortBreak: return 5 * 60
        case .longBreak: return 15 * 60
        }
    }
}

/// 番茄钟计时服务
@MainActor
final class PomodoroService: ObservableObject {
    @Published var mode: PomodoroMode = .focus
    @Published var remainingSeconds: Int = PomodoroMode.focus.defaultSeconds
    @Published var isRunning: Bool = false
    @Published var completedSessions: Int = 0

    var onSessionFinished: ((String) -> Void)?

    private var timer: Timer?

    var formattedTime: String {
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var progress: Double {
        let total = Double(mode.defaultSeconds)
        guard total > 0 else { return 0 }
        return 1.0 - Double(remainingSeconds) / total
    }

    func switchMode(_ newMode: PomodoroMode) {
        pause()
        mode = newMode
        remainingSeconds = newMode.defaultSeconds
    }

    func toggleStartPause() {
        if isRunning {
            pause()
        } else {
            start()
        }
    }

    func start() {
        guard !isRunning else { return }
        if remainingSeconds <= 0 {
            remainingSeconds = mode.defaultSeconds
        }
        isRunning = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    func pause() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    func reset() {
        pause()
        remainingSeconds = mode.defaultSeconds
    }

    private func tick() {
        guard isRunning else { return }
        if remainingSeconds > 1 {
            remainingSeconds -= 1
        } else {
            remainingSeconds = 0
            pause()
            NSSound(named: "Glass")?.play()
            if mode == .focus {
                completedSessions += 1
                onSessionFinished?("🍅 专注完成！休息一下吧（今日已完成 \(completedSessions) 个番茄）")
                mode = .shortBreak
                remainingSeconds = mode.defaultSeconds
            } else {
                onSessionFinished?("✨ 休息结束，准备开始下一轮专注！")
                mode = .focus
                remainingSeconds = mode.defaultSeconds
            }
        }
    }
}
