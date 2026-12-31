import Foundation
import AppKit

/// 系统剪贴板监听服务
@MainActor
final class ClipboardService: ObservableObject {
    @Published var history: [ClipboardItem] = []

    private var timer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private let maxCount = 5

    func startMonitoring() {
        captureCurrentIfNeeded(force: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.captureCurrentIfNeeded(force: false)
            }
        }
    }

    func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount
    }

    func clearHistory() {
        history.removeAll()
    }

    func removeItem(_ item: ClipboardItem) {
        history.removeAll { $0.id == item.id }
    }

    private func captureCurrentIfNeeded(force: Bool) {
        let pb = NSPasteboard.general
        if !force && pb.changeCount == lastChangeCount {
            return
        }
        lastChangeCount = pb.changeCount

        guard let str = pb.string(forType: .string) else { return }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // 去重并将最新内容置顶
        history.removeAll { $0.text == str }
        history.insert(ClipboardItem(text: str, copiedAt: Date()), at: 0)
        if history.count > maxCount {
            history = Array(history.prefix(maxCount))
        }
    }
}
