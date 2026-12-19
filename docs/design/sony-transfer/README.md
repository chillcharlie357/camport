# Sony 相机导入 · 完整设计稿

当前设计见 [CamPort 工作原型](CamPort-prototype.html)，历史对照见 [CamPort v4 冻结基线](../baselines/camport-v4/README.md)。Android 为唯一发布目标，iOS 仅保留工程编译检查，桌面端不再支持或构建。

工作原型提供手机 390×844、平板 668×1069 及对应横屏的亮暗两套视图。导入队列优先展示缩略图（RAW 预览也写入 512 px 队列缓存，已核验的 JPEG/PNG/ARW/DNG/CR2 任务可回退 Android MediaStore），失败时回退文件夹图标。导入详情支持点击照片全屏预览，横屏时照片和任务信息分栏。平板横屏的首页、月历和队列按可用高度布局。Flutter 截图生成方式见[视觉核对](../../wiki/V4-Visuals.md)。

- `CamPort-prototype.html`：当前全流程工作原型。
- `photo-preview-prototype.html`：当前单图预览工作原型。
- HTML 原型直接在各自文件上原地迭代，不再用 v1/v2/v3 后缀另存副本；需要冻结的版本另存到 `../baselines/` 并附 SHA-256 清单。
- `index.html`：可离线浏览的完整画板，包含 12 个移动页面、2 个桌面页面；点击按钮进入流程演示。
- `connection-flow-v2.html`：新版连接页交互稿，突出扫码主流程、已连 Wi-Fi 搜索、连接进度与失败恢复。
- `gallery-v3.html`：Android 图库新稿，增加拍摄日期选择、时间排序和按需原图查看。
- `print.html`：五页打印版。
- `exports/`：高清图片与五页 PDF。

设计范围包括连接、相机图库、RAW/JPEG/MP4 直接筛选、原片预览、保存位置、导入进度、完成、断线恢复、权限补救、同名文件处理和设置。

旧画板保留先前多平台探索记录，其中桌面页面仅作历史参考。当前实施覆盖 Android 手机和平板。稿件中的文件、连接状态和速度均为演示数据。移动端采用大图两列，界面随文本放大与窄屏重排。

## v3 图库与导入目的地

`gallery-v3.html` 展示拍摄日期、时间排序、RAW 缩略图/内嵌预览、JPEG/PNG“查看并保存原图”，以及导入前的保存位置选择。当前交互收敛为**相机日历 → 完整图库 → 单图预览**：日历保持月历交互，点日期进入按日期分组、仅纵向无限滚动的完整图库；单图预览左右滑动相邻条目，优先显示压缩预览或同拍 RAW 内嵌预览。底部选择摘要统一为“已选 X 个文件”。默认 Pictures 目标按 Android MediaStore 能力分流：JPEG/PNG → `Pictures/CamPort`，RAW/MP4 → `Download/CamPort`；选择 Downloads 时全部 → `Download/CamPort`；系统自选文件夹延后。合并卡片查看 JPEG 原图时导入 RAW 与 JPEG，JPEG 完成即可查看，RAW 在队列继续。RAW 保持原格式，部分相册应用可能不会提供预览。日期与排序扫描中先显示部分结果并标明状态，完整扫描后才称全库结果。详见[Android 首版需求澄清](../../requirements/android-v1-clarifications.md)。

当前应用已在应用私有暂存区完成 `.part` 写入与校验，再通过 Android 共享存储机制发布到 `Pictures/CamPort` 或 `Download/CamPort`；目标类型、目标身份、发布状态与校验结果随导入任务持久化。跨重启和权限撤销场景仍按真机验收清单核对。

## 示例照片

公开示例照片来自 Unsplash，仅用于设计示意，不作为相机样片或用户实际作品。

- https://images.unsplash.com/photo-1476514525535-07fb3b4ae5f1
- https://images.unsplash.com/photo-1464822759023-fed622ff2c3b
- https://images.unsplash.com/photo-1518837695005-2083093ee35b
- https://images.unsplash.com/photo-1441974231531-c6227db76b6e
- https://images.unsplash.com/photo-1500534623283-312aade485b7
- https://images.unsplash.com/photo-1509316785289-025f5b846b35

## v2 配色与字体更新

- 中性银灰画布、白面板、深灰主按钮，钢蓝限用于选中与进度。
- 中文 Noto Sans SC，西文 IBM Plex Sans；字体在 assets/fonts 中离线打包，附 OFL 许可证。
- 颜色和排版源定义在 theme-v2.css，视觉决策见 VISUAL-DIRECTION.md。
- 最新图片与五页 PDF 见 exports/v2；v1 的完整包保存在相邻 archive 目录。

## v2.1 新增功能

已批准的 v2 视觉基线保存在 `../baselines/sony-transfer-v2-approved/`，Git 提交 `6c4db3b`；附文件 SHA-256 清单。

按同名（忽略扩展名）合并 RAW 与 JPG/JPEG/PNG。右上角“…” → “筛选与显示”提供格式与合并开关。预览页切换 RAW/JPG/PNG 时共用同一评分，0–5 星期望评分与显示偏好先保存于本机；用户已允许评分写回本机及相机原文件的元数据，图像内容保持不变；实际写回尚未接入。合并操作本身不改动文件。

最新图稿与六页 PDF 位于 `exports/v2.1`。演示文件为 24 个物理文件，开启合并后 18 项，其中 6 对 RAW/光栅文件。

## v2.2 原文件评分授权

用户已确认本机与相机卡内原文件均可写入评分元数据。两处状态分别显示；当前应用与浏览器示例仍只暂存期望评分，尚未实现文件元数据/相机写回，不显示已写入。此补充不允许重编码图像或为评分自动下载/回传原片。最新图稿位于 exports/v2.2，先前版本与批准基线保留。
