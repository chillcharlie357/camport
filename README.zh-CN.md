# CamPort

[English](README.md) | **简体中文**

CamPort 是一个面向 Android、本地优先的 Sony 相机照片浏览与导入应用，使用
Flutter 构建。它通过 Wi-Fi 连接相机，按拍摄日期展示文件数量，按需加载预览，
只传输用户选择的原片，不会把整张存储卡拷到手机。

## 为什么做 CamPort

现有 Sony 相机应用对老机型仍有明显缺口：

- **Imaging Edge Mobile**：连接与图传偏慢，切到后台后容易断开。
- **Monitor+**：部分功能付费，连接慢且容易失败。
- **Creators' App**：不支持第一代 ZV-E10 这类老机型。

CamPort 聚焦快速连接、按需元信息浏览和可靠的原片导入。遥控拍摄与实时监看不在
首版范围内。

## 功能

### 连接

- 首页提供四个明确入口：扫码连接、已连接相机 Wi-Fi 时搜索相机、手动输入局域网
  IPv4 地址与端口，以及已保存相机的重连。
- 首页沿用 v4 配色、图标描边、字重与 190 ms 入场动画，
  覆盖亮暗主题和横竖屏；内置 Inter 与 Noto Sans SC 字体，不依赖设备已装字体。
  平板横屏时，首页封面和连接卡片随可用高度伸展。相机日历将状态和快捷入口
  并排放在上方，下方月历横跨两栏，按剩余高度分配每周的空间。
  首页底部以低对比度显示安装包版本号（`v<version>`）；内容不足一屏时贴近底部，
  内容更长时随页面末尾滚动。
- 手动地址和端口错误就地提示并可原位修正，重试直接使用修正后的值；非局域网
  地址和 1–65535 之外的端口会在发起网络操作前被拒绝。
- 连接过程展示实际阶段：等待相机网络、发现相机、读取相机信息。取消会使进行中
  的请求失效，迟到的结果不会打开图库；失败后可重试或重新扫码。
- 解析 Sony `W1:` 与标准 `WIFI:` 二维码，通过 Android
  `WifiNetworkSpecifier` 加入相机热点；WEP 相机网络会明确提示改从系统 Wi-Fi
  设置手动连接。
- 相机 Wi-Fi 采用进程级路由：CamPort 加入相机热点后只用
  `ConnectivityManager.bindProcessToNetwork` 绑定自身进程，不提交常驻的
  `WifiNetworkSuggestion`，也不修改系统默认网络。无法并行时仍走同一流程并提示
  “正在使用相机网络，暂时无法上网”。路由所有权、并行/回退规则、释放时机与
  厂商 ROM 限制见 [Android 相机 Wi-Fi 进程级路由调研](docs/research/android-wifi-routing.md)，
  真机结果见 [V5 验收](docs/wiki/V5-Acceptance.md)。
- 只在本地网络内做 SSDP 发现，不扫描任意地址。
- 从凭证库重连已保存相机，并在复用会话或导入队列前核对相机身份。
- 相机休眠导致原生网络或 PTP/IP 会话断开后，CamPort 在前台自动重连，无需重新
  扫码：连接丢失后立即尝试一次；失败后按可注入的 2 分钟间隔最多再自动重试 3
  次；回到前台立即触发下一次尝试，但不重置重试计数。只有手动重试、新连接或
  成功重连会重置计数。重连会读取凭证库、重新加入 Wi-Fi、重新发现相机，并在
  PTP 握手时复核身份（单端点也不能跳过）；WEP 与未验证身份的手动记录不会自动
  加入 Wi-Fi。耗尽或终止失败后停止自动循环，保留离线快照与手动重试/重新扫码
  入口。
- 断开连接会保留该相机的记录和 Wi-Fi 凭据。忘记相机需要确认，且只删除该相机
  的连接记录与凭据；已导入的原片和已完成的队列任务保持不变。
- 应用跟随系统亮暗主题并使用中性表面色，单图画布在两种主题下都保持黑色。首页
  和连接页适配横竖屏，旋转时不丢失已输入的地址/端口和当前连接阶段。
