import SwiftUI

/// 音频与设备控制视图（高度还原参考视频 00:22~00:38：CoreAudio 实时音量 + 真实多设备切换 + 音乐联动）
struct AudioTabView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var media: MediaService
    @ObservedObject var audio: AudioService

    var body: some View {
        HStack(spacing: 12) {
            // 左侧主卡片：真实输出设备音量 + 多设备切换 + 音乐控制
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    // 静音圆章按钮
                    Button {
                        audio.toggleMute()
                    } label: {
                        Image(systemName: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 40, height: 40)
                            .background(Color.white, in: Circle())
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(audio.currentOutputName)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(audio.isMuted ? "已静音" : "默认输出设备")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(width: 128, alignment: .leading)

                    // 零延迟 CoreAudio 音量滑块
                    Slider(
                        value: Binding(
                            get: { Double(audio.outputVolume) },
                            set: { audio.setVolume(Int($0)) }
                        ),
                        in: 0...100
                    )
                    .tint(.white)

                    // 超大音量数字（不换行，完整容纳 100）
                    Text("\(audio.outputVolume)")
                        .font(.system(size: 24, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 58, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))

                // 下排：真实音频输出设备一键切换条 + 音乐播放控制
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(audio.outputDevices) { dev in
                                let selected = dev.id == audio.currentOutputDeviceID
                                Button {
                                    audio.selectOutputDevice(dev)
                                    appState.showToast("输出已切换至 \(dev.name)")
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: dev.name.contains("AirPods") || dev.name.contains("耳机") ? "headphones" : "hifispeaker.fill")
                                            .font(.system(size: 10))
                                        Text(dev.name)
                                            .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(selected ? Color.white.opacity(0.22) : Color.white.opacity(0.06), in: Capsule())
                                    .foregroundStyle(selected ? .white : .white.opacity(0.65))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 音乐播放快捷控制（带实时专辑缩略图）
                    HStack(spacing: 8) {
                        if let art = media.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        Button { media.previousTrack() } label: {
                            Image(systemName: "backward.fill").font(.system(size: 11))
                        }.buttonStyle(.plain)
                        Button { media.togglePlayPause() } label: {
                            Image(systemName: media.nowPlaying.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 20))
                        }.buttonStyle(.plain)
                        Button { media.nextTrack() } label: {
                            Image(systemName: "forward.fill").font(.system(size: 11))
                        }.buttonStyle(.plain)
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))

            // 右侧输入设备卡片（对标参考图 4 右侧麦克风卡）
            VStack(spacing: 8) {
                Menu {
                    ForEach(audio.inputDevices) { dev in
                        Button {
                            audio.selectInputDevice(dev)
                            appState.showToast("输入已切换至 \(dev.name)")
                        } label: {
                            HStack {
                                Text(dev.name)
                                if dev.id == audio.currentInputDeviceID {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 48, height: 48)
                            .background(Color.white.opacity(0.12), in: Circle())

                        HStack(spacing: 3) {
                            Text(audio.currentInputName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .frame(maxWidth: 120)
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
            }
            .frame(width: 146)
            .frame(maxHeight: .infinity)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
        }
        .onAppear {
            audio.startMonitoring()
        }
        .onDisappear {
            audio.stopMonitoring()
        }
    }
}
