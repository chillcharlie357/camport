# 兼容与验证状态

## 目标矩阵

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| Android | 首版唯一发布目标 | 连接、日历、分页元信息、图库、缩略图、方向与压缩预览已在第一代 ZV-E10 + Android 真机核对；完整导入/后台矩阵待验收 |
| iOS | 仅工程编译检查 | 不发布 Release 附件；本地网络权限与后台传输未在物理设备验证 |
| macOS / Windows | 不支持 | 不再纳入构建、测试或发布流水线 |

## 相机兼容

| 相机 | 状态 |
| --- | --- |
| Sony ZV-E10 一代 | 首版目标；核心连接与图库读取已核对，完整导入/性能基线待完成 |
| 其他 Sony 机型 | 未验证，不宣称兼容 |
| 其他品牌 | 仅保留扩展接口，未实现；协议版图见 [多品牌相机连接协议调研](https://github.com/chillcharlie357/camport/blob/main/docs/research/multi-brand-camera-protocols.md) |

## 扫码连接

- 解析 Sony `W1:` 与标准 `WIFI:` 二维码，得到 SSID 与密码。
- 平台桥接：Android 用 `WifiNetworkSpecifier` 自动加入相机 Wi-Fi；iOS 仅保留编译检查，未接入自动加入。
- 状态：代码完成并有单元测试；真机已确认扫码与已保存相机都能进入 PTP/IP 内容传输，完整 30 次连接矩阵、密码变化和后台恢复仍在验收。

## 验证边界

- 当前自动化测试验证的是协议编解码、传输状态机、适配器逻辑、队列和界面行为，使用模拟数据和真实 `ServerSocket`，不代表相机性能。
- 以下结论必须等待真实设备验收后再写：
  - 连接成功率和耗时。
  - 冷图库首图时间。
  - 原片导入速度和字节完整性。
  - 后台切换后的连接保持和恢复。
  - 具体机型和固件组合。

## v4 首页与相机管理（#61）

- 自动化覆盖：首页扫码/搜索/手动/重连入口，手动地址与端口的就地校验和修正，
  等待网络/发现相机/读取信息阶段，取消后迟到结果不打开图库，失败重试与重新
  扫码，重连身份不匹配阻断，断开保留记录，忘记需确认且只删除该相机的记录与
  凭据（已导入原片保留），以及系统亮暗主题和横竖屏下首页/连接页的适配与输入
  保留。
- 模拟相机覆盖：本地 `tool/mock_camera.dart`（真实 `ServerSocket` PTP/IP）验证
  成功连接、拒绝连接、超时、身份不匹配和忘记后重新进入；测试使用回环重定向，
  生产适配器仍只接受局域网 IPv4。
- 未完成：上述 v4 界面与流程尚未在第一代 ZV-E10 + Android 真机上做亮暗主题、
  横竖屏和连接/忘记/重连人工验收；不把模拟相机与界面测试视为真机通过。

## 真机已验证的协议事实（2026-12-13）

环境：第一代 ZV-E10 + Android（vivo）+ Smartphone Connect。以下只证明具体协议行为，不改变“完整机型验收与性能基线仍待完成”的结论。

- 扫码与已保存相机都能进入 PTP/IP 内容传输，`GetStorageIDs` / `GetObjectHandles` / `GetObjectInfo` 可分页枚举文件。
- `GetThumb (0x100A)` 返回约 160×120 的 JPEG，且不含 EXIF orientation。
- 原片 ARW/JPG 的 EXIF `orientation (0x0112)` 可读：竖拍为 8、横拍为 1；`ObjectInfo` 宽高恒为 6000×4000，不能用来判断横竖。
- `GetObjectPropList (0x9805)` 返回标准 MTP 对象属性；`0xDCD3` 是 `ImageBitDepth`，不是方向，标准属性里没有方向。
- 缩略图磁盘缓存升级到 `thumbnail-v3` 后，旧版本保存的未归正竖拍缩略图被淘汰；重新加载的方向与 `metadata.orientation.resolved` 一致。

## 单图预览实测

2026-12-14 至 15 日，第一代 ZV-E10 固件 `2.02`，Android 通过 Wi-Fi 使用普通 PTP/IP 会话。USB 只用于手机调试。复核时仅读取每张 JPEG 的前 192 KiB 来解析索引，另用现有 RAW 预览服务检查同拍 ARW。两次读取针对不同的物理文件。

| 样片编号 | JPEG 文件字节数 | MPF 第二图起点（字节） | 第二图长度（字节） | 同拍 ARW 返回的预览（宽×高） |
| --- | ---: | ---: | ---: | ---: |
| 5859 | 21,351,607 | 20,304,896 | 1,046,711 | 1080×1616 |
| 5865 | 15,844,834 | 15,245,312 | 599,522 | 1616×1080 |
| 5866 | 15,224,481 | 14,659,072 | 565,409 | 1080×1616 |

**如何复算**。以 5866 为例，`MPF\0` 位于字节 105,393，紧接着的 TIFF 头位于 105,397。第二项中的偏移量相对这个 TIFF 头计算，`105397 + 14553675 = 14659072`，再加 `565409` 正好到文件末尾。三组样本都符合这个关系。约 48–50 KB 处是第一段 APP1 的边界，约 105–107 KB 处是 MPF 索引，两处都不能直接当作第二图起点。前部另有可识别的 160×120 小图。

**验证边界**。上表的第二图位置和长度来自索引，未读回尾部图像验证画质。右列尺寸来自 ARW 实际返回值。5859 的 RAW 预览调用约 1.44 秒，5865、5866 的复用调用分别约 21、25 毫秒，含调试调用开销。它们不能用作 JPEG 首帧时间或冷缓存 P50/P95。

**5866 的尾部读取实测**。另在同一普通会话中，分别从第二图起点 `14,659,072` 和文件最后 8 KiB 的起点 `15,216,289` 请求 8,192 字节。两次 Sony `0x9211` 都返回 `0x2001`，但内容与文件头逐字节相同。两次 `0x101B` 都返回 `0x2009`，没有数据。仅凭响应成功和长度正确就接受数据，会把文件头误当作尾图。

### 同拍 RAW 预览

本次卡内 5,391 个文件中有 2,679 张 JPEG、2,664 个 ARW。按同一相机和存储、同目录、同名主干、相同拍摄时间统计，2,664 张 JPEG 各有唯一 RAW，15 张无配对，未发现歧义。**99.44% 是这张卡的配对率**，全卡可解码率和显示一致性仍待实测。

2026-12-15，在同型号、同固件的普通 PTP/IP 会话中，用 Android 调试版从日历筛选 JPEG，打开 12 月 4 日的图库。以下是单次操作的 `preview.loaded.elapsed_ms`，包含取图和处理，不含屏幕绘制。横竖方向与来源标签均已对照手机画面。

| 操作 | 来源与尺寸 | 耗时 | 证据 |
| --- | --- | ---: | --- |
| 首开 5866.JPG | 同拍 RAW，1080×1616 | 1,434 ms | 缓存未命中，从 ARW 偏移 0 分别读取 8,192 和 684,193 字节 |
| 返回日历后打开 5866.ARW | RAW 内嵌图，1080×1616 | 93 ms | `embedded_disk_cache` 命中，同一份 323,682 字节预览 |
| 切回 JPEG，横滑至 5865.JPG | 同拍 RAW，1616×1080 | 1 ms | 邻近预取后内存命中 |
| 连续横滑至 5859.JPG | 同拍 RAW，1080×1616 | 18 ms | 已启动邻近预取，不能作为冷加载样本 |

自动测试覆盖 JPEG 筛选、配对歧义、RAW 删除和替换、并发共享、损坏与超预算降级，以及「查看并保存原图」的回调目标。尚未逐张比较 JPEG 与 RAW 内嵌图的色彩、裁切或测得全库冷启动 P50/P95。

### 纯 JPEG：对象属性压缩预览（2026-12-15）

同一机型与固件、普通 PTP/IP 会话，对 15 张没有同拍 RAW 的 JPEG（含 `DSC05688.JPG`，其余原片约 10.6–15.9 MB）做只读取证：`GetObjectPropsSupported (0x9801)` 对 JPEG 格式 `0x3801` 列出 `0xD8B0`，再用标准 `GetObjectPropValue (0x9803)` 以 `[handle, 0xD8B0]` 取回相机生成的预览。

| 实测项 | 结果 |
| --- | --- |
| 成功与格式 | 15/15 均返回完整 JPEG，响应数据前 4 字节为小端长度，长度与后续字节数一致 |
| 尺寸与体积 | 1616×1080；398,888–932,293 字节，中位数 556,741 |
| 方向与解码 | `inspectPreview` + `preparePreview(maxEdge: 2048)` 全部通过；9 张 `orientation=1`、5 张 `8`、1 张 `6`；输出方向已烘焙为 `1` 且宽高正确。3 张对照 `0xD8B1` 缩略图核对构图与方向一致 |
| 相机命令耗时 | 扫描后 12 次 `0x9803` 请求 233–499 ms，中位数 408.5 ms，P95 499 ms（仅 `command_ms`，不含排队、版本校验、解码或界面） |
| 其他属性 | `0xD8B1` 为 120×160 或 160×120、约 109–119 KiB 的小缩略图；`0xD8AF` 仅 1 字节 |

**后缀/MPF 路线的结论。** 3 张纯 JPEG 的 MPF 第二图约 0.4–1.05 MB，却位于 13–20 MB 原片尾部；普通会话中 Sony `0x9211` 的尾读返回重复文件头，`0x101B` 返回 `0x2009`。因此不能靠读取后缀在预算内拿到第二图，纯 JPEG 改走对象属性路径；该能力已接入 Sony 适配器的 `PreviewMethod.cameraJpeg` 并由自动测试覆盖。

**接入后的真机端到端记录（2026-12-15，debug 构建）。** `DSC05688.JPG` 冷加载 `source=cameraJpeg`、1080×1616、`elapsed_ms=969`（`0x9803` 命令约 540 ms，响应约 932,293 字节）；`DSC03478.JPG`（orientation 6）冷加载 1080×1616、方向正确、`elapsed_ms=766`；`DSC03477.JPG`（orientation 1）缓存/预取命中 `elapsed_ms=0`、`first_frame=18 ms`。冷加载没有请求 `GetObject 0x1009`、`0x9211`、`0x9219` 或 `0x101B`；弱网/超时/取消与全库 P50/P95 仍待复测。详见[纯 JPEG 调研记录](https://github.com/chillcharlie357/camport/blob/main/docs/research/zve10-jpeg-only.md)。

### 快速翻图与纯 JPEG

以下为接入对象属性路径之前的历史观测。2026-12-15，第一代 ZV-E10 固件 `2.02` 在全库扫描期间连续翻图，停在无同拍 RAW 的 `DSC05868.JPG`。调整调度前，`preview.loaded` 记录 9,330 ms，最终只有 120×160 缩略图。128 KiB 前缀请求占 7,842 ms，其中版本校验占 4,223 ms，分段占 3,618 ms。随后才请求缩略图，适配器用时 1,453 ms。各阶段包含命令排队时间，不能据此推算传输带宽。

新版在本地、同拍 RAW 和已验证的 `cameraJpeg` 均未命中后，对前缀受限的纯 JPEG 提前请求缩略图。切图时，已发出的 PTP 命令正常收尾，失去所有使用者的预览停止后续分段和回退。仍有使用者的同拍 RAW 读取继续共享。

模拟测试阻塞第一张的文件头后连续翻过 12 张。放行后仅最后一张继续读取，跳过中间 11 张。另有测试验证等候中的缩略图取消、当前图优先、预取转为当前图和首帧去重。以上验证请求顺序，尚无新版相同条件下的真机耗时。

复测时保持相同的扫描状态和翻页速度，分别记录目标图的缩略图缓存状态、首帧和最终预览。复用磁盘缩略图时单列热缓存数据。再打开一组横竖拍 JPEG 与 RAW，核对方向、来源与原片保存目标。

参见[单图预览与分段读取](Camera-Connection-and-Protocol#单图预览与分段读取)和[真机排查](Diagnostics-and-Observability#真机排查)。

## PTP 实现与平台适配

- 标准依据：ISO 15740:2013（PTP）；PTP/IP 传输参考 CIPA DC-X005。DC-X005 页面明确标注为 2005 年 tentative draft，不能将其称作当前 ISO 正式标准。
- 开源库评估：优先评估 [libgphoto2](https://github.com/gphoto/libgphoto2) 的 PTP 核心与 PTP/IP 传输实现。它采用 LGPL-2.1，并包含多品牌相机驱动；Sony 私有 SDIO 命令仍属于 CamPort 的品牌适配层。
- 集成状态：当前 App 仍通过仓库内 Dart `PtpIpTransport` 连接。尚未将 libgphoto2 原生库打包进 App，因此不能称为已切换。下一步只评估 Android 与未来 iOS 的原生构建、流式下载、PTP/IP 网络绑定和 Sony 私有命令桥接；桌面端不再支持。
- 早期曾在 Sony 会话协商成功后收到空存储列表，后续普通 PTP 会话能枚举一张卡。复测时同时记录会话路径和 `storage_count`，避免把某次空列表推广成机型限制。

## 证据来源

- [需求与验收标准](https://github.com/chillcharlie357/camport/blob/main/docs/requirements/sony-camera-requirements-and-acceptance.md)
- [产品与架构设计](https://github.com/chillcharlie357/camport/blob/main/docs/superpowers/specs/2026-11-10-sony-camera-transfer-design.md)
- [Android 参考应用静态协议线索](https://github.com/chillcharlie357/camport/blob/main/docs/research/android-protocol-evidence.md)
- [ISO 15740:2013](https://www.iso.org/standard/63602.html)
- [CIPA DC-X005 PTP-IP 文档](https://cipa.jp/std/documents/e/DC-X005.pdf)
- [libgphoto2 PTP/IP 实现说明](https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/README.ptp2)
- [libgphoto2 PTP 操作码与 Sony SDIO 扩展](https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/ptp.h)
