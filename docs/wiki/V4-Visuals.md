# CamPort V4 视觉核对（#71）

2026-12-16。按 2026-12-15 冻结的 [CamPort v4 设计基线](../design/baselines/camport-v4/README.md) 核对，其中首页已按亮色竖屏与暗色横屏参考复刻。全部图片来自真实 Flutter 页面与 widget harness，使用模拟相机和脱敏数据；它们不是 APK 或 Android 真机截图。真机验收状态见 [V4 验收](V4-Acceptance.md)。

## 运行方式

视觉截图默认跳过，避免普通回归写出大图。需要显式指定输出目录：

```sh
source scripts/dev.sh
CAMPORT_V4_VISUAL_DIR=/private/tmp/camport-v4-visual-final \
  tool/flutterw --no-version-check test --no-pub test/v4_visual_test.dart
```

2026-12-16 运行结果：`00:28 +4: All tests passed!`。四个用例分别渲染亮色竖屏、亮色横屏、暗色竖屏、暗色横屏；逻辑尺寸为 390×844 和 844×390，导出时按 1.5 倍像素比保存。

- 文件：`test/v4_visual_test.dart` 负责流程、截图和拼图，`test/v4_visual_fixtures.dart` 提供模拟相机、样片和文件夹具。
- 字体：设计稿使用 `-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif`。Flutter 主题和首页内置 `assets/fonts/Inter-VF.ttf`（拉丁与数字）与 `assets/fonts/NotoSansSC-VF.ttf`（中文），测试把二者同时加载到 `Inter`、`NotoSansSC`、`Roboto` 和 `FlutterTest`，并从打包资源加载 `MaterialIcons`。系统字体与内置字体的字形仍有细微差别，但截图与应用使用同一套内置字体，不依赖机器已装字体。`CAMPORT_V4_VISUAL_FONT=/path/to/chinese-font` 可覆盖两族；找不到文件时测试直接失败。
- 数据：复用 `test/qr_connection_flow_test.dart`、`test/import_queue_reverify_test.dart`、`test/exif_metadata_fixtures.dart` 的模拟会话、凭据、共享存储和 EXIF 构造器；六张样片取自冻结原型内嵌照片，清除 EXIF 并等比缩至宽 1000 像素以内。模拟相机有 8 个物理文件（6 个 JPEG、2 个 ARW），分布在 2026-11-11 与 2026-11-12，合并显示为 6 项。
- 脱敏：模拟共享存储根目录为 `/tmp/camport-v4-visual-data/<mode>`，任务 ID 与内容 URI 为测试数据；不使用真机路径、GPS 或个人文件。
- 覆盖：每个模式按同一路径走完 13 个原型场景，并额外捕获「拍摄详情」以及旋转和大字号压测。`writeSheets` 断言 1–13 号场景均已捕获。

## 场景与截图索引

| 场景分组 | 包含场景 | 每个模式生成 |
| --- | --- | --- |
| 连接与恢复 | 01 连接相机、02 扫码配对、03 连接失败、13 相机管理 | `connection-<mode>.png` |
| 日历、图库与预览 | 04 相机日历、05 完整图库、06 单图预览、07 筛选与显示、12 离线缓存、14 拍摄详情 | `browse-<mode>.png` |
| 导入 | 08 确认导入、09 导入队列、10 导入详情、11 传输失败 | `transfer-<mode>.png` |
| 旋转与大字号 | 单图预览在 1.5× 字号与旋转后保持当前文件 | `large-text-<theme>-<orientation>.png` |

`<mode>` 为 `light-portrait`、`light-landscape`、`dark-portrait`、`dark-landscape`。共 12 张分组拼图和 4 张大字号单图。分组拼图只加了灰底、编号和场景名；格内是原始渲染画面的完整单元格。

### 亮色 · 竖屏（390×844）

[![亮色竖屏：连接与恢复](v4-visuals/connection-light-portrait.png)](v4-visuals/connection-light-portrait.png)

[![亮色竖屏：日历、图库与预览](v4-visuals/browse-light-portrait.png)](v4-visuals/browse-light-portrait.png)

[![亮色竖屏：确认导入与队列](v4-visuals/transfer-light-portrait.png)](v4-visuals/transfer-light-portrait.png)

### 亮色 · 横屏（844×390）

[![亮色横屏：连接与恢复](v4-visuals/connection-light-landscape.png)](v4-visuals/connection-light-landscape.png)

[![亮色横屏：日历、图库与预览](v4-visuals/browse-light-landscape.png)](v4-visuals/browse-light-landscape.png)

