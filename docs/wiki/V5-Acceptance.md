# CamPort V5 验收（#73）

V5 面向相机网络隔离、相机休眠后自动重连、有界本地存储与四 APK 发布。本页记录
本地自动化、本地构建校验、GitHub Actions 与 GitHub Release 结果，以及仍需
Android + 第一代 ZV-E10 真机验证的矩阵。**模拟测试、本地构建或 CI 构建都不
等同于真机相机验收。**

## 决策与范围

- 不做 USB-C 传输方案；先探索进程级相机路由，失败或不支持并行时沿用同一
  `WifiNetworkSpecifier` + 进程绑定流程兜底，并以 `routeMode=fallback`、
  `originalWifiRetained=false` 与“正在使用相机网络，暂时无法上网”如实提示。
- 尽可能只在相机前台页面、显式准备和前台传输期间持有相机网络；离开、取消、
  断开、退后台且无传输、关闭进程时释放并恢复原绑定。
- 相机休眠后在应用前台基于凭证库自动重连：丢失后立即尝试一次，失败后每 2 分钟
  最多再重试 3 次，回前台立即再试但不重置计数；单端点也复核身份；WEP 与未验证
  身份的手动记录不自动加入 Wi-Fi。
- 缩略图磁盘缓存 64 MiB；元信息快照合计 128 MiB / 单相机 64 MiB；暂停、失败
  或取消任务的 `.part` 自最后活动起保留 7 天并仅在队列加载/应用启动时自动
  清理，另提供确认后的手动清理与占用摘要。继续使用 `.part` + 原子 JSON，
  不引入 SQLite；已导入原片永不自动删除。
- 同时发布通用 APK 与 `armeabi-v7a` / `arm64-v8a` / `x86_64` 分包 APK，
  推荐 `arm64-v8a`，通用 APK 作为兼容兜底；四个包同一版本、同一发布签名。

相关文档：

- [V5 规格](../superpowers/specs/2026-12-16-camport-v5-network-storage-release.md)与[实施计划](../superpowers/plans/2026-12-16-camport-v5-delivery.md)
- [ADR 0005：进程级相机 Wi-Fi 路由](../adr/0005-process-scoped-camera-network.md)
- [ADR 0006：有界缓存与临时传输文件](../adr/0006-bounded-cache-and-temporary-files.md)
- [ADR 0007：休眠后前台自动重连](../adr/0007-saved-camera-auto-reconnect.md)
- [Android 相机 Wi-Fi 进程级路由调研](../research/android-wifi-routing.md)
- [诊断与可观测性](Diagnostics-and-Observability.md)

## 本地自动化验证

2026-12-16 在最终工作区运行 `scripts/check.sh` 全部通过，日志为
`output/logs/check-20261216-214124-27700.log`：

| 检查 | 结果 |
| --- | --- |
| Dart Format | `Formatted 135 files (0 changed)` |
| Flutter Analyze | `No issues found!` |
| Flutter tests | `00:32 +765 ~4: All tests passed!` |
| Python tests | `Ran 71 tests in 3.131s`（`OK`） |

另外验证：

- 全流程模拟日志 `output/logs/v5-flow.log`：`00:08 +1: All tests passed!`，
  包含 `network.*`、`import.*` 与 `network.released` 事件。
- 最终 Kotlin 改动后的 Android debug 构建通过：
  `tool/flutterw --no-version-check build apk --debug`，
  日志 `output/logs/v5-final-debug-build.log`
  （`✓ Built build/app/outputs/flutter-apk/app-debug.apk`）。

### 覆盖矩阵

