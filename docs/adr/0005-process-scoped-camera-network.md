# 相机 Wi-Fi 采用进程级路由，按需持有并恢复原绑定

CamPort 加入相机热点后，用 `ConnectivityManager.bindProcessToNetwork` 只给本进程绑定相机网络，不修改系统默认网络，也不调用 `WifiNetworkSuggestion`。路由由单一所有权状态机管理，设备或系统支持两路并存时其他应用继续使用原 Wi-Fi；不支持时仍走同一 `WifiNetworkSpecifier` + 进程绑定流程（不另建旧连接分支），并在界面明确提示“正在使用相机网络，暂时无法上网”。完整判定条件、持有/释放时机与路由字段见 [Android 相机 Wi-Fi 进程级路由调研](../research/android-wifi-routing.md)。

**Considered Options**
- 继续直接加入相机 Wi-Fi 并替换系统网络：实现最简单，但其他应用会失去原 Wi-Fi；当设备无法并行时系统会呈现这一实际行为，CamPort 不另建分支，只以 `fallback` 报告并明确提示，不作为默认承诺。
- 单射频或厂商限制下的并行能力：以 `ConnectivityManager` 的活动网络能力近似判断，支持时报告 `parallel`；不支持时如实报告 `fallback` 并提示，不承诺两路同时在线；选中。
- `WifiNetworkSuggestion` + 系统自动选网：可减少手动加入，但建议是系统级、持久且影响其他应用和默认网络选择；拒绝。
- 用 USB-C 传输彻底不影响 Wi-Fi：可严格隔离，但需要额外验证 USB Host/ADB 且当前不作为 v5 范围；暂缓。
- `bindProcessToNetwork` 进程级 local-only 路由：只影响 CamPort，不改系统默认网络，离开相机路径与传输后可恢复；选中。加入相机 AP 仍使用 `WifiNetworkSpecifier`，绑定前校验 SSID/预期 host/相机网关，避免绑定无关 Wi-Fi。

**Consequences**
- 2026-12-17 补充。Android 回调可能隐藏非隐藏热点的 SSID；精确请求返回的本地网络在名称不可读时可继续发现，可读名称不符仍拒绝。已保存相机仍按 [ADR 0007](0007-saved-camera-auto-reconnect.md) 核实身份，规则详见[调研](../research/android-wifi-routing.md#2026-12-17-ssid-误判与修复)。
- 并行能力取决于设备与系统，CamPort 按活动网络能力近似报告，不声称两路同时在线；判断顺序与字段语义以[调研](../research/android-wifi-routing.md)和 [`log-schema.json`](../observability/log-schema.json) 为准。
- 界面提示与诊断共用同一组路由字段，不新增独立路由事件；真机结果记录在 [V5 验收](../wiki/V5-Acceptance.md)。
- 路由释放、失败、网络丢失和重连都带代次令牌并保持幂等，迟到回调不能释放或污染新路由；`onLost` 立即解绑并上抛丢失事件，完整持有/释放规则见[调研](../research/android-wifi-routing.md)。
- 系统授权、生命周期、真实 Wi-Fi 保持/恢复与休眠自动重连以 [V5 验收](../wiki/V5-Acceptance.md) 矩阵为准。
