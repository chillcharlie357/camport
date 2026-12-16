# CI/CD 与 Tag Release

日期：2026-11-10；2026-12-15 更新为按平台 tag 发布。当前交付范围：Android 为唯一发布目标；iOS 只做无签名编译检查；桌面端不再支持或构建。

## 触发与职责

- **PR 到 main**：执行格式、分析、Flutter 测试、Python 发布逻辑测试，以及 Android 原生 release-mode 构建检查。PR 阶段不读取项目发布签名、不创建 tag/Release。Android 使用一次性 CI 验证密钥分别构建通用与三个 ABI 分包 release-mode APK，文件名带 `-validation` 后缀（如 `camport-<version>-android-validation.apk`），仅作为 CI 产物，不得作为正式版本发布。
- **推送 tag**：只有 `android-*` 和 `ios-*` tag 触发 `.github/workflows/release.yml`。流程依次为 `prepare` → `checks`（复用 `ci.yml` 的格式/分析/测试）→ `packages`（复用 `build.yml` 的目标平台构建）→ Android 的 `publish`。普通提交和 push main 不再触发发布。
- **删除或强制更新 tag**：`prepare` 直接跳过，不构建也不发布。
- **单次构建绑定 SHA**：`prepare` 从 `GITHUB_EVENT_PATH` / `GITHUB_REF` 解析 tag，`checks`、`packages` 和 `publish` 都使用该 tag 指向的提交，不在运行中切换分支。

## Tag 规则

由 `tool/release.py` 解析，不合法 tag 直接失败：

| Tag 示例 | 平台 | 版本 | 通道 | 流水线结果 |
| --- | --- | --- | --- | --- |
| `android-v1.2.3` | Android | 1.2.3 | 正式版 | 检查、构建并发布稳定 Release |
| `android-v1.2.3-release` / `android-v1.2.3-stable` | Android | 1.2.3 | 正式版兼容写法 | 同上 |
| `android-v1.2.3-test` / `-beta` / `-rc` / `-alpha`（可加 `.N`） | Android | 1.2.3 | 测试版 | 检查、构建并发布 pre-release，不设为 Latest |
| `ios-v1.2.3` | iOS | 1.2.3 | 正式版 | 只做 `flutter build ios --no-codesign` 编译检查，不发布 Release |

补充约定：

- 平台前缀必须是 `android-` 或 `ios-`；`v0.1.8` 这类无平台 tag 会被拒绝。
- 版本接受可选 `v` 前缀，例如 `android-1.2.3`。
- 正式版通道可省略后缀，也可写 `-release` / `-stable`，但不接受通道编号；测试版通道为 `-test` / `-beta` / `-rc` / `-alpha`，可带 `.1` 这类编号。
- 版本和通道完全来自 tag，不再从 `pubspec.yaml` 推算或自动递增；应用 `build-name` 使用 tag 版本，`build-number` 使用 `GITHUB_RUN_NUMBER`。
- 流水线不自动创建 tag。由维护者明确推送目标 tag；推送前应确认 tag 指向预期提交。

## 构建与发布流程

1. `prepare` 解析 tag、校验 SHA、生成 `publish`、`platform`、`version`、`channel`、`prerelease`、`build_number`、`sha` 和 `tag` 输出。
2. `checks` 调用 `ci.yml`，对 tag 指向的提交运行完整格式、分析、Flutter 测试和 Python 测试。
3. `packages` 调用 `build.yml` 并传入 `platform`。Android 在需要发布的 tag 上使用项目发布密钥分别构建通用 APK 与 `armeabi-v7a` / `arm64-v8a` / `x86_64` 分包 APK；`tool/check_release_apk.py --abi-layout` 检查四个包的归档完整性、release 诊断前缀和实际 ABI 集合，`apksigner verify --print-certs` 检查每个包并确认四个签名证书一致。iOS 仅无签名编译。
4. 只有 Android 且 `prepare` 判定需要发布时运行 `publish`。它下载 `package-android`，生成 `BUILD-INFO.json` 与 `SHA256SUMS.txt`，上传并校验全部附件后再公开 Release。

