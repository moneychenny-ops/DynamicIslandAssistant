#!/bin/zsh
set -e

cd "$(dirname "$0")/.."

VERSION="${1:-1.0.0}"
APP_NAME="灵动岛助手"
DIST_DIR="dist"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
DMG_STAGING="$DIST_DIR/dmg_staging"
DMG_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}.dmg"

echo "🔨 正在编译 Release 正式版..."
swift build -c release

echo "📦 正在组装 ${APP_NAME}.app ..."
rm -rf "$DIST_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp ".build/release/DynamicIslandAssistant" "$APP_DIR/Contents/MacOS/DynamicIslandAssistant"
chmod +x "$APP_DIR/Contents/MacOS/DynamicIslandAssistant"
# 拷贝 SwiftPM 生成的资源 bundle（含 QuickRecorder 中文本地化与图标资源）
for b in .build/release/*.bundle; do
    [ -d "$b" ] && cp -R "$b" "$APP_DIR/Contents/Resources/"
done
# 同步一份 zh-Hans.lproj 到主 App Resources，确保所有 SwiftUI LocalizedStringKey 菜单 100% 显示中文
mkdir -p "$APP_DIR/Contents/Resources/zh-Hans.lproj"
cp "Sources/DynamicIslandAssistant/QuickRecorder/Resources/zh-Hans.lproj/Localizable.strings" "$APP_DIR/Contents/Resources/zh-Hans.lproj/Localizable.strings"

if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>DynamicIslandAssistant</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.chenny.dynamic-island-assistant</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>灵动岛助手需要访问前置摄像头，以提供快捷照镜子功能（仅在你手动开启时使用，收起自动关闭）。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>灵动岛助手需要与 Apple Music 通信，以同步显示正在播放的曲目、专辑封面与播放控制。</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>灵动岛助手需要访问本地网络，以通过 LocalSend 与同一 Wi-Fi 下的手机和电脑高速互传文件。</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>灵动岛助手需要蓝牙权限，以在 Mac 休眠时自动关闭蓝牙、唤醒时自动恢复（Bluesnooze）。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>灵动岛助手需要访问麦克风，以在屏幕录制时同步录制麦克风声音。</string>
</dict>
</plist>
EOF

echo "🔏 正在执行本地签名..."
codesign --force --deep --sign - "$APP_DIR"

echo "💿 正在生成 DMG 安装镜像..."
mkdir -p "$DMG_STAGING"
cp -R "$APP_DIR" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

hdiutil create \
    -volname "${APP_NAME} v${VERSION}" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

rm -rf "$DMG_STAGING"

echo "✅ 打包完成："
echo "   App: $(pwd)/$APP_DIR"
echo "   DMG: $(pwd)/$DMG_PATH"
ls -lh "$DMG_PATH"
