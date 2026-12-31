import Foundation
import AppKit

/// 已安装的 macOS 应用信息
struct InstalledAppInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let url: URL

    static func == (lhs: InstalledAppInfo, rhs: InstalledAppInfo) -> Bool {
        lhs.id == rhs.id
    }
}

/// 扫描本机已安装应用（对标 Nook X 应用启动台）
@MainActor
final class AppLauncherService: ObservableObject {
    @Published var apps: [InstalledAppInfo] = []
    @Published var searchQuery: String = ""

    var filteredApps: [InstalledAppInfo] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(q) ||
            $0.url.deletingPathExtension().lastPathComponent.lowercased().contains(q)
        }
    }

    func scanApps() {
        Task.detached(priority: .utility) {
            let dirs = [
                "/Applications",
                "/System/Applications",
                "/System/Applications/Utilities",
                NSHomeDirectory() + "/Applications"
            ]
            let fm = FileManager.default
            var found: [InstalledAppInfo] = []
            var seen = Set<String>()

            for dir in dirs {
                guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for item in items where item.hasSuffix(".app") {
                    let fullPath = (dir as NSString).appendingPathComponent(item)
                    guard !seen.contains(fullPath) else { continue }
                    seen.insert(fullPath)
                    let url = URL(fileURLWithPath: fullPath)
                    var displayName = fm.displayName(atPath: fullPath)
                    if displayName.hasSuffix(".app") {
                        displayName = String(displayName.dropLast(4))
                    }
                    found.append(InstalledAppInfo(id: fullPath, name: displayName, url: url))
                }
            }

            found.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
            let result = found
            await MainActor.run { [weak self] in
                self?.apps = result
            }
        }
    }

    func openApp(_ app: InstalledAppInfo) {
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
    }
}
