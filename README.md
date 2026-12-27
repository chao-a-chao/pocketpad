# 口袋触控板 PocketPad：把闲置 iPhone 变成 Mac 触控板

> 中文名 **口袋触控板**（英文/仓库名 PocketPad）。装好后 Mac 菜单栏、应用程序列表和 iPhone 桌面图标显示的都是「口袋触控板」。

## 项目简介

「口袋触控板」是一款把闲置 iPhone 变成 Mac 无线触控板的小工具：Mac 端是常驻菜单栏的接收程序，iPhone 端是触控板 App，两端通过局域网 UDP 直连，不需要数据线，也不需要安装驱动，延迟通常在几毫秒级。

它尽可能还原 MacBook 触控板的手感与操作：单指移动、轻点点击、长按拖动；双指滚动、捏合缩放、旋转、轻扫翻页、轻点右键、双击智能缩放；三指 / 四指调度中心、应用窗口、切换桌面、切换应用（⌘Tab）、启动台、显示桌面与查词。并提供与 macOS「系统设置 › 触控板」对应的设置面板（轻点以点按、辅助点按、跟踪速度、自然滚动、滚动惯性、各手势开关）以及横屏操作模式。

界面遵循 Apple 设计规范：系统字体与 SF Symbols、原生分组列表与系统语义色、自动适配深色模式。应用内置「关于」页，可检查更新、查看更新记录、访问开源仓库、打赏作者与提交意见反馈。

适用场景：手边有闲置的 iPhone（iOS 16 及以上）和一台 macOS 13 及以上的 Mac，想在沙发上、床上或外接显示器时也能舒服地操作电脑。

```
触控板/
├── Receiver/                 # Mac 端（SwiftPM 可执行程序，菜单栏常驻）
│   ├── Package.swift
│   └── Sources/PocketPadReceiver/
│       ├── main.swift
│       ├── AppDelegate.swift        # 菜单栏、状态、灵敏度/自然滚动/惯性开关
│       ├── UDPServer.swift          # UDP 监听 + Bonjour 广播 + ping/pong
│       ├── EventSynthesizer.swift   # CGEvent 注入：移动/点击/滚动/惯性/缩放/旋转/翻页/手势
│       ├── DockSwipe.swift          # 原生 Dock 滑动手势事件（切换桌面）
│       └── Packet.swift             # 32 字节协议编解码
├── Sender/                   # iPhone 端（SwiftUI，Xcode 工程）
│   ├── PocketPad.xcodeproj
│   ├── Info.plist            # 本地网络 + Bonjour 权限声明
│   └── PocketPad/
│       ├── PocketPadApp.swift
│       ├── ContentView.swift
│       ├── AppModel.swift
│       ├── UDPClient.swift          # UDP 发送 + RTT 测量
│       ├── BonjourBrowser.swift     # 自动发现 Mac
│       ├── TouchSurfaceView.swift   # 触摸状态机（核心手感在这里）
│       ├── TouchSurfaceRepresentable.swift
│       ├── TrackpadSettings.swift   # 触控板设置（对应系统设置 > 触控板）
│       ├── Haptics.swift            # Core Haptics 点击反馈
│       └── Packet.swift
├── tools/
│   └── fake_iphone.py        # 不依赖 iPhone 的模拟发送脚本
├── packaging/
│   └── make_icon.swift       # 用 CoreGraphics 生成 1024 图标（macOS .icns 与 iOS AppIcon 共用）
├── scripts/
│   ├── package_macos.sh      # 构建 PocketPad.app + zip + dmg（支持通用二进制）
│   └── package_ios.sh        # 归档无签名 .ipa
├── .github/workflows/
│   └── release.yml           # GitHub Actions：构建 macOS / iOS 产物，打 tag 自动发布 Release
└── README.md
```

## 下载安装（GitHub Releases）

仓库地址：<https://github.com/chao-a-chao/pocketpad>，在 **Releases** 页面下载（打 `v*` 标签后由 GitHub Actions 自动构建上传）。

**先看清楚装哪一端：电脑装 `Mac-Computer` 版，手机装 `iPhone-Phone` 版，两端都要装。**（GitHub Release 附件名不支持中文，所以文件名用英文标明装在哪一端）

