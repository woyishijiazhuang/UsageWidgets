#!/bin/bash
# 构建 UsageWidgets.app（宿主 + 内置插件，仅依赖系统自带的 Swift / Clang 工具链）
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="UsageWidgets"
DIST="dist"
APP="$DIST/$APP_NAME.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>UsageWidgets</string>
    <key>CFBundleDisplayName</key>
    <string>Usage Widgets</string>
    <key>CFBundleIdentifier</key>
    <string>com.usagewidgets.app</string>
    <key>CFBundleExecutable</key>
    <string>UsageWidgets</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> 编译 Liquid Glass 辅助文件"
mkdir -p build
SDK="$(xcrun --show-sdk-path)"
clang -c Native/GlassHelper.m -o build/GlassHelper.o -fobjc-arc -isysroot "$SDK" -mmacosx-version-min=13.0

echo "==> 编译 Swift 源码"
swiftc -O -swift-version 5 \
    main.swift \
    Core/*.swift \
    UI/*.swift \
    App/*.swift \
    Plugins/JMS/*.swift \
    Plugins/OpenCode/*.swift \
    Plugins/Peripheral/*.swift \
    build/GlassHelper.o \
    -import-objc-header Native/Bridging.h \
    -o "$APP/Contents/MacOS/$APP_NAME" \
    -framework AppKit -lsqlite3

echo "==> 临时签名（固定 identifier 级 designated requirement，避免每次重编译后丢失输入监控权限）"
codesign --force --sign - --requirements '=designated => identifier "com.usagewidgets.app"' "$APP" >/dev/null 2>&1 || true

echo "==> 构建完成: $(pwd)/$APP"
