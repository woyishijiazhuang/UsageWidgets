# UsageWidgets — macOS 桌面用量小组件合集

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

一个原生 macOS 桌面小组件应用：单进程宿主 + 内置插件，当前包含三个小组件：

- **JustMySocks**：流量已用 / 总量、进度条、剩余流量、重置日倒计时
- **OpenCode Go**：5 小时滚动 / 每周 / 每月额度、月底预测曲线（周期累积满 1 天后显示）与重置时间
- **外设电量**：通过 USB 只读查询鼠标/键盘电量（ATK 蜻蜓 A9、迈从 G75 Pro，均支持 2.4G 接收器与 USB 有线）

纯原生实现：Swift + 一个很小的 ObjC 运行时辅助文件（`NSGlassEffectView`），不依赖 Xcode、Electron 或任何第三方库，用系统自带的 Command Line Tools 即可编译成独立 `.app`。

## 功能

- **原生窗口与尺寸**：按 macOS 桌面原生小组件实测尺寸 164×164 / 344×164 / 344×344 pt，圆角 28 pt，边距 16 pt，最小字号 11 pt；各插件按需支持小/中/大
- **主题**：极夜（深色）/ 晨雾（浅色）/ 透明玻璃（原生 Liquid Glass `NSGlassEffectView`，macOS 26+，失焦保持聚焦高光；常驻高光通过覆盖 `NSWindow` 私有查询实现，属未公开 API，系统升级可能失效，失效时可切回极夜/晨雾）
- **拖动吸附**：自由跟手拖动 + 目标格子半透明预览框 + 松手缓动吸附 + 180 pt 网格对齐 + 屏幕边缘磁吸 + 位置记忆（只有拖动/改尺寸/重置会更新保存的布局；锁屏、唤醒或显示器临时切分辨率时只做临时停靠，不覆盖原布局，恢复后自动回到原位）
- **刷新机制**：
  - 启动、每 5 分钟定时、双击立即刷新 / 右键菜单「立即刷新」
  - **休眠 / 熄屏 / 锁屏 / 屏保时主动暂停定时刷新并释放 Timer**；恢复后立即刷新一次并从恢复时刻重新计 5 分钟
  - 三个插件各有独立缓存、独立刷新周期、加载/错误状态和 15 分钟过期提示；失败时保留上次数据并在卡片上显示简短原因
- **低内存**：
  - 三个小组件同进程运行，物理内存约 55–60 MB
  - 内容用 CPU 位图上下文渲染为 `CGImage` 再赋给 `layer.contents`，避开自定义 `NSView.draw(_:)` 在 macOS 27 上触发的约 188 MB Metal binary archive
  - 玻璃视图仅在透明玻璃主题时按需创建，切走时移除
- **外设电量**：只读查询厂商 HID 报告，支持 ATK 蜻蜓 A9（2.4G 接收器 `373B:10C9`；USB 有线 `373B:1116`，同一套 17 字节帧直连鼠标）与迈从 G75 Pro（2.4G 接收器 `3554:FA09`；USB 有线 `258A:010C`，通过 Feature Report `0x06` / 命令 `0x87` 读取电量与充电状态）；有线可用时优先于接收器，休眠/未响应时保留上次读数并标注；仅需一次性「输入监控」权限（右键菜单可跳转设置）
- **生命周期**：LaunchAgent 开机自启（右键开关在下次登录生效）；单实例；崩溃后 launchd 自动拉起并恢复窗口/主题/缓存
- **右键菜单**：立即刷新、尺寸、主题、网格吸附、开机启动、插件自定义项（账号/凭证设置、输入监控权限设置、打开后台等）

