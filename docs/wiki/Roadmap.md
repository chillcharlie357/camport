# 路线图

## 已完成

- Android 主目标与 iOS 编译检查目标；桌面端不再支持或构建。
- PTP/IP 传输层与编解码器，含命令串行、超时、保活、背压和连接关闭释放。
- Sony PTP/IP 相机适配器：握手、元数据分页、按需缩略图、原片导入和取消。
- 扫码连接：Sony `W1:` 与标准 `WIFI:` 二维码解析、加入相机 Wi-Fi、随后 SSDP 发现（真机已确认扫码与已保存相机可进入 PTP/IP 内容传输，完整矩阵待验收）。
- 相机日历：按拍摄日期统计物理文件数量、重连展示完整元信息快照、后台核对成功后替换。
- 完整图库：按日期分组、只纵向滚动并双向无限分页；单图预览支持左右滑动、缩放和邻近预取，并已实现 V4 黑色等比画布、竖屏下方/横屏右侧信息、随成员更新的信息行与仅多成员显示的轻量格式 Tab（自动化界面测试覆盖，真机验收待进行）。
- 多来源压缩预览：本地缓存/已导入原片、同拍 RAW 内嵌预览、Sony 纯 JPEG `0x9803` + `0xD8B0` 压缩预览、有界内嵌预览与缩略图降级；ZV-E10 纯 JPEG 15/15 可解码。
- 日历、完整图库和单图预览共享选择，底部严格显示“已选 X 个文件”。
- 持久化导入队列与 Android 原生后台传输；iOS 保留编译检查用通道代码。
- 同名 RAW/JPG/PNG 合并与格式筛选。
- 缩略图与预览按需解析[拍摄方向](https://github.com/chillcharlie357/camport/blob/main/docs/research/sony-ptpip-protocol.md#拍摄方向)并只归正一次，已在 ZV-E10 核对。
- 结构化诊断日志：JSON Lines 事件、关联 ID、事件/字段 schema、本地采集与摘要
  工具；release 通过 `assert` 编译剔除，CI 同时检查源码约定与 APK 前缀。
- Debug 独立图标和低透明度 `DEBUG` 角标；本机调试优先 Flutter 热重载。
- CI/CD：PR 运行检查与 Android 原生构建检查；显式 `android-*` / `ios-*` tag 触发构建，Android tag 发布 GitHub Release，iOS tag 仅编译检查。

## 进行中

- 仓库与应用命名。
- 真实 ZV-E10 + Android 连接、导入、后台恢复与性能验收。

## 下一步

- 补齐第一代 ZV-E10 + Android 的 30 次扫码连接矩阵、两种共享存储目标导入和后台恢复验收。
- 记录完整图库冷/热缩略图与压缩预览 P50/P95、弱网/超时/取消回退，并冻结性能门槛。
- 验证跨会话句柄稳定性、换卡、同型号机身切换和同名替换的一致性。
- 根据真实机型补全 Sony 会话协商的模型分支。
- 评估 libgphoto2 原生桥接：仅考虑 Android 与未来 iOS，先完成构建、流式数据与 Sony 厂商命令对照再决定是否切换。
- 按多品牌协议调研，优先做 Nikon PTP/IP 与 GoPro Open GoPro 的静态协议核对（见 [多品牌相机连接协议调研](https://github.com/chillcharlie357/camport/blob/main/docs/research/multi-brand-camera-protocols.md)）。

## 后续版本

- iOS 物理设备本地网络权限与后台传输验证。
- USB/MTP/PTP 导入。
- 评分写回（需先独立验证目标机型协议能力，再设计实现）。
- 遥控拍摄与实时监看。
- 通过 `CameraSession` 注册表接入其他相机品牌和传输协议。

## 明确不在首版

- macOS/Windows 桌面端。
- 云同步、账号、AI 修图。
- 直播推流、多机位、外置存储云盘。
- 声称支持全部 Sony 机型或全部相机协议。
