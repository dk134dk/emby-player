# Emby Player 验证版

Emby 播放器的「播放链路验证版」MVP：一套 Flutter 代码出 Windows +
Android（手机 / 平板）。目标是先验证登录 → 浏览 → 直连播放 → 进度
回传这条链路在真实服务器和真实片源上是否稳定，界面只做够用的程度，
不追求复刻任何现有 App 的外观或素材。

## 功能（本版已实现）

- **服务器登录**：地址 / 用户名 / 密码；地址自动规范化
  （`http://192.168.1.10:8096`、`https://域名/emby`、不写协议头、
  带尾斜杠都可）；登录态持久化，重启自动恢复；可退出登录。
- **媒体库**：媒体库列表 → 海报墙（海报 / 名称 / 年份 / 续播进度条），
  列数按宽度自适应：手机 3 列、横屏/小平板 4 列、平板 5 列、
  Windows 窗口 6–8 列。
- **详情页**：简介 / 年份 / 评分 / 时长；电影直接播放；
  剧集列出全部集数选集播放；有进度时显示「继续播放 时间」和进度条。
- **播放**：media_kit（libmpv）直连播放（Direct Play 优先，
  服务器不支持直连时才用转码地址兜底）；播放/暂停、进度拖动、
  时间显示、全屏（自适应控件）；字幕切换（内嵌字幕 + 服务器
  外挂字幕）、音轨切换、倍速（0.5x–2x）。
- **进度回传**：开始播放、每 10 秒、暂停/切后台、退出播放时
  向 Emby 上报；下次打开按 `PlaybackPositionTicks` 断点续播。

## 技术与取舍

- Flutter + media_kit / media_kit_video / media_kit_libs_video
  （libmpv，两端共用内核）；网络用 `http`；状态管理只用
  StatefulWidget，未引入重型框架。
- 登录 token 存在 `shared_preferences`（本地明文存储）——这是
  验证版的取舍，正式发布前应换 `flutter_secure_storage`。
  密码不落盘，只在登录时发送一次。
- 海报和播放流地址带 `api_key` 查询参数而不是只靠请求头，
  避免服务器 302 跳转（反代 / STRM 网盘直链）时丢头导致 401。
- 媒体库条目请求未设置 `Recursive=true`：按库 ParentId 非递归
  列出顶层电影/剧集，避免把每一集平铺进海报墙；合集（BoxSet）
  等文件夹型条目本版不处理。
- Android 已加 `INTERNET` 权限和 `usesCleartextTraffic=true`，
  以便连接局域网 http 服务器。
- 代码使用了当前 Flutter stable 的 `material_ui` 包
  （`pubspec.yaml` 中 Dart SDK 约束为生成工程时的版本），
  构建请用最新 stable Flutter。

## 构建

前置：安装最新 stable 版 Flutter 并通过 `flutter doctor`。

```bash
flutter pub get
flutter analyze
flutter test
```

Windows 版（必须在 Windows 上构建，Linux/macOS 无法交叉编译）：

```bash
flutter build windows --release
# 产物：build/windows/x64/runner/Release/（整个目录一起分发）
```

Android 版（需要 Android SDK）：

```bash
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk
# 注：release 包默认用 debug 签名，仅适合自测安装。
```

也可以把本仓库推到 GitHub 私有仓库，用自带的
`.github/workflows/build.yml` 在 windows / ubuntu runner 上
自动构建并下载 artifact。注意：该 workflow 尚未在真实 GitHub
环境验证过，首次运行如失败请看 Actions 日志调整。

## 测试填法（DK 实测时）

1. 打开 App，服务器地址填你自己的 Emby 地址，例如
   `http://192.168.x.x:8096` 或你的反代域名（带 `/emby` 路径也可）。
2. 输入用户名和密码登录（账号信息只存在本机，不要发到聊天里）。
3. 进入媒体库，点一部电影播放，重点观察：
   - 能否起播、拖动进度是否流畅、4K/HDR/高码率是否卡顿或偏色
   - ASS/外挂字幕是否显示、音轨切换是否正常
   - 退出后重进是否从断点继续，Emby 网页端进度是否同步
   - 剧集选集播放、平板/Windows 窗口缩放时海报墙列数是否合理
4. 把出问题片源的格式（容器/编码/字幕类型）和现象记下来反馈。

## 已知限制（本版未做 / 未验证）

- 未在真实 Emby 服务器上验证（开发环境无测试账号），
  API 按 Emby 官方接口约定实现，实测可能暴露兼容问题。
- Windows exe 和 Android APK 未在开发机实际构建：
  开发机是 Linux 且无 Android SDK。已验证的是
  `flutter pub get` + `flutter analyze`（无问题）和单元测试。
- 只支持单个服务器；无聚合搜索、收藏、继续观看聚合页、弹幕、
  双字幕、离线下载、ExoPlayer 第二内核（均为后续阶段）。
- 媒体库最多拉取前 200 条（`Limit=200`），未做分页/搜索筛选。
- HDR / 杜比视界效果取决于设备、驱动和片源，需实机验证；
  Windows 端色调映射、Android 端硬解都可能与预期有出入。
- 播放失败时只显示错误信息，无自动重试/切转码的复杂策略。
