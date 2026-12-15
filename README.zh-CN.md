# CamPort

[English](README.md) | **简体中文**

CamPort 是一个本地优先、跨平台的 Sony 相机照片浏览与导入应用，使用 Flutter
构建。它通过 Wi-Fi 连接相机，按需读取媒体信息，只传输用户选择的原片，不会把
整张存储卡拷到手机。

## 为什么做 CamPort

现有 Sony 相机应用对老机型仍有明显缺口：

- **Imaging Edge Mobile**：连接与图传偏慢，切到后台后容易断开。
- **Monitor+**：部分功能付费，连接慢且容易失败。
- **Creators' App**：不支持第一代 ZV-E10 这类老机型。

CamPort 聚焦快速连接、按需元信息浏览和可靠的原片导入。遥控拍摄与实时监看不在
首版范围内。

## 功能

### 连接

- 解析 Sony `W1:` 与标准 `WIFI:` 二维码，通过平台 Wi-Fi API 加入相机热点。
- 只在本地网络内做 SSDP 发现，不扫描任意地址。
- 从凭证库重连已保存相机，并在复用会话或导入队列前核对相机身份。
- 建立 PTP/IP 命令/事件通道，兼容 Sony Smartphone Connect 内容传输协商。

### 图库与预览

- 元信息分页读取：首批 8 条，之后默认每页 20 条；可在图库显示设置中调整。
- 缩略图按可见区域按需加载，带并发上限、内存预算和磁盘缓存；不会解码原片来生成
  缩略图。
- 支持 RAW、JPEG、PNG、MP4 格式筛选，同名 RAW/JPG/PNG 合并，以及按拍摄日期的
  日历。
