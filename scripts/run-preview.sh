#!/bin/zsh
set -e

cd "$(dirname "$0")/.."

echo "🔨 正在编译 灵动岛助手（预览版）..."
swift build -c debug

APP_DIR=".build/debug/灵动岛助手.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp ".build/debug/DynamicIslandAssistant" "$APP_DIR/Contents/MacOS/DynamicIslandAssistant"
if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>灵动岛助手</string>
    <key>CFBundleExecutable</key>
    <string>DynamicIslandAssistant</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.chenny.dynamic-island-assistant</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>灵动岛助手</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0-preview</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>灵动岛助手需要访问前置摄像头，以提供快捷照镜子功能（仅在你手动开启时使用，收起自动关闭）。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>灵动岛助手需要与音乐播放器通信，以同步显示正在播放的曲目与控制播放。</string>
</dict>
</plist>
EOF

# 本地 ad-hoc 签名，保证 macOS 摄像头/音乐隐私授权稳定，避免 TCC 秒退
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

# 若已有旧预览进程，先结束
pkill -x DynamicIslandAssistant 2>/dev/null || true
sleep 0.3

echo "🚀 启动 灵动岛助手 预览版..."
open "$APP_DIR"
sleep 0.5
pgrep -x DynamicIslandAssistant >/dev/null && echo "✅ 灵动岛助手已成功运行！请查看屏幕顶部中央灵动岛及菜单栏 ✨ 图标。"
