# 多品牌相机连接协议调研

日期：2026-11-12。本文把 CamPort 当前只实现的 Sony PTP/IP 路径放到整个相机连接协议版图里，整理各品牌的连接/图传协议、公开或开源的参考实现，以及接入 CamPort `CameraSession` 扩展点的可行路径。

结论性质：**调研与静态交叉比对，不是兼容性承诺**。除 Sony PTP/IP 已有自动化测试外，其余品牌没有代码、没有真机验证，不能据此宣称"已支持某品牌"或"比某 App 更快"。

## 一、协议分层总览

相机与手机/电脑的连接，普遍由三层组成，只有中间"媒体访问"层决定图传怎么走：

1. **发现与配网**：SSDP/UPnP、mDNS、二维码、BLE GATT，决定"怎么找到相机并连上它的网络"。
2. **控制/媒体访问**：PTP/IP、HTTP/JSON、专有二进制、MTP/PTP(USB)，决定"怎么列表、取缩略图、拉原片"。
3. **实时取景（可选）**：HTTP MJPEG 流、UDP 流、专有流，只在遥控/监看时用到，与首版图传无关。

把这三层解耦，正是 CamPort 现有 `CameraSessionFactory` / `CameraSessionRegistry` 的设计意图：每个品牌实现自己的发现 + 媒体访问，但都挂在同一个 `CameraSession` 接口上。

## 二、跨品牌的核心标准：PTP/IP

PTP/IP 是 CIPA 标准化（ISO 15740 / CIPA DC-005）的"图传通用语言"，把 USB 时代的 PTP 协议搬到 TCP/IP 上：

- 默认端口 `15740`，两条 TCP 连接：命令/数据连接（发起方建立）+ 事件连接（响应方反向建立）。
- 命令/数据用 12 字节包头 + 载荷，事件用 12 字节包头；GUID、事务 ID、会话、phase、长度、EndData 都需要严格校验。
- 枚举对象、取 ObjectInfo 元数据、`GetThumb` 缩略图、`GetObject`/`GetPartialObject` 原片，都是标准 PTP 操作。

这意味着 Sony、Nikon、Canon 等只要在"Send to Smartphone / 连接智能手机"这类内容传输模式下，底层走的其实是同一套 PTP/IP，品牌差异集中在握手、厂商扩展操作码（vendor opcode）和发现方式上。

CamPort 已实现的 `PtpIpTransport` + `PtpCodec` 是**通用 PTP/IP 层**，不是 Sony 专属；Sony 专属逻辑集中在 `SonyPtpCameraAdapter` 的握手和厂商扩展操作码。这正是后续复用到 Nikon/Canon 的基础。

## 三、按品牌调研

### Sony（已实现）

Sony 有三条并存的访问路径，机型与菜单决定走哪条：

| 模式 | 协议 | 发现 | 能力 | CamPort 状态 |
| --- | --- | --- | --- | --- |
| Smart Remote / Camera Remote API | HTTP/JSON（`avContent`、`actTakePicture`、`startLiveview`） | SSDP `scalarwebapi` | 遥控、实时取景、JPEG | 未实现 |
| Send to Smartphone / 内容传输 | PTP/IP + `SDIO_*` 厂商操作码 | SSDP + 二维码 `W1:S:...` | 原片/RAW 图传 | 已实现 |
| USB PTP/MTP | PTP over USB | USB | 原片 | 未实现 |

> **为什么不用 Camera Remote API 做快速图库**：`getContentList` 在「手机直连相机（AP）」模式下只返回 JPEG（`content.original[].stillObject` 仅 jpeg），拼路径也拿不到 ARW；RAW 只能走 USB 或 PTP-IP 基础设施模式。少数老机身（A7ii/7RM2 + Smart Remote Control v4）能经 `setCameraFunction(["Contents Transfer"])` 列出 RAW，但那仍是旧 HTTP API 自己的「内容传输」相机功能，与 CamPort 使用的 PTP「Send to Smartphone」互斥——相机一次只能处于一种 Wi-Fi 功能。因此 CamPort 的图库/日历元信息以 PTP/IP 为唯一通道（见 `docs/adr/0001-single-ptp-metadata-channel.md`）。

参考实现：`sony-pm-alt`（Python，PTP/IP + SSDP）、`raw2dng`（PTP/IP）、libgphoto2（`camlibs/ptp2`）。

### Nikon

- **SnapBridge**：BLE GATT 负责发现/唤醒/自动传输，Wi-Fi 负责大图批量传输。
- **PTP/IP**：D 系、Z 系在 15740 端口走标准 PTP/IP；Z 系列常需先用 BLE GATT 写入才能激活 Wi-Fi 图传端口。
- **Wireless Mobile Utility**（旧）：Wi-Fi PTP/IP。

参考实现：`nikon-snoop`（Rust，D750 PTP/IP）、`aero-shutter`（Go，Nikon PTP/IP）。

接入 CamPort 的关键点：复用 `PtpIpTransport`，替换握手与 BLE 激活逻辑，厂商操作码很少。

### Canon