- 建立 PTP/IP 命令/事件通道，兼容 Sony Smartphone Connect 内容传输协商。

### 图库与预览

- **相机日历**是连接后的默认入口，按拍摄日期分组并统计物理文件数量；同拍 RAW
  与 JPEG 分开计数，格式筛选同步更新数量，未知日期和全部文件都可访问。点日期
  打开完整图库并定位到该日，返回时保留当前月份和结果；支持切月、选年和空月。
  页面展示上次同步时间、部分扫描进度、缓存过期提示和重试入口；增量校准失败
  不会替换上次完整元信息快照，完整重建前会先确认。离线时仍可浏览缓存，但新
  导入和预览保存会禁用，重连后恢复。日历与图库随亮暗主题及横竖屏布局调整。
  元信息快照总预算为 128 MiB、单相机 64 MiB，按最近使用淘汰；只统计
  CamPort 受管文件，损坏或超限快照会被清理且不触碰未知文件。
- **完整图库**从所选日期打开并按拍摄日期分组，只纵向滚动，像数据库游标一样向
  上下两个方向分页；重叠页去重，遇到重复游标会停止扫描。只请求可见区域和
  下一行的缩略图，带并发上限、32 MiB 内存 LRU 和 64 MiB 磁盘缓存（单条
  2 MiB、7 天过期）；导入时缩略图并发降到 1。旋转和预览返回会保留滚动锚点，
  切换时间排序、合并显示或每页
  数量后也能定位到同一张照片。浏览不请求原片。
- **单图预览**从完整图库打开，并预取相邻预览。单击照片显隐控件，双击以触点为
  中心放大或还原，双指缩放后可拖动查看。缩放上限为 4×，并按当前解码图像尺寸
  与适屏尺寸进一步限制，低分辨率缩略图不会被无意义放大，双击放大目标同样受
  此限制。适屏时左右滑动切图，下滑返回图库并保留
  浏览位置，上滑打开拍摄详情。胶片带可独立横向滚动。亮暗主题均使用固定黑色
  画布，图片等比完整显示，竖屏信息在下方、横屏信息在右侧，旋转保留当前文件与
  勾选状态。
- 进出预览时，有可见缩略图就衔接缩略图，缺少目标时使用淡入淡出。切换格式和
  缩略图升级到清晰预览时淡入淡出。开启系统减少动画设置后，跳过预览转场和拖动
  归位动画。
- 预览信息行跟随当前成员显示文件名、序号、格式、大小、拍摄时间与预览来源；仅
  合并的多成员条目显示轻量格式 Tab，单格式不显示无效按钮。切换格式不请求原片。
- **拍摄详情**只解析当前原片开头最多 64 KiB 的 JPEG/TIFF EXIF，通过会话的受限
  预览范围读取，绝不自动下载完整原片。首屏以常用摄影单位显示可用的焦距、光圈、
  快门与 ISO；点信息图标、上滑或点曝光摘要可打开可滚动详情，竖屏从底部展开，
  横屏显示右侧面板。详情展示可用的拍摄时间、机身、镜头、曝光模式与补偿、测光、
  白平衡、闪光灯，以及原片格式、大小、分辨率（EXIF 尺寸；缺失时使用有界前缀内
  完整 JPEG SOF 帧头）、像素数、宽高比、由 PTP association 父链解析的可信卡目录、
  保存状态和仅在已校验保存后显示的实际路径，另有可选 GPS。缺失字段与空分组隐藏；
  不用预览尺寸、同拍 RAW 元数据或其他文件的 GPS 补齐；坐标不写日志，切换图片或
  格式时丢弃过期元信息。
- **可配置胶片带与选片标记**：预览在照片下方默认显示中号横向胶片带，可在“更多
  → 筛选与显示”中隐藏或改为小、中、大；偏好跨重启保留，保存失败可重试。胶片
  带跟随当前过滤、排序与合并结果，点缩略图切图，翻页时当前项滚入视口；长列表
  保持固定尺寸并横向滚动。当前、已选与已保存标记可区分，合并条目仅部分成员
  选中时显示部分标记。标记依据现有选择与导入记录，只请求可见邻域缩略图，浏览
  不触发原片下载。
