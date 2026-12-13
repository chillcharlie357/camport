# 相机连接与协议

首版先打通 Sony 相机无线传输，协议层按通用 PTP/PTP-IP 与厂商扩展分层。真实机型行为仍需硬件验证；本文记录实现状态，不是兼容性承诺。

## 标准与开源实现

- **PTP**：ISO 15740:2013 定义数码影像设备间的图片传输协议；ISO 页面显示该版本于 2023 年复审确认仍为现行版本。PTP 定义会话、事务和对象操作，但不保证每台相机开放相同操作或存储卡访问能力。
- **PTP/IP**：CIPA 的 DC-X005 描述如何把 ISO 15740 PTP 承载在 TCP/IP 上，包含命令/数据通道和事件通道。该公开文档标注为 2005 年的 tentative draft，因此不把它写成现行 ISO 正式标准。
- **成熟实现参考**：[libgphoto2](https://github.com/gphoto/libgphoto2) 是 LGPL-2.1 授权的相机访问库，包含通用 PTP 核心、PTP/IP 传输实现和多品牌相机驱动。CamPort 的连接层以它作为标准 PTP/PTP-IP 的首选成熟实现评估目标；Sony/Nikon/Canon 等非标准命令仍由各自适配器处理。
- **平台状态**：libgphoto2 上游 PTP/IP 代码具备可移植性，但完整库的官方平台支持并不等于 Flutter 四端现成可用。Android/iOS 需要各自的原生构建与桥接；上游没有 Windows 支持承诺。正式切换前须完成 Android、iOS、macOS、Windows 的构建验证，并确认数据流式传输和 Sony 厂商命令可用。
- **当前实现状态**：仓库内的 `PtpIpTransport` 仍是当前运行实现，具备真实 `ServerSocket` 协议测试。尚未把 libgphoto2 打包进 App；在各平台替代实现通过构建与真机验收前，不宣称已经由 libgphoto2 驱动。

## 多品牌协议版图

除 Sony 外，Nikon、Canon 在内容传输模式下也走标准 PTP/IP（端口 15740），Fujifilm 走专有 55740 端口协议，Panasonic/Olympus/GoPro 走 HTTP 系协议，Nikon/Fujifilm/GoPro/Panasonic 还依赖 BLE 做发现与配网。完整的品牌协议分解、参考实现索引和接入顺序建议见 [多品牌相机连接协议调研](../research/multi-brand-camera-protocols.md)。

## 发现

- 使用 SSDP 发现相机，按设备描述和 USN 识别。
- 区分 PC Remote 与真实媒体传输，避免把遥控端点当作文件端点。
- 只在用户主动连接时发现，不持续扫描任意网段。

## 扫码配网

- 解析相机屏幕上显示的二维码，支持 Sony `W1:S:<prefix>:C:<name>:P:<password>:` 与标准 `WIFI:` 两种格式。
- 从 Sony 负载推导 `DIRECT-<prefix>:<name>` 形式的 SSID，区分 WPA 与开放网络，并正确处理 `\;` 等转义。
- 得到 SSID/密码后调用平台能力加入相机 Wi-Fi（Android 用 `WifiNetworkSpecifier`；iOS/macOS 无自动加入 API，退回手动连接提示），随后进入 SSDP 发现。
- 二维码中的 Wi-Fi 密码不落盘、不写日志，只作为一次性参数传给平台。

## PTP/IP 连接

- 建立命令连接和数据连接，完成握手后才发送命令。
- 先按 PTP 标准会话尝试读取存储卡；若机型需要 Sony `SDIO_*` 内容传输扩展，再使用 Sony 专属协商。零存储返回会与 PC Remote、协议错误区分显示。
- 校验会话、GUID、事务 ID、长度、phase 和 EndData。
- 命令串行执行；`tid=0` 不消耗从 1 开始的默认事务 ID。
- 设置 I/O 进展等待和 `sink.flush` 上限超时、可选保活间隔、最大包大小。
- 数据接收按块 flush 背压，`RawSocket` 每次最多读取 64 KiB，取消按块释放，避免累积。
- 连接中断、超时或 `close` 会释放活动命令和排队命令。

## 对象枚举与元数据

- 通过 ObjectInfo 获取文件名、格式、大小和可用拍摄时间等元数据。
- 目录分页读取，首页只读本页，避免一次拉取整卡元数据。
- 用稳定的存储信息哈希构建缩略图缓存键，避免错配缓存。
- 竖拍方向来自原片 EXIF `orientation (0x0112)`：分页扫描时对每页 RAW/JPEG 各读取 8 KiB 头部（Sony `0x9211`，退回标准 `0x101B`），批量解析并按文件缓存。ObjectInfo 的宽高与标准对象属性都不包含方向。

## 缩略图

- 使用 `GetThumb` 按需请求。
- 只解码 JPEG/PNG 缩略图，限制头部像素尺寸；RAW 不作为缩略图解码。
- ZV-E10 实测 `GetThumb` 返回约 160×120、无 EXIF 的 JPEG，因此缩略图本身没有方向；显示时套用预取到的原片方向，只在转码时归正一次。
- 原图预览在用户明确载入或导入时才请求，不使用原图生成图库缩略图。

## 原片下载

- 先 `describeFile` 再用 `expectFile` 校验源版本和预期长度。
- 优先使用相机在 `GetDeviceInfo` 中实际报告的 Sony 分块读取：ZV-E10 / Creators' App 为 `SDIO_GetPartialLargeObject (0x9219)`，旧 IEM 固件为 `0x9211`，参数都是对象句柄、低位偏移、高位偏移、单块不超过 1 MiB。
- 退回标准 `GetPartialObject (0x101b)` 或 `GetObject (0x1009)`；不符合期望字节数时回滚到已提交进度。
- 仅支持 `GetObject` 的相机重头下载，不声称支持断点续传。
- 下载过程进行字节计数与校验，成功校验后才发布最终文件。

## 扩展点

- `CameraSession` 接口把“能力”和“协议”解耦。
- `CameraSessionRegistry` 根据目标返回对应会话，未来可加入其他相机品牌的适配器。
- 首版 `canDownloadOriginals` 依据能力操作码判断，不在 UI 中写死机型分支。
- `PtpIpTransport` / `PtpCodec` 是通用 PTP/IP 层，可直接复用于 Nikon、Canon 的无线图传；HTTP 系品牌复用 `CameraHttpTransport`。
