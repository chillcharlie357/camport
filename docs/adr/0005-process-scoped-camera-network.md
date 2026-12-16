# 相机 Wi-Fi 采用进程级路由，按需持有并恢复原绑定

CamPort 加入相机热点后，用 `ConnectivityManager.bindProcessToNetwork` 只给本进程绑定相机网络，不修改系统默认网络，也不调用 `WifiNetworkSuggestion`。路由由单一所有权状态机管理：前台相机页面、显式准备或前台服务传输任一成立即持有；全部不成立时解绑并恢复 `previousBinding`。设备或系统支持两路并存时，其他应用继续使用原 Wi-Fi；不支持时仍走同一 `WifiNetworkSpecifier` + 进程绑定流程（不另建旧连接分支），由 `routeMode=fallback`、`originalWifiRetained=false` 报告，并在界面明确提示“正在使用相机网络，暂时无法上网”。释放路由时解绑并恢复 `previousBinding`，由系统按原策略恢复原 Wi-Fi（真机核对）。

**Considered Options**
- 继续直接加入相机 Wi-Fi 并替换系统网络：实现最简单，但其他应用会失去原 Wi-Fi；当设备无法并行时系统会呈现这一实际行为，CamPort 不另建分支，只以 `fallback` 报告并明确提示，不作为默认承诺。
- 单射频或厂商限制下的并行能力：以 `ConnectivityManager` 的活动网络能力近似判断，支持时报告 `parallel`；不支持时如实报告 `fallback` 并提示，不承诺两路同时在线；选中。
- `WifiNetworkSuggestion` + 系统自动选网：可减少手动加入，但建议是系统级、持久且影响其他应用和默认网络选择；拒绝。
- 用 USB-C 传输彻底不影响 Wi-Fi：可严格隔离，但需要额外验证 USB Host/ADB 且当前不作为 v5 范围；暂缓。
- `bindProcessToNetwork` 进程级 local-only 路由：只影响 CamPort，不改系统默认网络，离开相机路径与传输后可恢复；选中。加入相机 AP 仍使用 `WifiNetworkSpecifier`，绑定前校验 SSID/预期 host/相机网关，避免绑定无关 Wi-Fi。

**Consequences**
- 并行能力取决于设备与系统：Android 12+ 通过 `WifiManager.isStaConcurrencyForLocalOnlyConnectionsSupported` 报告支持情况；单射频设备无法同时维持两路 Wi-Fi 时系统会断开或替换原 Wi-Fi，CamPort 仍走同一流程并以 `routeMode=fallback`、`originalWifiRetained=false` 配合界面提示如实告知，不声称两路同时在线。
- 界面与诊断使用 `routeMode`（`parallel` / `cellular` / `other` / `fallback`）、`originalWifiRetained`（存在其他已验证 Wi-Fi，或绑定前原 Wi-Fi 仍在 `allNetworks` 中）、`internetAvailable`（存在相机网络之外的已验证 `INTERNET` 网络）、`localOnlyConcurrency` 与 `fallback` 描述当前路由；这些字段基于 `ConnectivityManager` 的已验证活动网络近似判断，真机行为仍需记录设备与系统版本。
- 路由释放、失败、网络丢失和重连都带代次令牌并保持幂等，迟到回调不能释放或污染新路由；`onLost` 立即解绑并上抛丢失事件。
- 离开相机流程、取消、断开、退后台且无传输、运行时关闭均释放并恢复原绑定；前台服务传输期间保持，传输结束后若不在前台则释放，回前台按需恢复。
- Android 系统确认弹窗、45 秒加入超时、用户拒绝、本地网络权限和 WEP 限制（不支持自动加入）仍需在第一代 ZV-E10 + Android 真机上验收。
