# CamPort 文档

## 项目 README

- [English README](../README.md) / [简体中文 README](../README.zh-CN.md)：Android 定位、功能、状态、热重载、tag 发布与文档入口。

## GitHub Wiki 页面

- [Home](wiki/Home.md)：项目定位、当前能力与现状。
- [功能与限制](wiki/Features-and-Limitations.md)：已实现功能、安全边界与未完成项。
- [路线图](wiki/Roadmap.md)：已完成、进行中与后续版本。
- [相机连接与协议](wiki/Camera-Connection-and-Protocol.md)：SSDP、扫码、PTP/IP、日历/图库、缩略图、压缩预览与原片下载。
- [兼容与验证状态](wiki/Compatibility-and-Validation.md)：平台与机型矩阵、验证边界、真机已验证的协议事实。
- [V4 验收](wiki/V4-Acceptance.md)记录 Flutter 全流程、视觉核对入口和 Android 真机待验项目。
- [V5 验收](wiki/V5-Acceptance.md)记录进程级相机路由、休眠自动重连、有界存储、`.part` 清理与四 APK 发布的自动化证据和真机待验矩阵。
- [诊断与可观测性](wiki/Diagnostics-and-Observability.md)：结构化事件、关联 ID、日志采集和发布守卫。

## 需求与验收

- [完整需求与验收标准](requirements/sony-camera-requirements-and-acceptance.md)：功能、无线预览专项、性能、安全隐私、可靠性、后台恢复、平台范围、易用性与发布门槛。需求编号用于实现和测试追踪。
- [产品与架构设计](superpowers/specs/2026-11-10-sony-camera-transfer-design.md)：首版范围、Flutter 架构与相机协议边界。
- [V5 相机网络、休眠重连与存储/包体优化规格](superpowers/specs/2026-12-16-camport-v5-network-storage-release.md)与[实施计划](superpowers/plans/2026-12-16-camport-v5-delivery.md)。
- [同名合并与评分](superpowers/specs/2026-11-10-raw-jpeg-rating-design.md)：RAW/JPG/PNG 的简单合并规则与本机评分。

- [原文件评分写回](superpowers/specs/2026-11-10-rating-writeback-design.md)：本机与相机两处授权、图像数据保护、独立同步状态及未实现边界。

## 设计稿与基线

- [已批准的 v2 快照](design/baselines/sony-transfer-v2-approved/index.html)，[校验清单](design/baselines/sony-transfer-v2-approved/BASELINE.json)，Git 提交 `6c4db3b`。
- [工作设计稿](design/sony-transfer/index.html)：在基线上增补功能，不覆盖批准快照。
- [v2.2 完整 PDF](design/sony-transfer/exports/v2.2/sony-camera-design-v2.2.pdf)，[同名合并/评分写回状态图](design/sony-transfer/exports/v2.2/merge-rating.png)。

最新用户决策及需求/验收文档优先于历史图稿和旧计划；设计数据不代表真实相机连接或性能实测。

## 实现与协议研究

- [结构化诊断日志](observability/README.md)：事件包络、关联 ID、隐私边界、采集与摘要命令。
- [ADR 0003：结构化诊断事件](adr/0003-structured-diagnostic-events.md)：选择 JSON Lines、开发构建输出和 release 编译剔除的原因。
- [ADR 0005：进程级相机 Wi-Fi 路由](adr/0005-process-scoped-camera-network.md)、[ADR 0006：有界缓存与临时传输文件](adr/0006-bounded-cache-and-temporary-files.md)与[ADR 0007：休眠后前台自动重连](adr/0007-saved-camera-auto-reconnect.md)。
- [实施计划与进度](superpowers/plans/2026-11-10-sony-camera-transfer.md)。
- [Sony PTP/IP 协议核对](research/sony-ptpip-protocol.md)：连接流程、分块下载、真机缩略图/方向元信息证据。
- [ZV-E10 纯 JPEG 预览调研](research/zve10-jpeg-only.md)：MPF 后缀读取结论与 `0x9803` + `0xD8B0` 对象属性压缩预览实测。
- [Android 相机 Wi-Fi 进程级路由调研](research/android-wifi-routing.md)：`WifiNetworkSpecifier`、`bindProcessToNetwork`、并行能力判断与真机验收边界。
- [Android 参考应用静态协议线索](research/android-protocol-evidence.md)：包哈希、IEM 媒体访问分支和评分写回的证据边界。
- [多品牌相机连接协议调研](research/multi-brand-camera-protocols.md)：PTP/IP 通用层与 Sony/Nikon/Canon/Fujifilm/Panasonic/Olympus/GoPro 的连接、图传协议及参考实现索引。
- [CI/CD 与 Tag Release](superpowers/specs/2026-11-10-cicd-release-design.md)：显式平台 tag 触发、Android 发布、iOS 编译检查、签名和失败恢复。
