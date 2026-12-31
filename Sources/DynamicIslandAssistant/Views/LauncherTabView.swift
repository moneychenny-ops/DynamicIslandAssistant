import SwiftUI
import AppKit

/// 应用启动台视图（高度还原参考图 2：搜索框 + 本机全部已安装应用 7 列图标网格）
struct LauncherTabView: View {
    @ObservedObject var launcher: AppLauncherService
    var onLaunched: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 7)

    var body: some View {
        VStack(spacing: 12) {
            // 顶部居中搜索框
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.55))

                TextField("搜索应用", text: $launcher.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)

                if !launcher.searchQuery.isEmpty {
                    Button {
                        launcher.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(width: 280)
            .background(Color.white.opacity(0.1), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))

            // 应用图标网格
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(launcher.filteredApps) { app in
                        Button {
                            launcher.openApp(app)
                            onLaunched()
                        } label: {
                            VStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 48, height: 48)
                                Text(app.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
    }
}