- **EDSDK**：USB 为主，底层是 PTP，Windows/macOS/Linux 最成熟的图传/遥控库。
- **CCAPI**：Wi-Fi/局域网，UPnP 发现 + HTTP 控制；现代、官方支持 iOS/Android/Linux，但需向 Canon SDK 门户申请授权（license-gated），不适合开源默认内置。
- **XC 协议**：多机位/视频场景的专有协议，不在首版范围。

参考实现：官方 EDSDK、CCAPI；CHDK 社区有 Wi-Fi PTP/IP 变体的逆向记录。

### Fujifilm

- 专有二进制消息协议，TCP 端口 `55740`，相机固定 IP `192.168.0.1`；**不是标准 PTP/IP**。
- 较新机型（X-T5、X100VI 等）的 Camera Remote / XApp 引入 BLE，发现与配对走 BLE，媒体访问仍走专有通道。

参考实现：`fuji-cam-wifi-tool`（C++）、`fffw`（Python，Fuji BLE 与固件）。

接入 CamPort 需要独立的 codec + 传输层，无法复用 PTP/IP。

### Panasonic / Lumix

- Image App / Lumix Sync：UPnP 发现 + `cam.cgi` HTTP 命令，实时取景走 UDP，BLE 用于唤醒。

参考实现：`liblumix`（C++）、`lumix-link-desktop`（JS/HTML）。

### Olympus / OM System

- OI.Share：HTTP CGI，相机固定 IP `192.168.0.10`，`get_*.cgi` / `set_*.cgi` / `switch_cammode.cgi` 命令，XML 响应；缩略图 `get_thumbnail.cgi`，原图走 `http://192.168.0.10/DCIM/...`。

参考实现：`libqt-omd`（Qt）、`olympus-wifi`（Python）。

### GoPro

- **Open GoPro**：官方开放协议，BLE 控制 + HTTP（Wi-Fi/USB，端口 8080），GPMF 元数据；本地 HTTP 无鉴权。

参考实现：官方 Open GoPro SDK（Python/Go）。

### 其他

- Samsung 智能相机：UPnP/DLNA（`nexus-cam` 等）。
- Ricoh/Pentax：以 USB PTP 为主，Wi-Fi 覆盖较窄。

## 四、参考实现索引

| 项目 | 品牌 | 协议 | 语言 | 用途 |
| --- | --- | --- | --- | --- |
| libgphoto2 / gphoto2 | 通用(USB) | PTP/MTP | C | USB 图传与遥控的事实标准 |
| sony-pm-alt | Sony | PTP/IP + SSDP | Python | Sony 无线图传参考 |
| raw2dng | Sony | PTP/IP | — | Sony RAW 拉取参考 |
| nikon-snoop | Nikon | PTP/IP | Rust | Nikon D750 无线协议参考 |
| aero-shutter | Nikon | PTP/IP | Go | Nikon 遥控/图传参考 |
| fuji-cam-wifi-tool | Fujifilm | 专有 55740 | C++ | Fuji X 无线协议参考 |
| fffw | Fujifilm | BLE | Python | Fuji BLE 发现/固件 |
| liblumix | Panasonic | cam.cgi HTTP | C++ | Lumix 无线参考 |
| lumix-link-desktop | Panasonic | cam.cgi HTTP | JS | Lumix 桌面参考 |
| libqt-omd | Olympus | HTTP CGI | Qt | OM/Olympus 参考 |
| olympus-wifi | Olympus | HTTP CGI | Python | Olympus 参考 |
| Open GoPro SDK | GoPro | BLE + HTTP | Python/Go | GoPro 官方开放协议 |

## 五、对 CamPort 架构的建议

现有扩展点已经足够，不需要推翻重做：

- `PtpIpTransport` / `PtpCodec` 保持通用，作为 Sony、Nikon、Canon 无线图传的共同底座。
- `SonyPtpSessionFactory` 只承载 Sony 的发现 + 握手 + `SDIO_*` 厂商操作码，不再往里面塞其他品牌。
- 新增 HTTP 协议适配器族（`CameraHttpTransport` 已存在）覆盖 Olympus/GoPro/Panasonic/Sony Smart Remote。
- 新增 BLE 发现/配网层（Nikon、Fujifilm、GoPro、Panasonic 都需要），作为"发现"能力的独立端口，与媒体访问解耦。
- 二维码解码从单一 Sony `W1:S:...` 扩展为按品牌路由：不同品牌二维码 payload 结构不同，需要品牌识别器。

**建议的落地顺序**（按复用程度与真实价值排序，不代表已获批准）：

1. Nikon：复用 PTP/IP，成本最低，先做静态协议核对再谈实现。
2. GoPro：Open GoPro 完全开放、文档齐全，是 HTTP + BLE 适配器的最佳起点。
3. Olympus/OM：HTTP CGI 结构规整，适合验证 `CameraHttpTransport` 抽象。
4. Canon：EDSDK（USB）成熟但需 SDK；CCAPI 需授权，都不适合首版静默内置。
5. Fujifilm / Panasonic：专有协议成本高，留到后续。

## 边界

- 本文所有品牌协议都来自公开文档、社区逆向与静态交叉比对，未在真机验证。
- Sony 之外没有代码，也没有自动化测试；接入其他品牌前必须先按本文件"参考实现索引"做静态核对，再谈实现与验收。
- 仍以第一代 ZV-E10 的 Sony PTP/IP 路径作为当前唯一"真实可用"的落地目标。
