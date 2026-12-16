# 相机连接与协议

首版先打通 Sony 相机无线传输，协议层按通用 PTP/PTP-IP 与厂商扩展分层。真实机型行为仍需硬件验证；本文记录实现状态，不是兼容性承诺。

## 标准与开源实现

- **PTP**：ISO 15740:2013 定义数码影像设备间的图片传输协议；ISO 页面显示该版本于 2023 年复审确认仍为现行版本。PTP 定义会话、事务和对象操作，但不保证每台相机开放相同操作或存储卡访问能力。
- **PTP/IP**：CIPA 的 DC-X005 描述如何把 ISO 15740 PTP 承载在 TCP/IP 上，包含命令/数据通道和事件通道。该公开文档标注为 2005 年的 tentative draft，因此不把它写成现行 ISO 正式标准。
- **成熟实现参考**：[libgphoto2](https://github.com/gphoto/libgphoto2) 是 LGPL-2.1 授权的相机访问库，包含通用 PTP 核心、PTP/IP 传输实现和多品牌相机驱动。CamPort 的连接层以它作为标准 PTP/PTP-IP 的首选成熟实现评估目标；Sony/Nikon/Canon 等非标准命令仍由各自适配器处理。
- **平台状态**：libgphoto2 上游 PTP/IP 代码具备可移植性，但完整库的官方平台支持并不等于 Flutter 端现成可用。当前只评估 Android 与未来 iOS 的原生构建与桥接；桌面端不再支持。正式切换前须完成目标平台构建验证，并确认数据流式传输和 Sony 厂商命令可用。
- **当前实现状态**：仓库内的 `PtpIpTransport` 仍是当前运行实现，具备真实 `ServerSocket` 协议测试。尚未把 libgphoto2 打包进 App；在各平台替代实现通过构建与真机验收前，不宣称已经由 libgphoto2 驱动。

## 多品牌协议版图

除 Sony 外，Nikon、Canon 在内容传输模式下也走标准 PTP/IP（端口 15740），Fujifilm 走专有 55740 端口协议，Panasonic/Olympus/GoPro 走 HTTP 系协议，Nikon/Fujifilm/GoPro/Panasonic 还依赖 BLE 做发现与配网。完整的品牌协议分解、参考实现索引和接入顺序建议见 [多品牌相机连接协议调研](https://github.com/chillcharlie357/camport/blob/main/docs/research/multi-brand-camera-protocols.md)。

## 发现

- 使用 SSDP 发现相机，按设备描述和 USN 识别。
- 区分 PC Remote 与真实媒体传输，避免把遥控端点当作文件端点。
- 只在用户主动连接时发现，不持续扫描任意网段。

## 扫码配网

- 解析相机屏幕上显示的二维码，支持 Sony `W1:S:<prefix>:C:<name>:P:<password>:` 与标准 `WIFI:` 两种格式。
- 从 Sony 负载推导 `DIRECT-<prefix>:<name>` 形式的 SSID，区分 WPA 与开放网络，并正确处理 `\;` 等转义。
- 得到 SSID/密码后调用 Android `WifiNetworkSpecifier` 加入相机 Wi-Fi，随后用
  `ConnectivityManager.bindProcessToNetwork` 只绑定 CamPort 进程并进入 SSDP
  发现；释放时恢复 `previousBinding`。不提交 `WifiNetworkSuggestion` 或修改
  系统默认网络；设备无法并行时以 `routeMode=fallback`、
  `originalWifiRetained=false` 报告并在界面提示“正在使用相机网络，暂时无法
  上网”。WEP 网络不支持自动加入，会提示改从系统设置手动连接。iOS 目前仅保留
  编译检查，未接入自动加入相机 Wi-Fi。
- 扫码连接成功并核实相机身份后，CamPort 将重连凭据交给[系统凭证库](https://github.com/chillcharlie357/camport/blob/main/docs/adr/0002-credential-store-for-reconnect.md)。普通配置和日志不保存密码或二维码原文。无法核实身份或保存失败时，下次可能需要重新扫码。

## 连接入口、阶段与相机记录

- 入口：扫码配网、已连接相机 Wi-Fi 时直接搜索、手动输入局域网 IPv4 地址与端口，以及已保存相机重连。手动表单在本地校验地址与 1–65535 端口，错误可原位修正，重试使用修正后的值。
- 阶段：等待/绑定相机网络 → 发现相机（搜索或扫码后 SSDP）→ 读取相机信息（PTP/IP 会话与存储/内容读取）。连接页按实际阶段更新，取消会递增连接代次，使迟到的网络加入、发现或握手结果失效，不会打开图库；失败后可按失败阶段重试或重新扫码。
- 重连：已核实身份（`identityVerified`）的保存记录通过系统凭证库读取凭据并重新发现目标，握手完成后再次核对相机 ID；身份不匹配会终止连接、保留旧记录并提示重新扫码或手动连接。相机休眠导致原生网络丢失或 PTP/IP 会话断开后，CamPort 在前台自动执行同一路径：立即尝试一次，失败后每 2 分钟最多再重试 3 次，回前台立即再试但不重置计数；未验证身份的手动记录只重试保存地址，不自动加入 Wi-Fi。
- 断开与忘记：断开只关闭当前会话与相机网络，保留相机记录和凭据。忘记需二次确认，仅删除该相机在 `runtime.json` 的记录和系统凭证库中的凭据；已导入原片、导入队列中的已完成任务和本地文件不受影响。正在使用或仍有未完成导入任务时拒绝忘记。

## PTP/IP 连接

- 建立命令/数据通道和事件通道，完成握手后才发送命令。
- `GetDeviceInfo (0x1001)` 返回本次会话声明的操作。支持 `OpenSession (0x1002)` 时，先开标准会话并调用 `GetStorageIDs (0x1004)`。第一代 ZV-E10 固件 `2.02` 实测 `session.ready` 中 `contents=false`、`storage_count=1`，此时已能浏览卡内文件。
- 标准路径没有可用存储且存在 Sony 内容传输线索时，再尝试[内容会话协商](https://github.com/chillcharlie357/camport/blob/main/docs/research/sony-ptpip-protocol.md#内容会话协商)。`GetStorageIDs` 成功但列表为空，说明相机响应了命令，下一步应核对会话模式和卡的可见性。强制改用内容会话能否改善预览仍待验证。
- 校验会话、GUID、事务 ID、长度、phase 和 EndData。
- 命令串行执行；`tid=0` 不消耗从 1 开始的默认事务 ID。
- 设置 I/O 进展等待和 `sink.flush` 上限超时、可选保活间隔、最大包大小。
- 数据接收按块 flush 背压，`RawSocket` 每次最多读取 64 KiB，取消按块释放，避免累积。
- 连接中断、超时或 `close` 会释放活动命令和排队命令。

## 对象枚举与元数据

- 通过 ObjectInfo 获取文件名、格式、大小和可用拍摄时间等元数据。
- 日历只读文件元信息，按拍摄日期统计物理文件。同拍 RAW 和 JPEG 各计一次，即使图库将它们合并显示。`GetObjectHandles` 返回的对象还可能包含目录，不能直接用作文件数。
- 首扫默认先报告 8 个文件，再继续分批更新。返回日历或扫描重试时，保留已显示的较完整结果，不退回首批 8 条。已有[完整快照](https://github.com/chillcharlie357/camport/blob/main/docs/adr/0004-cached-metadata-snapshot.md)时，后台校准成功后再替换，只有完整结果能确认文件已删除。
- ZV-E10 真机已确认 `GetObjectHandles (0x1007)` 会返回 association（目录）句柄，媒体句柄跨会话稳定。快照以已核实的相机序列号加存储信息指纹为键（空卷标不可靠）；复用快照时只对新增句柄调用 `GetObjectInfo (0x1008)`。目录句柄不进入媒体列表，但其名称与 parent 可用于沿 association 父链解析真实卡目录（如 `DCIM/100MSDCF`），并校验目录名、循环、深度（≤32）与存储归属；无法确认时回退为不透明内部标识并在 UI 隐藏。同一句柄内容被替换且句柄与存储指纹未变时，当前只能靠手动完整刷新检测。
- 用稳定的存储信息哈希构建缩略图缓存键，避免错配缓存。
- 分页扫描只取文件元信息。展示时按需解析并缓存[拍摄方向](https://github.com/chillcharlie357/camport/blob/main/docs/research/sony-ptpip-protocol.md#拍摄方向)，不根据 ObjectInfo 宽高猜测。
- 单图拍摄详情只按需读取当前原片开头的 JPEG/TIFF EXIF（最多 64 KiB，复用预览受限范围读取）；缺少 EXIF 尺寸标签时仅在前缀内有完整 JPEG SOF 帧头时读取编码分辨率，不从 `ObjectInfo` 或预览图尺寸推断原片分辨率，不借用同拍 RAW 的元数据，也不记录 GPS 坐标。

## 缩略图

- 使用 `GetThumb` 按需请求。
- 只解码 JPEG/PNG 缩略图，限制头部像素尺寸；RAW 不作为缩略图解码。
- ZV-E10 实测 `GetThumb` 返回约 160×120、无 EXIF 的 JPEG，转码时按原片方向归正一次。
- 磁盘缩略图缓存带版本（当前 `thumbnail-v3`），默认上限 64 MiB（单条 2 MiB、7 天过期）；方向修复后旧版本中未归正的缩略图会被淘汰，重载时重新归正。
- 竖拍样本的 `ObjectInfo` 仍为 6000×4000，`0xDCD3` 是位深。需要时读取原片开头 8 KiB 的 EXIF `0x0112`。解码器已经处理过方向的 JPEG 直接显示，避免重复旋转。

## 单图预览与分段读取

打开单图时先查预览缓存和已导入、版本匹配的本地 JPEG。远端来源由适配器能力决定。浏览时禁止为了生成预览自动下载完整 JPEG 或 RAW。当前内嵌预览累计读取上限为 `min(2 MiB, 文件字节数 ÷ 4)`，从头重读的部分也消耗预算。纯 JPEG 的 `PreviewMethod.cameraJpeg` 走同一预览服务；相机侧压缩预览不计入前缀读取预算，但单次响应仍受 `maxBytes` 限制。

拍摄详情是独立于预览解码的受限读取：只读取当前照片原片偏移 0 起最多 64 KiB 解析曝光、机身/镜头和可信原片字段，不发送 `GetObject`，不缓存或展示其他文件的字段；保存路径只在保存状态经校验为完成后显示。

以下结果限于第一代 ZV-E10、固件 `2.02`、Android 普通 PTP 会话。每次重连都要重新核对能力。

| 操作 | 本次观测 | 排查要点 |
| --- | --- | --- |
| `GetThumb (0x100A)` | 约 160×120 的 JPEG | 可先展示。单图加载成功也可能只得到这张缩略图 |
| `GetObjectPropsSupported (0x9801)` / `GetObjectPropValue (0x9803)` | ZV-E10 对 JPEG 格式 `0x3801` 支持 `0xD8B0`；按 `[handle, 0xD8B0]` 返回相机生成的 1616×1080 JPEG | 标准 PTP 操作查询 Sony 属性；15/15 纯 JPEG 样本可解码。适配器连接时探测该能力，校验 4 字节小端长度与 JPEG 后返回预览 |
| Sony `0x9211` | 偏移 0 可读。部分非零偏移请求返回与文件头相同的字节 | 请求参数为 `[handle, offsetLow, offsetHigh, count]`。除长度外还要核对内容，重复头只影响本次预览的偏移读取 |
| `GetPartialObject (0x101B)` | 对上述样本改用 `[handle, offset, count]`，非零偏移返回 `0x2009` | 先核验对象版本和偏移 0 的可读性，单次分段失败不足以判定文件已删除 |
| `0x9219`、`0x1022`、`0x923E` | 本次 `GetDeviceInfo` 均未声明 | 不能据其他机型的抓包启用这些命令 |
| `GetObject (0x1009)` | 已声明，可以请求整个对象 | 仅供用户明确请求原片的流程使用，预览失败时回退缩略图 |

**纯 JPEG 端到端实测（2026-12-15，debug 构建）。** `DSC05688.JPG` 冷加载 `source=cameraJpeg`、1080×1616、`elapsed_ms=969`（`0x9803` 命令约 540 ms，响应约 932,293 字节）；`DSC03478.JPG`（orientation 6）冷加载 1080×1616、方向正确、`elapsed_ms=766`；`DSC03477.JPG`（orientation 1）缓存/预取命中 `elapsed_ms=0`、`first_frame=18 ms`。冷加载没有请求 `GetObject 0x1009`、`0x9211`、`0x9219` 或 `0x101B`。

**有同拍 RAW 时**，在已扫描的文件元信息中按相机、存储、目录、忽略大小写的文件名主干和准确拍摄时间查找唯一匹配。即使只筛选 JPEG 也不额外扫描。双方版本有效时，从 RAW 的 TIFF 目录定位内嵌 JPEG，按 RAW 的读取预算取图并归正方向。切换同拍 JPEG 和 RAW 共享同一份内嵌图。借用失败时保留 JPEG 的缩略图，不能把 RAW 缺失当成 JPEG 已删除。

**只有 JPEG 时**，由会话适配器提供读取能力，上层只请求 `PreviewMethod.cameraJpeg`。ZV-E10 已真机验证并对接：连接时查询 JPEG 格式的 `0x9801` 确认支持 `0xD8B0`，再用 `0x9803` 取回相机生成的 1616×1080 压缩 JPEG 并归正方向，无需原片下载。不支持该属性、超出预算或响应损坏时回退缩略图，不自动 `GetObject`。对支持随机读取的其他设备，可继续按 APP2 MPF 索引取第二图；只能在偏移 0 读取的设备（包括本次 ZV-E10 普通会话）不要扩读尾部。三张实测 JPEG 的第二图虽均小于 2 MiB，但都在 13–20 MB 原片尾部，普通会话的非零偏移会重复返回文件头。详见[纯 JPEG 真机记录](https://github.com/chillcharlie357/camport/blob/main/docs/research/zve10-jpeg-only.md)和[样片偏移与配对验证](Compatibility-and-Validation#单图预览实测)。

[Sony ZV-E10 帮助指南](https://helpguide.sony.net/ilc/2070/v1/zh-cn/contents/TP1000432932.html)中的「2M」是相机端发送影像的尺寸选项，官方文档未说明第三方可按文件请求该设置。本次实测的 `0xD8B0` 属性返回 1616×1080 压缩 JPEG，是独立验证的对象属性路径，不直接等同于官方 2M。CamPort 的 `2 MiB` 是读取字节预算，两者没有换算关系。

## 原片下载

- 先 `describeFile` 再用 `expectFile` 校验源版本和预期长度。
- 根据当前会话声明的能力选择[分块读取](https://github.com/chillcharlie357/camport/blob/main/docs/research/sony-ptpip-protocol.md#分块读取)操作，单块不超过 1 MiB。字节数不符合预期时回滚到已提交进度。
- 仅支持 `GetObject` 的相机重头下载，不声称支持断点续传。
- 下载过程进行字节计数与校验，成功校验后才发布最终文件。

## 扩展点

- `CameraSession` 接口把“能力”和“协议”解耦。
- `CameraSessionRegistry` 根据目标返回对应会话，未来可加入其他相机品牌的适配器。
- 首版 `canDownloadOriginals` 依据能力操作码判断，不在 UI 中写死机型分支。
- `PtpIpTransport` / `PtpCodec` 是通用 PTP/IP 层，可直接复用于 Nikon、Canon 的无线图传；HTTP 系品牌复用 `CameraHttpTransport`。
