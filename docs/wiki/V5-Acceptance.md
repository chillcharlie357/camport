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

2026-12-17 在最终工作区运行 `scripts/check.sh` 全部通过，日志为
`output/logs/check-20261217-155434-10942.log`。`scripts/check.sh` 现已包含
Android 原生单测：

| 检查 | 结果 |
| --- | --- |
| Dart Format | `Formatted 136 files (0 changed)` |
| Flutter Analyze | `No issues found!` |
| Flutter tests | `00:38 +769 ~4: All tests passed!` |
| Python tests | `Ran 74 tests in 2.471s`（`OK`） |
| Android native tests | `:app:testDebugUnitTest` 通过；`CameraRoutePolicyTest` 9 项 |

2026-12-19 的 V4 UI 改版与队列缩略图修复再次运行 `scripts/check.sh` 全部通过，
日志为 `output/logs/check-20261219-223758-51298.log`：Dart Format 136 个文件、
Analyze 无问题、Flutter `+780 ~4`、Python 74 项；Android 原生单测与构建通过。

2026-12-16 另外验证：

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

### Android v0.1.14 · V4 UI 改版与队列缩略图修复

2026-12-19，[Release #16](https://github.com/chillcharlie357/camport/actions/runs/50501853878)
从 `b475012e5c2825febc9433d2a1b6425a5b7dabaf` 构建并发布
[android-v0.1.14](https://github.com/chillcharlie357/camport/releases/tag/android-v0.1.14)。
已确认 `draft=false`、`prerelease=false`，GitHub Latest 从 `android-v0.1.13`
切换到此版本。`BUILD-INFO.json` 记录版本 `0.1.14`、build number `16`、
stable 通道与同一 commit；`Check tagged commit` 与 Android 构建均成功。

| 附件 | 大小 | SHA-256 |
| --- | ---: | --- |
| `camport-0.1.14-android.apk` | 76,757,781 B | `a1f2b684d29bab0159b906dc7dc82cc771e01a625337b018359a2ef5aa566a17` |
| `camport-0.1.14-arm64-v8a.apk` | 28,423,860 B | `905d2825cc57861cce14f030fc65c1818ca34c7b9649bcfd1c5bcd0c289e383f` |
| `camport-0.1.14-armeabi-v7a.apk` | 24,473,894 B | `bba45d071303fed8fb22d803b779e07a65faa66e1da0ab111fad8fb80ec46503` |
| `camport-0.1.14-x86_64.apk` | 30,963,375 B | `ef3f7e6a193c059df652273e2064e87e3edb8d069728eefe207cd900892aaf45` |
| `BUILD-INFO.json` | 542 B | `b8fe9b20c56f191fc6948ae03b39174cfe3f971c9f8f98b9edc7f7068f29c355` |
| `SHA256SUMS.txt` | 459 B | `834edca0522b6df47232fccf5d7e47718d02f426f9b2e1db313841f69f7aa8d5` |

- 重新下载六个公开附件，`shasum -a 256 -c SHA256SUMS.txt` 全部通过，资产摘要与
  GitHub API 一致。`tool/check_release_apk.py --abi-layout` 确认四包 ABI 内容与
  无开发诊断前缀；`tool/verify_release_apks.py --version 0.1.14 --build-number 16`
  验证四包为 `com.example.camport 0.1.14`、ABI `versionCode` 偏移
  （`16` / `2016` / `1016` / `4016`）及项目签名，签名证书 SHA-256 均为
  `a1353154ca70fa3e9ca0acfe7a5f0cb96ef55c31d758bbfd0d06cada178a8938`。
- 本版包含 V4 首页/日历/队列/详情与平板布局改版、导入队列照片缩略图与全屏预览、
  RAW 预览写入队列缓存及已核验 JPEG/PNG/ARW/DNG/CR2 的 MediaStore 缩略图回退。
  真机记录见 [V4 验收](V4-Acceptance.md)。

### Android v0.1.13 · Wi-Fi 路由修复与 V5 收尾

2026-12-17，[Release #15](https://github.com/chillcharlie357/camport/actions/runs/50006676336)
从 `1a39c20e8bdbfe6ff2647691f6e75ddb02674d65` 构建并发布
[android-v0.1.13](https://github.com/chillcharlie357/camport/releases/tag/android-v0.1.13)。
已确认 `draft=false`、`prerelease=false`，GitHub Latest 从 `android-v0.1.11`
切换到此版本。`BUILD-INFO.json` 记录版本 `0.1.13`、build number `15`、
stable 通道与同一 commit；本次 `Check tagged commit` 已包含 Android 原生路由测试。

| 附件 | 大小 | SHA-256 |
| --- | ---: | --- |
| `camport-0.1.13-android.apk` | 76,675,801 B | `530486024ea014da4ce22419a4ae2df12898282225202f857a926db98c5474f1` |
| `camport-0.1.13-arm64-v8a.apk` | 28,423,804 B | `1f6665ecc9c2f63662d4c72a3d0763cbb3923f19a9276af553ff3e9dd9ca1690` |
| `camport-0.1.13-armeabi-v7a.apk` | 24,391,918 B | `ad7fab424c4ce765576bb6187a4d39a24027eca6f5bea26813a1fe36b0037bac` |
| `camport-0.1.13-x86_64.apk` | 30,963,319 B | `074705ea25c08c171084cc35cc1da7ee0d44713a3bb374d36e05e788cf4954ad` |
| `BUILD-INFO.json` | 542 B | `cd17b6a0b4a961c5de5a93afc376a10b56f4d5c7877716f834481557febf3554` |
| `SHA256SUMS.txt` | 459 B | `e18304d1c073e74f045b7f014861dc1a3124f575b96e600a118cf3445e5a41ba` |

- `android-v0.1.12` 在检查阶段失败，未生成 Release：`android/gradlew` 与
  wrapper jar 原本被 `.gitignore` 排除，干净检出后不存在。`1a39c20` 将
  Gradle wrapper 纳入版本控制，并改用 `android-v0.1.13` 重新发布。
- 重新下载六个附件，核对 `BUILD-INFO.json` 的版本 `0.1.13`、构建号 `15` 和
  提交。六个附件的本地 SHA-256 均与 `SHA256SUMS.txt`、GitHub 资产摘要一致。
  `tool/check_release_apk.py --abi-layout` 与
  `tool/verify_release_apks.py --version 0.1.13 --build-number 15` 验证了四包的
  ABI、版本、ABI `versionCode` 偏移（`15` / `2015` / `1015` / `4015`）、
  诊断前缀和项目签名；四包签名证书 SHA-256 均为
  `a1353154ca70fa3e9ca0acfe7a5f0cb96ef55c31d758bbfd0d06cada178a8938`。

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

## 2026-12-17 真机复测（原版失败，修复版已通过已保存相机连接）

小米平板 `25079RPDCC`，Android 17 / API 37，`OS4.0.4.0.XAOCNXM`，
第一代 ZV-E10 固件 `2.02`。本轮通过 USB 调试，时间为北京时间。
`main` 的 `8c45b07` 与 `android-v0.1.9` 的相机路由和重连代码一致。
重新核验了 `0.1.9` 四个正式包的清单、签名和 ABI，通用包 76,610,269 B，
arm64 包 28,358,268 B。真机安装的是 Debug 包，未安装正式包。

**原版 Debug（0.1.0+1）** 的 SHA-256 为
`0d84ce80da804d65ff41728f92fae6a06acf6abe5515e8d0e95b48ddab025ce6`。
覆盖安装保留了已保存相机，恢复 3 条队列记录。

- 相机热点不可见时，点击已保存相机，约 39 秒后提示不可用。等待期间原 Wi-Fi 可上网。
- 相机进入二维码页后，14:24:10 从已保存记录重试。系统先断开原 Wi-Fi，
  14:24:11.003 关联相机，约 150 ms 后又断开。应用提示“收到的网络与相机
  Wi-Fi 不匹配”，未进入相机发现。14:24:15 原 Wi-Fi 和外网 TCP 已恢复。
- `TransferNetwork.evaluateJoin()` 在非隐藏网络的 SSID 不可读时也返回
  `route_mismatch`。下述对照实验支持这个判断。原版仍有此问题。

**临时对照包** 的 SHA-256 为
`6a00fe228898359c22c6d2b69f8d5d841ad3061cd548e86fc26eb5586b6af28e`。
仅在本次指定 `DIRECT-` 热点的请求回调中，对不可读 SSID、无互联网且未验证、
网关为 `192.168.122.1` 的网络继续执行发现与相机身份校验。三次成功加入
都观测到 `ssidAvailable=false`、`hidden=false`、`concurrent=false`。
下列结果仅用于定位问题。实验改动已撤回，随后单独测试了修复版。

| 对照包场景 | 观测结果 |
| --- | --- |
| 前台连接 | 651 ms 加入热点，9.42 秒建立会话，日历显示 4,916 个文件。相机网络独占 `wlan0`，系统无默认网络，外网 DNS 与 TCP 失败。界面提示“正在使用相机网络，暂时无法上网”。 |
| 手动退出传输后重开二维码页 | 14:28:42 会话关闭，立即尝试失败。14:28:48 原 Wi-Fi 恢复。平板留在前台，无点击、无重扫。14:30:46 定时再试，14:30:57 同一相机的会话恢复。未测自然休眠。 |
| 无传输退后台 | 14:31:25 按 Home，14:31:27 已回原 Wi-Fi，外网可达。14:31:48 回前台，加入热点耗时 20.678 秒，26.283 秒后会话就绪。 |
| 重连后的日历 | 定时重连后显示扫描中 108 个文件，回前台重连后从 0 增至 88 个。旧快照仍在，未立即恢复 4,916 个文件的显示，待查。 |
| 退出连接流程 | 日历返回连接页时保持相机网络，14:33:28 再返回首页记录 `network.released`，14:33:29 恢复原 Wi-Fi，外网可达。 |
| 存储抽样 | 缩略图目录 813 个文件合计 66,585,074 B，快照 1,344,631 B，临时目录无文件。未测试超额淘汰和 7 天清理。 |

通过系统关联日志匿名比对原 Wi-Fi，结合 `dumpsys connectivity`、平板端
DNS、ping 和 TCP 443 探测判断联网。未单独测试浏览器。首次连接及定时重连
均发生一次存储初始化失败，内置重试恢复。`scripts/device-acceptance.sh`
混合采集含 `adbd` 命令回显，按构建和 Flutter 日志标签分离后，原版 5 条、
对照包 56 条事件均通过格式校验。本机证据目录为 `output/v5-device-20261217/`。

### SSID 修复版 Debug

在 `8c45b07` 上应用本地修复。平板与本机构建的 APK SHA-256 均为
`94761855003323abf2b55729596abc68604f3f1ae8c3a01fcfd5e013cd6a9de1`。
仅本次精确请求返回的本地 Wi-Fi 在 SSID 不可读时可继续发现，复用时限定同一
已选网络。保留可读名称冲突拒绝、预期主机检查和已保存相机身份复核。
中间版本重复检查网络能力，加入后 54 ms 准备网络失败，最终版本已撤销重复检查。

| 场景 | 加入 Wi-Fi | 发现相机 | 连接总耗时 | 结果 |
| --- | ---: | ---: | ---: | --- |
| 14:52:56 点击已保存 ZV-E10 | 481 ms | 5,219 ms | 9,096 ms | 存储首次初始化失败，自动重试后进入日历，显示 4,916 个文件与离线提示 |
| 14:53:43 退后台，14:54:05 返回 | 1,735 ms | 5,217 ms | 7,436 ms | 默认网络在后台恢复，前台自动重连成功。日历从 0 重新扫描，约 22 秒后显示 148 个文件 |
| 14:54:58 退后台，14:55:20 返回 | 39,137 ms | 未进入 | 39,144 ms | 用户确认相机已休眠，平板扫描未见热点，系统返回不可用，原网络保持在线。未测唤醒后的自动恢复 |

对照包 26,283 ms 的回前台连接中，加入 Wi-Fi 占 20,678 ms，发现占 5,105 ms。
本次未调整发现、超时与重连间隔。单次成功耗时不能证明重连性能稳定改善。
返回首页后记录 `network.released`，平板已连接 Wi-Fi。

`./android/gradlew -p android :app:testDebugUnitTest` 通过 6 项路由策略测试。
`scripts/check.sh` 通过格式、分析、Flutter 768 项（跳过 4 项）与 Python 71 项。
`output/v5-device-20261217/ssid-resume2-events.log` 保留修复版进程的 35 条事件，
全部通过格式校验。首次扫码、双 Wi-Fi 并行和正式包此次未复测。

### 审查修复版 Debug（后台传输复测）

在 SSID 修复上补齐候选/代次所有权边界、冲突和迟到回调回归，并让
`network.joined` / `network.prepared` 记录原生路由能力字段。
APK SHA-256 为
`bc7c0355e42adc30c408f646492683be6ee4a5fcfe9186439e9c08774df70472`。
覆盖安装保留已保存 ZV-E10 和 9 条队列记录（4 条已完成、5 条待续传）。

- 15:34 点击已保存 ZV-E10：首次存储初始化失败后内置重试成功，10.493 秒就绪。
  `network.joined` 与 `network.prepared` 均记录 `connected=true`、
  `routeMode=fallback`、`originalWifiRetained=false`、
  `internetAvailable=false`、`localOnlyConcurrency=false`、`fallback=true`；
  `host` 脱敏。系统默认网络为 `none`，界面显示离线提示。
- 15:35:24 恢复剩余 5 个任务，约 3 秒后按 Home 并保持亮屏。前台服务持续运行，
  相机 Wi-Fi 地址、系统默认网络 `none` 与已发布文件数逐次变化；5 张共
  82,518,594 B 在 24.836 秒内全部完成。服务随后停止，`wlan0` 恢复原 Wi-Fi
  地址，系统默认网络恢复，原 Wi-Fi 重新关联。
- 15:36 回前台，自动重连同一台 ZV-E10，7.415 秒就绪；队列显示“已完成 9 / 9”，
  无待处理任务。导入目录由 4 个文件增至 9 个，其中 1 个是锁屏中断前已完成的
  首张原片。之后又完成 1 张 11,982,571 B 的 JPEG，队列 10 / 10。
- 深睡限制：上一版 SSID 修复 Debug 在 15:22:37 灭屏后，系统日志
  `PowerManagerServiceImpl` 于 15:22:42 将 `camport:transfer` 的部分唤醒锁标为
  `disabled: true, reason: greeze`；15:23:20 唤醒时恢复 CPU，随后会话关闭，
  第 2 张在 12,582,912 / 15,592,817 B 处中断并记为 `_Aborted`。灭屏期间相机
  Wi-Fi 仍有地址，前台服务仍为前台。此次修复未改变系统冻结策略或传输服务；
  审查修复包的一次短时灭屏测试中 `mStayOn=true`、系统未进入 `Asleep`，单张
  JPEG 完成，不能据此宣称深睡通过。小米 ROM 深睡冻结仍是该设备上的限制，
  需要系统电池白名单或保持亮屏验证。

`./android/gradlew -p android :app:testDebugUnitTest` 通过 9 项原生路由与生命周期
测试；`scripts/check.sh` 通过格式 136 项、分析、Flutter 769 项（跳过 4 项）与
Python 71 项。完整事件保存在
`output/v5-device-20261217/review-background-events.log`，后台逐时状态与截图在
同目录的 `review-bg-home-state.log`、`review-*.png`。首次扫码、双 Wi-Fi 并行
和其他厂商 ROM 未复测。

## 真机验收矩阵

验收前准备：记录 Android 机型、系统版本/厂商 ROM、相机型号与固件、APK 版本与
SHA-256、commit；准备一张含 RAW+JPEG 的存储卡并在连接前记录原 Wi-Fi 与浏览器
联网状态；用 debug 构建或 `--dart-define=CAMPORT_VERBOSE_LOG=true` 采集脱敏
诊断摘要。

| 场景 | 通过条件 | 本轮证据 |
| --- | --- | --- |
| 支持并行的 Android 设备连接相机 | 记录 `routeMode=parallel`、`originalWifiRetained=true`、`internetAvailable=true`、`localOnlyConcurrency`；浏览器/其他应用继续通过原 Wi-Fi 上网；CamPort 可浏览与传输 | 待实测 |
| 单射频或不支持并行的设备连接 | 记录 `routeMode=fallback`、`originalWifiRetained=false`、`internetAvailable=false`、`fallback=true`；完成连接并如实提示“正在使用相机网络，暂时无法上网” | 审查修复版 Debug 在 `network.joined` / `network.prepared` 记录全部字段，系统默认网络 `none`，界面提示离线；双 Wi-Fi 并行设备仍待实测 |
| 系统授权与生命周期 | 记录 `WifiNetworkSpecifier` 系统弹窗、批准/拒绝/超时表现；旋转或弹窗导致 Activity 生命周期变化不会误取消有效连接 | 待实测 |
| 按需持有与释放 | 离开相机页面、取消、断开、退后台且无传输时释放；前台服务传输期间保持；传输结束且不在前台时释放；回前台按需恢复 | 审查修复版亮屏 Home 后台 5 张全部完成，服务在传输结束且不在前台时停止；小米深睡冻结见上方限制 |
| 释放后恢复原 Wi-Fi | 断开相机或退出相机流程后，系统恢复原 Wi-Fi 绑定；浏览器恢复上网，无需手动重开 Wi-Fi（失败时记录系统提示） | 审查修复版后台传输结束及退后台后原 Wi-Fi 地址与默认网络恢复；浏览器未单测 |
| 相机休眠后自动重连 | 相机休眠断开后回到应用，前台自动重连同一台相机；记录立即尝试结果、重试次数/间隔、回前台行为、成功率、失败原因与是否需重新扫码；身份不匹配与 WEP 按预期终止 | 已观测休眠时热点不可见及等待重试，唤醒后自动恢复待测 |
| 有界存储与临时文件清理 | 缩略图磁盘缓存不超过 64 MiB、元信息快照合计不超过 128 MiB；导入队列占用摘要与实际一致；手动确认清理不删除活动/待发布/已发布任务或已导入原片；7 天后重启清理暂停/失败/取消 `.part` | 待实测 |
| 四 APK 安装与升级 | 安装推荐 `arm64-v8a` 或通用 APK，核对版本、签名一致；从旧版同签名覆盖升级保留已保存相机、导入队列与已导入原片；不同 ABI 包不混装 | 待实测 |

真机记录应附脱敏截图、`routeMode` 等路由字段、操作步骤、观测结果与可关联的
`network.*` / `connection.failed` / `session.*` 诊断摘要；隐藏个人路径、SSID
与 GPS。采集命令见 [诊断与可观测性](Diagnostics-and-Observability.md)。