- **单图仅下载当前格式**：预览顶栏的紧凑下载图标只提交当前显示的文件，不会因
  RAW/JPEG 合并卡片下载整组，也不改变批量选择。各文件状态区分待下载、排队、
  正在传输、已保存与失败重试（含共享发布待核实与重新核验）；重复点击不重复
  入队，离线不能开始新传输，切图、旋转、切换格式与重开预览不串状态。只有任务
  完成、已发布且核验通过才显示已保存；已保存 JPEG/PNG 可从本机副本查看，RAW
  保持原始格式，继续复用 Pictures/Downloads 目标分流与长度/SHA-256 校验。
- **RGB 预览直方图**：默认显示在格式 Tab 下方，可在“更多 → 筛选与显示”关闭，
  选择写入既有 v1 图库偏好并在重启后保留。来源标签与当前显示的图像一致（压缩
  预览、内嵌预览 · 非原片、同拍 RAW 内嵌预览、相机缩略图、已导入原片
  预览），不声称 RAW 传感器直方图。只使用已经取得的预览或缩略图字节在后台
  isolate 计算，沿用预览解码上限（1200 万像素、单边 16384、JPEG 按 1/2/4/8
  DCT 缩放逼近 1024 px 最长边），最多采样 65,536 个像素。关闭后不再计算；损坏或缺图会隐藏
  图表并清除旧结果，切换图片、格式或来源时用代次令牌丢弃迟到的异步结果，且
  不请求任何原片。
- **压缩预览降级链**：有效本地缓存或已导入原片、唯一同拍 RAW 内嵌预览、相机
  生成的 Sony JPEG 压缩预览（ZV-E10 已验证 `0x9803` + `0xD8B0`）、有界内嵌
  预览、最后回退缩略图。预览内存预算为 24 MiB。CamPort 不会为了生成预览自动
  下载完整 RAW 或 JPEG。
- **筛选、合并与按日选择**：格式筛选先于同名 RAW/JPG/PNG 合并执行，顺序为
  全部、JPEG、RAW、PNG、MP4。日期标题提供全选/取消全选；按日全选、部分选择、
  跨日勾选与清除共享同一物理文件集合，合并显示不改变物理计数。日历、完整
  图库和单图预览共享该选择状态。底部严格显示“已选 X 个文件”，不附日期来源
  统计；相机上已删除的文件自动取消选择，断线后重连已保存相机保留仍存在的
  选择，切换相机或确认导入后才清空。无结果、
  加载失败可重试，选择后切换筛选仍保持选择一致。图库界面使用
  `ThemeData` / `colorScheme` 适配亮暗主题（全局暗色开关由 #61 负责），并适配
  横竖屏。
