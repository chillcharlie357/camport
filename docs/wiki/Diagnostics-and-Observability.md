# 诊断与可观测性

CamPort 在 Debug/Profile 构建中输出带 `CAMPORT_EVENT ` 前缀的 JSON Lines 诊断事件。事件用于定位连接、PTP、图库扫描、缩略图、预览和导入队列问题；release 构建不包含这些日志。

## 事件结构

每条事件包含版本、序号、UTC 时间、级别、事件名和状态，并按需携带：

- `op_id`：一次用户操作或后台任务。
- `session_id`：一次相机会话。
- `scan_id`：一次图库扫描。
- `job_id`：一个导入任务。
- `duration_ms`：阶段耗时。
- `fields`：schema 白名单内的补充字段。
- `error`：失败阶段、错误类型、稳定错误码、可重试性和脱敏栈信息。

完整事件目录与字段白名单见仓库中的 `docs/observability/log-schema.json`，设计说明见 `docs/observability/README.md`。

v5 相机网络事件与字段以 [`log-schema.json`](../observability/log-schema.json) 为准，字段语义与分组见 [结构化诊断日志](../observability/README.md)。路由模式与“暂时无法上网”提示由原生返回给 Dart 并驱动界面，不新增独立路由事件。休眠自动重连耗尽或终止失败（身份不匹配、凭据缺失、WEP 等）时发送 `connection.failed`，带 `fields.source=auto_reconnect`、`fields.retries` 和 `stage=auto_reconnect`；回前台触发的立即重试也计入 `retries`。临时文件清理仍通过队列返回值与界面反馈呈现。

## 采集与摘要

```sh
scripts/device-acceptance.sh --events 50 --json --system-context
scripts/device-status.sh --events 5 --summary
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

`device-acceptance.sh` 一键打印设备状态、保存最近 50 条 `CAMPORT_EVENT` 到
`output/logs/device-acceptance-<timestamp>.log` 并输出摘要。`--events 0` 采集
完整当前缓冲区，`--follow` 持续采集到 Ctrl-C 后再摘要，`--json` 写入同名 JSON
摘要，`--screenshot output/screen.png` 保存当前屏幕，多台设备时用
`--serial SERIAL` 选择，`--system-context` 在主日志旁写入
`${output%.log}.system.log`，只保留 CamPort PID、前台服务筛选字段、屏幕/电源
状态和事件时间窗内的 `PowerManagerService`/`greeze`/`camport:transfer` 行
（最多 200 行）。`device-status.sh`、`capture-logs.sh` 和 `summarize_logs.py`
仍可按需单独使用。

摘要工具会校验事件 schema，按关联 ID 聚合，优先展示错误，并统计 P50/P95/最大耗时。坏 JSON、未知事件或未知字段会返回非零退出码。

本机调试优先使用 Flutter 热重载，不必每次构建并安装 APK；需要异常 message
和 stack 时带上 verbose 参数：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check run -d <device-id> \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

在 Flutter 终端按 `r` 热重载、按 `R` 热重启。需要独立安装包时再构建 debug APK 并安装：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check build apk --debug \
  --dart-define=CAMPORT_VERBOSE_LOG=true
adb -s <adb-serial> install -r build/app/outputs/flutter-apk/app-debug.apk
```

debug 构建使用带 `DEBUG` 角标的独立图标，应用右下角也显示低透明度 `DEBUG` 标记；release 构建两者都不显示。它们可用于确认手机上当前运行的是开启 verbose 的 debug 包。

## 隐私边界

日志不记录 Wi-Fi 密码、令牌、二维码原文、SSID、原始文件名、完整 URL、绝对路径或图片字节。主机只保留网段形式，单条记录最大 16 KiB。
`--system-context` 旁路日志不保存完整 `dumpsys` 或完整 logcat，只保留匹配的精简系统行；分享前仍应检查进程名、包名等系统信息。

## 真机 UI 稳定定位

