import SwiftUI
import AppKit

/// 文件暂存箱视图（高度还原参考图 3：极简黑底居中拖放区 + 文件网格）
struct ShelfClipboardTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var clipboard: ClipboardService

    var body: some View {
        VStack(spacing: 8) {
            if appState.shelfFiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("把文件拖到灵动岛上，就会放进这里")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("只记下文件的位置，不占用额外空间；支持随时拖出到其他应用")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text("暂存箱 · \(appState.shelfFiles.count) 个文件（可拖拽到其他应用）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Button("清空暂存箱") {
                        appState.clearShelf()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .buttonStyle(.plain)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(appState.shelfFiles) { item in
                            VStack(spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                                        .resizable()
                                        .frame(width: 44, height: 44)
                                        .padding(8)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                                    Button {
                                        appState.removeShelfFile(item)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 4, y: -4)
                                }

                                Text(item.fileName)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                                    .frame(width: 82)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                NSWorkspace.shared.open(item.url)
                            }
                            .onDrag {
                                NSItemProvider(object: item.url as NSURL)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