- 缩略图与预览按需解析[拍摄方向](docs/research/sony-ptpip-protocol.md#拍摄方向)，
  在转码时只归正一次，原片字节保持不变。

### 导入

- 只下载用户选择的原片（或单图预览中当前显示的文件），保持源字节，不缩放、不
  转码、不重编码。
- 批量确认只汇总待传原片的格式、数量与总大小，并说明所选目标下已保存或已在
  队列中的跳过项；复用判断包含目标类型、目标身份与目录，同一源文件仍可导入
  另一个目标。取消或入队失败保留选择，入队成功后才清空。
- 相册目标按 Android 集合能力将 JPEG、PNG 存入 `Pictures/CamPort`，将 RAW、
  MP4 存入 `Download/CamPort`；下载目标统一保存全部原片。
- 使用 `.part` 临时文件并在校验后发布，失败可回滚；持久化队列支持逐文件进度、
  全局暂停/继续、单任务暂停/继续/重试（不误启动其他任务）、取消和重启恢复。
  共享存储校验以有界内存流式计算长度与 SHA-256；查看已保存原片时校验已读取的
  字节，不重复读取同一文件。相机身份不符绝不续传，权限失效或发布
  结果待确认时不会误报成功。
- 暂停、失败或取消任务的 `.part` 临时文件自最后活动时间（UTC 毫秒；旧记录
  缺失时回退为 `.part` mtime）起保留 7 天，自动清理只在队列加载/应用启动时
  执行。导入队列显示临时文件占用，并提供确认后的手动清理（不受 7 天限制）。
  清理使用同一保护矩阵：活动、排队/连接/复制、已校验待发布、发布中或结果
  未知、已发布任务和已导入原片都受保护；仅 CamPort 受管 `.part` 与 CamPort
  暂存目录中的孤立 `.part` 可清理。清理后保留任务记录并重置临时路径、进度与
  校验，后续重试重新创建 `.part`。媒体本体仍是普通文件，队列与元信息继续使用
  原子 JSON，不引入 SQLite。
- 导入队列优先显示图库缩略图。新任务记录可用的缓存键，离线重启后也能复用
  仍有效的缩略图。RAW 预览也会写入队列缩略图缓存（限制在 512 px 缩略图边长），
  新导入的 RAW 任务不再依赖此前的图库缩略图请求。已核验发布且没有可用缓存键的
  JPEG/PNG/ARW/DNG/CR2 任务（包括旧版升级的任务）可在 Android 10 及以上离线读取
  Android MediaStore 生成的缩略图；仍缺失或解码
  失败时显示文件夹图标。手机横屏时
  摘要在列表左侧，平板横屏时摘要和统计并排放在列表上方。
- 点任务行打开导入详情。竖屏上方显示照片，横屏左侧显示照片、右侧滚动查看
  信息。点照片进入全屏，已完成的 JPEG/PNG 优先打开核验通过的本机原片，
  其他任务（包括 RAW）显示缓存或 MediaStore 缩略图。
  点击图片可在适屏和 2 倍放大间切换，点击空白关闭。查看任务不会触发相机下载。
- 导入详情展示系统实际返回的保存位置、重试次数、最近错误、发布与校验结果及
  本机 SHA-256；共享存储任务可重新核验，已完成且可解码的 JPEG/PNG 原片可在
  本机打开，字节保持不变。
- Android 通过原生前台服务支持后台传输；iOS 保留原生通道代码用于编译检查，
  尚未在物理设备验证。

## 当前状态

CamPort 以 Android 为主目标，iOS 仅保留编译检查，桌面端不再纳入构建或发布
流水线。第一代 Sony ZV-E10 是参考机型。协议、队列和界面行为已有自动化测试
覆盖，其中导入确认、目标分流、队列恢复、重新核验与详情界面使用模拟共享存储
验证；连接、元信息、日历、图库分页、缩略图、方向与压缩预览链路已在真实
ZV-E10 上核对。完整硬件验收和性能基线仍在进行中，因此暂不宣称广泛机型兼容或
比同类应用更快。
V4 单图预览的黑色画布、信息行、格式 Tab、可配置胶片带、单图仅下载当前格式、
RGB 预览直方图与 EXIF 拍摄详情目前只有自动化界面测试覆盖，真机验收仍待进行。
直方图基于当前显示的预览图像，不是 RAW 传感器数据；显示已保存的本机原片时暂
不显示直方图。拍摄详情当前只解析当前原片前 64 KiB 的 JPEG/TIFF EXIF，并在
缺少 EXIF 尺寸时读取前缀内完整 JPEG SOF 帧头；卡内目录由 PTP association
父链解析并校验，无法确认时隐藏，不猜测或伪造卡内路径。

V4 相机日历的离线同步、校准失败保留完整快照、完整重建确认和离线禁用传输由
快照与模拟相机自动测试覆盖；这些 V4 交互尚未单独做真机验收。

v4 首页与相机管理流程已有界面/运行时测试和本地模拟 PTP/IP 相机覆盖（成功、
拒绝、超时、身份不匹配、忘记后重新进入）。首页另于 2026-12-16 在一台
Android 17 平板上实测了亮暗主题与横竖屏。2026-12-19 又在同一台平板上离线回归
新版首页、日历、导入队列、导入详情、本机原片全屏预览、2 倍缩放与旋转，并保留
了原有的 10 条已完成任务；完整连接相机的 V4 真机验收和手机尺寸真机核对仍待完成。
同日稍后在同一台平板连接第一代 ZV-E10，完成了同步、图库、单图预览、拍摄详情及
JPEG/RAW 导入检查，并发现和修复了新导入 RAW 任务缺少缩略图的问题；详见
[V4 验收](docs/wiki/V4-Acceptance.md)。

遥控拍摄、实时监看、相机设置修改、USB/MTP 导入和评分写回不在首版范围内。

V4 完整图库的筛选、合并、按日选择、双向分页、锚点保留以及亮暗/横竖屏行为
目前由自动化界面与单元测试覆盖；这些 V4 图库交互的真机验收仍待进行。全局
暗色主题开关由 #61 跟踪，V4 单图预览改版另行跟踪。

V5 的进程级相机路由、相机休眠后的前台自动重连、缩略图/元信息快照存储预算、
7 天 `.part` 自动清理与手动清理，以及通用 + ABI 分包发布由 Flutter、模拟相机
和 Python 发布流水线测试覆盖。2026-12-17 在小米 Android 17 平板上实测，
原版 V5 Debug 在热点名称不可读时误拒绝已保存的 ZV-E10，修复版 Debug
已通过已保存相机连接并显示日历。该平板连接相机期间仍会断开原 Wi-Fi。详见
[V5 验收](docs/wiki/V5-Acceptance.md)。

## 真机已验证

[V4 验收](docs/wiki/V4-Acceptance.md)记录 Flutter 全流程、模拟相机原片请求
与本轮待完成的第一代 ZV-E10 + Android V4 验收。

[V5 验收](docs/wiki/V5-Acceptance.md)记录本地自动化、发布校验与待完成的
Android + 第一代 ZV-E10 真机矩阵。

2026-12-16，一台 Android 17 真机安装 debug APK 后确认首页在亮暗主题和横竖屏下
均无运行时异常；该轮未连接第一代 ZV-E10，V4 其余真机检查仍待完成。

2026-12-19，同一台 Android 17 平板覆盖安装新版 debug APK，保留了 10 条已校验完成
的旧任务。补充已核验 MediaStore 缩略图回退后，离线队列在竖屏与平板横屏下均显示
真实本机缩略图；本机原片全屏预览、2 倍缩放、点击空白关闭及横竖屏导入详情布局
均通过。本轮未覆盖手机尺寸真机与连接相机的实时传输，详见
[V4 验收](docs/wiki/V4-Acceptance.md)。

同日稍后，同一台平板连接第一代 ZV-E10：相机日历同步 4,988 个文件，完整图库与
单图预览正常显示相机缩略图、同拍 RAW 内嵌预览和 EXIF，真实 JPEG 与 RAW 分别导入
到 `Pictures/CamPort` 与 `Download/CamPort`。新导入的 RAW 行最初显示文件夹图标；
修复后 RAW 预览会写入队列缩略图缓存，已核验的 RAW 家族任务也可回退到 MediaStore。
重新构建并覆盖安装后，离线实机确认队列行、导入详情和全屏查看均显示真实 RAW
缩略图。重装后热点已不在 Wi-Fi 扫描结果中，修复版未在连接状态复测；断线重连、
批量确认、连接状态暗色主题与手机尺寸真机仍未覆盖。

2026-12-13，第一代 ZV-E10 与 Android 真机确认：

- 可进入 PTP/IP 内容传输，并分页调用 `GetObjectInfo`。
- `GetThumb` 返回约 160×120 的 JPEG，且不含 EXIF 方向。
- 原片 ARW/JPG 的 EXIF 方向可读（竖拍 `8`、横拍 `1`）；`ObjectInfo` 宽高恒为
  6000×4000。
- `GetObjectPropList` 只返回标准 MTP 属性；`0xDCD3` 是 `ImageBitDepth`，不是
  方向。

完整证据与实现说明见 [Sony PTP/IP 协议核对](docs/research/sony-ptpip-protocol.md)。

2026-12-15，同一机型与 Android 设备还确认：

- 对没有同拍 RAW 的 JPEG，`GetObjectPropValue (0x9803)` 配合 Sony 属性
  `0xD8B0` 在 15/15 样本上返回可解码的 1616×1080 压缩 JPEG；相机命令中位
  408.5 ms、P95 499 ms。
- 测试卡 2,679 张 JPEG 中有 2,664 对唯一同拍 RAW；在 JPEG 与 RAW 条目之间切换
  时会复用同一份 RAW 内嵌预览。

详见 [纯 JPEG 预览调研](docs/research/zve10-jpeg-only.md)。

## 架构

- Flutter 界面以 Android 为目标；iOS 仅保留编译检查。
- `CameraSession` / `CameraAdapter` 端口把能力与协议解耦。
- `PtpIpTransport` 与 `SonyPtpCameraAdapter` 实现 PTP/IP 和 Sony 厂商操作。
- `ThumbnailRepository` 与预览服务负责按视口加载、多来源压缩预览降级、有界缓存
  和邻近预取。
- 元信息快照让日历数量在重连后立即可用。
- 持久化传输队列协调 Android 后台传输。
- 原生 `TransferNetwork` / `CameraRoutePolicy` 管理进程级相机路由；Dart
  `AppRuntime` 负责基于凭证的前台自动重连、有界缓存淘汰与临时文件清理。

## 项目标识

| 项目 | 值 |
| --- | --- |
| 用户可见名称 | CamPort |
| 仓库 | `chillcharlie357/camport` |
| Dart 包名 | `camport` |
| 本地 pubspec 版本 | `0.1.0+1`（本地构建回退值） |
| 构建版本 | 由推送的 tag 决定，如 `android-v1.2.3` 或 `ios-v1.2.3` |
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
```

`scripts/dev.sh` 设置 `JAVA_HOME`、共享 Android SDK 和共享缓存；
`tool/flutterw` 依次从 `$FLUTTER_ROOT`、仓库根的 `.tools/flutter` 或
`$HOME/.tools/flutter` 解析共享 Flutter SDK，并关闭版本检查。
`scripts/check.sh` 依次运行 CI 的格式检查、静态分析、Flutter 测试、Android 原生
单测和 Python 测试。终端只显示摘要，完整输出保存在 `output/logs/check-*.log`。

本机真机调试优先使用 Flutter 热重载，不必每次重新构建和安装 APK：

```sh
source scripts/dev.sh
tool/flutterw --no-version-check run -d <device-id> \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

在 Flutter 终端里按 `r` 热重载、按 `R` 热重启。确实需要独立安装包时再构建：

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

### 通过 tag 发布

GitHub Actions 不再在每次推送到 `main` 时构建或发布。推送明确的平台 tag 后，
才运行检查、构建目标平台，并对 Android 发布 GitHub Release：

| Tag | 结果 |
| --- | --- |
| `android-v1.2.3` | Android 正式版 |
| `android-v1.2.3-release` / `android-v1.2.3-stable` | 正式版兼容写法 |
| `android-v1.2.3-test` / `-beta` / `-rc` / `-alpha`（可加 `.N`） | Android 测试版；标记为 pre-release，不设为 Latest |
| `ios-v1.2.3` | 仅 iOS 编译检查，不发布 Release 附件 |

没有 `android-` 或 `ios-` 平台前缀的 tag 会被拒绝。版本和通道来自 tag，Android
build number 来自工作流运行编号。重跑会复用同一草稿，已发布版本保持只读幂等；
同名 tag 指向其他提交时会失败，不会强行覆盖。

Android 正式版同时发布四个版本相同、签名一致的 APK：
`camport-<version>-android.apk`（通用兜底）、
`camport-<version>-arm64-v8a.apk`（大多数手机推荐）、
`camport-<version>-armeabi-v7a.apk` 与
`camport-<version>-x86_64.apk`，以及 `BUILD-INFO.json`、
`SHA256SUMS.txt`。分包 APK 保留 Flutter 默认的 ABI `versionCode` 偏移并共用
同一 `versionName`；升级时保持同一签名密钥，每台设备安装一个包。

```sh
git tag android-v0.1.8
git push origin android-v0.1.8

# 测试版示例
git tag android-v0.1.8-beta.1
git push origin android-v0.1.8-beta.1
```

## 文档

- [文档索引](docs/README.md)
- [发布流水线设计](docs/superpowers/specs/2026-11-10-cicd-release-design.md)
- [需求与验收标准](docs/requirements/sony-camera-requirements-and-acceptance.md)
- [重连、图库与导入规格](docs/requirements/android-reconnect-gallery-import-spec.md)
- [架构决策记录](docs/adr/)
- [V5 验收](docs/wiki/V5-Acceptance.md)
- [Android 相机 Wi-Fi 进程级路由调研](docs/research/android-wifi-routing.md)
- [结构化诊断与日志 schema](docs/observability/README.md)
- [Sony PTP/IP 协议核对](docs/research/sony-ptpip-protocol.md)
- [Wiki](docs/wiki/Home.md)：功能、路线图、连接与兼容状态。

## 仓库结构

```text
lib/        Flutter 应用、领域模型、端口与协议适配器
test/       单元测试与组件测试
docs/       需求、ADR、调研与 Wiki 源文件
android/    Android 平台壳与后台传输
ios/        iOS 平台壳（仅编译检查）
tool/       Flutter SDK 包装、发布脚本与诊断工具
scripts/    共享开发环境
.github/    PR 检查与 tag 触发的发布工作流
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
- 图像解码器只接收明确允许的预览来源：有界 `GetThumb` 缩略图、相机生成的压缩
  预览、读取预算内的同拍 RAW 或文件内嵌预览、以及身份匹配的已导入本地原片。
  不为预览解码完整 RAW，也不为预览自动下载完整原片。
- 诊断日志不会进入 release 包，并由 CI 校验。

## 诊断与可观测性

Debug/Profile 构建输出带稳定 `CAMPORT_EVENT ` 前缀的结构化 JSON Lines 事件。
事件带操作、会话、图库扫描和导入任务关联 ID，因此连接、PTP、元信息、图库、
缩略图、预览与队列阶段不依赖自由文本匹配。

```sh
scripts/device-acceptance.sh --events 50 --json
scripts/device-status.sh --events 5 --summary
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

`device-acceptance.sh` 会打印设备状态，将最近 50 条 `CAMPORT_EVENT` 保存到
`output/logs/device-acceptance-<timestamp>.log` 并运行摘要。`--events 0` 采集
完整当前缓冲区，`--follow` 持续采集到 Ctrl-C 后再摘要，`--json` 在旁边写入
同名 JSON 摘要，`--screenshot output/screen.png` 保存当前屏幕，连接多台设备时
用 `--serial SERIAL` 指定目标，`--system-context` 另存精简系统旁路日志
（`*.system.log`），包含 CamPort PID、前台服务、电源状态与时间窗内的
`PowerManagerService`/`greeze`/传输唤醒锁行。按需排查仍可单独使用
`device-status.sh`、`capture-logs.sh` 和 `summarize_logs.py`。

关键按钮和已保存相机卡片带有稳定的 Flutter semantics 标识，在 Android
`uiautomator dump` 中映射为 `resource-id`（如 `scan-connect`、
`saved-camera-<id>`、`other-connections`、`manage-connections`）。真机操作时
优先使用这些标识而不是截图坐标，详见
[诊断与可观测性](docs/wiki/Diagnostics-and-Observability.md#真机-ui-稳定定位)。

异常 message 与 stack 需要 `--dart-define=CAMPORT_VERBOSE_LOG=true`，输出前会先
脱敏；本机用 `flutter run` 热重载调试时也可以直接带上该参数。仓库中的
[schema 与字段目录](docs/observability/log-schema.json) 由自动测试和 Dart 源码
保持一致。release 构建会移除所有 `assert(devLog(...))`，CI 还会拒绝包含诊断
前缀的 APK。

## 许可

仓库目前没有 LICENSE 文件。在添加许可证之前，源码不按开源许可证提供。

## 致谢

- [libgphoto2](https://github.com/gphoto/libgphoto2)：PTP 与 PTP/IP 参考定义。
- Dart 的 `image`、`archive`、`crypto`、`xml` 与 `mobile_scanner` 包。
- Sony 与 CIPA 公开的 PTP/IP 协议资料。