[![亮色横屏：确认导入与队列](v4-visuals/transfer-light-landscape.png)](v4-visuals/transfer-light-landscape.png)

### 暗色 · 竖屏（390×844）

[![暗色竖屏：连接与恢复](v4-visuals/connection-dark-portrait.png)](v4-visuals/connection-dark-portrait.png)

[![暗色竖屏：日历、图库与预览](v4-visuals/browse-dark-portrait.png)](v4-visuals/browse-dark-portrait.png)

[![暗色竖屏：确认导入与队列](v4-visuals/transfer-dark-portrait.png)](v4-visuals/transfer-dark-portrait.png)

### 暗色 · 横屏（844×390）

[![暗色横屏：连接与恢复](v4-visuals/connection-dark-landscape.png)](v4-visuals/connection-dark-landscape.png)

[![暗色横屏：日历、图库与预览](v4-visuals/browse-dark-landscape.png)](v4-visuals/browse-dark-landscape.png)

[![暗色横屏：确认导入与队列](v4-visuals/transfer-dark-landscape.png)](v4-visuals/transfer-dark-landscape.png)

### 1.5× 字号与旋转

大字号截图在单图预览中先双击放大、再点「缩小查看」，随后切到相反方向和 1.5× 字号捕获；文件名按截图实际方向命名。

| 亮色竖屏 | 亮色横屏 |
| --- | --- |
| [![亮色大字号竖屏](v4-visuals/large-text-light-portrait.png)](v4-visuals/large-text-light-portrait.png) | [![亮色大字号横屏](v4-visuals/large-text-light-landscape.png)](v4-visuals/large-text-light-landscape.png) |

| 暗色竖屏 | 暗色横屏 |
| --- | --- |
| [![暗色大字号竖屏](v4-visuals/large-text-dark-portrait.png)](v4-visuals/large-text-dark-portrait.png) | [![暗色大字号横屏](v4-visuals/large-text-dark-landscape.png)](v4-visuals/large-text-dark-landscape.png) |

## 与冻结设计的实际差异

以下差异来自逐张查看本轮实际渲染并对照 `docs/design/baselines/camport-v4/exports/` 中的冻结导出图。数量和路径使用模拟数据，不作为相机实测结论。

### 连接与恢复

- **01 连接相机**：已按冻结基线复刻。竖屏把 380×806 参考（含 36px 状态栏）扣除状态栏后与 Flutter 首页对齐：标题 18/550、hero 348×236 圆角 19、主标题 26/700 字距 -0.6、主按钮高 46 圆角 12、卡片圆角 17/水平内边距 14、行最小高 61、标题 15/550、副标题 12/400 行高 1.55；亮色、暗色及横屏两栏结构一致，内容以 190 ms 淡入出现。首页采用 380dp 竖屏 / 806dp 横屏居中画板并铺满可用高度；在 390×844 与 844×390 测试窗口内按设计稿尺寸居中，在逻辑宽度约 668dp 的 Android 平板上两侧会保留较宽背景留白。「上次连接于」时间来自运行数据，参考图固定为 09:18。参考图「浏览本机缓存」左侧因基线 CSS 的 `.calendar` 内边距误作用到同名 SVG 上而只显示一个小点，应用按设计意图显示完整日历图标。
- **02 扫码配对**：基线和导出图有取景框示例照片及「模拟识别成功／模拟连接失败」按钮；基线说明这些模拟按钮只用于评审，不进入产品。当前截图是实际扫码页的相机权限被拒状态：黑色背景、「无法启动相机」及权限提示。widget 测试不展示真实相机取景画面，扫码成功路径需真机验证。
- **03 连接失败**：基线是居中无线图标、说明文字及「重新搜索／重新扫码／手动输入地址」。当前页使用卡片布局，增加「Wi-Fi 设置」，并显示原始异常前缀：`Bad state: 没有发现相机；请确认智能手机连接模式，或手动输入相机 IP`；下方同时显示已保存相机卡。
- **12 离线缓存**：基线用「离线缓存」徽标和「重新连接」按钮；当前页显示「连接中断 · 缓存仍可查看」、黄色横幅「缓存可能已过期，重新连接后会自动同步」，重连入口是顶栏刷新图标，没有文字按钮。断开后保留之前的「已选 2 个文件」和底栏状态；基线该场景为 0 个文件。
- **13 相机管理**：基线是从首页打开的 `Sony ZV-E10` 弹层，展示连接状态、网络 `DIRECT-7F:ZV-E10`、固件 `2.02` 以及「断开连接／忘记相机」。当前视觉 harness 的第 13 张截图仍是从连接页捕获的「断开连接」已连接页面，因此分组拼图没有展示首页的管理弹层；首页「管理连接」实际会打开底部弹层，显示型号、连接状态、可用时的网络和固件，以及断开/重连与「忘记相机」。该弹层由 `test/v4_connection_mock_test.dart` 和 `test/runtime_screens_test.dart` 覆盖，未包含在本轮截图。
- **01 连接相机（页脚版本号）**：首页底部按需求新增低对比度安装包版本号，不来自冻结基线；内容不足一屏时贴底，内容更长时随页面滚动。现有导出图生成于该页脚加入之前。

