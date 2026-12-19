# CamPort V4 验收（#71）

基于集成提交 `528c3fd`（含审查修复），按 2026-12-15 冻结的设计核对。本页记录 Flutter 自动化和 Android 真机验收路径。亮暗主题 × 横竖屏的 13 个原型场景、应用截图与设计差异见视觉验收；2026-12-16 的首页复刻在未提交工作区上另行完成自动化与真机首页核对。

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

2026-12-16 本轮本地验证：`scripts/check.sh` 全部通过（Dart 格式检查 135 个文件无变更、Flutter analyze 无问题、Flutter 测试 735 通过、4 跳过、Python 测试 35 通过）。`test/v4_visual_test.dart` 在四个亮暗 × 横竖模式下通过（`00:28 +4: All tests passed!`），冻结设计基线哈希校验返回 `OK 9`。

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

## Android 首页真机核对（2026-12-16，部分）

本轮只核对首页视觉与主题/方向适配，不替代连接相机后的完整 V4 实机验收。

- 设备：`25079RPDCC`，Android 17，物理分辨率 1880×3008，密度 450 dpi（逻辑约 668×1069dp），系统字体缩放 1.1。
- 构建：当前工作区的 debug APK，应用 ID `com.example.camport`，`0.1.0+1`（versionCode 1，targetSdk 36），`adb install -r` 安装成功。
- 步骤：保留设备上已有的已保存相机记录（显示为 `ZV-E10`），未连接相机；固定屏幕方向后依次切换系统夜模式与竖/横屏，采集四种组合截图。
- 结果：亮/暗 × 竖/横四种首页均正常显示；标题、hero、主按钮、链接、分组标题、卡片和两栏横屏布局与冻结设计一致，190 ms 入场动画正常完成；首页固定 v4 字号，不受系统 1.1 字体缩放影响。CamPort 进程无 Flutter 异常（设备日志中的字体管理器与 recents 日志来自微信和系统桌面）。
- 已知布局特征：竖屏画板固定 380dp、横屏固定 806dp 居中，因此在逻辑宽度约 668dp 的本机上两侧留白明显；这是按设计稿固定画板宽度复刻的结果，尚未改为流式全宽。
- 未覆盖：未连接真实相机，也未验证扫码、搜索、重连、日历、图库、预览、导入队列、MediaStore 发布、权限与断线恢复。调试构建右下角的 `DEBUG` 标记不属于正式界面。

- 后续变更：本轮核对早于首页底部低对比度版本号的新增；版本号读取、弱化样式与底部布局已由 Flutter widget 测试和视觉捕获覆盖，真机视觉效果待复测。

## Android 平板离线 UI 实机回归（2026-12-19，部分）

本轮在保留设备已有数据的前提下回归新版首页、相机日历、导入队列、导入详情与全屏预览，不替代连接相机后的完整 V4 验收。

- 设备与构建：`25079RPDCC`，Android 17，物理分辨率 1880×3008，密度 450 dpi，系统字体缩放 1.1；当前工作区 debug APK，应用 ID `com.example.camport`，`0.1.0+1`（versionCode 1，targetSdk 36）。
- 安装与数据保留：设备原有 10 条已完成 JPEG 导入任务（保存目标 `Pictures/CamPort`，校验均为 `matched`）。用与旧安装包签名一致的 debug APK 执行 `adb install -r`，安装后队列恢复事件为 `import.queue.recovered`、`count=10`；未连接相机，未重新下载或改写已有原片。
- 发现与修复：旧任务的持久化记录没有 `thumbnailCacheKey`，首次安装新版后 10 行全部显示文件夹图标。补充 Android MediaStore 系统缩略图回退后重新构建并覆盖安装：仅对已核验发布、文件大小匹配的 JPEG/PNG 请求系统缩略图，不写入缓存或触发相机传输。复测竖屏和平板横屏队列时 10 行均显示真实照片，离线重启后仍成立。
- 实机核对：平板横屏首页双栏和日历月视图铺满可用高度，底部无大片空白；手机宽度仅由自动化覆盖。导入队列手机形态为摘要与列表上下布局、平板横屏为摘要与统计在列表上方。导入详情竖屏上图下文、横屏左图右文，长路径与 SHA-256 可在固定操作区上方滚动查看。点照片进入全屏显示已核验的本机 JPEG；单击图片切换 2× 放大并还原，点击右侧空白返回详情，旋转后仍保持同一文件和对应布局。返回日历与首页后页面状态正常。
- 日志：`scripts/device-acceptance.sh --serial JFX85PGQYLE6NR85 --events 50 --json --system-context` 记录 2 条 `import.queue.recovered` 事件、0 条错误；CamPort 进程日志无 Flutter 异常或 `E/F` 级错误。测试结束后已恢复系统自动旋转设置。
- 未覆盖：没有第二台手机尺寸真机，未在真机核对手机 390×844/844×390 布局与暗色主题；文件夹图标回退由 widget 测试覆盖，未在真机删除原片复现。未连接第一代 ZV-E10，实时相机 Wi-Fi/PTP 导入、失败重试与断线恢复仍待实测。
- 后续变更：Android 10 以下的系统缩略图读取返回空，仍由持久化缓存或文件夹图标承接；该限制只在单元测试和代码路径核对中覆盖。

## 连接真实第一代 ZV-E10 的 Android 平板回归（2026-12-19，部分）