| 装到哪里 | 下载文件 | 说明 |
|---|---|---|
| 💻 **电脑端（Mac）** 接收端 | `PocketPad-<版本>-Mac-Computer.dmg`（推荐）<br>`PocketPad-<版本>-Mac-Computer.zip` | Mac 菜单栏 App「口袋触控板」（通用二进制，Apple 芯片 + Intel），ad-hoc 签名，拖进「应用程序」即可；dmg 与 zip 内容完全一样，二选一 |
| 📱 **手机端（iPhone）** 发送端 | `PocketPad-<版本>-iPhone-Phone-unsigned.ipa` | iPhone 无签名包，需要用自己的 Apple ID 重签后安装（Sideloadly / AltStore / SideStore / Xcode 均可） |

**电脑端（Mac）安装**：打开 dmg（或解压 zip），把「口袋触控板」拖进「应用程序」。首次打开若被 Gatekeeper 拦（ad-hoc 签名）→ 右键「打开」或在 系统设置 > 隐私与安全性 里点「仍要打开」。启动后菜单栏出现「口袋触控板」，首次需要在 隐私与安全性 > 辅助功能 里勾选「口袋触控板」（菜单里有直达按钮）。**注意**：ad-hoc 签名的 App 每次重新下载/替换后，系统可能要求重新勾选辅助功能。

**手机端（iPhone）安装**（无签名 ipa 重签，任选其一）：
- Xcode：直接用 `Sender/PocketPad.xcodeproj`，把 Team 选成你的 Apple ID 后 ⌘R 安装（最省事，不需要 ipa）；
- Sideloadly / AltStore / SideStore：把 `PocketPad-<版本>-iPhone-Phone-unsigned.ipa` 拖进去，用你的 Apple ID 签名安装（免费账号 7 天需重签一次）。
- 装好后 iPhone 桌面图标名字是「口袋触控板」。

**从源码构建**：

```bash
# 电脑端 Mac App（输出到 dist/PocketPad-<版本>-Mac-Computer.zip 和 .dmg）
UNIVERSAL=1 VERSION=1.0.3 BUILD_NUMBER=1 ./scripts/package_macos.sh

# 手机端 iPhone 无签名 ipa（输出到 dist/PocketPad-<版本>-iPhone-Phone-unsigned.ipa）
VERSION=1.0.3 BUILD_NUMBER=1 ./scripts/package_ios.sh
```

## 自动化构建与发布（GitHub Actions）

`.github/workflows/release.yml`：

- 触发：推送到 `main`、Pull Request、手动 `workflow_dispatch`，以及推送 `v*` 标签。
- `macos` job（Mac 电脑端 App）：`swift build -c release --arch arm64 --arch x86_64` → 生成图标 → 组装 `口袋触控板.app`（`LSUIElement`，菜单栏常驻，无 Dock 图标）→ ad-hoc 签名 → 输出 `PocketPad-<版本>-Mac-Computer.zip` 与 `.dmg` → 冒烟测试（解压、验签、`lipo` 检查通用架构、`--dry-run` 启动确认监听）。
- `ios` job（iPhone 手机端 App）：`xcodebuild archive`（无签名）→ 打包 `Payload/` 成 `PocketPad-<版本>-iPhone-Phone-unsigned.ipa`，并校验 ipa 内含可执行文件、`Assets.car` 和中文显示名。
- `release` job（仅 `v*` 标签）：汇总两个 job 的产物，用 `gh release create` 创建 Release 并上传 zip / dmg / ipa；Release 标题为「口袋触控板 PocketPad vX.Y.Z」，说明正文顶部有「电脑端 / 手机端分别下载哪个文件」的对照表；重复推送同一标签时改为覆盖上传并更新说明。
- 非标签构建的版本号是 `0.0.0-dev.<短 SHA>`，产物只在 Actions 的 Artifacts 里，不会发 Release。

发新版只需要：

```bash
git tag v1.0.6 && git push origin v1.0.6
```

## 当前状态