### 日历、图库与预览

- **04 相机日历**：基线显示 31 个文件，并在日历下方单独列出「全部文件」「筛选与显示」；横屏为左侧信息、右侧日历的两栏。当前使用 8 个文件的模拟集，显示「上次同步 今天 HH:mm」（随运行时刻变化，本次截图为 04:14）、顶栏同步／下载／更多图标，以及「全部 8／JPEG 6／RAW 2」筛选片；筛选入口收进「更多」菜单。横屏未使用基线两栏布局，日历按单栏滚动，844×390 首屏只露出星期行，日期网格在折叠下方。
- **05 完整图库**：基线显示「21 项 · 31 个文件」，顶部有格式筛选片，竖屏 3 列、横屏 6 列紧凑方格，并带 `JPEG`／`RAW + JPG` 角标。当前为「6 项 · 8 个文件 · 全部 · 合并显示」，竖屏 2 列、横屏 3 列的大卡片，带文件名、大小与成员数、右上角复选框和固定底栏；格式筛选在弹层内。
- **06 单图预览**：基线示例为 `DSC02842.JPG`、3/19，信息面板内放格式页签、压缩来源和大小、曝光行、小直方图及胶片带，底部用圆形选择按钮。当前使用 `DSC_2840.JPG`、1/6 和 0.4 MB；黑色画布占主体，胶片带位于照片下方并带已选勾标，信息面板显示「缩略图预览」「RGB · 预览直方图 / 基于相机缩略图」、JPEG/RAW 页签及底栏已选计数。查看内置 RAW 预览时直方图说明为「基于内嵌预览 · 非原片」；保存后来源切换为本机原片并重新同步直方图，该状态未在本组截图捕获，由 widget 测试覆盖。390×844 下信息面板内容超过首屏、可继续滚动，「待下载」后的说明被底栏部分遮挡；横屏信息面板同样只显示首屏。
- **07 筛选与显示**：基线的格式筛选是横排片，页大小为 20/50/100 分段按钮，另有「外观 暗色/亮色」和「完成」按钮。当前页为「筛选与显示」底部弹层：格式是带数量的单选列表（全部 8、JPEG 6、RAW 2），页大小为 20 的下拉选择，没有应用内外观切换（跟随系统主题），关闭使用右上角 `×`。横屏首屏只显示到 RAW 选项，其余选项需滚动。
- **14 拍摄详情**：基线详情面板在曝光行下重复展示直方图、来源与大小，并列出相机型号 `Sony ZV-E10` 及「拍摄位置」GPS。当前详情面板从「拍摄详情 / DSC_2840.JPG」和曝光行直接进入「相机与镜头」「曝光与色彩」「原片信息」，直方图留在后方预览面板；模拟 EXIF 的相机型号为 `SONY ILCE-6400`（连接相机名称为 Sony ZV-E10），没有 GPS 字段。截图只覆盖面板上半部分到「宽高比」，更下方的存储卡目录、原片状态、保存位置和拍摄位置未进入首屏。

### 确认导入与队列

