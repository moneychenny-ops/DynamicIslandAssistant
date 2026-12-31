import Foundation
import AppKit
import Combine

/// 音乐播放状态模型
struct NowPlayingInfo: Equatable {
    var appName: String = ""
    var title: String = "未在播放"
    var artist: String = "点击右侧卡片启动 Apple Music"
    var isPlaying: Bool = false
    var isFavorited: Bool = false
    var isShuffleEnabled: Bool = false
    var position: Double = 0
    var duration: Double = 0

    var hasActiveTrack: Bool {
        !appName.isEmpty && title != "未在播放"
    }

    var trackKey: String {
        "\(appName)|\(title)|\(artist)"
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var formattedPosition: String {
        Self.formatTime(position)
    }

    var formattedRemaining: String {
        let remain = max(duration - position, 0)
        return "-\(Self.formatTime(remain))"
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// 媒体同步与控制服务（深度绑定 Apple Music，实时同步歌名/进度与 600x600 专辑封面）
@MainActor
final class MediaService: ObservableObject {
    @Published var nowPlaying = NowPlayingInfo()
    @Published var artwork: NSImage? = nil
    @Published var playlists: [String] = []

    private var timer: Timer?
    private var isFetching = false
    private var lastArtworkTrackKey: String = ""

    func startPolling() {
        refresh()
        refreshPlaylists()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard !isFetching else { return }
        isFetching = true
        let cachedKey = lastArtworkTrackKey

        Task.detached(priority: .utility) {
            let info = Self.queryAppleMusic()
            var loadedArtwork: NSImage? = nil
            var shouldUpdateArtwork = false

            if info.hasActiveTrack {
                if info.trackKey != cachedKey {
                    shouldUpdateArtwork = true
                    loadedArtwork = Self.fetchAppleMusicArtwork()
                }
            } else if !cachedKey.isEmpty {
                shouldUpdateArtwork = true
                loadedArtwork = nil
            }

            let finalArt = loadedArtwork
            let updateArt = shouldUpdateArtwork
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.nowPlaying != info {
                    self.nowPlaying = info
                }
                if updateArt {
                    self.artwork = finalArt
                    self.lastArtworkTrackKey = info.hasActiveTrack ? info.trackKey : ""
                }
                self.isFetching = false
            }
        }
    }

    func togglePlayPause() {
        runMusicCommand("playpause")
    }

    func nextTrack() {
        runMusicCommand("next track")
    }

    func previousTrack() {
        runMusicCommand("previous track")
    }

    /// 拖拽进度条跳转到指定播放秒数（使用整数秒，避免系统小数点区域格式差异）
    func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), max(nowPlaying.duration, 0))
        nowPlaying.position = clamped
        let intSec = Int(clamped.rounded())
        let script = "tell application \"Music\" to set player position to \(intSec)"
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript(script)
        }
    }

    /// 将原版 Apple Music 窗口弹出到最前台
    func activateAppleMusic() {
        let url = URL(fileURLWithPath: "/System/Applications/Music.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript("tell application \"Music\" to activate")
        }
    }

    /// 切换随机播放模式
    func toggleShuffle() {
        let target = !nowPlaying.isShuffleEnabled
        nowPlaying.isShuffleEnabled = target
        let script = "tell application \"Music\" to set shuffle enabled to \(target ? "true" : "false")"
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript(script)
            try? await Task.sleep(nanoseconds: 250_000_000)
            await MainActor.run { [weak self] in
                self?.refresh()
            }
        }
    }

    /// 刷新 Apple Music 用户歌单列表
    func refreshPlaylists() {
        Task.detached(priority: .utility) {
            let script = """
            if application "Music" is running then
                tell application "Music"
                    set pList to name of every user playlist
                    set AppleScript's text item delimiters to "|||"
                    return pList as string
                end tell
            end if
            return ""
            """
            guard let out = Self.runOsascript(script), !out.isEmpty else { return }
            let raw = out.components(separatedBy: "|||")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "音乐视频" && $0 != "Music Videos" }
            await MainActor.run { [weak self] in
                self?.playlists = raw
            }
        }
    }

    /// 播放指定名称的 Apple Music 歌单
    func playPlaylist(_ name: String) {
        let escaped = name.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Music"
            if it is not running then
                launch
                delay 1.0
            end if
            play playlist "\(escaped)"
        end tell
        """
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript(script)
            try? await Task.sleep(nanoseconds: 450_000_000)
            await MainActor.run { [weak self] in
                self?.refresh()
            }
        }
    }

    /// 切换当前曲目的 Apple Music 喜爱（★ 收藏）状态，并回读校验是否真正写入成功
    func toggleFavorite(completion: @escaping @MainActor (Bool, Bool) -> Void) {
        guard nowPlaying.hasActiveTrack else { return }
        let target = !nowPlaying.isFavorited
        let script = """
        tell application "Music"
            try
                set favorited of current track to \(target ? "true" : "false")
                set afterFav to favorited of current track
                if afterFav is \(target ? "true" : "false") then
                    return "ok"
                else
                    return "readonly"
                end if
            on error
                return "error"
            end try
        end tell
        """
        Task.detached(priority: .userInitiated) {
            let res = Self.runOsascript(script) ?? "error"
            await MainActor.run { [weak self] in
                guard let self else { return }
                if res == "ok" {
                    self.nowPlaying.isFavorited = target
                    completion(true, target)
                } else {
                    self.refresh()
                    completion(false, self.nowPlaying.isFavorited)
                }
            }
        }
    }

    /// 直接绑定 Apple Music：冷启动或 stopped 空队列时自动起播「喜爱歌曲」或资料库，无需手动切去点播放
    func openAndPlayAppleMusic() {
        let script = """
        tell application "Music"
            if it is not running then
                launch
                delay 1.2
            end if
            set pState to (player state as string)
            if pState is "playing" then
                pause
            else if pState is "paused" then
                play
            else
                -- stopped 状态：先尝试续播，若仍为 stopped 则自动播放喜爱歌曲或资料库
                try
                    play
                end try
                delay 0.35
                if (player state as string) is not "playing" then
                    try
                        play playlist "喜爱歌曲"
                    on error
                        try
                            play playlist "Favorite Songs"
                        on error
                            try
                                play library playlist 1
                            end try
                        end try
                    end try
                end if
            end if
        end tell
        """
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript(script)
            try? await Task.sleep(nanoseconds: 450_000_000)
            await MainActor.run { [weak self] in
                self?.refresh()
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await MainActor.run { [weak self] in
                self?.refresh()
            }
        }
    }

    private func runMusicCommand(_ command: String) {
        let script = "tell application \"Music\" to \(command)"
        Task.detached(priority: .userInitiated) {
            _ = Self.runOsascript(script)
            try? await Task.sleep(nanoseconds: 250_000_000)
            await MainActor.run { [weak self] in
                self?.refresh()
            }
        }
    }

    nonisolated private static func queryAppleMusic() -> NowPlayingInfo {
        let script = """
        if application "Music" is running then
            tell application "Music"
                set pState to (player state as string)
                if pState is "playing" or pState is "paused" then
                    set tName to name of current track
                    set tArtist to artist of current track
                    set tPos to player position
                    set tDur to duration of current track
                    set tFav to false
                    try
                        set tFav to favorited of current track
                    end try
                    set tShuf to false
                    try
                        set tShuf to shuffle enabled
                    end try
                    return "Music|||" & pState & "|||" & tName & "|||" & tArtist & "|||" & tPos & "|||" & tDur & "|||" & tFav & "|||" & tShuf
                end if
            end tell
        end if
        return ""
        """

        guard let output = runOsascript(script), !output.isEmpty else {
            return NowPlayingInfo()
        }

        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return NowPlayingInfo() }

        return NowPlayingInfo(
            appName: parts[0],
            title: parts[2].isEmpty ? "未知曲目" : parts[2],
            artist: parts[3].isEmpty ? "未知艺术家" : parts[3],
            isPlaying: parts[1].lowercased() == "playing",
            isFavorited: parts.count >= 7 ? (parts[6].lowercased() == "true") : false,
            isShuffleEnabled: parts.count >= 8 ? (parts[7].lowercased() == "true") : false,
            position: Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0,
            duration: Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        )
    }

    nonisolated private static func fetchAppleMusicArtwork() -> NSImage? {
        let tempPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("dia_music_artwork.img")
        let escapedPath = tempPath.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Music"
            if (count of artworks of current track) > 0 then
                set rawData to raw data of artwork 1 of current track
                set outFile to open for access POSIX file "\(escapedPath)" with write permission
                set eof outFile to 0
                write rawData to outFile
                close access outFile
                return "ok"
            end if
        end tell
        return ""
        """
        guard runOsascript(script) == "ok",
              let data = try? Data(contentsOf: URL(fileURLWithPath: tempPath)),
              let img = NSImage(data: data) else {
            return nil
        }
        return img
    }

    nonisolated private static func runOsascript(_ script: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