连接页和首页的关键按钮、已保存相机卡片使用 Flutter
`Semantics(identifier: ...)`，在 Android 无障碍树中映射为 `resource-id`。常用
ID：

- 首页与入口：`scan-connect`、`search-camera`、`scan-qr`、
  `search-connected-wifi`、`manage-connections`、`other-connections`、
  `manual-connect`、`open-wifi-settings`
- 相机列表与弹层：`saved-camera-<id>`、`discovered-camera-<id>`、
  `forget-saved-camera-<id>`、`manage-disconnect`、`manage-reconnect`、
  `manage-forget`、`confirm-forget-camera`
- 连接与重连状态：`auto-reconnect-retry`、`auto-reconnect-stop`、
  `cancel-connection`、`connection-retry`、`connection-rescan`

`<id>` 由相机记录 ID 转义生成：非字母数字或 `._-` 的字符替换为 `-`。真机验收
优先用 ID 定位，不依赖截图坐标：

```sh
adb shell uiautomator dump /sdcard/window.xml
adb shell cat /sdcard/window.xml
```

## 真机排查

USB 调试连接的是手机，不是相机。抓日志前先看 `scripts/device-status.sh` 输出的包名、版本和前台窗口；USB 验收需要新装正式 `com.example.camport`，不能沿用诊断包。再用 `scripts/device-status.sh --summary` 查看已输出的事件。一次完成设备快照、日志保存和摘要时运行 `scripts/device-acceptance.sh`；持续采集日志时运行 `scripts/capture-logs.sh --serial <adb-serial>`。

按症状取最小证据：

| 现象 | 先看什么 | 常见误判 |
| --- | --- | --- |
| 画面清楚但来源不是相机 JPEG | `preview.loaded` 的 `source`、`quality`、`image_width`、`image_height`。再对照 `preview.stage` 的 `stage` 和 `method` | 把 ARW 的内嵌预览当成相机提供的 JPEG 压缩预览。`compressed` 也可能来自已导入原片；请求失败时界面仍可回退缩略图 |
| 纯 JPEG 只有缩略图或出现清晰图但不知来源 | 对照 `preview.stage` 的 `method=cameraJpeg`、`preview.loaded` 的 `source=cameraJpeg`，以及 `ptp.command.completed` 中 `operation=0x9803`、`received_bytes`、`elapsed_ms` | 不要把 120×160 的 `GetThumb`/`0xD8B1` 当成清晰预览；`0x9803` 的 `command_ms` 只含传输，不能当端到端预览延迟。`0x9211` 返回成功和正确长度却重复文件头，也不能记为尾读命中 |
| JPEG 显示「同拍 RAW 内嵌预览」 | `preview.loaded` 的 JPEG 文件 ID、`source=pairedRaw` 和 `quality=embeddedPreview`。远程分段与 `embedded_disk_cache` 记录对应 RAW 文件 ID | 只按 JPEG 文件 ID 查 `preview.range` 会漏掉借用的 RAW 流量 |
| 重开预览很快但 `cached=false` | `preview.loaded.cached` 只标记请求前同步命中。再查 `preview.stage` 中的 `disk_cache`、`embedded_disk_cache` 和 `preview.prefetch` | 把磁盘命中或正在进行的预取计作相机冷加载。统计实际传输要对照 `preview.range`，逻辑分段数可能包含前缀复用 |
| 快速翻图后迟迟不出图 | 先按 `file_id` 查看 `preview.stage` 的 `stage=viewer_queue`、`queue_wait_ms`、`prefetched`，再看 `ptp.command.completed` 的命令排队和执行耗时 | 两处排队时间来自不同层级。`result=cancelled` 表示该阶段因切图等原因停止。已发出的命令仍可能返回数据 |
| 已看到缩略图但预览仍在加载 | 用相同 `op_id` 对照 `preview.requested`、`preview.stage` 的 `stage=first_frame` 和 `preview.loaded`，分别记录 `source` 与 `elapsed_ms` | 首帧是当前图首次显示缩略图或预览的 Flutter 帧回调。`preview.loaded` 表示最终资源就绪，可能早于绘制，也可能晚于缩略图首帧 |
| 分段停在旧偏移，或拖慢很长时间 | `preview.range` 的 `offset`、`length`、`method`、`result`、`describe_ms`、`range_ms`、`total_ms` | 把重复文件头看作额外读取了预览数据。索引已指出预览在尾部时应停止扩大前缀 |
| 非零偏移返回 `0x2009` | 同次 `preview.range` 是否已有 offset 0 成功、对象元信息是否一致 | 直接记成文件消失并删缓存。`GetPartialObject` 的分段支持可能独立于文件存在性 |
| 返图后带回了更小的数量 | 重连后的 `gallery.scan.*` 与当前快照是否完整 | 把尚未完成的扫描结果写成新快照。首扫较早的 8 个文件和完整元信息是两件事 |
| 已保存相机仍要求扫码 | `network.*`、`session.ready` 的耗时，手机当前 Wi-Fi，凭证保存是否失败 | 把系统 45 秒 Wi-Fi 确认超时、未批准请求或仍连接日常 Wi-Fi，误判成相机协议拒绝 |
| 相机休眠后没有自动恢复 | `connection.failed` 的 `source=auto_reconnect`、`retries` 与 `error.stage=auto_reconnect`，以及此前 `network.join.failed`/`session.failed` | 自动重连只在前台运行：连接丢失后立即尝试一次，失败后默认每 2 分钟重试、最多再重试 3 次；退后台会取消，回前台立即触发下一次尝试但不重置计数。不要用模拟测试结果代替真机结论 |

