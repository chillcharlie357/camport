# Android 相机 Wi-Fi 进程级路由调研

日期：2026-12-16。范围：Android 手机通过 Wi-Fi 连接 Sony 相机热点，同时尽量保持其他应用使用原 Wi-Fi 或移动网络的能力。本文记录 v5 的设计依据与仍需真机验证的边界，不代表已覆盖所有厂商系统。

## 问题

相机热点（`DIRECT-*` 或 Sony `W1:` 二维码对应的 AP）通常不提供互联网。若 CamPort 直接让系统连接相机 Wi-Fi，Android 可能把该网络当作活动默认网络，导致其他应用暂时无法通过原 Wi-Fi 上网。单 Wi-Fi 射频设备在加入相机 AP 时也可能必须断开原 Wi-Fi，无法同时维持两路连接。

## 可用机制对比

| 机制 | 作用范围 | 结论 |
| --- | --- | --- |
| `WifiNetworkSpecifier` + `ConnectivityManager.requestNetwork` | 请求并关联指定 SSID 的本地 Wi-Fi 网络，系统可弹出确认 | 用于**加入相机 AP**；加入后不自动把所有应用流量导向相机。 |
| `ConnectivityManager.bindProcessToNetwork(network)` | 只绑定当前应用进程的默认网络句柄 | 用于**CamPort 进程路由**；释放时恢复 `previousBinding`，不修改系统默认网络，不向其他应用建议相机网络。 |
| `WifiNetworkSuggestion` | 向系统提交可自动选网的网络建议，影响系统网络选择且持久 | **拒绝使用**：会干预系统网络选择，可能让其他应用或后续连接行为受相机网络影响。 |
| 直接断开/切换系统 Wi-Fi | 系统级 | 不是 CamPort 的连接分支；单射频设备加入相机 AP 时可能由系统执行，CamPort 以 `routeMode=fallback` 与界面提示如实报告。 |
| USB-C / USB Host | 不经过 Wi-Fi | 严格不占用 Wi-Fi，但不在 v5 范围，待单独验证。 |

Android 12（API 31）起，`WifiManager.isStaConcurrencyForLocalOnlyConnectionsSupported` 可查询设备是否支持 STA 与 local-only（无互联网）连接并行；CamPort 将其暴露为 `localOnlyConcurrency` 诊断字段。该能力因设备、芯片与厂商实现而异，不能仅凭版本号推断。

## CamPort 的两阶段流程

1. **加入相机 AP**。用二维码或凭证库中的完整 SSID 发起 `WifiNetworkSpecifier.setSsid` 请求。仅处理本次请求、同一代次和同一候选网络的回调，要求 Wi-Fi 和 IPv4。SSID 可读时必须完全一致。SSID 不可读时，只接受同时缺少 `INTERNET` 和 `VALIDATED` 能力的本地网络。隐藏标志只影响如何请求热点，不放松已选网络的 SSID 检查。保留 WEP 限制与 45 秒超时。
2. **进程绑定与身份复核**。调用 `bindProcessToNetwork` 并保留 `previousBinding`。后续准备网络时，只有同一已选 `Network` 的 SSID 不可读才可沿用请求名称。可读但不同的名称、预期主机不可达仍会被拒绝。枚举其他 Wi-Fi 时不借用本次请求。没有可用请求名称的 `prepare` 分支仍只在 `expectedHidden=true`、预期主机可达且网络未通过 `VALIDATED` 时接受不可读 SSID；它不放宽加入请求。已保存相机仍要通过发现匹配和 PTP 握手身份复核。

绑定后的路由状态通过 `ConnectivityManager` 的活动网络能力近似判断。`description()` 先取除相机网络之外、同时具备 `INTERNET` 与 `VALIDATED` 的网络作为 `alternates`：`internetAvailable = alternates.isNotEmpty()`；若其中存在已验证的 Wi-Fi，或绑定前记录的原 Wi-Fi 仍在 `allNetworks` 中，则 `originalWifiRetained=true`。`CameraRoutePolicy.internetMode` 按以下顺序报告：没有已验证网络 → `fallback`（`fallback=true`），界面提示“正在使用相机网络，暂时无法上网”；存在其他已验证 Wi-Fi → `parallel`；仅蜂窝已验证 → `cellular`；其他已验证网络 → `other`。`localOnlyConcurrency` 来自 Android 12+ 的 `WifiManager.isStaConcurrencyForLocalOnlyConnectionsSupported`。该判断依赖系统对活动网络的报告，**必须真机核对**（尤其是单射频设备与厂商省电/双通道加速实现）。CamPort 不另建“旧连接分支”：无法并行时仍走同一 `WifiNetworkSpecifier` + 进程绑定流程，只如实报告并提示。

## 路由所有权与释放

- `CameraRoutePolicy` 是单一状态机：前台相机页面、显式准备、前台服务传输任一需要即持有；全部不需要时释放并恢复 `previousBinding`。
- 离开相机流程、取消连接、断开、应用退后台且无活动传输、运行时关闭都会释放；后台传输期间由前台服务保持，传输结束后若不在前台则释放，回前台按需恢复。
- 释放时注销回调、释放 `MulticastLock` 并恢复 `previousBinding`；系统随后按自身策略恢复原 Wi-Fi（真机核对）。
- 网络丢失（`onLost`）时立即解绑并恢复原绑定，再通知 Dart 层进入离线或自动重连；释放、失败和重连均带代次令牌，保证幂等且迟到回调不污染新路由。
- 路由持有的 `MulticastLock` 仅用于 SSDP 发现，随路由一并释放。

## 2026-12-17 SSID 误判与修复

小米 `25079RPDCC`（Android 17）与 ZV-E10 `2.02` 实测，系统能关联指定热点，
但 `transportSsid(caps)` 未取得名称。原版 `evaluateJoin()` 将非隐藏网络上缺失
的 SSID 与可读但不同的 SSID 都判为不匹配。Android 12 起，
[`NetworkCallback`](https://developer.android.com/reference/android/net/ConnectivityManager.NetworkCallback#FLAG_INCLUDE_LOCATION_INFO)
默认会隐藏位置敏感信息。修复沿用现有权限，按本次精确请求和本地网络能力判断，
不依赖 `DIRECT-` 前缀或固定网关。修复版 Debug 已正常进入相机日历。
该设备报告不支持本地 Wi-Fi 并发，连接期间系统没有默认网络。
详见 [V5 验收](../wiki/V5-Acceptance.md)。

## 真机验收要点

第一代 ZV-E10 + Android 真机需记录：

- 设备型号、Android 版本/厂商 ROM、相机型号与固件、APK 版本与 SHA-256。
- 连接相机 Wi-Fi 前后 `routeMode`、`originalWifiRetained`、`internetAvailable`、`localOnlyConcurrency` 与界面提示。
- 连接相机时浏览器或其他应用能否继续访问互联网；单射频设备断开原 Wi-Fi 时是否出现回退提示而非假装在线。
- 离开相机页面、退后台、后台传输中与传输结束后的路由释放/保持行为，以及释放后原 Wi-Fi 是否恢复。
- 系统 `WifiNetworkSpecifier` 确认弹窗出现时，Activity 生命周期是否导致连接被误取消。
- 相机休眠后前台自动重连的成功率、重试计数与终止原因。

## 相关实现

- `android/app/src/main/kotlin/com/example/camport/CameraRoutePolicy.kt`
- `android/app/src/main/kotlin/com/example/camport/TransferNetwork.kt`
- `android/app/src/main/kotlin/com/example/camport/TransferBackgroundBridge.kt`
- `docs/adr/0005-process-scoped-camera-network.md`
