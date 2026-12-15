# CamPort V4 验收（#71）

基于集成提交 `528c3fd`（含审查修复），按 2026-12-15 冻结的设计核对。本页记录 Flutter 自动化和 Android 真机验收路径。亮暗主题 × 横竖屏的 13 个原型场景、应用截图与设计差异见视觉验收。

- [V4 设计基线](../design/baselines/camport-v4/README.md)
- [13 个场景的视觉核对与截图](V4-Visuals.md)
- [ILCE-7M3 样片核对](V4-Samples.md)（9/9 通过）

## 本地回归

在工作树根目录用 Bash 执行。仓库检查包括 Dart 格式、Flutter analyze、Flutter 测试和 Python 测试，完整日志保存在 `output/logs/check-*.log`。

```bash
source scripts/dev.sh
tool/flutterw --no-version-check pub get --offline
tool/flutterw --no-version-check test --no-pub --reporter expanded test/v4_flow_test.dart test/v4_connection_mock_test.dart test/mock_camera_test.dart
scripts/check.sh
```

2026-12-16 本轮本地验证：`scripts/check.sh` 全部通过（Dart 格式无变更、Flutter analyze 无问题、Flutter 测试 731 通过、4 跳过、Python 测试 35 通过）。

| 验证路径 | 自动化观察点 |
| --- | --- |
| 扫码 → 离线 → 已保存相机重连 | 从扫码按钮进入相机日历。中断后显示缓存过期提示，保留 4 个文件的快照。点已保存的相机重连后，日历恢复连接并可继续筛选选片。 |
| 日历 → 跨日选片 | JPEG 筛选更新每日物理文件计数。返回日历并打开另一日后，合并卡片的两个成员与先前选中的文件合计显示「已选 3 个文件」。 |
| 预览 → 拍摄详情 → 返回 | JPEG/RAW 切换、可信 EXIF 镜头字段、RGB 图表来源、缩放和返回。以 1.35 倍文字在亮暗主题和横竖屏切换后核对当前文件、选择与布局异常。此段模拟相机的完整原片请求为 **0**，允许缩略图和有界 EXIF 读取。 |
| 单图下载 | 合并卡片显示 JPEG 时仅请求 `PAIR.JPG` **一次**。预览显示已保存，原有批量选择仍为 3 个文件。 |
| 批量确认 → 导入详情 | 确认显示剩余 2 个文件、JPEG 和 RAW 各 1 个、共 512 KB，跳过已有 JPEG。取消时保留选择且新增请求为 **0**。确认后净新增 **2** 个请求，对应 `PAIR.ARW` 和 `OLDER.JPG`。核对每个发布文件的字节、目标分流及 RAW 详情中的发布与校验状态。 |

全流程测试运行实际连接页、相机日历、完整图库、单图预览、导入队列和持久化队列逻辑。QR 结果、相机对象、网络事件、系统凭据和共享存储在测试边界提供。合成样本使用两天四个文件，包含同拍 RAW/JPEG 和未选中的 JPEG。真实 Sony adapter 到本地 PTP/IP 套接字有独立测试，覆盖握手、预览与原片操作，以及拒绝、超时与错误身份。

| 专项 | 关联测试 |
| --- | --- |
| 扫码重试、取消、凭据与重连 | `qr_connection_flow_test.dart`、`v4_connection_mock_test.dart` |
| 缓存优先、离线、扫描失败、空态和分页 | `camera_calendar_screen_test.dart`、`gallery_v4_screen_test.dart` |
| 预览手势、胶片带、拍摄详情、直方图和单图状态 | `photo_preview_gestures_test.dart`、`photo_preview_filmstrip_test.dart`、`photo_preview_details_test.dart`、`preview_histogram_widget_test.dart`、`photo_preview_download_test.dart` |
| 暂停、后台恢复、重启后续传和重新核验 | `runtime_screens_test.dart`、`transfer_queue_test.dart`、`transfer_background_test.dart`、`import_queue_reverify_test.dart` |

## Android + 第一代 ZV-E10

2026-12-16 的设备验收状态为 **待实测**。协调者已从 `528c3fd` 构建 debug APK，应用 ID 为 `com.example.camport`，版本为 `0.1.0+1`，APK v2 签名已验证，安装待进行。Android 17 手机仍装旧版 CamPort `0.1.0`，状态记录显示设备锁定且 Wi-Fi 关闭。第一代 ZV-E10 当前不可用，本轮网络与固件待核实。

| 步骤 | 通过条件 | 本轮证据 |
| --- | --- | --- |
| 安装对应提交的 V4 构建，准备跨两天的 RAW+JPEG、竖拍、横拍和缺少 EXIF 的样片。分别从扫码及已保存相机进入日历。 | 按机身实际型号识别；记录 Android 机型、系统版本、APK 构建信息、相机固件及样片格式/方向。重连先呈现上次完整快照，再同步。 | 待实测 |
| 在四种主题与方向组合打开日历、图库和预览，改大系统字体并旋转；筛选、跨日勾选、切格式、查看详情和直方图，缩放后返回。 | 物理文件计数正确；当前文件、选择和返回位置保留。核对可信曝光/镜头字段、缺失字段隐藏、直方图来源与构图；浏览阶段完整原片请求为 0。 | 待实测 |
| 下载当前 JPEG，再确认含 RAW 的批量导入。分别核对相册目标与下载目标。 | 单图只出现当前一份，批量仅包含确认中列出的待传项。核对 Android 相册、文件管理器可见性、队列详情中的实际 URI 或位置、字节校验和发布状态。 | 待实测 |
| 在浏览和传输时分别断开相机 Wi-Fi，检查离线状态，再重连并从队列继续。另做退后台和重启恢复。 | 缓存标记明确，离线不能新建导入；队列恢复后完成，已保存的原片不重复写入，文件仍可打开。 | 待实测 |

真机记录应附脱敏截图、样片格式与大小、操作步骤、观测结果，以及可关联的连接与任务日志摘要。参考设备诊断说明，记录实际发布目标和媒体可见性时隐藏个人路径或 GPS，日志保留必要的关联 ID。历史的协议实测和本轮 V4 操作记录见各自条目。

- [设备诊断与证据采集](Diagnostics-and-Observability.md)
- [历史兼容与验证状态](Compatibility-and-Validation.md)
