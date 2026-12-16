# CamPort v4 · Android 设计基线

2026-12-15 冻结。保留用户选定的两份离线原型原始内容，覆盖全应用流程和单图预览。页面是设计目标，不能作为已发布功能或相机实测证据。v2 快照保持不变。

## 如何评审

直接在浏览器中打开 [全流程原型](CamPort-prototype.html)，无需联网。按「扫描相机二维码 → 模拟识别成功 → 11 月 12 日 → 湖面照片」体验主路径。点击照片右上角勾选，再从图库导入。外部导航可切换 13 个评审场景，跳转会重置选片与任务。底栏可切换方向和明暗。用 [单图原型](photo-preview-v4-prototype.html) 核对单图细节及上滑面板。两稿重叠时，跨页状态以全流程稿为准，预览视觉以单图稿为准。

| 界面 | 参考图 |
| --- | --- |
| 首页、日期、选片、看图 | [浏览](exports/CamPort-browse.png) |
| 筛选、确认、队列、结果 | [导入](exports/CamPort-transfer.png) |
| 扫码、断线、缓存、重试 | [异常与恢复](exports/CamPort-recovery.png) |
| 横屏暗色 | [横屏](exports/CamPort-landscape.png) |
| 拍摄详情 | [竖屏](exports/preview-v4-details.png) · [横屏](exports/preview-v4-landscape.png) |

## 产品边界

- 默认亮色控件配黑色画布，暗色控件同样使用黑色画布。竖屏信息在下、横屏在右。胶片带在照片下方，可关闭或选择小、中、大。默认中号，预览直方图默认开启。
- 日历统计物理文件。完整图库先按格式筛选，再合并。选择摘要保持「已选 X 个文件」。合并卡片的勾选面向该卡片全部成员。单图下载图标只保存当前格式，这一点取代旧稿中单图整组导入的设计，批量导入仍遵循选择集。
- 预览详情按可信来源展示，缺失字段隐藏。预览直方图不表示 RAW 传感器数据。浏览、缩放、切换格式、展开详情均不得自动下载原片。
- 原型的数字、GPS、存储路径、固定进度、视频封面及连接均为示例。实际目录使用 Android 发布结果；界面中的 Downloads 对应系统 Download 目录。评审导航和模拟按钮不进入 App。真实绑定、断线保护、缓存边界、校验与权限规则遵循现有产品要求。
- 本次只冻结设计。运行时实现、自动化测试和真机验证分别跟踪，不把示例画面作为验收通过记录。

## 快照完整性

在此目录运行以下命令。新设计另存版本，勿在本目录改稿。

```sh
python3 -c 'import hashlib,json,pathlib; m=json.load(open("BASELINE.json")); assert all(hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest()==v for p,v in m["sha256"].items()); print("OK",len(m["sha256"]))'
```
