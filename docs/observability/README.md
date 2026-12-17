# CamPort 结构化诊断日志

状态：已实现。适用于 debug/Profile 构建、真机排障和 agent 自动分析。

CamPort 的诊断日志是一组带固定前缀的 JSON Lines 事件，而不是自由文本。目标是让同一个连接、扫描、缩略图请求或导入任务能够被稳定关联、统计和回放，同时保证 release 包不包含诊断字符串。

## 设计原则

- **机器可读**：每行是 `CAMPORT_EVENT ` 加一个 JSON 对象。
- **可关联**：连接、扫描、预览和导入使用稳定的关联 ID。
- **默认安全**：密码、令牌、完整 URL、二维码原文、SSID、绝对路径和图片字节不进入事件。
- **开发可详细，发布为零**：所有调用都写成 `assert(devLog(...))`，release 编译时连同闭包和字符串一起剔除。
- **契约先行**：事件名和字段名以 [`log-schema.json`](log-schema.json) 为准；自动测试保证 Dart 目录与 schema 完全一致。

## 事件包络

| 字段 | 必填 | 含义 |
| --- | --- | --- |
| `v` | 是 | schema 版本，当前为 `1`。 |
| `seq` | 是 | 进程内递增序号，用于稳定排序；重启后从 1 开始。 |
| `ts` | 是 | UTC ISO-8601 时间。 |
| `level` | 是 | `trace`、`info`、`warning`、`error`。 |
| `event` | 是 | 来自固定事件目录的稳定名称，例如 `connection.ready`。 |
| `status` | 是 | `ok`、`error`、`cancelled`、`timeout`。 |
| `op_id` | 否 | 一次用户操作或后台任务的关联 ID。 |
| `session_id` | 否 | 一次相机会话的关联 ID。 |
| `scan_id` | 否 | 一次图库扫描的关联 ID。 |
| `job_id` | 否 | 一个持久化导入任务的 ID。 |
| `duration_ms` | 否 | 该阶段耗时，单位毫秒。 |
| `fields` | 否 | 白名单内的结构化补充字段。 |
| `error` | 否 | 结构化错误对象。 |
| `truncated` | 否 | 超长事件被裁剪后为 `true`。 |

示例：

```text
CAMPORT_EVENT {"v":1,"seq":12,"ts":"2026-12-13T13:00:00.000Z","level":"info","event":"gallery.page.loaded","status":"ok","op_id":"gallery-...","scan_id":"scan-...","duration_ms":157,"fields":{"page":2,"items":20,"scanned":40,"has_more":true}}
```

## 关联 ID

| ID | 生命周期 | 典型用途 |
| --- | --- | --- |
| `op_id` | 一次连接、发现、预览或清理操作 | 把用户动作与后续网络/PTP 阶段串起来。 |
| `session_id` | 一次成功的相机会话 | 定位设备信息、存储、对象枚举和关闭阶段。 |
| `scan_id` | 一次图库扫描 | 统计首图、首个日期、分页、全库完成或中断。 |
| `job_id` | 一个持久化导入任务 | 跟踪入队、开始、完成、失败、恢复和取消。 |

一个事件可以同时带多个 ID。`tool/summarize_logs.py` 会分别按四类 ID 聚合，便于从不同入口排查。

## 错误对象

错误事件包含：

| 字段 | 含义 |
| --- | --- |
| `stage` | 失败阶段，例如 `ptp_transport_connect`、`gallery_first_page`。 |
| `error_type` | Dart 异常类型。 |
| `error_code` | 稳定错误码，例如 `socket_51`、`timeout`、`state`。 |
| `retryable` | 当前阶段是否值得自动重试。 |
| `top_frame` | 脱敏后的首个栈帧，不包含绝对路径。 |
| `message` | 仅 verbose 模式输出，已脱敏。 |
| `stack` | 仅 verbose 模式输出，已脱敏并截断。 |

普通构建只保留可聚合的错误元信息；需要排查具体异常时再开启 verbose。

## 事件分组

完整事件目录见 [`log-schema.json`](log-schema.json)。主要分组：

- `app.*`：应用启动和关闭清理。
- `network.*`、`discovery.*`：Wi-Fi 加入/进程路由准备与释放、SSDP、设备描述读取。
- `connection.*`、`credential.*`：连接尝试、保存相机重连、自动重连耗尽、凭据保存。
- `session.*`：PTP/IP 传输、会话、存储和设备信息。
- `ptp.*`：命令开始、完成、失败和存储列表。
- `metadata.*`：EXIF 头读取、方向、批量解析和文件版本变化检测。`metadata.file.version_changed` 只记录 `reason` 和 `changed_fields` 字段名，不记录文件名或目录值。
- `gallery.*`：扫描开始、首图、首个日期、分页、完成和中断。
- `thumbnail.*`、`preview.*`：缩略图、RAW 内嵌预览和回退。
- `import.*`：批次、队列恢复、任务生命周期和重试。

