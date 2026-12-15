# Sony PTP/IP 协议交叉核对

2026-11-11 首次对照公开资料核查 `SonyPtpCameraAdapter`。2026-12-13 至 15 日补充第一代 ZV-E10 的实测结果。下文区分参考抓包和 CamPort 真机记录，完整兼容性仍需通过 C-01 验收。

## 交叉核对来源

- `peiyuanix/zv-e10-creators-app-patcher`（`docs/en/01-how-it-works.md`、`docs/en/02-patches.md`）：针对 ZV-E10 一代与 Creators' App 的逆向，类名未混淆，含真实 PTP/IP 请求日志。
- `profitpioneer/iphone-protocol-sniffer`（`docs/sony-a7m4-case-study.md`）：对 A7 IV 的抓包记录，证明 Wi-Fi 控制通道走 PTP/IP，实时取景是端口 60152 的 HTTP 流。
- `gphoto/libgphoto2`（`camlibs/ptp2/ptp.h`、`library.c`）：PlayMemories / Imaging Edge Mobile 时代的 Sony PTP 扩展命名。

## 内容会话协商

下列顺序来自 Creators' App 的 Smartphone Connect 内容传输参考抓包。CamPort 优先尝试标准 `OpenSession` 和 `GetStorageIDs`，能读到存储卡就继续枚举。仅在标准路径未取得存储、设备有内容传输线索时，才尝试下列 Sony 协商。`0x9202` 返回的属性和控制码数组不能补入 `GetDeviceInfo` 声明的操作集。

```
GetDeviceInfo (0x1001)
→ SDIO_OpenSession (0x9210, [1, 1])
→ SDIO_Connect (0x9201, [1,0,0])
→ SDIO_Connect (0x9201, [2,0,0])
→ SDIO_GetExtDeviceInfo (0x9202, [300])
→ SDIO_Connect (0x9201, [3,0,0])
→ SDIO_SetContentsTransferMode (0x9212, [2,1,0])
→ GetStorageIDs / GetObjectHandles / GetObjectPropList
```

## 分块读取

以当前会话 `GetDeviceInfo` 报告的操作为准，按 `0x9219 → 0x9211 → 0x101B` 的优先级选择，跳过未声明的操作。不要按机型、固件或配套 App 写死操作码。

- 参考资料中 Creators' App 的抓包使用 `0x9219`，libgphoto2 的 IEM 定义使用 `0x9211`。两种 Sony 扩展都传 `[handle, offsetLow, offsetHigh, count]`。标准 `GetPartialObject (0x101B)` 只传 `[handle, offset, count]`，偏移量限 32 位。
- 2026-12-14，CamPort 连接第一代 ZV-E10（固件 `2.02`）的 Android 日志记录到 `0x9211` 分块读取，方向解析结果包括 `8` 和 `1`。复核时用 `scripts/capture-logs.sh` 对照同一会话的机型、固件、`operation` 和 `metadata.orientation.resolved`。
- 读取方向时若相机返回 `OperationNotSupported (0x2005)`，本会话移除该操作再尝试下一项。浏览时禁止为解析方向或生成预览而下载完整原片。只有用户明确请求原片且文件大小允许时，才可退回 `GetObject (0x1009)` 从头传输。

## 单图预览实测

