# Sony 相机导入 · 完整设计稿

基于已批准的 B 布局。当前开发范围收敛为 Android 手机端；iOS 与桌面端暂缓。

- `index.html`：可离线浏览的完整画板，包含 12 个移动页面、2 个桌面页面；点击按钮进入流程演示。
- `connection-flow-v2.html`：新版连接页交互稿，突出扫码主流程、已连 Wi-Fi 搜索、连接进度与失败恢复。
- `gallery-v3.html`：Android 图库新稿，增加拍摄日期选择、时间排序和按需原图查看。
- `print.html`：五页打印版。
- `exports/`：高清图片与五页 PDF。

设计范围包括连接、相机图库、RAW/JPEG/MP4 直接筛选、原片预览、保存位置、导入进度、完成、断线恢复、权限补救、同名文件处理和设置。

旧画板保留先前多平台探索记录；当前实施以 Android 手机为唯一目标。稿件是产品目标界面，所有文件、连接状态和速度均为演示数据，不代表已经完成的协议能力或实测性能。移动端采用大图两列，界面随文本放大与窄屏重排。

## v3 图库与导入目的地

`gallery-v3.html` 展示拍摄日期、时间排序、RAW 缩略图/内嵌预览、JPEG/PNG“查看并保存原图”，以及导入前的保存位置选择。产品目标默认保存到 `Pictures/CamPort`，可改为 `Downloads/CamPort`；系统自选文件夹延后。合并卡片查看 JPEG 原图时导入 RAW 与 JPEG，JPEG 完成即可查看，RAW 在队列继续。RAW 保持原格式，部分相册应用可能不会提供预览。日期与排序扫描中先显示部分结果并标明状态，完整扫描后才称全库结果。详见[Android 首版需求澄清](../../requirements/android-v1-clarifications.md)。

当前应用仍将导入文件保存在应用私有的 `Documents/CamPort Imports`。队列依赖普通文件路径写入 `.part`、校验后改名，因此尚不能直接发布到共享目录。Android 目标需要接入系统共享存储发布，并验证断点恢复与文件完整性。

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