同一天稍后，同一台 Android 17 平板连接第一代 ZV-E10 完成连接状态的界面与导入回归。本轮不是完整 V4 验收，失败重试、断线重连与批量确认等仍未覆盖。

- 连接与同步：相机日历识别 `ZV-E10`，显示上次同步 22:19、4,988 个文件及 18 日 72 个；竖屏与平板横屏布局无底部大片空白。截图为 `output/real-ui-20261219/live-calendar-*.png`（产物已忽略，不作为版本库附件）。
- 图库与预览：完整图库显示真实相机缩略图；`DSC06065.JPG` 先显示低清缩略图，随后升级为「同拍 RAW 内嵌预览 · 13.7 MB」；切到 `DSC06065.ARW`（23.7 MB）显示「内嵌预览 · 非原片」。两者均显示可信 EXIF（35 mm、f/1.7、1/80 s、ISO 100、2026.12.18 21:31），拍摄详情横屏布局正常。
- 真实导入：JPEG 导入 `Pictures/CamPort`，队列 11/11；RAW 导入 `Download/CamPort`，队列 12/12、共 190.0 MB。任务完成后详情显示实际路径、校验与发布结果。
- 发现与修复：新导入的 `DSC06065.ARW` 队列行显示文件夹图标。原因是合并卡片以 JPEG 为代表，RAW 预览走内嵌预览不写图库缩略图缓存，而队列在缓存未命中时仅对 JPEG/PNG 启用 MediaStore 回退；实机缓存索引确认 JPEG 键存在、RAW 键缺失，同时 MediaStore 已索引该 ARW（`image/x-sony-arw`，6000×4000）。修复为 RAW 预览写入 512 px 队列缩略图缓存，且已核验发布、共享存储且大小匹配的 JPEG/PNG/ARW/DNG/CR2 任务可回退到 MediaStore 缩略图；详情页同样回退，本机原片查看仍仅限 JPEG/PNG。新增 `test/import_queue_reverify_test.dart` 与 `test/preview_service_test.dart` 用例，针对性测试 52 通过、2 跳过。
- 修复版复测：重新构建并覆盖安装后，离线实机确认 `DSC06065.ARW` 队列行、导入详情与全屏查看均显示真实照片，详情显示已完成、已发布、重试 0 与 `Downloads/CamPort` 路径。重装后相机热点已不在 Wi-Fi 扫描结果中，平板当前连接本地 Wi-Fi，因此修复版未在连接状态复测。
- 日志：`scripts/device-acceptance.sh --serial JFX85PGQYLE6NR85 --events 50 --json --system-context` 捕获 44 条 `CAMPORT_EVENT`、0 条无效记录；连接阶段一次保存相机重连因 `CameraWifiUnavailableException` 终止，随后连接在 `CameraStorageUnavailableException` 后重试存储初始化并进入 `connection.ready`，两次导入任务均完成（4.1 s / 6.1 s）。日志无 Flutter 异常、`E/flutter` 或 `FATAL`；测试结束后已恢复系统自动旋转。
- 未覆盖：修复版连接状态复测、浏览或传输中断开 Wi-Fi 后的重连继续、退后台/重启恢复、批量确认、连接状态暗色主题与手机尺寸真机；这些仍按下方矩阵待实测。

## Android + 第一代 ZV-E10

2026-12-16 的完整设备验收状态为 **待实测**（首页视觉核对已完成，见上节）。已从当前工作区构建并安装 debug APK（`com.example.camport`，`0.1.0+1`，targetSdk 36）。第一代 ZV-E10 当前不可用，因此下表涉及相机连接、媒体浏览、原片导入与断线恢复的矩阵仍待实测。

| 步骤 | 通过条件 | 本轮证据 |
| --- | --- | --- |
| 安装对应提交的 V4 构建，准备跨两天的 RAW+JPEG、竖拍、横拍和缺少 EXIF 的样片。分别从扫码及已保存相机进入日历。 | 按机身实际型号识别；记录 Android 机型、系统版本、APK 构建信息、相机固件及样片格式/方向。重连先呈现上次完整快照，再同步。 | 待实测 |
| 在四种主题与方向组合打开日历、图库和预览，改大系统字体并旋转；筛选、跨日勾选、切格式、查看详情和直方图，缩放后返回。 | 物理文件计数正确；当前文件、选择和返回位置保留。核对可信曝光/镜头字段、缺失字段隐藏、直方图来源与构图；浏览阶段完整原片请求为 0。 | 待实测 |
| 下载当前 JPEG，再确认含 RAW 的批量导入。分别核对相册目标与下载目标。 | 单图只出现当前一份，批量仅包含确认中列出的待传项。核对 Android 相册、文件管理器可见性、队列详情中的实际 URI 或位置、字节校验和发布状态。 | 待实测 |
| 在浏览和传输时分别断开相机 Wi-Fi，检查离线状态，再重连并从队列继续。另做退后台和重启恢复。 | 缓存标记明确，离线不能新建导入；队列恢复后完成，已保存的原片不重复写入，文件仍可打开。 | 待实测 |

真机记录应附脱敏截图、样片格式与大小、操作步骤、观测结果，以及可关联的连接与任务日志摘要。参考设备诊断说明，记录实际发布目标和媒体可见性时隐藏个人路径或 GPS，日志保留必要的关联 ID。历史的协议实测和本轮 V4 操作记录见各自条目。

- [设备诊断与证据采集](Diagnostics-and-Observability.md)
- [历史兼容与验证状态](Compatibility-and-Validation.md)