Release 附件固定为：

- `camport-<version>-android.apk`
- `camport-<version>-arm64-v8a.apk`（推荐给大多数 Android 手机）
- `camport-<version>-armeabi-v7a.apk`
- `camport-<version>-x86_64.apk`
- `BUILD-INFO.json`
- `SHA256SUMS.txt`

### 通用 APK、ABI 分包与版本语义

- 通用 APK 与三个分包 APK 使用同一构建版本、同一提交和同一项目发布签名；`arm64-v8a` 作为推荐下载，通用 APK 作为兼容兜底。
- 分包 APK 保留 Flutter 默认的 ABI `versionCode` 偏移，因此四个 APK 的 `versionCode` 数值不必相同；它们共享同一 `versionName`。同一设备升级时保持同一签名密钥，不要把不同 ABI 的包当作同一安装包直接覆盖。
- `BUILD-INFO.json` 记录 tag、平台、版本、通道、预发布标记、构建号、commit 和 `android_abi_splits`（`recommended: arm64-v8a`、通用文件名与各 ABI 文件名）。`SHA256SUMS.txt` 覆盖四个 APK 与 `BUILD-INFO.json`。
- `tool/check_release_apk.py` 支持多个 APK、目录和 glob；`--abi-layout` 根据 CamPort 稳定文件名核对包内 `lib/<abi>/libapp.so` 与 `libflutter.so` 的 ABI 集合，通用包必须含三个 ABI，分包必须只含其名称对应的 ABI。
- 发布说明由 `tool/release.py` 生成，明确推荐 `arm64-v8a`、通用包兜底、分包 `versionCode` 偏移和升级时保持同一签名密钥。

### 为什么使用 REST Release ID

首次创建草稿时直接 `POST /repos/{repo}/releases` 并使用响应里的 `id` 上传附件，不再创建后扫描列表反查。此前 GitHub 列表/按 tag 查询存在短暂可见性延迟，导致刚创建的草稿被误判为不存在。草稿重跑时先按 tag 查询，再分页扫描 Release 列表作为恢复路径。

上传使用 GitHub 专用上传主机 `POST https://uploads.github.com/repos/{repo}/releases/{id}/assets?name=...` 和 `Content-Type: application/octet-stream`；不能走 `api.github.com`，否则会返回 404。附件上传后轮询 release id，确认所有预期文件名可见、每个资产有正整数 `size` 与 `sha256:` 摘要；随后把远端文件名集合、非空、大小和 SHA-256 与本地四个 APK、`BUILD-INFO.json`、`SHA256SUMS.txt` 逐项比对，并复核 tag 仍指向同一提交，才 `PATCH` 发布。正式版设置 `prerelease=false`、`make_latest=legacy`；测试版设置 `prerelease=true`、`make_latest=false`。

## 幂等与失败恢复

- 同一 tag 的草稿重跑会先校验本地待发布文件名集合完整、无重复、无未知文件和空文件，再删除同名旧附件并重新上传，避免重复附件；仍复用已有草稿 Release。
- 已公开版本重跑只校验附件集合、非空、大小与 SHA-256，不做覆盖；若已公开 Release 附件不完整、摘要不符或与本地文件不一致则失败，要求人工核查。
- 同名 tag 或 Release 指向其他提交时失败，不强行覆盖。
- 任一检查或构建失败都不会公开缺附件 Release。
- 已发布失败后修复代码时，应创建新版本 tag；仅对原草稿运行重跑失败任务时可保留原 tag 和 run number。

## 签名与权限

Android 使用固定项目发布密钥，通过 GitHub Actions secrets 注入；不得使用每台 runner 临时生成的 debug 签名发布正式 APK。发布构建缺少签名时明确失败。Secrets 为：`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`。临时密钥只供签名 job 使用，任务结束清理；上传目录只含分发包。

