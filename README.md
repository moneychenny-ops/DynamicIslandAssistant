# 灵动岛助手 (DynamicIslandAssistant)

一款专为 macOS 打造的原生轻量灵动岛 / 刘海屏效率工具（Swift + SwiftUI + AppKit + CoreAudio 构建，零第三方重型依赖）。

## 核心功能

- **液态灵动岛交互**：动态读取 MacBook 硬件刘海像素尺寸（`NSScreen.safeAreaInsets` / `auxiliaryTopLeftArea`），默认极简无痕贴合刘海；鼠标移至顶部刘海平滑展开，点击外部空白处优雅收起，支持右下角一键锁定展开。
- **总览仪表盘**：
  - 实时简体中文天气与大号时钟（支持自定义城市）。
  - 带具体日期数字的中文当月日历。
  - **速记便签 / 待办清单 / 最近 5 条剪贴板历史**三合一卡片（已完成的待办保留 24 小时后自动清理）。
  - **Apple Music 深度联动**：实时显示 600×600 高清专辑封面、动态音律、可拖拽跳转的播放进度条、喜爱星标同步，以及双击封面直接弹出原版 Apple Music。
- **应用启动台**：自动扫描本机已安装应用，支持关键词搜索与 7 列图标网格一键启动。
- **文件暂存箱**：将任意文件拖至屏幕顶部灵动岛即可暂存，支持随时拖出到其他应用、双击打开。
- **原生 CoreAudio 音频中心**：零延迟实时同步系统音量滑块、一键静音，并支持列出与一键切换本机所有扬声器/耳机及麦克风设备。
- **前置摄像头镜子**：强制调用 MacBook 内置前置摄像头（不误唤 iPhone 连续互通相机），收起灵动岛自动关闭以保护隐私。

## 系统要求

- macOS 14.0 (Sonoma) 及以上（Apple Silicon / Intel）

## 安装使用

### 方式一：直接下载安装包（推荐）
前往本仓库 [Releases](../../releases) 页面下载最新 `.dmg` 镜像，双击打开后将 **灵动岛助手.app** 拖入 `Applications` 文件夹即可使用。

> 首次打开若提示来自未验证开发者，请在「系统设置 → 隐私与安全性」中点击“仍要打开”，或在终端执行 `xattr -cr /Applications/灵动岛助手.app`。

### 方式二：源码编译运行

无需安装完整 Xcode，仅需 macOS Command Line Tools（Swift 5.10+）：

```bash
# 运行调试预览版
./scripts/run-preview.sh

# 编译 Release 正式版并打包 DMG
./scripts/package-dmg.sh
```

打包产物位于 `dist/灵动岛助手-v1.0.0.dmg`。

## 开源协议

基于 [MIT License](LICENSE) 开源。