### 相机网络与自动重连字段

- 可用字段以 [`log-schema.json`](log-schema.json) 为准；路由取值、所有权与并行/回退规则以 [Android 相机 Wi-Fi 进程级路由调研](../research/android-wifi-routing.md) 为准，本文不复制字段清单。
- `network.*` 区分加入/准备、释放与不匹配；失败事件带 `reason`。自动重连耗尽或终止失败通过 `connection.failed` 的 `fields.source=auto_reconnect` 与 `fields.retries` 记录；回前台触发的立即重试同样计入 `retries`。路由字段同时用于界面提示，不新增独立路由事件。
- 2026-12-17 小米平板实测，`network.joined` 的 `status=ok` 仍可能带 `fields.connected=false`。热点不可见和原版 SSID 误判都可能出现该组合。结合系统关联记录和界面错误区分。若 `connected=true` 后紧接 `network.prepare.failed`，检查已选网络的复用。若 `connection.failed` 后存在 `connection.storage_retry`，继续核对最终 `connection.ready`。按进程和 `flutter` 标签分离日志可避免混入 `adbd` 回显。见 [V5 验收](../wiki/V5-Acceptance.md)。
- 临时文件清理没有新增独立诊断事件；清理结果通过队列 API 返回值和界面状态展示，`import.*` 仍覆盖任务生命周期与重试。

## 性能分段

缩略图和压缩预览会记录队列等待、相机命令、磁盘读取、方向解析、缩放和
内嵌预览分段。主要事件如下：

| 事件 | 关键字段 | 用途 |
| --- | --- | --- |
| `ptp.command.completed` | `queue_wait_ms`、`command_ms`、`scan_active` | 判断串行队列和元信息扫描造成的阻塞。 |
| `thumbnail.viewport` | `visible_count`、`ready_count`、`failed_count`、`unavailable_count`、`prefetch_count`、`queued_count`、`in_flight`、`scan_active`、`threshold_count` | 观察视口请求量、终态健康度和调度积压；全部可见项都没有成功图时带 `all_failed: true`。 |
| `thumbnail.loaded` | `stage`、`disk_read_ms`、`camera_ms`、`total_ms`、`scan_active` | 区分磁盘命中与相机取图耗时。适配器事件还会记录 `get_thumb_ms`、`orientation_ms`、`resize_ms`。 |
| `thumbnail.failed` | `stage`、`reason`、`scan_active`、`camera_ms`、`total_ms` | `reason=version_changed` 表示本地快照过期，`session_changed`/`listing_changed` 分别表示会话或列表变化；这类拒绝通常 `camera_ms=0`，不是相机错误。 |
| `preview.stage` | `stage`、`method`、`local_ms`、`remote_ms`、`thumbnail_ms` | 判断本地已导入、相机压缩预览或缩略图兜底哪一段慢。 |
| `preview.stage` / `viewer_queue` | `queue_wait_ms`、`prefetched`、`result` | 单图页等待相机读取的时间。`cancelled` 表示排队期间需求已失效。 |
| `preview.stage` / `first_frame` | `op_id`、`source`、`elapsed_ms` | 同次打开只记首次显示的图像帧。与 `preview.loaded` 对照，区分缩略图先显示与最终资源就绪。 |
| `preview.range` | `offset`、`length`、`describe_ms`、`range_ms` | 定位内嵌预览分段读取的开销。 |
| `preview.prefetch` | `cached`、`result`、`elapsed_ms`、`prefetch_count` | 检查相邻图片预取是否命中缓存或与当前图竞争。 |

当前慢请求阈值为：PTP 队列等待 `300 ms`、PTP 命令总耗时 `1500 ms`、
缩略图总耗时 `1500 ms`、单次预览分段 `750 ms`、预览总耗时 `2500 ms`、
视口队列深度 `8` 个请求。超过阈值的事件会带 `slow: true`；时长事件带
`threshold_ms`，视口队列事件带 `threshold_count`，汇总器会在
`Slow events` 中按对应单位列出。

## 调试与 verbose

debug/Profile 构建默认输出诊断事件。需要异常 message 和 stack 时：