当前项目签名备份位于实施 worktree 的 `.tools/release-signing/`（不入 Git），其中 `camport-release.p12` 与 `keystore-password.txt` 必须一并保留，移除 worktree 前先另行备份。公开证书 SHA-256 为 `a1353154ca70fa3e9ca0acfe7a5f0cb96ef55c31d758bbfd0d06cada178a8938`。已配置四项仓库 Secrets。首次从 release 构建后，可对 APK 的签名证书指纹进行核对。

默认 token 只读；仅发布 job 有 `contents: write`。PR job 不继承签名 secrets。外部 Actions 固定提交 SHA，Flutter 固定为当前工程的 3.47.5，依赖按 lockfile 安装。

## 本地开发与热重载

本机真机调试优先使用 Flutter 热重载，不为每次改动构建和安装 APK：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check run -d <device-id> \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

需要独立安装包时再构建 `flutter build apk --debug`。本地构建 release APK 时，设置 `ANDROID_KEYSTORE_PATH` 及上述三个密码/别名环境变量，分别执行 `flutter build apk --release --build-name <version> --build-number <n>` 与 `flutter build apk --release --split-per-abi ...`，再用 `python3 tool/check_release_apk.py --abi-layout <四个APK>` 与 `apksigner verify` 核对 ABI 布局和签名一致；缺失签名配置时明确失败。日常 `flutter run` 和 debug 构建不需要发布私钥。

## 验收

- 普通 PR 更新只检查，不创建 tag/Release；push main 不发布。
- 推送合法 Android tag 时，检查、构建和发布使用同一 SHA 与 tag 版本；产出通用 APK 与 `armeabi-v7a` / `arm64-v8a` / `x86_64` 三个分包 APK，正式版和测试版的 `prerelease` / `make_latest` 正确。
- 推送 iOS tag 只执行编译检查，不创建 Release 附件。
- 非法 tag、无平台前缀 tag、删除/强制更新事件不发布。
- 任一检查、构建、ABI 布局或签名一致性检查失败都不产生公开的缺附件 Release。
- 发布前核对精确的六个附件名、非空、远端大小与 SHA-256 和本地一致；缺项、重复、未知资产或摘要不符时不公开。
- 草稿重跑可恢复并替换同名附件；已发布版本只读幂等；不接受 tag 指向其他提交。
- 必须区分本地静态/逻辑校验与 GitHub runner 的实际结果；`tool/tests/test_release.py` 覆盖 tag 解析、REST 草稿 ID、四个 APK 资产集合、ABI 元信息、SHA-256 清单、摘要不符拒绝、预发布、幂等重跑和草稿恢复，但首次真实 tag 发布仍需在 GitHub Actions 运行后核对。

参考：[GitHub PR/工作流事件](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows)、[Flutter Android 发布签名](https://docs.flutter.dev/deployment/android)、[Release API](https://docs.github.com/en/rest/releases/releases)。

## 操作与恢复

1. 确认提交与检查通过后，推送目标 tag，例如 `git tag android-v0.1.8 && git push origin android-v0.1.8`；测试版使用 `android-v0.1.8-beta.1`。
2. 发布失败时，在 Actions 中对原工作流运行选择重新运行失败任务。草稿阶段会补齐或替换附件；已发布阶段不会覆盖公开版本。
3. 已公开版本附件不完整或同名 Release 指向其他提交时，需要人工核查，流水线不会强行修复。
4. 发布附件位于 GitHub Releases，CI 临时构建包保留 7 天。Android APK 发布前应校验签名证书指纹和四个包的签名一致，并确认 `BUILD-INFO.json`、`SHA256SUMS.txt` 与实际文件一致；普通 Android 手机优先下载 `arm64-v8a` 分包，只有不确定 ABI 时使用通用 APK。