- Mac 端：已在本机编译通过，`--dry-run --verbose` 下用 `fake_iphone.py` 验证过协议解析（96 个包全部收到）、ping/pong RTT（本机回环约 0.5–3 ms）、Bonjour 服务监听正常。
- iPhone 端：已用 Xcode 27.3 编译通过（iOS 模拟器目标，0 error、源码 0 warning）；Bundle ID 为 `com.ch.pocketpad`。本机未安装 iOS 模拟器运行时，未在模拟器里跑界面；真机签名安装需要你自己的 Apple ID 登录 Xcode。
- 手势（v4，MacBook 触控板同款）：在 v3 的 7 种手势基础上，补齐了两指捏合缩放、两指旋转、两指左右轻扫翻页、两指轻点两下智能缩放、右下角点按右键，并新增「触控板」设置面板（对应 系统设置 > 触控板）。本机实测：捏合缩放（原生 magnify 手势事件，Safari 页面缩放正常）、智能缩放（⌘+ / ⌘0 近似）、旋转（Preview 中 ⌘R 步进生效）、自然滚动/惯性配置同步；两指滑动/三指手势沿用 v3 已验证的通道。**更新后需要重启 Mac 接收端，并在 Xcode 里重新 ⌘R 安装手机 App**（或直接用命令行装，见下文），两端都更新才会生效。

## 快速开始

### 1. Mac 端

```bash
cd /Volumes/rj/code/触控板/Receiver
swift run PocketPadReceiver
```

也可以直接双击打包好的 `PocketPad.app`（Releases 下载或 `./scripts/package_macos.sh` 生成），效果相同且没有终端窗口；菜单栏图标和日志在「控制台」里看。

- 菜单栏出现 `PocketPad`，终端会打印本机局域网 IP（例如 `192.168.5.8`）。
- 首次运行如果系统弹「是否允许接受传入网络连接」，点允许；没弹但 iPhone 连不上，去 系统设置 > 网络 > 防火墙 里放行。
- **辅助功能权限**：菜单栏点「口袋触控板」→ `辅助功能：未授权，点此打开设置`，在 隐私与安全性 > 辅助功能 里勾选运行它的终端（或直接添加 `.build/debug/PocketPadReceiver`）。未授权时程序仍会收包、显示状态，但不会移动光标。
- 如果 `swift run` 报 `sandbox-exec: sandbox_apply: Operation not permitted`（某些受限终端环境），改用：

```bash
swift build --disable-sandbox
.build/debug/PocketPadReceiver
```

先不接 iPhone，用模拟脚本验证接收端：

```bash
# 终端 A：只记录不注入，方便看日志
.build/debug/PocketPadReceiver --dry-run --verbose

# 终端 B（--code 填 Mac 面板/日志里显示的 6 位配对码，首次配对后才会收输入）
python3 /Volumes/rj/code/触控板/tools/fake_iphone.py --code 123456 demo     # 移动 + 左键 + 滚动 + 右键
python3 /Volumes/rj/code/触控板/tools/fake_iphone.py --code 123456 ping     # 看 RTT
```

> 调试时也可以用固定配对码启动接收端：`PocketPadReceiver --pair-code 123456`；不传则首次启动随机生成并保存在本机。未配对设备发来的点击/滑动会被直接丢弃，只有配对码校验通过后才接收输入。

`--dry-run` 去掉后就是真实注入，`demo` 会真的移动你的光标、点击、滚动（建议先把光标放在空白处）。

### 2. iPhone 端（真机）

1. 用数据线把 iPhone 13 连到 Mac，解锁并点「信任此电脑」。
2. 打开 `Sender/PocketPad.xcodeproj`（需要 Xcode 15 或更新版本）。
3. 选中 `PocketPad` target → Signing & Capabilities → Team 选你的 Apple ID（个人免费账号即可）；bundle id 已设为 `com.ch.pocketpad`，如提示冲突改成 `com.你的名字.pocketpad`。仓库里的 `DEVELOPMENT_TEAM` 已清空，首次打开需要你自己选一次 Team（Xcode 会写回本机工程文件，不会影响仓库，提交时可用 `git update-index --skip-worktree Sender/PocketPad.xcodeproj/project.pbxproj` 或直接不提交该改动）。
   - 还没登录 Apple ID：Xcode 菜单栏 > Settings…（⌘,）> Accounts > 左下角 `+` > Apple ID，登录后回到这里选 Team。
4. 顶部设备选你的 iPhone 13 → Run（⌘R）。
5. 首次在 iPhone 上运行自签名 App 需要：设置 > 隐私与安全性 > 开发者模式 打开并重启；之后在 设置 > 通用 > VPN与设备管理 里信任你的开发者证书。
6. App 启动后首次会弹「允许访问本地网络」，点允许。

改完代码后也可以在终端里直接构建、安装、启动（设备已配对且本机已信任签名证书时）：

