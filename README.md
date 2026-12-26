# 少年先生的电台 · Radio

原生 macOS 订阅式网络收音机。应用不内置任何电台源，所有电台均来自用户订阅的链接；支持 M3U / M3U8 / PLS / XSPF / ASX / JSON 列表、EPG 节目单、收藏、菜单栏常驻与台标两级缓存。

## 功能

- **订阅方式**
  - 从链接订阅：粘贴电台列表 URL，支持 M3U / M3U8 / PLS / XSPF / ASX / JSON；可另填节目单（XMLTV / JSON）地址
  - 导入本地列表：选择本地列表文件直接解析，名称与节目单可选
- **浏览与检索**
  - 搜索：在全部电台中按名称、分类、标签检索
  - 发现：按国家 / 地区分组浏览
  - 广播：已订阅电台，顶部筛选条在全部 / 各订阅 / 收藏之间切换
  - 收藏：侧边栏独立入口，集中展示已收藏电台
  - 订阅源：订阅源管理（刷新、编辑名称与节目单地址、移除订阅源）
- **播放**：AVPlayer 播放普通音频流与 HLS（`.m3u8`），http / https 均可；暂停 / 继续、音量、收藏当前电台
- **节目单（EPG）**：解析 XMLTV / JSON，显示当前与接下来节目；源不可用时不影响列表播放
- **菜单栏**：常驻原生收音机图标，菜单含当前电台、暂停 / 继续、停止、刷新全部订阅、打开主窗口、退出；关闭主窗口后应用仍驻留菜单栏
- **台标缓存**：内存 NSCache + 本地磁盘两级缓存；启动 / 刷新后后台批量预取台标，电台移除后同步清理不再被引用的磁盘缓存
- **iCloud 同步**：收藏与订阅源写入 iCloud Drive 的 `少年先生的电台/sync.json`，由系统云盘在多台 Mac 间自动同步；收藏取并集，订阅按地址去重合并；侧边栏云图标可查看同步状态并手动同步。电台列表与节目单属可重新拉取的缓存，不纳入同步
- **深浅色双外观图标**：`AppIcon.icon` 为 Icon Composer 分层格式，浅色 / 深色两套互斥显示，跟随系统外观自动切换
- **桌面小组件**：中号 WidgetKit 小组件，在桌面展示当前电台与收藏电台

## 系统要求

macOS 15.0 及以上（Apple Silicon，arm64）。

## 构建

```bash
xcodegen generate
xcodebuild -project Radio.xcodeproj -scheme Radio -configuration Release \
  -derivedDataPath build/dd-rel -destination 'platform=macOS' build
```

产物：`build/dd-rel/Build/Products/Release/Radio.app`（含 `RadioWidget.appex` 桌面小组件）。

安装：

```bash
ditto "build/dd-rel/Build/Products/Release/Radio.app" /Applications/少年先生的电台.app
open "/Applications/少年先生的电台.app"
```

## 数据位置

订阅、电台、收藏与节目单保存在：

```
~/Library/Application Support/电台/radio.json
```

台标磁盘缓存目录：`~/Library/Application Support/电台/logos/`。

iCloud 同步快照（收藏 + 订阅源）：`iCloud Drive/少年先生的电台/sync.json`。

## 目录结构

```
Sources/
  main.swift      AppKit 手动入口（NSApplication + delegate）
  App.swift       AppDelegate、菜单命令、主窗口、深链
  Models.swift    电台 / 订阅源 / 节目单 / 持久化快照模型
  Parser.swift    列表解析（M3U/PLS/XSPF/ASX/JSON）与 EPG 解析
  Store.swift     订阅、收藏、检索、分组、缓存同步
  Player.swift    AVPlayer 播放控制
  StatusBar.swift 菜单栏常驻项
  LogoCache.swift 台标内存 + 磁盘两级缓存
  Sync.swift      iCloud Drive 同步快照与合并
  Views.swift     侧边栏、列表、播放栏等界面
Widget/           桌面小组件扩展（RadioWidget.appex）
Support/          Info.plist 模板
Entitlements/     主 App 与 Widget 签名权限
AppIcon.icon/     Icon Composer 图标工程（icon.json + 浅色/深色 PNG）
project.yml       XcodeGen 工程定义
```

## 版本

当前 1.13.23（build 102）。
