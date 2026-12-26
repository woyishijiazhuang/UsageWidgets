#!/bin/bash
# UsageWidgets 安装 / 开机自启 / 卸载脚本
set -euo pipefail
cd "$(dirname "$0")"

DEST="$HOME/Applications/UsageWidgets.app"
LA="$HOME/Library/LaunchAgents/com.usagewidgets.app.plist"
LABEL="com.usagewidgets.app"
UID_NUM="$(id -u)"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

register_installed_app() {
    if [ -x "$LSREGISTER" ]; then
        "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
    fi
}

xml_escape() {
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

write_launch_agent() {
    mkdir -p "$(dirname "$LA")"
    local escaped_exe
    escaped_exe="$(xml_escape "$DEST/Contents/MacOS/UsageWidgets")"
    cat > "$LA" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.usagewidgets.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>$escaped_exe</string>
        <string>--launchd</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
PLIST
}

stop_running() {
    pkill -x UsageWidgets 2>/dev/null || true
    for _ in $(seq 1 30); do
        if ! pgrep -x UsageWidgets >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    pkill -9 -x UsageWidgets 2>/dev/null || true
    sleep 0.2
}

build_and_install() {
    ./build.sh
    local had_autostart=0
    if [ -f "$LA" ]; then
        had_autostart=1
        launchctl bootout "gui/$UID_NUM" "$LA" 2>/dev/null || true
    fi
    mkdir -p "$HOME/Applications"
    stop_running
    rm -rf "$DEST"
    cp -R .build/UsageWidgets.app "$DEST"
    register_installed_app
    if [ "$had_autostart" = "1" ]; then
        write_launch_agent
        launchctl bootstrap "gui/$UID_NUM" "$LA"
    else
        open "$DEST"
    fi
}

case "${1:-install}" in
    install)
        build_and_install
        echo "==> 已安装并启动: $DEST"
        echo "==> 开机自启: ${0} autostart（在桌面卡片上右键 → 退出 可临时关闭）"
        ;;
    autostart)
        if [ ! -d "$DEST" ]; then
            # 只构建并拷贝，不先 open，避免随后 bootstrap 时短时间出现两个实例
            ./build.sh
            mkdir -p "$HOME/Applications"
            stop_running
            rm -rf "$DEST"
            cp -R .build/UsageWidgets.app "$DEST"
            register_installed_app
        fi
        write_launch_agent
        launchctl bootout "gui/$UID_NUM" "$LA" 2>/dev/null || true
        launchctl bootstrap "gui/$UID_NUM" "$LA"
        echo "==> 已开启开机自启（${LABEL}）"
        ;;
    noautostart)
        launchctl bootout "gui/$UID_NUM" "$LA" 2>/dev/null || true
        rm -f "$LA"
        echo "==> 已关闭开机自启"
        ;;
    uninstall)
        launchctl bootout "gui/$UID_NUM" "$LA" 2>/dev/null || true
        rm -f "$LA"
        stop_running
        rm -rf "$DEST"
        echo "==> 已卸载 UsageWidgets（源码和日志保留）"
        ;;
    *)
        echo "用法: $0 [install|autostart|noautostart|uninstall]"
        exit 1
        ;;
esac