```bash
cd /Volumes/rj/code/触控板/Sender
xcodebuild -project PocketPad.xcodeproj -scheme PocketPad -configuration Debug \
  -destination 'id=<设备 UDID>' -derivedDataPath /tmp/pp_device_dd -allowProvisioningUpdates build
xcrun devicectl device install app --device <设备 UDID> /tmp/pp_device_dd/Build/Products/Debug-iphoneos/PocketPad.app
xcrun devicectl device process launch --device <设备 UDID> com.ch.pocketpad
```

设备 UDID 用 `xcrun devicectl list devices` 查看（本机这台是 `00008101-0004750C3EA1001E`）。注意：只按 ⌘R 的停止/运行不会更新手机上的包，必须重新构建；在受限终端里跑 `xcodebuild` 若报 `SwiftUIMacros.StateMacro ... malformed response`，给 `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'` 即可。

### 3. 连接

- App 里点「自动搜索局域网里的 Mac」，列表里出现「口袋触控板」后点它；或直接在输入框填 Mac 菜单栏里显示的 IP（默认端口 49200）。
- 首次连接会要求输入 **6 位配对码**：打开 Mac 菜单栏「口袋触控板」面板即可看到（只输入一次，之后手机会记住并自动验证；配对码保存在 Mac 本机，重装/清空偏好后才会变）。
- 连上后顶部状态变成 `已连接 · RTT xx ms`，连接卡片消失，整块屏幕就是触控面。Mac 端重启或切换 Wi‑Fi 后手机会自动重连，无需重新操作。
- 自然滚动 / 滚动惯性以 Mac 端为准：配对成功后 Mac 会把当前设置同步到手机设置面板，手机端修改也会立即写回 Mac。

## 手势（默认值 = MacBook 触控板默认）

| 手势 | 效果 | 对应 macOS 触控板选项 |
|---|---|---|
| 单指滑动 | 移动指针 | 光标与点按 > 跟踪速度 |
| 单指轻点 | 左键单击（带触觉反馈） | 轻点以点按 |
| 单指按住约 0.3 秒再滑动 | 按住左键拖动（拖窗口、选文字） | —（代替三指拖移） |
| 右下角轻点 | 右键（当「辅助点按」选右下角时） | 辅助点按 > 右下角点按 |
| 双指滑动 | 滚动（松手后有惯性） | 自然滚动 / 滚动惯性 |
| 双指轻点 | 右键（当「辅助点按」选双指时，默认） | 辅助点按 > 双指轻点 |
| 双指捏合 / 张开 | 缩放（原生 magnify 手势事件，Safari/预览/地图等） | 双指捏合以缩放 |
| 双指旋转 | 旋转（按约 28° 一步执行 ⌘R / ⌘L，Preview/照片可用） | 双指旋转 |
| 双指轻点两下 | 智能缩放（⌘+ 放大 / ⌘0 还原 的近似开关） | 双指轻点两下以智能缩放 |
| 双指快速左右轻扫 | 页面后退 / 前进（⌘[ / ⌘]） | 双指左右轻扫以翻页 |
| 双指滚动中抬起一根手指 | 剩下那根手指无缝接着控制指针（不触发点击） | — |
| 三指上滑 | 调度中心（Mission Control） | 调度中心 > 三指上滑 |
| 三指下滑 | 应用窗口（App Exposé） | 应用窗口 > 三指下滑 |
| 三指左滑 / 右滑 | 上一个 / 下一个桌面（原生 Dock 滑动手势事件，瞬间切换） | 切换桌面 > 三指左右轻扫 |
| 四指左滑 / 右滑 | 下一个 / 上一个最近使用的应用（⌘Tab / ⌘⇧Tab，即 macOS 的 Alt+Tab 应用切换器） | 切换应用 > 四指左右轻扫 |
| 四指捏合（四指往中间收） | 启动台 / Apps（macOS 26+ 的聚焦应用面板） | 启动台 > 四指捏合 |
| 四指张开（四指往外扩） | 显示桌面（再张开一次恢复） | 显示桌面 > 四指张开 |
| 三指轻点 | 查词（Look Up，⌃⌘D） | 查词 > 三指轻点 |

