import SwiftUI

/// 主页总览（高度还原参考图 1：天气大时钟 + 绿点日历阵 + 速记/待办卡 + 环形番茄钟 + 音乐/视觉卡）
struct DashboardTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var media: MediaService
    @ObservedObject var pomodoro: PomodoroService
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var weather: WeatherService
    @ObservedObject var audio: AudioService

    var body: some View {
        HStack(spacing: 14) {
            // 第 1 列：天气 + 大时钟 + 高低温
            weatherClockColumn
                .frame(width: 112)

            // 第 2 列：当月带数字日历
            calendarDotMatrix
                .frame(width: 134)

            // 第 3 列：速记 / 待办 / 剪贴板切换卡 + 右侧竖向圆点导航
            centerCardWithDots
                .frame(maxWidth: .infinity)

            // 第 4 列：右侧 Apple Music 原生风格卡片（歌单/随机/进度/输出设备）
            rightMediaVisualCard
                .frame(width: 234)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 第 1 列：天气与超大时钟
    private var weatherClockColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: weather.weather?.symbol ?? "cloud.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.pink.opacity(0.85))
                Text(weather.weather?.condition ?? "多云")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.pink.opacity(0.85))
                    .lineLimit(1)
            }

            TimelineView(.periodic(from: .now, by: 10)) { context in
                let cal = Calendar.current
                let h = String(format: "%02d", cal.component(.hour, from: context.date))
                let m = String(format: "%02d", cal.component(.minute, from: context.date))
                HStack(spacing: 1) {
                    Text(h)
                        .foregroundStyle(.white)
                    Text(":")
                        .foregroundStyle(.white.opacity(0.5))
                    Text(m)
                        .foregroundStyle(.orange)
                }
                .font(.system(size: 32, weight: .heavy, design: .rounded))
            }

            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Text("▼")
                        .font(.system(size: 8))
                        .foregroundStyle(.cyan)
                    Text(weather.weather?.minTemp ?? "17°")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                HStack(spacing: 2) {
                    Text("▲")
                        .font(.system(size: 8))
                        .foregroundStyle(.pink)
                    Text(weather.weather?.maxTemp ?? "24°")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: - 第 2 列：当月绿点矩阵日历（对标参考图 1）
    private var calendarDotMatrix: some View {
        let cal = Calendar.current
        let now = Date()
        let today = cal.component(.day, from: now)
        let weekday = cal.component(.weekday, from: now) // 1 = Sun ... 7 = Sat
        let range = cal.range(of: .day, in: .month, for: now) ?? 1..<31
        let daysCount = range.count
        let firstOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
        let firstWeekday = cal.component(.weekday, from: firstOfMonth) - 1 // 0-based offset
        let headers = ["日", "一", "二", "三", "四", "五", "六"]

        return VStack(spacing: 5) {
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { idx in
                    Text(headers[idx])
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(idx == (weekday - 1) ? .orange : .white.opacity(0.45))
                        .frame(width: 16)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(16), spacing: 3), count: 7), spacing: 3) {
                ForEach(0..<(firstWeekday + daysCount), id: \.self) { slot in
                    if slot < firstWeekday {
                        Color.clear.frame(width: 16, height: 15)
                    } else {
                        let day = slot - firstWeekday + 1
                        let isToday = (day == today)
                        let isPast = (day < today)
                        Text("\(day)")
                            .font(.system(size: 8.5, weight: isToday ? .heavy : .semibold, design: .rounded))
                            .foregroundStyle(isToday ? .black : (isPast ? Color(red: 0.35, green: 0.92, blue: 0.55) : .white.opacity(0.55)))
                            .frame(width: 16, height: 15)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(isToday ? Color.orange : (isPast ? Color(red: 0.25, green: 0.85, blue: 0.45).opacity(0.18) : Color.white.opacity(0.06)))
                            )
                    }
                }
            }
        }
    }

    // MARK: - 第 3 列：速记 / 待办 / 剪贴板卡 + 右侧小圆点切换器
    private var centerCardWithDots: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                switch appState.homeCenterMode {
                case .note:
                    TextEditor(text: $appState.quickNote)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(.white.opacity(0.92))

                    HStack(spacing: 6) {
                        Button {
                            appState.selectedTab = .tasks
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .help("打开完整待办与速记")

                        Spacer()

                        Text("速记 · \(appState.quickNote.count)字")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.4))

                        Button {
                            clipboard.copyToPasteboard(appState.quickNote)
                            appState.showToast("已复制速记内容")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(width: 20, height: 20)
                                .background(Color.white.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                case .todo:
                    HStack {
                        Text("待办清单")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Button("管理") { appState.selectedTab = .tasks }
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .buttonStyle(.plain)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(appState.todos.prefix(4)) { item in
                                Button {
                                    appState.toggleTodo(item)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11))
                                            .foregroundStyle(item.isCompleted ? .green : .white.opacity(0.5))
                                        Text(item.title)
                                            .font(.system(size: 11))
                                            .strikethrough(item.isCompleted)
                                            .foregroundStyle(item.isCompleted ? .white.opacity(0.4) : .white.opacity(0.88))
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                case .clipboard:
                    HStack {
                        Text("最近剪贴板")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Text("\(clipboard.history.count)/5")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(clipboard.history.prefix(5)) { item in
                                Button {
                                    clipboard.copyToPasteboard(item.text)
                                    appState.showToast("已回填复制")
                                } label: {
                                    Text(item.text.replacingOccurrences(of: "\n", with: " "))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.8))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )

            // 竖向小圆点指示器（放大热区 + contentShape 确保 100% 好点）
            VStack(spacing: 4) {
                ForEach(HomeCenterCardMode.allCases) { mode in
                    let isSelected = appState.homeCenterMode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            appState.homeCenterMode = mode
                        }
                    } label: {
                        ZStack {
                            if isSelected {
                                Circle()
                                    .fill(Color.white.opacity(0.18))
                                    .frame(width: 16, height: 16)
                            }
                            Circle()
                                .fill(isSelected ? Color.cyan : Color.white.opacity(0.42))
                                .frame(width: isSelected ? 8 : 5.5, height: isSelected ? 8 : 5.5)
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(mode == .note ? "速记便签" : (mode == .todo ? "待办清单" : "剪贴板历史"))
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
            .background(Color.white.opacity(0.06), in: Capsule())
        }
    }

    // MARK: - 第 4 列：大号环形番茄钟（对标参考图 1）
    private var circularPomodoroView: some View {
        ZStack {
            // 棕色背景轨道
            Circle()
                .trim(from: 0.04, to: 0.96)
                .stroke(Color.orange.opacity(0.28), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 96, height: 96)

            // 橙色进度环
            Circle()
                .trim(from: 0.04, to: max(0.04, 0.04 + 0.92 * pomodoro.progress))
                .stroke(Color.orange, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 96, height: 96)

            // 中央时间
            VStack(spacing: 2) {
                Text(pomodoro.formattedTime)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                Text(pomodoro.mode.rawValue)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
            }

            // 左上角：重置
            Button { pomodoro.reset() } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.22), in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: -40, y: -38)

            // 右上角：运行状态点
            Circle()
                .fill(pomodoro.isRunning ? Color.green : Color.red.opacity(0.9))
                .frame(width: 10, height: 10)
                .offset(x: 38, y: -38)

            // 左下角：开始 / 暂停
            Button { pomodoro.toggleStartPause() } label: {
                Image(systemName: pomodoro.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.orange.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: -40, y: 38)

            // 右下角：切换专注/短休
            Button {
                pomodoro.switchMode(pomodoro.mode == .focus ? .shortBreak : .focus)
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.22), in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 40, y: 38)
        }
    }

    // MARK: - 第 5 列：Apple Music 灵动岛音乐卡片（上方放大封面歌名，下方贴底进度与控制）
    private var rightMediaVisualCard: some View {
        VStack(spacing: 0) {
            if media.nowPlaying.hasActiveTrack {
                // 上排：大号圆角封面 + 大字歌名/歌手 + 右侧动态波形
                HStack(spacing: 10) {
                    Group {
                        if let art = media.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .scaledToFill()
                        } else {
                            LinearGradient(
                                colors: [Color.pink.opacity(0.75), Color.purple.opacity(0.75)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                            )
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(media.nowPlaying.title)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(media.nowPlaying.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 2)

                    VStack(spacing: 6) {
                        MusicBarsView(isAnimating: media.nowPlaying.isPlaying)
                            .frame(width: 18, height: 14)

                        Button {
                            media.toggleFavorite { success, isFav in
                                if success {
                                    appState.showToast(isFav ? "★ 已同步收藏到 Apple Music" : "已取消 Apple Music 喜爱")
                                } else {
                                    appState.showToast("在线流媒体曲目受苹果接口限制，需在 Apple Music 内点击喜爱")
                                }
                            }
                        } label: {
                            Image(systemName: media.nowPlaying.isFavorited ? "star.fill" : "star")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(media.nowPlaying.isFavorited ? .pink : .white.opacity(0.6))
                                .frame(width: 22, height: 22)
                                .background(
                                    media.nowPlaying.isFavorited ? Color.pink.opacity(0.22) : Color.white.opacity(0.08),
                                    in: Circle()
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(media.nowPlaying.isFavorited ? "取消 Apple Music 喜爱" : "收藏到 Apple Music 喜爱")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    media.activateAppleMusic()
                }
                .help("双击弹出原版 Apple Music")

                Spacer(minLength: 10)

                // 下半区：贴底的进度条 + 喜爱/播放控制
                VStack(spacing: 9) {
                    // 进度条
                    HStack(spacing: 6) {
                        Text(media.nowPlaying.formattedPosition)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 28, alignment: .leading)

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.18))
                                    .frame(height: 6)
                                Capsule()
                                    .fill(Color.white.opacity(0.75))
                                    .frame(width: max(6, geo.size.width * media.nowPlaying.progress), height: 6)
                            }
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard media.nowPlaying.duration > 0 else { return }
                                        let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                                        media.seek(to: ratio * media.nowPlaying.duration)
                                    }
                            )
                        }
                        .frame(height: 14)

                        Text(media.nowPlaying.formattedRemaining)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 34, alignment: .trailing)
                    }

                    // 歌单切换 + 随机播放 + 上一首 / 圆形播放暂停 / 下一首 + 输出设备切换
                    HStack(spacing: 0) {
                        // 左：歌单菜单
                        Menu {
                            if media.playlists.isEmpty {
                                Button("刷新歌单列表") {
                                    media.refreshPlaylists()
                                }
                            } else {
                                ForEach(media.playlists, id: \.self) { name in
                                    Button(name) {
                                        media.playPlaylist(name)
                                        appState.showToast("正在播放歌单：\(name)")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 26, height: 26)
                        .help("切换 Apple Music 歌单")
                        .onAppear {
                            if media.playlists.isEmpty { media.refreshPlaylists() }
                        }

                        Spacer(minLength: 4)

                        // 随机播放
                        Button {
                            media.toggleShuffle()
                            appState.showToast(media.nowPlaying.isShuffleEnabled ? "已开启随机播放" : "已关闭随机播放")
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(media.nowPlaying.isShuffleEnabled ? .pink : .white.opacity(0.65))
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(media.nowPlaying.isShuffleEnabled ? "关闭随机播放" : "开启随机播放")

                        Spacer(minLength: 4)

                        // 上一首
                        Button { media.previousTrack() } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.92))
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        // 居中圆形播放/暂停大按钮
                        Button { media.togglePlayPause() } label: {
                            Image(systemName: media.nowPlaying.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.white.opacity(0.14), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        // 下一首
                        Button { media.nextTrack() } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.92))
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        // 右：音频输出设备切换菜单
                        Menu {
                            ForEach(audio.outputDevices) { dev in
                                Button {
                                    audio.selectOutputDevice(dev)
                                    appState.showToast("输出已切换至 \(dev.name)")
                                } label: {
                                    HStack {
                                        Text(dev.name)
                                        if dev.id == audio.currentOutputDeviceID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: audio.currentOutputName.contains("AirPods") || audio.currentOutputName.contains("耳机") ? "headphones" : "laptopcomputer")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 26, height: 26)
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 26, height: 26)
                        .help("切换声音输出设备（\(audio.currentOutputName)）")
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("点击听歌")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("连接 Apple Music")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    media.openAndPlayAppleMusic()
                    appState.showToast("正在连接 Apple Music 播放…")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
        )
    }
}
