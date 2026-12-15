# 本地模拟 Sony 相机

在 Flutter 工程根目录（含 pubspec.yaml）运行。两个终端都用 Bash，先执行 `source scripts/dev.sh`。首次使用先执行 `tool/flutterw --no-version-check pub get`。

## Android 真机联调（Mac 运行模拟服务）

终端一启动只读 PTP/IP 服务。App 只接受局域网 IPv4，因而使用 Mac 自己的 Wi-Fi 地址。若 Wi-Fi 不在 en0，请换成实际网卡。只在可信网络使用，局域网内其他设备也能读取示例照片。

```bash
source scripts/dev.sh
ip=$(ipconfig getifaddr en0)
test -n "$ip" && tool/flutterw --dart tool/mock_camera.dart --host="$ip"
```

终端二在 Android 真机上优先用 Flutter 热重载，不必每次构建安装 APK：

```bash
source scripts/dev.sh
tool/flutterw --no-version-check run -d <android-device-id>
```

在连接页展开「其他连接方式」，填服务打印的 IP 和端口（默认 15740）。无需扫码或搜索。打开相机日历后，默认有三个日期，每天 24 张。可检查缩略图、预览、导入，再用 Ctrl+C 停服务模拟断线，原命令重启后重连。导入会实际写入本地文件。

## Android 模拟器

终端一运行 `tool/flutterw --dart tool/mock_camera.dart`，默认仅监听 127.0.0.1。终端二用 `tool/flutterw --no-version-check run -d <模拟器ID>` 启动 App。Android Studio 模拟器中开启 Wi-Fi，在「其他连接方式」填写 10.0.2.2 和 15740。

## 测试场景

- `--count=0` 模拟空卡，`--count=2400` 测分页。六张仓库 JPEG 循环使用，每个对象有独立文件名与句柄。
- `--delay-ms=80` 让每条 PTP 命令延迟 80 毫秒。
- `--no-partial` 关闭分段读取，测试整文件下载。
- `--port=15741` 更换监听端口，App 连接时同步修改。
- `--model=ILCE-7M3` 设置 `GetDeviceInfo` 返回的相机型号，默认 `ZV-E10 Mock`；可用不同值检查已保存相机记录和新会话是否按机型区分。
- `--serial=CAMPORTMOCK02` 设置 `GetDeviceInfo` 返回的序列号，默认 `CAMPORTMOCK01`；同一主机启动多个模拟服务时用不同序列号避免保存记录混淆。

例如模拟一台自定义机型和序列号的相机：

```bash
tool/flutterw --dart tool/mock_camera.dart \
  --host="$ip" --port=15741 --model=ILCE-7M3 --serial=CAMPORTMOCK02
```

运行 `tool/flutterw --no-version-check test test/mock_camera_test.dart` 可单独验证真实适配器和模拟服务之间的连接。测试自动使用随机本机端口，无需预先启动服务。

[V4 验收](../docs/wiki/V4-Acceptance.md)列出了扫码与重连的 PTP/IP 回归命令，
以及带 RAW/JPEG 跨日样本和共享存储模拟的 Flutter 全流程测试。

此服务只实现 CamPort 使用的 PTP/IP 子集，不模拟 Wi-Fi 配对、自动发现、RAW 文件或真实相机的传输性能。