- 三 / 四指滑动的指数量由设置决定（关闭 / 三指 / 四指）：调度中心、应用窗口、切换桌面、切换应用各自可选三指或四指。默认三指负责调度中心 / 应用窗口 / 切换桌面，四指左右轻扫负责切换最近使用的应用（左滑下一个、右滑上一个，等同 ⌘Tab / ⌘⇧Tab）。同一手指数量同时绑定了「切换桌面」和「切换应用」时，优先切换应用。
- 多指滑动是「一滑触发一次」：质心移动超过约 44pt 就触发并轻振一下，手指全部抬起后才能触发下一次。四指捏合/张开按「四指到质心的平均距离」相对起始值变化 ±28% 判定。
- 双指手势会先判定类型再锁定：只有两指相对距离累计变化 ≥16%（且相对张开量 ≥16pt、明显大于质心位移）才进入缩放；两指夹角累计变化 ≥0.25rad（且弧长 ≥24pt、质心位移 ≤40pt）才进入旋转；否则一直是滚动。一旦进入缩放/旋转，本次手势剩余时间不再发滚动；一旦判定为滚动，也不会再被手指间距/角度的轻微抖动带成缩放或旋转。这样在 Chrome 里滚动和缩放不会再互相干扰（之前只要间距变化 0.25% 就发 magnify 事件，Chrome 会立刻把页面缩放）。
- 双指轻点右键与双指轻点两下智能缩放同时开启时，右键会延迟约 0.26 秒发出；若 0.45 秒内来了第二次双指轻点，则取消右键并触发智能缩放。

建议在 iPhone 上开启 设置 > 辅助功能 > 引导式访问，在 App 里连按三次侧边键开启，避免误触底部 Home 条、通知横幅和来电。

## iPhone 端触控板设置（对应 系统设置 > 触控板）

连上后点右上角齿轮打开，改动即时生效并保存在手机本地：

- **光标与点按**：轻点以点按（开/关）；辅助点按（双指轻点 / 右下角点按 / 关闭）；跟踪速度 0.4×–2.4× 滑杆（乘在单指位移上）。
- **滚动与缩放**：自然滚动、滚动惯性（这两项会通过 type 7 config 包同步到 Mac 接收端，连上时也会自动推送一次）；双指捏合以缩放；双指旋转；双指轻点两下以智能缩放；双指左右轻扫以翻页。
- **更多手势**：调度中心（关闭/三指上滑/四指上滑）、应用窗口（关闭/三指下滑/四指下滑）、切换桌面（关闭/三指左右轻扫/四指左右轻扫）、切换应用（关闭/三指左右轻扫/四指左右轻扫，默认四指，发 ⌘Tab / ⌘⇧Tab，即 Alt+Tab 应用切换）、启动台（四指捏合）、显示桌面（四指张开）、查词（三指轻点）。旧版本里把「切换桌面」设成四指的用户升级后会自动迁移为：三指切桌面、四指切应用。
- **屏幕方向 / 横屏操作模式**（v1.0.2）：在设置 →「屏幕」→「屏幕方向」里选「自动旋转」（默认，横过来就用横屏）/「竖屏」/「横屏（操作模式）」。选横屏后手机会锁定在横屏，整块屏幕变成更宽的触控板（接近 MacBook 触控板比例），界面会自动避开刘海和 Home 条，连接卡片和设置面板在横屏下可滚动；顶部状态栏会显示「横屏」徽标，底部提示精简为两行。旋转由 `AppDelegate.orientationLock` + `requestGeometryUpdate` 控制，无需重启 App。
- **连接**：Mac 地址、已发现的 Mac、断开连接。

## Mac 菜单栏设置

点击菜单栏「口袋触控板」会弹出磨砂玻璃（vibrancy）状态面板（v1.0.9 起，替代系统默认菜单）：顶部显示连接状态与本机地址，信息区显示 **6 位配对码**（可选中复制），中间是指针灵敏度（可展开选择）、自然滚动 / 滚动惯性 / 反转桌面切换方向开关，底部是检查更新、关于与退出。

- 指针灵敏度：1.2× / 1.8× / 2.4×（默认）/ 3.0× / 4.0×（与手机端「跟踪速度」相乘生效）。
- 自然滚动：默认开（手指往上推，内容往上走），手机端「自然滚动」开关改动后会同步过来。
- 滚动惯性：默认开，松手后按速度衰减继续滚约 0.5–1 秒，手机端可同步。
- 反转桌面切换方向：默认关；如果左右滑动切桌面的方向和你的预期相反就勾上。
- 检查更新…：打开「关于」窗口并立即向 GitHub 查询最新版本；有新版时菜单里也会显示「发现新版本 vX，点此查看」。
- 关于 口袋触控板…：打开关于窗口（见下节）。