```sh
tool/flutterw --no-version-check run \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

一键完成 Android 真机快照、日志采集和摘要：

```sh
scripts/device-acceptance.sh --events 50 --json --system-context
```

脚本会调用 `scripts/device-status.sh` 打印设备、CamPort 版本与前台窗口，将最近
50 条 `CAMPORT_EVENT` 保存到
`output/logs/device-acceptance-<timestamp>.log`，再用
`tool/summarize_logs.py` 输出摘要。`--events 0` 采集完整当前缓冲区，`--follow`
持续采集到 Ctrl-C 后再摘要，`--json` 写入同名 JSON 摘要，`--screenshot FILE`
保存当前屏幕，多台设备同时连接时用 `--serial SERIAL` 或 `ANDROID_SERIAL`
选择，`--system-context` 在主日志旁保存 `${output%.log}.system.log`，只记录
CamPort PID、前台服务筛选字段、屏幕/电源状态与事件时间窗内的
`PowerManagerService`/`greeze`/`camport:transfer` 行（最多 200 行），不保存
完整 `dumpsys` 或完整 logcat。

需要单独查看 Android 设备、CamPort 版本与更新时间、前台窗口和最近的诊断事件：

```sh
scripts/device-status.sh
scripts/device-status.sh --serial SERIAL --events 20 --summary
```

默认显示最近 5 条事件。`--summary` 复用 `tool/summarize_logs.py`，只分析选取的事件。多台设备同时连接时用 `--serial` 或 `ANDROID_SERIAL` 选择。`--screenshot output/screen.png` 会保存整个设备屏幕，可能包含私人信息，默认关闭且不覆盖已有文件。

持续抓取 Android 真机日志：

```sh
scripts/capture-logs.sh --serial <adb-serial>
```

默认写入 `output/logs/camport-<timestamp>.log`，只保留包含 `CAMPORT_EVENT ` 的行。也可以直接使用 `adb`：

```sh
adb logcat -v threadtime | grep --line-buffered -F 'CAMPORT_EVENT '
```

Android logcat 可能把超长单行截断在第 1009 字节左右；当捕获脚本只保留含
`CAMPORT_EVENT ` 的行时，后续续行也会被过滤。此类 `invalid JSON` 属于抓取
限制，不是应用契约错误。需要完整分析时优先缩小字段数量或使用 verbose 模式
下的分段事件，而不要简单放大 `max_record_bytes`。

## 自动摘要

```sh
python3 tool/summarize_logs.py output/logs/camport-20261213-130000.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

摘要工具会：

- 解析并校验 JSON、schema 版本、必填字段、事件名和字段白名单。
- 按 `op_id`、`session_id`、`scan_id`、`job_id` 聚合。
- 优先列出错误组，再按 P95 耗时排序相关操作。
- 按事件和 `stage` 输出 P50、P95、最大值。
- 单独列出带 `slow: true` 的超阈值事件。
- 统计缩略图成功、不可用和失败数量、失败原因分布，以及“可见项全部失败”的视口次数。
- 统计事件数量、耗时分布和契约违规行。
- 对有坏行或未知事件的日志返回非零退出码，适合 CI 或 agent 自动判断。

## 隐私与限制

- 不记录 Wi-Fi 密码、令牌、二维码原文、SSID、原始文件名、完整 URL、绝对路径或图片字节。
- 主机只保留网段形式，例如 `192.168.*.*`、`10.*.*.*`、`169.254.*.*`。
- 文件名只允许扩展名；对象身份使用相机提供的 ID 或不可逆哈希。
- 普通字符串先脱敏，再截断；单条记录最多 16 KiB。
- `--system-context` 旁路日志只保留匹配的精简系统行，不含密码、令牌或 SSID；分享前仍应检查进程名、包名等系统信息。
- 诊断默认只在本机输出，不上传远端；是否导出由开发者或用户主动执行。

## Release 保证

源码约定：

```dart
assert(devLog(() => DiagnosticEvent(
  event: DiagnosticEvents.connectionStarted,
  context: diagnostic,
)));
```

release 构建会移除 `assert` 及其闭包。CI 还会：

- 扫描 `lib/`，拒绝非 `assert(devLog(...))` 调用。
- 拒绝在诊断实现之外直接输出 `debugPrint` 或 `CAMPORT_EVENT`。
- 检查生成的 APK AOT snapshot，拒绝包含 `CAMPORT_EVENT ` 或历史诊断前缀的包。

## 新增事件或字段

1. 在 `DiagnosticEvents` 或 `DiagnosticFieldNames` 中登记。
2. 同步修改 `docs/observability/log-schema.json`。
3. 确认字段不含敏感值，并说明成功、失败、超时和取消的语义。
4. 为关键分支补测试；至少运行：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check analyze
tool/flutterw --no-version-check test
python3 -m unittest discover -s tool/tests -v
```

5. 发布前构建 release APK，并运行 `python3 tool/check_release_apk.py <apk>`。