覆盖安装调试包后，先确认新进程和日志时间。`logcat` 可能仍保留上个进程的成功事件。若 `network.joined` 带 `connected=false`，随后出现 `CameraWifiUnavailableException`，先核对相机是否仍停在发送到智能手机的等待画面，手机能否看到相机热点。同一组合也可能发生在系统已关联热点、但旧版逻辑因 SSID 不可读而拒绝该网络时：核对系统 Wi-Fi 关联、`network.join.failed` 的 `reason`（旧版为 `route_mismatch`）、界面错误以及 APK 构建时间，不能只看 `connected=false`。仅凭该异常无法区分热点不可见与系统未批准连接。SSID 修复规则见 [调研](../research/android-wifi-routing.md)，本轮结果见 [V5 验收](V5-Acceptance.md)。

**取数边界**。`session.ready` 可确认 `contents` 和 `storage_count`，`session.operations.loaded` 可用于核对本次声明的操作。某些事件标记 `verboseOnly`，即使 debug 构建也要用 `CAMPORT_VERBOSE_LOG=true` 启动，普通 debug 日志看不到它们。分段事件可能带 `slow: true` 和 `threshold_ms`，不能只看成功状态。单张 JPEG、ARW 或个别偏移失败只说明这一次请求，不能直接推广为整卡或整个机型不支持。

**验证层次**。用合成的 TIFF/JPEG 夹具写测试只能证明解析器符合夹具假设。若夹具把 MPF 索引放在 50 KB、把第二图放在索引之后，测试与实现会一起通过，却不符合真机把第二图放到文件尾部的布局。只有在真机上核对实际字节布局，才能据否定结果调整读取路径或发布真机限制。

**记录实测**。分别记下冷缓存、热缓存、文件编号与格式、输入偏移、读取字节数、适配器返回和 UI 最终显示的尺寸与来源。测速时不把 5865、5866 的缓存命中与 5859 的冷读混在一组；分别报告单次命令和包含排队、解码、首帧的体验耗时。

## 发布保证

- 源码只允许 `assert(devLog(...))`。
- release 编译会移除 assert、闭包和诊断字符串。
- CI 检查源码约定，并扫描 release APK 的 AOT snapshot，拒绝泄漏 `CAMPORT_EVENT ` 或历史诊断前缀。