- 深色全屏预览支持左右滑动、缩放、位置计数和逐文件导入状态。
- 缩略图与预览按需解析[拍摄方向](docs/research/sony-ptpip-protocol.md#拍摄方向)，
  在转码时只归正一次，原片字节保持不变。

### 导入

- 只下载用户选择的原片，保持源字节，不缩放、不转码、不重编码。
- 使用 `.part` 临时文件并在校验后发布，失败可回滚；持久化队列支持暂停、取消、
  重试和重启恢复。
- Android 走共享存储并核对实际保存结果。
- Android / iOS 通过原生通道支持后台传输。

## 当前状态

CamPort 以 Android 优先，iOS 仅保留编译检查，不再构建或发布 macOS/Windows
桌面端。第一代 Sony ZV-E10 是参考机型。协议、队列和界面行为
已有自动化测试覆盖；连接、元信息、缩略图与方向链路已在真实 ZV-E10 上核对。完整
硬件验收和性能基线仍在进行中，因此暂不宣称广泛机型兼容或比同类应用更快。

遥控拍摄、实时监看、相机设置修改、USB/MTP 导入和评分写回不在首版范围内。

## 真机已验证

2026-12-13，第一代 ZV-E10 与 Android 真机确认：

- 可进入 PTP/IP 内容传输，并分页调用 `GetObjectInfo`。
- `GetThumb` 返回约 160×120 的 JPEG，且不含 EXIF 方向。
- 原片 ARW/JPG 的 EXIF 方向可读（竖拍 `8`、横拍 `1`）；`ObjectInfo` 宽高恒为
  6000×4000。
- `GetObjectPropList` 只返回标准 MTP 属性；`0xDCD3` 是 `ImageBitDepth`，不是
  方向。

完整证据与实现说明见 [Sony PTP/IP 协议核对](docs/research/sony-ptpip-protocol.md)。

## 架构

- Flutter 界面覆盖 Android 与 iOS（Android 为主目标）。
- `CameraSession` / `CameraAdapter` 端口把能力与协议解耦。
- `PtpIpTransport` 与 `SonyPtpCameraAdapter` 实现 PTP/IP 和 Sony 厂商操作。
- `ThumbnailRepository` 负责按视口加载和有界缓存。
- 持久化传输队列协调各平台的后台通道。

## 项目标识

| 项目 | 值 |
| --- | --- |
| 用户可见名称 | CamPort |
| 仓库 | `chillcharlie357/camport` |
| Dart 包名 | `camport` |
| 当前版本 | `0.1.0+1` |
| Android applicationId / namespace | `com.example.camport` |
| iOS bundle identifier | `com.example.camport` |
| 原生方法通道 | `camport/transfer_background` |

包名与应用 ID 统一使用 `camport`；CamPort 不使用 Sony 或 Imaging Edge 商标。

## 快速开始

### 环境要求

- 与 `pubspec.yaml`（`sdk: ^3.13.4`）匹配的 Flutter SDK。
- Android 构建需要 Android SDK 与 JDK。

### 构建与测试

```sh
source scripts/dev.sh
tool/flutterw --no-version-check pub get
scripts/check.sh
tool/flutterw --no-version-check build apk --debug
```

`scripts/dev.sh` 设置 `JAVA_HOME`、共享 Android SDK 和共享缓存；
`tool/flutterw` 解析固定版本的 Flutter SDK 并关闭版本检查。
`scripts/check.sh` 依次运行 CI 的格式检查、静态分析、Flutter 测试和 Python 测试。
终端只显示摘要，完整输出保存在 `output/logs/check-*.log`。

Android 调试阶段可开启 verbose 日志并构建 debug 包：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check build apk --debug \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

debug 构建使用单独的启动图标，应用右下角有低透明度 `DEBUG` 标记；
release 构建两者都不显示。

### 多个 Git worktree 共用工具链

每个新 worktree 首次运行一次，让它生成自己的 `.dart_tool/` 和插件配置：

```sh
./tool/flutterw --version
./tool/flutterw pub get --offline
./tool/flutterw analyze --no-pub
./tool/flutterw test --no-pub
```

默认共用 `~/.pub-cache` 和 `~/.gradle`，可用 `PUB_CACHE` 与
`GRADLE_USER_HOME` 覆盖。Android SDK 依次读取 `ANDROID_HOME` /
`ANDROID_SDK_ROOT`，再查找常见的用户目录。

## 文档

- [文档索引](docs/README.md)
- [需求与验收标准](docs/requirements/sony-camera-requirements-and-acceptance.md)
- [重连、图库与导入规格](docs/requirements/android-reconnect-gallery-import-spec.md)
- [架构决策记录](docs/adr/)
- [结构化诊断与日志 schema](docs/observability/README.md)
- [Sony PTP/IP 协议核对](docs/research/sony-ptpip-protocol.md)
- [Wiki](docs/wiki/Home.md)：功能、路线图、连接与兼容状态。

## 仓库结构

```text
lib/        Flutter 应用、领域模型、端口与协议适配器
test/       单元测试与组件测试
docs/       需求、ADR、调研与 Wiki 源文件
android/    Android 平台壳与后台传输
ios/        iOS 平台壳与后台传输
macos/      macOS 平台壳
windows/    Windows 平台壳
tool/       Flutter SDK 包装脚本
scripts/    共享开发环境
```

## 参与贡献

- Issue 统一记录在 GitHub Issues；见 `docs/agents/issue-tracker.md`。
- 使用 `docs/agents/triage-labels.md` 中的标准标签。
- 提交 PR 前运行 `analyze` 与完整测试。
- 诊断日志统一写成 `assert(devLog(...))`；CI 会检查源码约定与 release APK
  的 AOT snapshot。

## 安全与隐私

- 本地优先，浏览和导入不依赖云账号。
- Wi-Fi 密码只向平台传递一次，不落盘、不写日志。
- 应用只读：不删除文件、不触发拍摄、不修改相机设置。
- 只有 `GetThumb` 数据进入图像解码器；缩略图生成不解析 RAW。
- 诊断日志不会进入 release 包，并由 CI 校验。

## 诊断与可观测性

Debug/Profile 构建输出带稳定 `CAMPORT_EVENT ` 前缀的结构化 JSON Lines 事件。
事件带操作、会话、图库扫描和导入任务关联 ID，因此连接、PTP、元信息、图库、
缩略图、预览与队列阶段不依赖自由文本匹配。

```sh
scripts/device-status.sh --events 5 --summary
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

连接多台设备时用 `--serial SERIAL` 指定目标。仅在需要保存当前屏幕时给
`device-status.sh` 加上 `--screenshot output/screen.png`。

异常 message 与 stack 需要 `--dart-define=CAMPORT_VERBOSE_LOG=true`，输出前会先
脱敏。仓库中的 [schema 与字段目录](docs/observability/log-schema.json) 由自动
测试和 Dart 源码保持一致。release 构建会移除所有 `assert(devLog(...))`，CI
还会拒绝包含诊断前缀的 APK。

## 许可

仓库目前没有 LICENSE 文件。在添加许可证之前，源码不按开源许可证提供。

## 致谢

- [libgphoto2](https://github.com/gphoto/libgphoto2)：PTP 与 PTP/IP 参考定义。
- Dart 的 `image`、`archive`、`crypto`、`xml` 与 `mobile_scanner` 包。
- Sony 与 CIPA 公开的 PTP/IP 协议资料。
