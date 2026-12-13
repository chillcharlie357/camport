# 兼容与验证状态

## 目标矩阵

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| Android | 首版优先 | 连接、分页元信息、缩略图与拍摄方向已在第一代 ZV-E10 + Android 真机核对；完整导入/后台矩阵待验收 |
| iOS | 工程可编译 | 本地网络权限与后台传输待物理设备验证 |
| macOS | 工程可编译 | ad-hoc 签名，未公证；桌面保存待验证 |
| Windows | 工程可编译 | 未做 Authenticode 签名；桌面保存待验证 |

## 相机兼容

| 相机 | 状态 |
| --- | --- |
| Sony ZV-E10 一代 | 首版目标；核心连接与图库读取已核对，完整导入/性能基线待完成 |
| 其他 Sony 机型 | 未验证，不宣称兼容 |
| 其他品牌 | 仅保留扩展接口，未实现；协议版图见 [多品牌相机连接协议调研](../research/multi-brand-camera-protocols.md) |

## 扫码连接

- 解析 Sony `W1:` 与标准 `WIFI:` 二维码，得到 SSID 与密码。
- 平台桥接：Android 用 `WifiNetworkSpecifier` 自动加入相机 Wi-Fi；iOS/macOS 无自动加入 API，退回手动连接提示。
- 状态：代码完成并有单元测试；真机已确认扫码与已保存相机都能进入 PTP/IP 内容传输，完整 30 次连接矩阵、密码变化和后台恢复仍在验收。

## 验证边界

- 当前自动化测试验证的是协议编解码、传输状态机、适配器逻辑、队列和界面行为，使用模拟数据和真实 `ServerSocket`，不代表相机性能。
- 以下结论必须等待真实设备验收后再写：
  - 连接成功率和耗时。
  - 冷图库首图时间。
  - 原片导入速度和字节完整性。
  - 后台切换后的连接保持和恢复。
  - 具体机型和固件组合。

## 真机已验证的协议事实（2026-12-13）

环境：第一代 ZV-E10 + Android（vivo）+ Smartphone Connect。以下只证明具体协议行为，不改变“完整机型验收与性能基线仍待完成”的结论。

- 扫码与已保存相机都能进入 PTP/IP 内容传输，`GetStorageIDs` / `GetObjectHandles` / `GetObjectInfo` 可分页枚举文件。
- `GetThumb (0x100A)` 返回约 160×120 的 JPEG，且不含 EXIF orientation。
- 原片 ARW/JPG 的 EXIF `orientation (0x0112)` 可读：竖拍为 8、横拍为 1；`ObjectInfo` 宽高恒为 6000×4000，不能用来判断横竖。
- `GetObjectPropList (0x9805)` 返回标准 MTP 对象属性；`0xDCD3` 是 `ImageBitDepth`，不是方向，标准属性里没有方向。

## PTP 实现与平台适配

- 标准依据：ISO 15740:2013（PTP）；PTP/IP 传输参考 CIPA DC-X005。DC-X005 页面明确标注为 2005 年 tentative draft，不能将其称作当前 ISO 正式标准。
- 开源库评估：优先评估 [libgphoto2](https://github.com/gphoto/libgphoto2) 的 PTP 核心与 PTP/IP 传输实现。它采用 LGPL-2.1，并包含多品牌相机驱动；Sony 私有 SDIO 命令仍属于 CamPort 的品牌适配层。
- 集成状态：当前 App 仍通过仓库内 Dart `PtpIpTransport` 连接。尚未将 libgphoto2 原生库打包进各端，因此不能称为已切换。下一步要验证 Android、iOS、macOS、Windows 的原生构建、流式下载、PTP/IP 网络绑定和 Sony 私有命令桥接；上游目前不承诺 Windows 支持，需单独验证或提供 Windows 传输实现。
- Android 真机日志显示：ZV-E10 的 PTP/IP 命令/事件通道与 Sony 会话协商成功，但 `GetStorageIDs` 返回成功且空列表。这个结果与网络未连通不同；须先验证标准 PTP 会话与 Sony 内容模式，再判断相机状态或扩展命令差异。

## 证据来源

- [需求与验收标准](../requirements/sony-camera-requirements-and-acceptance.md)
- [产品与架构设计](../superpowers/specs/2026-11-10-sony-camera-transfer-design.md)
- [Android 参考应用静态协议线索](../research/android-protocol-evidence.md)
- [ISO 15740:2013](https://www.iso.org/standard/63602.html)
- [CIPA DC-X005 PTP-IP 文档](https://cipa.jp/std/documents/e/DC-X005.pdf)
- [libgphoto2 PTP/IP 实现说明](https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/README.ptp2)
- [libgphoto2 PTP 操作码与 Sony SDIO 扩展](https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/ptp.h)
