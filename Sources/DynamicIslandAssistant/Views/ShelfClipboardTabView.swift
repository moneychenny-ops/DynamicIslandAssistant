import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 文件暂存箱 + 官方 LocalSend 极速投递左右分栏视图
struct ShelfClipboardTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var localSend: LocalSendService

    var body: some View {
        HStack(spacing: 14) {
            // 左侧：原文件暂存箱
            leftShelfPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 中间极细竖向分隔线
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(width: 1)
                .padding(.vertical, 6)

            // 右侧：官方 LocalSend 极速拖放投递区
            rightLocalSendPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            localSend.refreshInstalledStatus()
        }
    }

    // MARK: - 左侧：文件暂存箱
    private var leftShelfPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.65))
                Text(appState.shelfFiles.isEmpty ? "文件暂存箱" : "暂存箱 · \(appState.shelfFiles.count) 个文件")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                if !appState.shelfFiles.isEmpty {
                    Button("清空") {
                        appState.clearShelf()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .buttonStyle(.plain)
                }
            }

            if appState.shelfFiles.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(appState.isDraggingOver ? .orange : .white.opacity(0.45))
                    Text(appState.isDraggingOver ? "松手放进暂存箱" : "把文件拖到这里暂存")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(appState.isDraggingOver ? .orange : .white.opacity(0.75))
                    Text("只记下位置，支持随时拖出到其他应用或右侧发送")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.38))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    appState.isDraggingOver ? Color.orange.opacity(0.12) : Color.white.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(
                            appState.isDraggingOver ? Color.orange : Color.white.opacity(0.08),
                            style: StrokeStyle(lineWidth: appState.isDraggingOver ? 1.5 : 1, dash: [4, 4])
                        )
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(appState.shelfFiles) { item in
                            VStack(spacing: 5) {
                                ZStack(alignment: .topTrailing) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                                        .resizable()
                                        .frame(width: 40, height: 40)
                                        .padding(8)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))

                                    Button {
                                        appState.removeShelfFile(item)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 4, y: -4)
                                }

                                Text(item.fileName)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                    .frame(width: 74)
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
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 4)
                .background(
                    appState.isDraggingOver ? Color.orange.opacity(0.1) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12)
                )
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $appState.isDraggingOver) { providers in
            handleDropToShelf(providers: providers)
        }
    }

    // MARK: - 右侧：官方 LocalSend 极速投递区
    private var rightLocalSendPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if let icon = localSend.officialAppIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: "paperplane.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.green)
                }
                Text("LocalSend 快传")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))

                Spacer()

                if !appState.shelfFiles.isEmpty && localSend.isOfficialAppInstalled {
                    Button {
                        localSend.sendFilesViaOfficialApp(appState.shelfFiles.map(\.url))
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 9.5))
                            Text("发暂存")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("把左侧暂存箱里的全部文件交给 LocalSend 发送")
                }

                Button {
                    localSend.openOfficialApp()
                } label: {
                    Text("打开")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("打开官方 LocalSend 接收或发送文件")
            }

            // 大面积拖放投递区（拖文件松手直接拉起官方 LocalSend 并载入文件，点击也可选择文件）
            VStack(spacing: 6) {
                if let icon = localSend.officialAppIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .scaleEffect(localSend.isDropTargeted ? 1.08 : 1.0)
                        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: localSend.isDropTargeted)
                } else {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.green)
                }

                Text(
                    localSend.isDropTargeted
                        ? "松手交给 LocalSend 发送"
                        : (localSend.isOfficialAppInstalled ? "拖文件到这里，直接交给 LocalSend" : "未检测到官方 LocalSend")
                )
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(localSend.isDropTargeted ? .green : .white.opacity(0.85))
                .lineLimit(1)

                Text(localSend.isOfficialAppInstalled ? "支持文件、文件夹与 .app 软件 · 点击可选文件" : "请先安装 LocalSend 到应用程序文件夹")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                localSend.isDropTargeted ? Color.green.opacity(0.16) : Color.white.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        localSend.isDropTargeted ? Color.green : Color.white.opacity(0.09),
                        style: StrokeStyle(lineWidth: localSend.isDropTargeted ? 1.8 : 1, dash: [4, 4])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture {
                if localSend.isOfficialAppInstalled {
                    localSend.pickAndSendFiles()
                } else {
                    localSend.openOfficialApp()
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $localSend.isDropTargeted) { providers in
                handleDropToLocalSend(providers: providers)
            }
        }
    }

    private func handleDropToLocalSend(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var matched = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    var resolved: URL?
                    if let data = item as? Data {
                        resolved = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolved = url
                    } else if let nsurl = item as? NSURL {
                        resolved = nsurl as URL
                    } else if let str = item as? String {
                        resolved = URL(string: str)
                    }
                    if let resolved {
                        let realURL = resolved.standardizedFileURL
                        lock.lock()
                        urls.append(realURL)
                        lock.unlock()
                    }
                }
            }
        }

        if matched {
            group.notify(queue: .main) {
                if !urls.isEmpty {
                    localSend.sendFilesViaOfficialApp(urls)
                }
            }
        }
        return matched
    }

    private func handleDropToShelf(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var resolved: URL?
                    if let data = item as? Data {
                        resolved = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolved = url
                    }
                    if let resolved {
                        Task { @MainActor in
                            appState.addShelfURLs([resolved])
                        }
                    }
                }
            }
        }
        return matched
    }
}