| 票 | 自动化覆盖 | 主要测试 |
| --- | --- | --- |
| T01 (#74) 进程级相机路由 | 两阶段加入/绑定、预期 SSID/host/网关匹配、拒绝无关 Wi-Fi、45 秒超时、WEP 拒绝、代次令牌与幂等释放、网络丢失解绑、前台页面/准备/后台服务所有权、离开/退后台/传输结束释放、`fallback` 离线提示 | `test/qr_connection_flow_test.dart`、`test/runtime_screens_test.dart`、`test/v4_connection_mock_test.dart` |
| T02 (#75) 休眠自动重连 | 原生网络丢失与 PTP/IP 会话断开触发、立即尝试 + 可注入 2 分钟间隔 + 最多 3 次自动重试、回前台立即尝试不重置计数、仅手动重试/新连接/成功重连重置、连接代次取消与迟到结果丢弃、退后台/进入传输取消、凭证库重连与 `expectedIdentity` 身份复核、WEP/未验证手动记录限制、耗尽后保留离线快照与手动入口 | `test/qr_connection_flow_test.dart`、`test/app_runtime_test.dart`、`test/v4_connection_mock_test.dart` |
| T03 (#77) 有界存储 | 64 MiB 缩略图默认预算、单条 2 MiB 与 7 天过期；128 MiB 总预算 / 64 MiB 单相机、mtime 跨实例 LRU、仅统计受管文件、损坏/超限快照清理、未知文件保护 | `test/thumbnail_disk_cache_test.dart`、`test/camera_metadata_repository_test.dart` |
| T04 (#76) 临时文件保留与清理 | `lastActivityAt` 与 mtime 回退、7 天自动清理、确认后的手动清理、统一保护矩阵（活动/排队/连接/复制/待发布/发布中或未知/已发布/自动重试中/已导入原片）、孤立 `.part`、清理后任务记录保留与重试重建、清理与队列写入互斥 | `test/transfer_queue_test.dart`、`test/runtime_screens_test.dart` |
| T05 (#78) 通用 + 分包发布 | 四 APK 文件集合与 ABI 布局、包名/`versionName`/ABI `versionCode` 偏移、单一且一致的签名证书、项目签名指纹钉住、严格资产集合/大小/SHA-256 校验、`BUILD-INFO.json`、`SHA256SUMS.txt`、上传/发布幂等恢复、release 诊断日志泄露拒绝 | `tool/tests/test_release.py`、`tool/tests/test_release_apk.py`、`tool/tests/test_verify_release_apks.py` |

### 本地 release 构建基线

本地构建产物位于临时目录，使用临时本地签名密钥（不是项目正式发布密钥），用于
核对包体与 ABI 布局；正式发布以 GitHub Actions 构建为准。本轮使用版本
`0.1.9`、构建号 `99999` 构建四包，并通过
`tool/verify_release_apks.py --version 0.1.9 --build-number 99999` 校验包名、
`versionName`、ABI `versionCode` 偏移与一致性签名；日志为
`output/logs/v5-local-release-verify.log`。

| 产物 | 体积 | ABI 内容 |
| --- | ---: | --- |
| `camport-0.1.9-android.apk`（通用） | 76,610,273 B（约 76.6 MB） | `armeabi-v7a`、`arm64-v8a`、`x86_64` |
| `camport-0.1.9-arm64-v8a.apk` | 28,358,272 B（约 28.4 MB） | `arm64-v8a` |
| `camport-0.1.9-armeabi-v7a.apk` | 24,391,918 B（约 24.4 MB） | `armeabi-v7a` |
| `camport-0.1.9-x86_64.apk` | 30,963,323 B（约 31.0 MB） | `x86_64` |

四个包临时签名证书 SHA-256 均为
`6dd2d199704412308204a90d37172c3eddcd050db88b04c3fb889d1ff0e1c4d7`；
正式构建与项目发布签名由 tag 触发的 GitHub Actions 重新产出。

## GitHub Actions 与发布

### Android v0.1.11 · 首页版本号

2026-12-16，[Release #13](https://github.com/chillcharlie357/camport/actions/runs/49818999691)
从 `a90a4ea487558d3cac7ec2875ba5fdaa29ecdb0d` 构建并发布
[android-v0.1.11](https://github.com/chillcharlie357/camport/releases/tag/android-v0.1.11)。
已将 GitHub Latest 从 `android-v0.1.9` 切换到此正式版，并复核 `draft=false`、
`prerelease=false` 和六个附件。首页底部版本号的真机视觉效果待复测。

| 附件 | 大小 | SHA-256 |
| --- | ---: | --- |
| `camport-0.1.11-android.apk` | 76,675,801 B | `967ee3be0caced48fd2d7f0a5be3117d8e97155579e8b75b282a12027703bb88` |
| `camport-0.1.11-arm64-v8a.apk` | 28,423,804 B | `e537209beaf21813a3f6a9063278bfe1a2a0cdb08df269504141e30453d657db` |
| `camport-0.1.11-armeabi-v7a.apk` | 24,391,918 B | `f75036ca91591b171493e96a99d0bb24c16e8f1b9af3483c64cbef0a0165779e` |
| `camport-0.1.11-x86_64.apk` | 30,963,319 B | `3b75d5130d73f3cf3dd0d13c03441110776e79c9a8ab1a410569422037382891` |
| `BUILD-INFO.json` | 542 B | `d7d2ef72d129d89b54a9ee9c9293b3c8917066a4cef383a1fbc5103c9fafd9b6` |
| `SHA256SUMS.txt` | 459 B | `8c10466e184a5ad744767a0266a6476bf30455480f199f937daba6cddfd14bfd` |

- `android-v0.1.10` 在导入流程测试中超时，未发布。`v4_flow_test.dart` 改为按
  实际耗时等待，最多 10 秒，保留三条已完成记录及原片字节校验。
  `scripts/check.sh` 通过，Flutter 768 项通过、4 项跳过，Python 71 项通过，
  日志见 `output/logs/check-20261216-222212-55183.log`。
- `v0.1.11` 首次构建下载 Kotlin 依赖时收到 HTTP 429，同一标签重跑失败任务后
  通过。
- 重新下载六个附件，核对 `BUILD-INFO.json` 的版本 `0.1.11`、构建号 `13` 和
  提交。四个 APK 及构建信息均通过 `SHA256SUMS.txt` 校验，清单自身的 SHA-256
  与 GitHub 一致。`tool/check_release_apk.py --abi-layout` 与
  `tool/verify_release_apks.py` 验证了四包的 ABI、版本、诊断前缀和项目签名；
  四包签名证书 SHA-256 均为
  `a1353154ca70fa3e9ca0acfe7a5f0cb96ef55c31d758bbfd0d06cada178a8938`。

### Android v0.1.9 · V5 基线

发布状态：**已发布并核对完成。** `android-v0.1.9` 指向 commit
`7929a103f7a6768220e31787b67cc3447359c469`，GitHub Actions Release 运行
#11 成功（commit `7929a10`，build number `11`，stable、非 draft、非
pre-release、发布时为 Latest）：

- [Release 运行 #11](https://github.com/chillcharlie357/camport/actions/runs/49810963190)
- [android-v0.1.9 Release](https://github.com/chillcharlie357/camport/releases/tag/android-v0.1.9)

流水线由 `android-*` tag 触发，使用项目发布签名证书 SHA-256
`a1353154ca70fa3e9ca0acfe7a5f0cb96ef55c31d758bbfd0d06cada178a8938`，
发布并核对了六个附件：

| 附件 | 大小 | SHA-256 |
| --- | ---: | --- |
| `camport-0.1.9-android.apk` | 73.1 MB | `256a446c07d7edd5238c957c4953820164c4289e0d480c549b55839a9ebe09c1` |
| `camport-0.1.9-arm64-v8a.apk` | 27 MB | `d56f447719706efb193a11686a588950d5b63718a098bd24bc73f289a5084afb` |
| `camport-0.1.9-armeabi-v7a.apk` | 23.3 MB | `a23660fc679914321087a25d2d7ded41adced1a7021a427084d47ca77f6e250f` |
| `camport-0.1.9-x86_64.apk` | 29.5 MB | `f5083a88f642a1a55ba8308fb38ac02869d8db28cf311235dacdb7d4234f6272` |
| `BUILD-INFO.json` | 536 B | `85d40915143efc0e531a9d87f66f694287ac0272400105ccb6bb0d97b52e8105` |
| `SHA256SUMS.txt` | 455 B | `3d2a3ec559f7171211530395a75c8ff85a3c7e52da269443de38419b32c12702` |

`BUILD-INFO.json` 的 tag、版本、通道、prerelease、build number、commit 与
Android release 签名信息已核对；`SHA256SUMS.txt` 中五个文件的摘要与 GitHub
Release 页面展示一致。四个 APK 已在流水线中通过包名、版本、ABI `versionCode`
偏移、单一且一致的发布签名及项目签名指纹校验。

## 真机验收矩阵（待实测）

当前没有 v5 的 Android + 第一代 ZV-E10 真机验收证据，以下矩阵保持**待实测**。

验收前准备：记录 Android 机型、系统版本/厂商 ROM、相机型号与固件、APK 版本与
SHA-256、commit；准备一张含 RAW+JPEG 的存储卡并在连接前记录原 Wi-Fi 与浏览器
联网状态；用 debug 构建或 `--dart-define=CAMPORT_VERBOSE_LOG=true` 采集脱敏
诊断摘要。

| 场景 | 通过条件 | 本轮证据 |
| --- | --- | --- |
| 支持并行的 Android 设备连接相机 | 记录 `routeMode=parallel`、`originalWifiRetained=true`、`internetAvailable=true`、`localOnlyConcurrency`；浏览器/其他应用继续通过原 Wi-Fi 上网；CamPort 可浏览与传输 | 待实测 |
| 单射频或不支持并行的设备连接 | 同一流程完成连接；明确显示“正在使用相机网络，暂时无法上网”，不假装在线；记录 `routeMode=fallback` 与 `originalWifiRetained=false` | 待实测 |
| 系统授权与生命周期 | 记录 `WifiNetworkSpecifier` 系统弹窗、批准/拒绝/超时表现；旋转或弹窗导致 Activity 生命周期变化不会误取消有效连接 | 待实测 |
| 按需持有与释放 | 离开相机页面、取消、断开、退后台且无传输时释放；前台服务传输期间保持；传输结束且不在前台时释放；回前台按需恢复 | 待实测 |
| 释放后恢复原 Wi-Fi | 断开相机或退出相机流程后，系统恢复原 Wi-Fi 绑定；浏览器恢复上网，无需手动重开 Wi-Fi（失败时记录系统提示） | 待实测 |
| 相机休眠后自动重连 | 相机休眠断开后回到应用，前台自动重连同一台相机；记录立即尝试结果、重试次数/间隔、回前台行为、成功率、失败原因与是否需重新扫码；身份不匹配与 WEP 按预期终止 | 待实测 |
| 有界存储与临时文件清理 | 缩略图磁盘缓存不超过 64 MiB、元信息快照合计不超过 128 MiB；导入队列占用摘要与实际一致；手动确认清理不删除活动/待发布/已发布任务或已导入原片；7 天后重启清理暂停/失败/取消 `.part` | 待实测 |
| 四 APK 安装与升级 | 安装推荐 `arm64-v8a` 或通用 APK，核对版本、签名一致；从旧版同签名覆盖升级保留已保存相机、导入队列与已导入原片；不同 ABI 包不混装 | 待实测 |

真机记录应附脱敏截图、`routeMode` 等路由字段、操作步骤、观测结果与可关联的
`network.*` / `connection.failed` / `session.*` 诊断摘要；隐藏个人路径、SSID
与 GPS。采集命令见 [诊断与可观测性](Diagnostics-and-Observability.md)。
