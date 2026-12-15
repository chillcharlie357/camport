# 第一代 ZV-E10 纯 JPEG 有界预览：对象属性与协议证据

2026-12-15。范围为第一代 ZV-E10 固件 `2.02`、Android 通过 Wi-Fi 使用的普通 PTP/IP 会话、已存入卡且没有同拍 RAW 的 JPEG；USB 只用于手机调试。结论是：**标准 `GetObjectPropValue (0x9803)` 可以按文件读取 Sony 对象属性 `0xD8B0`，直接返回相机生成的 1616×1080 JPEG 预览，不需要下载原片。** 这是当前成本最低、已接入现有 `PreviewMethod.cameraJpeg` 通用槽位的路径，不依赖随机读取或文件尾部偏移。[协议实测](sony-ptpip-protocol.md#单图预览实测) · [Wiki 兼容性与验证](../wiki/Compatibility-and-Validation.md#单图预览实测)

## 真机已确认

- 会话声明了 `GetObjectPropsSupported (0x9801)`、`GetObjectPropValue (0x9803)`、`GetObjectPropList (0x9805)`，未声明 `0x9219`、`0x1022`、`0x923E`。
- 对 JPEG 对象格式 `0x3801` 查询 `GetObjectPropsSupported (0x9801)`，可用属性包含 `0xD8AF`、`0xD8B0`、`0xD8B1`。`GetObjectPropList (0x9805)` 是另一个操作，已有记录只返回标准 MTP 属性，不能替代这里的属性支持查询。
- `GetObjectPropValue (0x9803)` 使用标准参数 `[handle, property]`。本次 `0xD8B0` 响应数据阶段的前 4 字节是小端长度，等于后续 JPEG 字节数；其后是完整 JPEG（`FF D8` 开头、`FF D9` 结尾）。这是本次 Sony 固件的响应格式，适配器需要校验长度并枚举，不宜把长度前缀推广到其他对象属性。
- **`0xD8B0` 是相机生成的压缩 JPEG 预览。** 15 个无同拍 RAW 的 JPEG 样本全部返回 1616×1080，字节数 398,888–932,293，中位数 556,741。样本包含 `DSC05688.JPG`（`00010001:4000a1d1`，原片 19,102,313 字节）及另外 14 个原片约 10.6–15.9 MB 的 JPEG。
- 用项目现有的 `inspectPreview` 和 `preparePreview(maxEdge: 2048)` 解码全部 15 份响应：9 份 `orientation=1` 保持 1616×1080，5 份 `orientation=8` 与 1 份 `orientation=6` 归正为 1080×1616，输出 EXIF 方向均为 `1`。另对 3 份有 `0xD8B1` 对照图的样本核对了拍摄时间、方向和像素构图，横拍与两种竖拍均保持正向。`0xD8B0` 自带原文件的 EXIF 方向，不能靠响应宽高猜测竖拍。
- 同批 3 个样本的 `0xD8B1` 返回 120×160 或 160×120 JPEG，约 109–119 KiB；`0xD8AF` 返回 1 字节 `00`。最小缩略图和属性方向信息都不是清晰预览的替代品。
- 扫描结束后的 12 次独立 `0x9803` 请求（属性 `0xD8B0`），相机命令耗时 233–499 ms，中位数 408.5 ms，P95 499 ms。这里只看 `ptp.command.completed` 的 `command_ms`，不含命令排队、`describeFile` 版本校验、图像解码或界面帧耗时；因此还不能当作端到端清晰预览 P50/P95。

## 为什么后缀/MPF 尾图不作为方案

- 普通会话里 `GetPartialObject (0x101B)` 即使偏移为 0 也返回 `0x2009`。Sony `0x9211` 在偏移 0 可读，但非零偏移不可靠：`DSC05688.JPG`（19,102,313 字节）的第二图起点 `18,278,400` 和末段 8 KiB 起点 `19,101,121` 均返回与原文件头相同的字节；`DSC05866.JPG` 的同类读取也重复返回文件头。响应成功且长度正确，不代表拿到的是目标偏移。
- 3 张纯 JPEG 的前 128 KiB 布局一致：APP1 Exif 约 46–50 KB（其中只有约 160×120 小图），APP1 XMP 为 57,344 字节，APP2 MPF 索引位于约 104–108 KB。MPF 第二图约 0.4–1.05 MB，但位于原片 13–20 MB 的尾部。
- 普通会话的 `0x9211` 只能可靠读前缀，`0x101B` 不可用。为取尾部第二图必须读完整张原片，违反“预览不自动下载完整原片”和累计读取预算 `min(2 MiB, 文件字节数 ÷ 4)`；反复从偏移 0 扩前缀只会白白耗费一到两秒。即使以后验证出可按偏移读取的会话，`0xD8B0` 在当前 ZV-E10 上更直接、更通用。

## 已接入方式

1. **沿用通用接口。** 上层只调用 `CameraPreviewSource.requestPreview(file, PreviewMethod.cameraJpeg, ...)`。`SonyPtpCameraAdapter` 把 `cameraJpeg` 映射到 `GetObjectPropValue (0x9803)` + `0xD8B0`；缓存、预取、调度、方向归一化和单图 UI 不出现品牌或属性号分支。其他品牌在各自适配器实现同一槽位。
2. **按会话和对象能力启用。** 连接时仅在会话声明 `0x9801` 与 `0x9803` 后，查询 JPEG 格式 `0x3801` 的属性列表，确认含 `0xD8B0` 才报告 `cameraJpeg`；不按品牌或文件名硬编码。属性不支持、协议错误或响应格式异常时仅关闭该能力，不误判文件删除，也不破坏会话；传输超时或已断开仍按连接失败处理。
3. **来源顺序保持一致。** 本地缓存/已导入原片 → 唯一同拍 RAW 的内嵌预览 → 已验证的 `cameraJpeg` → 缩略图。有同拍 RAW 时仍优先使用 RAW 前缀内嵌图，失败后再尝试 `cameraJpeg`；随机读取设备在无法使用 `cameraJpeg` 时仍可按 APP2 MPF 索引兜底，ZV-E10 普通会话前缀受限，跳过 MPF 直接回退缩略图。失败、超预算或无效 JPEG 时回退缩略图，只保留用户主动点击单图下载图标（或批量确认导入）触发的完整 `GetObject` 入口，预览路径禁止自动回退完整原片。
4. **响应校验。** 请求前后复核对象版本（`thumbnailKey`/文件名/大小/拍摄时间），校验 4 字节小端长度前缀、响应数据长度、`maxBytes`、JPEG SOI/EOI 和可解码尺寸；旧响应不能覆盖已替换文件。方向交给现有 `preparePreview` 只归正一次，避免双重旋转。

## 自动测试与真机验证边界

自动测试覆盖来源排序、失败和超预算降级、元数据变化、能力探测、`0x9803` 参数、响应长度与 JPEG 校验、连接关闭、方向 6/8，以及探测传输失败不会把会话误判为可用。

接入后的真机端到端预览（第一代 ZV-E10 固件 `2.02`，debug 构建开启 `CAMPORT_VERBOSE_LOG=true`）：

| 样本 | 场景 | 结果 |
| --- | --- | --- |
| `DSC05688.JPG`（`00010001:4000a1d1`） | 冷加载 | `source=cameraJpeg`，输出 1080×1616、506,386 字节；`preview.loaded.elapsed_ms=969`，其中 `0x9803` 命令约 540 ms、响应约 932,293 字节 |
| `DSC03478.JPG`（`00010001:40005a41`，orientation 6） | 冷加载 | `source=cameraJpeg`，输出 1080×1616 且方向正确；`elapsed_ms=766`，`0x9803` 约 352 ms |
| `DSC03477.JPG`（`00010001:40005a31`，orientation 1） | 缓存/邻近预取命中 | `elapsed_ms=0`，`first_frame=18 ms`，输出 1616×1080 且方向正确 |

冷加载记录中没有出现 `GetObject 0x1009`、`0x9211`、`0x9219` 或 `0x101B`。弱网/超时/取消、全库冷启动 P50/P95 与预取命中率统计仍待复测。

缩略图磁盘缓存已升级到 `thumbnail-v3`，旧版本中未归正的缩略图会被淘汰；重载后竖拍方向与 `metadata.orientation.resolved` 一致。

## 仍未验证

- 只有 15 张无配对 JPEG 的真机样本；带同拍 RAW 的 JPEG 是否也返回 `0xD8B0` 尚未单独测试，但当前优先走 RAW 内嵌图，不影响该方案。其他机型、固件或 Sony 内容会话未验证。
- `0xD8B0` 在更多文件上的尺寸上限、弱网/超时/取消行为，以及全库冷启动 P50/P95、预取收益和缓存命中率统计均待实测。
- 以上事实不改变 Sony 官方“2M”是相机端发送设置、亦不证明任意第三方能请求 2M；`0xD8B0` 是本次固件对象属性直接返回 1616×1080 JPEG 的独立实证。

## 外部资料边界

- [Sony 相机选图指南](https://helpguide.sony.net/ilc/2070/v1/en/contents/TP1000201577.html) 与 [Sony 手机选图指南](https://helpguide.sony.net/ilc/2070/v1/en/contents/TP1000201576.html)：说明官方 2M 传输选项，但没有公开对象属性号。
- [libgphoto2 PTP 定义](https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/ptp.h) 与 [alpha2go 协议记录](https://github.com/knallli/alpha2go/blob/v0.3.0/docs/protocol.md#handshake)：确认 `0x9211` 等 Sony 扩展的命名和参数，以及 α6700 会话差异；这些资料未证明 ZV-E10 普通会话可随机读取尾部。
- [SonyPhotoTransfer 的 ZV-E10 客户端](https://github.com/Morning-Sea/SonyPhotoTransfer/blob/main/app/src/main/java/com/morningsea/sonytransfer/ptp/SonyCameraClient.kt#L196-L378)：已尝试 `GetObjectPropValue(0xD8B1)`，并把清晰预览实现为完整 `GetObject`；本次实测把相邻属性 `0xD8B0` 验证为可直接返回的压缩 JPEG。