- **08 确认导入**：基线为 5 个文件、75.4 MB、JPEG×3／RAW×2，保存位置是带说明的单选行，底部一个整宽主按钮。当前为 2 个文件、2.2 MB、JPEG×1／RAW×1，保存位置使用 `Pictures`／`Downloads` 分段按钮，底部为「取消」和「加入导入队列」。390 宽度下 `Downloads` 发生断行（显示成 `Download` + `s`）；横屏弹窗高度受限，底部说明在折叠下方（`AlertDialog` 可滚动）。取消确认后模拟相机的原片下载计数保持 0。
- **09 导入队列**：基线是「已完成 1/5」、75.4 MB 与 5 条带缩略图的队列行。当前页有「导入任务」标签和全局「继续」按钮，显示「已完成 1/3」、2.9 MB；任务卡片展开显示进度条和「已完成／失败／待导入」状态，没有缩略图。操作按状态区分：已完成卡为「重新核验」，失败卡为「重新核验／重试」，待导入卡为「暂停任务／取消」。失败卡片直接显示模拟异常 `Bad state: 模拟传输失败，文件未写入`。
- **10 导入详情**：基线顶部有图片缩略图、分组信息卡和底部主按钮，保存位置为 `Pictures/CamPort/DSC02840.JPG`，校验显示「已通过 · 模拟」。当前页没有缩略图，操作以轮廓按钮放在上方，详情为单列字段，模拟保存位置为 `content://fake/1`，并显示模拟 SHA-256（`532e99…`）；这些是脱敏测试数据，不代表 Android 实际发布位置。
- **11 传输失败**：基线详情显示进度 35%、错误「传输超时，请重试」，并在详情内提供「重试」与「取消任务」。当前显示 `DSC_2841.JPG`、0%、原始错误 `Bad state: 模拟传输失败，文件未写入`、脱敏路径 `/tmp/camport-v4-visual-data/<mode>/Pictures/CamPort/DSC_2841.JPG` 和「尚未计算」的 SHA-256；详情页顶部只有「重新核验」，「重试」位于队列卡片内。

### 跨主题与通用

- 亮暗主题都使用黑色画布查看照片，普通页面分别为浅灰底深色控件和近黑底蓝色主操作。该实现不切换原型中的「外观」选项，而是跟随系统亮度。
- 所有 widget 截图右下角都有 `kDebugMode` 的 `DEBUG` 角标，属于调试构建叠加层，不在正式 APK 中；它会覆盖底栏右侧（例如预览底栏「清除」附近）的一小块区域。
- 分组拼图的灰底和场景编号由 harness 绘制，原型导出图的手机外框、状态栏和 9:41 时间不在 widget 截图中。

## 已实际执行的交互检查

- 先在模拟相机上扫码连接再断开，形成已保存相机；首页、扫码权限失败、搜索失败、重连和离线缓存均来自真实页面状态。
- 日历进入 11 月 12 日，打开筛选并打开「合并显示同名文件」；完整图库选择合并卡片后显示「已选 2 个文件」。
- 单图预览显示直方图，打开拍摄详情并关闭；双击照片放大，出现「缩小查看」，点击后恢复；旋转到相反方向并以 1.5× 字号截图，当前文件仍为 `DSC_2840.JPG`。
- 从预览返回后仍保留「已选 2 个文件」；再次打开筛选并按取消导入，模拟相机 `downloadOriginal` 计数为 0。
- 注入成功、失败和待导入三种队列任务后进入队列及对应详情；断开前暂停传输，离线页仍保留 2 个已选文件，并显示缓存过期提示。单任务暂停／继续／重试未在视觉流程中点击，由 `test/transfer_queue_test.dart` 与 `test/import_queue_reverify_test.dart` 覆盖。
- 每个场景捕获前断言 `tester.takeException()` 为空；最终人工查看全部 16 张输出，确认中文与图标可读、没有 Ahem 方块。

## 未覆盖与待实测项

- 2026-12-16 已在 Android 17 真机（`25079RPDCC`，1880×3008，450 dpi，系统字体缩放 1.1）安装 debug APK 并核对首页亮暗主题与横竖屏；未连接第一代 ZV-E10，也未验证其余 V4 页面的 APK 与真机行为。真实相机 Wi-Fi、PTP/IP、真实二维码取景、Android MediaStore、发布路径、相册可见性、权限与恢复仍需按 [V4 验收](V4-Acceptance.md) 实测。
- 大字号只在单图预览中以 1.5× 捕获；未覆盖系统最大字号下的首页、日历、图库、弹窗和队列全部滚动状态，也未做跨进程重启。
- 横屏多页（首页、日历、筛选、确认弹窗、队列等）在 844×390 首屏有折叠内容；截图记录的是打开后的首屏，未逐页补拍滚动到底部的状态。
- 场景 02 只证明权限被拒时的界面，不证明真实扫码预览；场景 10/11 只证明模拟共享存储和失败展示，不证明真实 URI、字节校验或媒体发布。
- 首页与冻结参考完成了几何与文本包围盒核对，其余场景为人工核对冻结导出图和真实渲染；当前没有自动像素差分或视觉回归门禁。上文列出的原始 `Bad state:` 文案、其他页面的布局与密度差异等需要由实现票确认是否接受或修复，本页不把它们标记为通过。
