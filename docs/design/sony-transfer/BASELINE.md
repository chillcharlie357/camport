# CamPort 当前设计基线

2026-12-15 冻结 [v4 全流程与单图预览](../baselines/camport-v4/README.md)。两份离线 HTML、六张参考图和说明均纳入 SHA-256 清单。当前 Android 设计冲突以 v4 为准。旧稿用于追溯，设计状态与已实现能力分开记录。

## v4 实施跟踪

[规格 #60](https://github.com/chillcharlie357/camport/issues/60) 包含 24 条用户故事。下表记录首次拆分时的直接依赖。执行状态和后续调整以 GitHub 原生子工单与阻塞关系为准。

| 工单 | 交付范围 | 前置工单 |
| --- | --- | --- |
| [#61](https://github.com/chillcharlie357/camport/issues/61) | 连接首页与相机管理 | 无 |
| [#62](https://github.com/chillcharlie357/camport/issues/62) | 相机日历与离线同步 | 无 |
| [#63](https://github.com/chillcharlie357/camport/issues/63) | 完整图库筛选、合并与跨日期选择 | 无 |
| [#64](https://github.com/chillcharlie357/camport/issues/64) | 单图预览黑色画布与格式 Tab | 无 |
| [#65](https://github.com/chillcharlie357/camport/issues/65) | 看图手势与过渡动画 | #64 |
| [#66](https://github.com/chillcharlie357/camport/issues/66) | 可配置胶片带与选片标记 | #64 |
| [#67](https://github.com/chillcharlie357/camport/issues/67) | EXIF 拍摄详情与缺失字段降级 | #64 |
| [#68](https://github.com/chillcharlie357/camport/issues/68) | RGB 预览直方图与显示开关 | #64 |
| [#69](https://github.com/chillcharlie357/camport/issues/69) | 单图仅下载当前格式及独立状态反馈 | #64 |
| [#70](https://github.com/chillcharlie357/camport/issues/70) | 批量确认、导入队列与失败恢复 | 无 |
| [#71](https://github.com/chillcharlie357/camport/issues/71) | 全流程回归与 Android 真机验收 | #61、#62、#63、#65、#66、#67、#68、#69、#70 |

## 历史基线 v2

用户于 2026-11-10 确认 v2 UI 设计。批准快照：`../baselines/sony-transfer-v2-approved/`。

快照包含 HTML、样式、字体、照片、PDF 和完整离线包；`BASELINE.json` 记录 SHA-256，可独立核对。后续变更不得覆盖快照。当前工作版本 v2.2 保留同名 RAW 与 JPG/PNG 合并和统一评分，允许评分写回本机与相机原文件，并区分两处结果；实际写回尚未实现。继续使用已批准的颜色、字体与布局。
