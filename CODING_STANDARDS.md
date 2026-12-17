# CamPort 编码标准

`code-review` 的 Standards 轴依据本文件。这里只放无法由工具强制、需要评审判断的跨文件约定；机械规则交给 `flutter analyze`（`analysis_options.yaml`）与测试。

## 领域术语

遵循根目录 `GLOSSARY.md`。UI 文案、日志和标识符优先使用术语表词条，避免其 `Avoid` 同义词。例如：完整 RAW 文件是「原片」不是「原图」；RAW 的可显示图像是「内嵌预览」不是「RAW 原图」。

## 共享存储导入的 MIME 分流

Android MediaStore 只允许系统识别的图片类型写入 `Pictures/` 主目录，否则报 `Primary directory Pictures not allowed`。因此共享存储导入必须按 MIME 分流：

- JPEG/PNG → `Pictures/CamPort`（相册可见）。
- RAW、MP4 等非图片 MIME → `Downloads/CamPort`（文件管理器可见）。

任何新增到 `lib/data/local/shared_storage.dart` 或 `lib/app/app_runtime.dart` 导入路径的文件类型，都必须先判断它能否进 Pictures，不能则落到 Downloads。禁止把非图片 MIME 写入 Pictures 集合。

## 格式标签单一来源

`CameraFileFormat` → 显示名（RAW/JPEG/PNG/MP4/…）的映射只能有一处。新增格式时只改那一处，不允许在图库条目、筛选、导入对话框等处各写一份 switch。

## 相机网络与验收文档单一来源

相机 Wi-Fi 路由条件、诊断字段和真机验收项必须分别引用 `docs/research/android-wifi-routing.md`、`docs/observability/log-schema.json` 和 `docs/wiki/V5-Acceptance.md`，不要在多个文档复制同一组条件、字段清单或验收矩阵。
