# 诊断日志采用结构化事件而不是自由文本

CamPort 的开发诊断统一输出带 `CAMPORT_EVENT ` 前缀的 JSON Lines 事件，并用 `op_id`、`session_id`、`scan_id`、`job_id` 关联完整操作；事件目录和字段白名单由 schema、测试和发布包检查共同约束。

**Considered Options**
- 继续使用按模块区分的中文前缀文本：实现简单，但不同阶段无法稳定聚合，错误字段随代码漂移，agent 分析依赖字符串匹配。放弃。
- 每行一个 JSON 对象：可校验、可聚合、可统计耗时，也便于 agent 和 CI 读取；代价是需要维护事件/字段目录。选中。
- 引入远端日志 SDK：能集中检索，但增加外部依赖、隐私暴露和 release 风险，与本地优先目标冲突。首版放弃。

**Consequences**
- 所有诊断调用保持 `assert(devLog(...))`，release 构建通过编译期剔除，而不是运行时判断。
- 错误 message 和 stack 只在 `CAMPORT_VERBOSE_LOG=true` 时输出，且先脱敏。
- 新增事件或字段必须同步 `DiagnosticEvents`/`DiagnosticFieldNames`、`log-schema.json` 和测试。
- 抓取与摘要由本地脚本完成；release APK 仍会扫描 AOT snapshot，防止诊断前缀意外泄漏。
