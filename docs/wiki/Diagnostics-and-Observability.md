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

## 采集与摘要

```sh
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/*.log
```

摘要工具会校验事件 schema，按关联 ID 聚合，优先展示错误，并统计 P50/P95/最大耗时。坏 JSON、未知事件或未知字段会返回非零退出码。

需要异常 message 和 stack 时使用：

```sh
tool/flutterw --no-version-check run \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

## 隐私边界

日志不记录 Wi-Fi 密码、令牌、二维码原文、SSID、原始文件名、完整 URL、绝对路径或图片字节。主机只保留网段形式，单条记录最大 16 KiB。

## 发布保证

- 源码只允许 `assert(devLog(...))`。
- release 编译会移除 assert、闭包和诊断字符串。
- CI 检查源码约定，并扫描 release APK 的 AOT snapshot，拒绝泄漏 `CAMPORT_EVENT ` 或历史诊断前缀。