早期独立版本见：[JMSUsage](https://github.com/woyishijiazhuang/JMSUsage) / [OCUsage](https://github.com/woyishijiazhuang/OCUsage)。

## 系统要求

- macOS 13+（Liquid Glass 需要 macOS 26+，旧系统自动回退 `NSVisualEffectView` 毛玻璃）
- 编译需要 Command Line Tools（`xcode-select --install`）
- 外设电量插件需要 macOS「输入监控」权限；首次在 系统设置 → 隐私与安全性 → 输入监控 中打开 `UsageWidgets`

## 构建与安装

```bash
./install.sh              # 编译并安装到 ~/Applications/UsageWidgets.app，然后启动
./install.sh autostart    # 登录后自动启动（等价于右键菜单里的「开机启动」）
./install.sh noautostart  # 关闭开机自启
./install.sh uninstall    # 卸载 App 和开机自启（源码和日志保留）

./build.sh                # 只重新编译，产物在隐藏目录 .build/UsageWidgets.app（日常使用只打开 ~/Applications 下的安装副本）
./test.sh                 # 运行纯逻辑自测（预测、解析、网络校验、HID 帧解析）
```

安装与签名说明：`build.sh` 使用 ad-hoc 签名，并固定 `identifier "com.usagewidgets.app"` 级 designated requirement，使重新编译后已授予的输入监控权限仍可继续匹配。

首次使用：

- JustMySocks：右键卡片 →「账号设置…」→ 粘贴订阅链接
- OpenCode Go：未填写 API Key 时自动读取本机 OpenCode 登录状态；右键「凭证设置…」可填写 API Key（填写后优先使用，留空保存则恢复自动读取）
- 外设电量：连接支持列表中的 2.4G 接收器或 ATK / 迈从 USB 线并授予输入监控权限后自动读取

## 目录结构

```
usage-widgets/
├── main.swift                      # 单实例入口
├── Core/                           # 宿主与插件契约、主题、格式化、日志、网络校验
├── App/                            # AppDelegate（生命周期/刷新调度）与 WidgetController（每个插件一个）
├── UI/                             # WidgetView（位图渲染/交互/绘制工具）、PreviewView
├── Plugins/
│   ├── JMS/                        # JustMySocks 插件（账号/网络/渲染）
│   ├── OpenCode/                   # OpenCode Go 插件（凭证/预测/渲染）
│   └── Peripheral/                 # 外设电量插件（HID 读取/渲染）
├── Native/                         # NSGlassEffectView 与桌面窗口辅助
├── Tests/                          # 纯逻辑自测（test.sh）
├── build.sh / install.sh / test.sh
└── LICENSE
```

### 插件接口

所有插件继承 `WidgetPlugin`（`Core/Plugin.swift`），只需实现：

- `id` / `displayName` / `supportedSizes` / `defaultSize`
- `isConfigured()` / `unconfiguredMessage` / `unconfiguredBrief`
- `fetch(previousPayload:completion:)`：返回插件自己的 `Codable` 数据（`Data`），耗时/阻塞操作需自行切到后台队列
- `render(view:state:)`：使用 `WidgetView` 的绘制工具画卡片内容
- 可选 `briefErrorText(_:)`：为 footer/标题栏提供简短错误原因（默认截断 `localizedDescription`）
- 可选 `menuItems(controller:)`

宿主统一处理窗口、主题、玻璃、吸附、位置/缓存持久化、刷新调度、过期状态和右键菜单。新增插件需要在 `App/AppDelegate.swift` 的插件列表和 `build.sh` 的编译文件列表中各加一项。

## 配置位置

- JustMySocks：`~/.config/jms-widget/config.json`（权限 600），保存订阅 `url`、可选后台前缀 `prefix`
- OpenCode：手动 API Key 保存在 `~/.config/ocusage/config.json`（权限 600，优先使用）；未填写时读取本机 `~/.local/share/opencode/opencode.db` 登录状态
- 回退代理：默认只使用系统代理；可在上述任一配置文件里写 `"proxy": "http://127.0.0.1:7897"`，或用环境变量 `USAGE_WIDGETS_PROXY` 统一指定，仅在显式配置时启用
- 位置、尺寸、主题、缓存：UserDefaults `com.usagewidgets.app`
- 日志：`~/Library/Logs/UsageWidgets.log`
- 开机自启：`~/Library/LaunchAgents/com.usagewidgets.app.plist`

## 许可

MITNC-1.0，详见 [LICENSE](LICENSE)。
