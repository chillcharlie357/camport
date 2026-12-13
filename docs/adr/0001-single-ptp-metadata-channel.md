# 图库元信息只走 PTP/IP，不用 Camera Remote API 并行快路径

CamPort 的图库元信息与日历计数以 PTP/IP `SDIO_*` 内容传输为唯一事实源，后台连续扫描到「全库结果」；不引入 Sony Camera Remote API（HTTP/JSON `getContentList`）作为并行快路径。

**Considered Options**
- HTTP `getContentList` 快路径 + 后台 PTP RAW 再合并：更快列出 JPEG，但 `getContentList` 在 AP 模式只暴露 JPEG、不暴露 RAW，且它属于 Smart Remote Control 相机功能，与 PTP「Send to Smartphone」内容传输互斥，无法同机并行；合并还需跨协议对账。放弃。
- 仅 PTP：JPEG/RAW 同一通道，信息完整，代价是每个文件一次 `GetObjectInfo`，首扫更慢。选中，并以「后台连续扫描 + 元信息索引持久化」缓解速度。

**Consequences**
- 元信息扫描必须主动推进（后台连续翻页），不能依赖视口按需触发。
- 后续如要支持 Smart Remote Control（遥控/实时取景），应作为独立连接模式，而不是与 PTP 并行混用。