设置保存在 UserDefaults（`~/Library/Preferences/` 下），重启保留。

## 关于页、检查更新与打赏（v1.0.4 起）

两端都内置了「关于」页：

- **入口**：Mac 菜单栏 →「关于 口袋触控板…」/「检查更新…」；iPhone → 设置（右上角齿轮）→「关于」→「关于 口袋触控板」。
- **内容**：应用图标、中文名、版本号胶囊、「检查更新」「更新记录」按钮，以及四张卡片——作者（`chao-a-chao`）、开源仓库（`pocketpad`）、赞助支持（打赏作者）、意见反馈（GitHub Issues）。
- **内部更新（应用内完成，不跳网页）**：请求 GitHub API `repos/chao-a-chao/pocketpad/releases/latest`，把 `tag_name` 与当前 `CFBundleShortVersionString` 按数字段比较。有新版会显示更新说明和「立即更新到 vX」按钮；已是最新会提示「已是最新版本」；网络失败给出错误提示和「打开 Releases 页面」。Mac 端启动 3 秒后还会静默检查一次，有新版直接在菜单里提示。
  - **Mac 端（v1.0.8 起自动安装）**：点「立即更新到 vX」→ 应用内显示下载进度 → 下载 `Mac-Computer.zip` → 与 GitHub Releases API 给出的 `sha256` 摘要比对校验（不一致或缺失都取消更新）→ 解压并校验包内 `CFBundleIdentifier` / 版本号 / `codesign` 签名 → 在应用所在目录原子替换 `.app`（失败自动回滚、保留备份）→ 自动重新启动新版本。若当前是从下载目录/App Translocation 运行或对所在目录没有写权限，会给出明确提示并保留「查看发布页」兜底。隐藏参数 `PocketPadReceiver --update-now` 可无界面执行完整自更新（便于冒烟测试）。
  - **iPhone 端（应用内下载更新包）**：点「立即更新到 vX」→ 应用内显示进度把 `.ipa` 下载到本机 Documents → 若安装了 AltStore / SideStore 可直接一键交给它们安装，否则用系统分享面板存储或用 Sideloadly 安装（iOS 系统不允许 App 自行覆盖安装自身）。
- **更新记录**：拉取最近 15 个 Release，显示版本号、日期、更新说明、发布页链接，并标出当前版本。
- **界面风格**：关于页、赞助页、更新记录页均采用 Apple 原生控件与设计规范——iPhone 用 `List(.insetGrouped)`、SF Symbols、系统语义色；Mac 用 `Form(.grouped)` 与标准按钮，自动跟随系统深浅色。
- **打赏作者**：已内置作者的微信支付收款码（v1.0.5 起）：
  - Mac：图片在 `packaging/sponsor/sponsor_wechat.png`，打包脚本自动复制进 `Contents/Resources/`；
  - iPhone：图片在 `Sender/PocketPad/Assets.xcassets/SponsorWechat.imageset/`；
  - 如需增加支付宝，按同样方式放 `packaging/sponsor/sponsor_alipay.png` 与 `Assets.xcassets/SponsorAlipay.imageset/` 即可；
  - 未配置任何收款码时显示「打赏方式即将上线 + 去 GitHub 点 Star」的占位卡片。
- **命令行自检**：`PocketPadReceiver --check-update` 会无界面执行一次检查更新与更新记录拉取并打印结果（便于验证 API 解码与网络）。


## 协议（32 字节，小端）

| 偏移 | 大小 | 字段 | 说明 |
|---|---|---|---|
| 0 | 4 | magic | `PPAD` |
| 4 | 1 | version | 1 |
| 5 | 1 | type | 1 指针 / 2 按键 / 3 滚动 / 4 ping / 5 pong / 6 手势 / 7 配置 |
| 6 | 1 | fingers | 触点数量 |
| 7 | 1 | buttons | 保留 |
| 8 | 4 | seq | 发送序号 |
| 12 | 8 | t0 | 发送端单调时钟（微秒），ping/pong 用来算 RTT |
| 20 | 4 | a | 指针: dx；按键: 0 左 1 右；滚动: dx（pt）；手势: 手势码（见下）；配置: key 1 自然滚动 / 2 滚动惯性 |
| 24 | 4 | b | 指针: dy；按键: 1 按下 0 抬起；滚动: dy（pt）；手势: 数值（缩放为 log 比例增量，旋转为弧度增量）；配置: 1 开 0 关 |
| 28 | 4 | c | 滚动: phase 1 开始 / 2 进行 / 3 结束；手势: 缩放/旋转的 phase 1/2/3 |