[三组样片与 MPF 偏移复算](../wiki/Compatibility-and-Validation.md#单图预览实测)记录了 JPEG 尾部第二图的位置、同拍 ARW 返回的实际尺寸和配对覆盖率。[真机排查](../wiki/Diagnostics-and-Observability.md#真机排查)说明如何区分缓存、分段命中和最终显示质量。

2026-12-14，第一代 ZV-E10 固件 `2.02` 在本次普通 PTP 会话中声明了 `0x9211` 和 `0x101B`，未声明 `0x9219` 或 `0x923E`。样本中的非零偏移请求经 `0x9211` 返回了重复的文件头，改用 `0x101B` 时返回 `0x2009`。重复头只影响本次预览的非零偏移读取，不能据此禁用其他文件或后续会话的读取能力。

- RAW 从 TIFF 目录读取内嵌 JPEG 的位置。在仅有旧版 Sony 扩展且预算足够时，从偏移 0 读到预览末尾，校验文件版本、头部一致性和 JPEG 首尾标记。单次预览的远程分段读取累计不超过 2 MiB 或文件大小的四分之一，取较小值。`DSC05866.ARW` 读取了 684193 字节的前缀，得到 1080×1616 的竖拍预览。`DSC05859.ARW` 读取了 1165495 字节的前缀。
- `DSC05866.JPG` 的 MPF 第二图起点为 `14659072`，最后 8 KiB 起点为 `15216289`。在这两个位置各读 8 KiB，`0x9211` 返回成功但内容均与文件头完全一致，`0x101B` 均返回 `0x2009`。该会话只从头读取最多 128 KiB 来定位 JPEG 索引，尾图不可达时停止。支持随机读取的适配器仍可按索引读取精确范围。
- 2026-12-15，单独打开 `DSC05866.JPG` 时，已验证可复用同拍 ARW 的内嵌图。`preview.loaded` 记录 `source=pairedRaw`、`quality=embeddedPreview`，读取事件对应 ARW 的文件 ID。若没有可用预览，界面仍可显示 `quality=thumbnail`。这两条路径本身不是按文件请求 2M；同日另行验证了纯 JPEG 的 `0x9803` + `0xD8B0` 压缩预览，见下一条。
- **纯 JPEG 的对象属性预览（2026-12-15 真机验证）。** 第一代 ZV-E10 固件 `2.02` 普通会话声明 `GetObjectPropsSupported (0x9801)` 与 `GetObjectPropValue (0x9803)`；对 JPEG 格式 `0x3801` 查询 `0x9801`，支持属性包含 `0xD8B0`。调用 `0x9803`，参数 `[handle, 0xD8B0]`，响应数据前 4 字节是小端长度，之后是完整 JPEG。15 张无同拍 RAW 的 JPEG 全部返回 1616×1080 的压缩 JPEG，398,888–932,293 字节，经现有 `preparePreview` 正确处理 `orientation=1/6/8`，没有请求 `GetObject`。扫描后的 12 次相机命令耗时 233–499 ms，中位数 408.5 ms（只含命令传输，不含排队与解码）。已接入 `SonyPtpCameraAdapter` 的 `PreviewMethod.cameraJpeg` 槽位，自动测试覆盖能力探测、响应校验、版本变化和方向归正。接入后的真机端到端记录：`DSC05688.JPG` 冷加载 `source=cameraJpeg`、1080×1616、`elapsed_ms=969`（`0x9803` 命令约 540 ms）；`DSC03478.JPG`（orientation 6）冷加载 1080×1616、方向正确、`elapsed_ms=766`；`DSC03477.JPG`（orientation 1）缓存/预取命中 `elapsed_ms=0`、`first_frame=18 ms`。冷加载没有请求 `GetObject 0x1009`、`0x9211`、`0x9219` 或 `0x101B`。这是独立于官方 2M 设置的真实响应，但不证明其他机型、固件或会话也有该属性。[真机样本与边界](zve10-jpeg-only.md) · [兼容性与验证记录](../wiki/Compatibility-and-Validation.md#单图预览实测)
- **纯 JPEG 的后缀/MPF 限制。** 3 张纯 JPEG 的 APP2 MPF 索引位于约 104–108 KB，第二图约 0.4–1.05 MB，却在原片 13–20 MB 的尾部。本次普通会话中 `0x9211` 可靠读取偏移 0，但非零偏移重复返回文件头（包括 `DSC05688.JPG` 的第二图起点与末段 8 KiB），`0x101B` 返回 `0x2009`。因此不能靠“读后缀”在预算内取尾图；反复从偏移 0 扩前缀只会白等。CamPort 纯 JPEG 现在直接走 `0x9803` + `0xD8B0`，失败时回退缩略图，不自动下载完整原片。
- **目录句柄与元信息快照（2026-12-15 真机验证；2026-12-16 目录解析补充）。** `GetObjectHandles (0x1007)` 在 ZV-E10 上还会返回 association（目录）句柄，不能直接当作文件数。ZV-E10 的卷标不可靠，快照以已核实的相机序列号加存储信息指纹为键。媒体句柄跨会话稳定：复用快照后只对新增句柄调用 `0x1008`，文件信息与缩略图缓存（`source=disk`）可直接命中。目录句柄不进入媒体列表，但适配器用 `0x1008` 返回的名称与 parent 字段沿 association 父链解析真实卡目录（如 `DCIM/100MSDCF`）：要求父句柄仍在当前存储句柄集内，逐段校验目录名，检测循环并限制深度为 32；任何一段缺失、非目录或非法名称时回退内部合成标识，UI 不展示它，也不猜测路径。该解析由模拟 PTP 适配器测试覆盖，真机目录文本待验收。`0x1007` 一次响应约 21,708 字节，耗时约 1.2–1.6 s。同一句柄内容被替换且句柄和存储指纹未变时，当前只能通过手动刷新（`forceFull`）检测，这是当前取舍。
- 复测时先筛选 RAW，打开图库后返回日历再进入同一天。对照 `thumbnail.loaded` 的 `stage=repository`、`source` 和 `total_ms`。切换横竖照片时核对 `preview.loaded` 的 `cached`、`elapsed_ms` 和画面方向。缓存读取时间不包含滑动动画。

## 实现差异与验证范围

- 参考抓包使用 `GetObjectPropList (0x9805)`。CamPort 在下述 ZV-E10 样本上已验证 `GetThumb`、`GetObjectInfo`、`GetObjectPropsSupported (0x9801)` 和 `GetObjectPropValue (0x9803)` 可用；其中 `0x9801`/`0x9803` 是标准 PTP 操作，`0xD8B0` 是 Sony 对象属性。
- GetObjectHandles 第三参：抓包为 `[65537, 0, 1073742000]`，CamPort 传标准 `[storageId, 0, 0]`（association=0 表示全部）。0 通常可工作，但需真机确认 Sony 是否要求特定关联过滤值。

## 拍摄方向

日期：2026-12-13。机型：第一代 ZV-E10，Smartphone Connect / 内容传输，Android 真机。以下是抓包与文件头解析得到的确定结论，用于解释“竖拍照片显示成横拍”。

1. **标准缩略图没有方向信息。** `GetThumb (0x100A)` 返回约 160×120 的 JPEG，真机上用系统工具读取不到 EXIF orientation。缩略图本身不携带方向信号，Flutter/Skia 也就无法自动旋转。
2. **ObjectInfo 的宽高不能判断横竖。** `GetObjectInfo (0x1008)` 的 `ImagePixWidth/ImagePixHeight` 在所有样本上都是 6000×4000，即传感器横向尺寸；竖拍照片同样如此，方向只存在于原片的 EXIF `orientation (0x0112)`。
3. **对象属性列表没有方向属性。** `GetObjectPropList (0x9805)` 返回 10 个标准 MTP 对象属性（StorageID、ObjectFormat、ProtectionStatus、ObjectSize、ObjectFileName、DateCreated、Width、Height、ImageBitDepth 等）。其中 `0xDCD3` 对照 libgphoto2 `ptp.h` 是 `PTP_OPC_ImageBitDepth`，不是方向；标准 MTP 也没有方向属性。
4. **可靠来源是原片头部的 EXIF。** 实测同一张照片的 ARW 与 JPG 都返回 `orientation=8`（竖拍），横拍为 `1`。Sony JPEG 的 APP1 Exif 段常大于 8 KiB 且内嵌整张缩略图，但 TIFF 头与 IFD0（含 0x0112）位于段首；ARW 是 TIFF 容器，IFD0 同样在文件前部。因此只读文件头即可解析方向，不需要下载完整原片。

日历计数和分页扫描不为方向读取原片。缩略图或预览首次需要方向时，优先复用会话缓存和图像自带的有效旋转信息。仍需解析时，通过[分块读取](#分块读取)获取 RAW/JPEG 原片开头 8 KiB，文件不超过 8 KiB 时跳过。结果按文件缓存，配对的 RAW/JPEG 可复用。缺少可靠方向时保持原样。

转码只归正一次。JPEG 解码器已应用内嵌 EXIF 方向时不再额外旋转。无方向的 `GetThumb` 图像使用按需解析的方向，原片字节保持不变。