手势码（type 6）：1 调度中心 / 2 应用窗口 / 3 上一个桌面 / 4 下一个桌面 / 5 显示桌面 / 6 启动台 / 7 查词 / 8 捏合缩放 / 9 旋转 / 10 页面后退 / 11 页面前进 / 12 保留 / 13 智能缩放。

`Packet.swift` 在两端各有一份，改协议时两边同步。

## 已知限制（第一版刻意不做的）

- 触摸上报按 60Hz 走（iPhone 13 没有 ProMotion），下一步用 `coalescedTouches` 提采样率。
- 没有压感；「点按力度 / 用力点按」不做；后续可以用 `UITouch.majorRadius` 估接触面积做轻/重按区分。
- 还没做的原版手势：**两指从右边缘左滑呼出通知中心**（试过点击菜单栏时钟的方案，在接收端进程里不稳定，已去掉）、三指拖移（本机 `TrackpadThreeFingerDrag = 0`，未开启；拖拽用长按拖动代替）、五指手势。
- 捏合缩放走原生 magnify 手势事件（`kCGSEventGesture` + `kIOHIDEventTypeZoom`，字段 55/110/113/132，macOS 27 + Safari 实测有效），不是 ⌘+滚动；不支持缩放的 App 里不会有反应。
- 旋转：原生 rotate 手势事件试了几组字段都没能生效，所以退化为按角度累计、每约 28° 发一次宿主的旋转快捷键（Preview 用 ⌘R / ⌘L，Photos 用 ⌘R / ⌥⌘R），不是像素级平滑旋转。
- 智能缩放：原生 smart magnify 事件同样无法合成，退化为「⌘+ 三档放大 / ⌘0 还原」的开关近似。
- 通知中心、控制中心、聚焦等菜单栏图标点击类操作没有做；「轻点以点按」「辅助点按」「跟踪速度」只在手机端生效，Mac 菜单里保留原有的灵敏度/自然滚动/惯性/反转桌面方向。
- 调度中心 / 应用窗口 / 启动台走 Dock 的 `CoreDockSendNotification`（`com.apple.expose.awake` / `expose.front.awake` / `launchpad.toggle`，macOS 27 实测有效）；切换桌面用原生 Dock 滑动手势事件（`DockSwipe.swift`，macOS 27 实测有效，含 macOS 27+ 需要的 IOHID 负载增强，参考 jurplel/InstantSpaceSwitcher）；事件构造失败时自动退回 `Ctrl+↑/↓/←/→` 快捷键。
- 显示桌面：macOS 26+ 不再响应 `com.apple.showdesktop.awake`，所以改为「隐藏所有其他常规 App，再触发一次恢复」的近似实现（macOS 27 实测隐藏/恢复成对生效）；如果你在隐藏状态下手动点开了某个 App，再张开一次仍会清掉隐藏列表。
- 三指轻点查词发的是系统默认快捷键 `⌃⌘D`，如果系统里关掉了这个快捷键就不会有反应。
- 合成事件在登录窗口、锁屏、部分安全输入框里无效，这是 `CGEventPost` 的边界。
- 长按拖动有 0.32 秒等待；如果觉得累，后续改成「轻点后快速再按住即拖动」。
- 横屏操作模式（v1.0.2）：新增「屏幕方向」设置与横屏自适应布局，已装到 iPhone 13 真机。iOS 端切到后台会断开，回前台自动重连（当前实现是回前台后连接仍在，UDP 无连接状态，直接继续发包即可）。
- 关于页与内部更新（v1.0.4）：两端新增关于页（检查更新 / 更新记录 / 作者 / 开源仓库 / 赞助支持 / 意见反馈）。
- 苹果风格与打赏（v1.0.5）：关于页 / 赞助页 / 更新记录页改为 Apple 原生风格；内置作者的微信支付收款码，Mac 与 iPhone 两端「赞助支持」均可直接扫码打赏。
- 应用内自动更新（v1.0.8）：Mac 端关于页点「立即更新」即可在应用内下载、校验并替换安装后自动重启（已用 1.0.6 → 1.0.7 实测通过）；iPhone 端应用内下载 ipa 后交给 AltStore / SideStore 或分享面板安装。
- 磨砂玻璃界面（v1.0.9）：Mac 菜单栏下拉改为 `NSPopover` + `NSVisualEffectView`（`.popover` / `behindWindow`）的磨砂玻璃状态面板，开关、灵敏度展开、悬停高亮均为原生观感；关于窗口改为透明标题栏 + `.underWindowBackground` 磨砂材质 + 半透明圆角卡片。
- 四指切换应用（v1.0.10 起，v1.0.12 改为 ⌘Tab）：四指左滑 / 右滑发送协议手势 15 / 14，Mac 端合成为 `⌘Tab` / `⌘⇧Tab`（macOS 的 Alt+Tab 应用切换器，切换最近使用的应用），默认绑定四指；「更多手势」新增「切换应用」选项（关闭 / 三指 / 四指），可自由改绑；旧数据里「切换桌面 = 四指」会自动迁移为三指切桌面 + 四指切应用。v1.0.12 把之前的 `⌃Tab` 标签页切换改成 `⌘Tab` 应用切换，旧设置键 `tp.tabSwipe` 自动迁移到 `tp.appSwipe`。
- 辅助功能授权提示（v1.0.13 / v1.0.14）：Mac 端启动时若尚未获得「辅助功能」授权（常见于应用内更新替换 .app 后系统收回权限），会自动把「系统设置 › 隐私与安全性 › 辅助功能」打开并置前（每个版本只触发一次），面板上也会显示「辅助功能未授权」；在列表里勾选「口袋触控板」（不在列表里就点 + 添加 /Applications/口袋触控板.app）后无需重启，1 秒内自动恢复响应。新增 `--dump-trust <文件>` 便于排查。
- 检查更新错误提示（v1.0.11）：iPhone 端把 `NSURLErrorDomain -1200`（TLS 握手被中断）/ `-1001`（超时）等网络错误翻译成中文原因与排查提示，失败卡片新增「重试」按钮；新增 `--check-update`、`--net-probe` 启动参数便于在真机 `devicectl --console` 下排查网络（手机所在 Wi‑Fi 若无法访问 GitHub，检查更新会失败，属网络问题而非 App 故障）。
- 连接可靠性、配对与同步（v1.0.15）：新增 6 位配对码认证（未配对设备的输入直接丢弃）、指针包携带按键掩码并配合 1 秒无包超时释放防止卡键、手机切后台/锁屏自动收尾手势、pong 超时自动重连、收包与事件合成移出主线程并移除 usleep 阻塞、自然滚动/滚动惯性以 Mac 为准同步到手机、手势绑定冲突自动关闭另一项、Mac 面板显示配对码、自动更新增加 GitHub 资源 sha256 校验。
- 水平滚动方向如果和你的预期相反，告诉我，把 `EventSynthesizer.postScroll` 里 `wheel2` 的符号翻一下即可。

## 下一步路线

1. 你先在真机上跑一遍 v4：重点试双指捏合缩放、双指旋转、双指左右轻扫翻页、右下角右键、双指轻点两下智能缩放，以及设置面板里把调度中心/应用窗口/切换桌面改成四指后的手感。
2. 把延迟（App 顶部 RTT）、跟踪速度、长按时间这几个数告诉我，再调默认值。
3. 如果手感可以接受：加 `coalescedTouches`、压感估计、通知中心手势（换一条不依赖菜单栏点击的实现路径）。
4. 如果 WiFi 延迟是瓶颈：换 USB 有线通道（usbmuxd / PeerTalk）或做 BLE HID 版本（iPhone 直接伪装蓝牙鼠标，Mac 不用装任何东西，但只能做相对位移 + 按键 + 滚轮）。

---

## 许可协议

本项目采用 [PolyForm Noncommercial License 1.0.0](./LICENSE)（源代码可见，非 OSI 开源协议）：

- **允许**：个人学习、研究、测试、娱乐等非商业用途，可修改并按相同条款分发（须保留 [LICENSE](./LICENSE) 与版权声明）。
- **禁止**：任何商业用途。
- **商业授权**：商业使用须事先取得作者书面授权，请通过 [GitHub Issues](https://github.com/chao-a-chao/pocketpad/issues) 联系作者。

第三方代码：`Receiver/Sources/PocketPadReceiver/DockSwipe.swift` 参考了 [jurplel/InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher)（MIT 协议），该部分继续适用 MIT 协议，详见 [THIRD-PARTY-NOTICES.md](./THIRD-PARTY-NOTICES.md)。
