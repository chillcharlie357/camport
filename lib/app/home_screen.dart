import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models/camera_profile.dart';
import '../features/connection/connect_screen.dart';
import 'app_runtime.dart';
import 'app_theme.dart';
import 'camera_routes.dart';
import 'prototype_ui.dart';
import 'prototype_widgets.dart';

const connectionCoverAsset = 'assets/connection-cover.jpg';

class CameraHomeScreen extends StatefulWidget {
  const CameraHomeScreen({required this.runtime, this.appVersion, super.key});

  final AppRuntime runtime;
  final String? appVersion;

  @override
  State<CameraHomeScreen> createState() => _CameraHomeScreenState();
}

class _CameraHomeScreenState extends State<CameraHomeScreen> {
  AppRuntime get runtime => widget.runtime;
  bool _retryingReconnect = false;

  Future<void> _retryReconnect() async {
    if (_retryingReconnect) return;
    _retryingReconnect = true;
    try {
      await runtime.retryReconnect();
      if (mounted && runtime.connected) _openGallery();
    } catch (error) {
      _tell(error.toString());
    } finally {
      _retryingReconnect = false;
    }
  }

  void _openConnection({
    bool scan = false,
    bool search = false,
    CameraProfile? saved,
  }) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ConnectScreen(
          runtime: runtime,
          scanOnOpen: scan,
          searchOnOpen: search,
          reconnectOnOpen: saved,
        ),
      ),
    );
  }

  void _openGallery() {
    final profile = runtime.profile;
    if (profile != null) {
      unawaited(openCameraCalendar(context, runtime, profile.id));
    }
  }

  Future<void> _showManual() {
    return showPrototypeModal<void>(
      context: context,
      builder: (sheetContext) => _ManualConnectSheet(
        onSearch: () {
          Navigator.of(sheetContext).pop();
          _openConnection(search: true);
        },
        onConnect: (host, port) async {
          Navigator.of(sheetContext).pop();
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => ConnectScreen(
                runtime: runtime,
                manualOnOpen: true,
                initialHost: host,
                initialPort: port,
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showManage(CameraProfile saved) async {
    final action = await showPrototypeModal<_ManageAction>(
      context: context,
      builder: (sheetContext) {
        final connected = runtime.connected && runtime.profile?.id == saved.id;
        return _ManageSheet(profile: saved, connected: connected);
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _ManageAction.disconnect:
        try {
          await runtime.disconnect();
        } catch (error) {
          _tell(error.toString());
        }
      case _ManageAction.reconnect:
        _openConnection(saved: saved);
      case _ManageAction.forget:
        await _confirmForget(saved);
    }
  }

  Future<void> _confirmForget(CameraProfile saved) async {
    final confirmed = await showPrototypeModal<bool>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PrototypeSheetTitle(
            '忘记这台相机？',
            onClose: () => Navigator.of(sheetContext).pop(false),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
            child: Text(
              '删除本机连接记录和 Wi-Fi 凭据，保留已导入的文件。',
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: sheetContext.prototype.dim,
              ),
            ),
          ),
          PrototypeButton(
            label: '忘记相机',
            kind: PrototypeButtonKind.secondaryDanger,
            semanticIdentifier: 'confirm-forget-camera',
            onPressed: () => Navigator.of(sheetContext).pop(true),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      if (runtime.connected && runtime.profile?.id == saved.id) {
        await runtime.disconnect();
      }
      await runtime.forgetProfile(saved.id);
    } catch (error) {
      _tell(error.toString());
    }
  }

  void _tell(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String? _lastSeen(CameraProfile profile) {
    final time = runtime.lastConnectedAt(profile.id);
    if (time == null) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    final now = DateTime.now();
    final clock = '${two(time.hour)}:${two(time.minute)}';
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return '上次连接于今天 $clock';
    }
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    if (time.year == yesterday.year &&
        time.month == yesterday.month &&
        time.day == yesterday.day) {
      return '上次连接于昨天 $clock';
    }
    return '上次连接于 ${time.month}月${time.day}日 $clock';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: runtime,
    builder: (context, _) => _home(context),
  );

  Future<void> _chooseCamera({required bool manage}) async {
    final cameras = runtime.savedProfiles;
    final selected = cameras.length == 1
        ? cameras.single
        : await showPrototypeModal<CameraProfile>(
            context: context,
            builder: (sheetContext) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PrototypeSheetTitle(
                  '选择相机',
                  onClose: () => Navigator.pop(sheetContext),
                ),
                for (final camera in cameras)
                  PrototypeRow(
                    title: camera.displayName,
                    subtitle: _lastSeen(camera) ?? '已保存的相机',
                    icon: 'cam',
                    semanticIdentifier:
                        'choose-camera-${semanticsIdPart(camera.id)}',
                    onTap: () => Navigator.pop(sheetContext, camera),
                  ),
              ],
            ),
          );
    if (!mounted || selected == null) return;
    if (manage) {
      await _showManage(selected);
    } else {
      await openCameraCalendar(context, runtime, selected.id, cachedOnly: true);
    }
  }

  Widget _home(BuildContext context) {
    final palette = context.prototype;
    final connected = runtime.connected;
    final profile = runtime.profile;
    final saved = runtime.savedProfiles;
    return Scaffold(
      backgroundColor: palette.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >= 520 &&
                constraints.maxWidth > constraints.maxHeight;
            final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
            final tabletWide = tablet && wide;
            final inset = tablet ? (wide ? 26.0 : 24.0) : (wide ? 18.0 : 16.0);
            return Center(
              child: SizedBox(
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                child: MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.noScaling),
                  child: Column(
                    children: [
                      PrototypeHeader(
                        title: 'CamPort',
                        wide: wide,
                        padTitle: true,
                        actions: const [SizedBox(width: 44, height: 44)],
                      ),
                      Expanded(
                        child: Builder(
                          builder: (context) {
                            final hero = _Hero(
                              connected: connected,
                              model: profile?.displayName,
                              wide: wide,
                              expanded: tabletWide,
                            );
                            final actions = connected
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      PrototypeButton(
                                        label: '浏览相机日历',
                                        semanticIdentifier: 'open-gallery',
                                        onPressed: _openGallery,
                                      ),
                                      PrototypeButton(
                                        label: '导入队列',
                                        kind: PrototypeButtonKind.link,
                                        semanticIdentifier: 'open-import-queue',
                                        onPressed: () => unawaited(
                                          openImportQueue(context, runtime),
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      PrototypeButton(
                                        label: '扫描相机二维码',
                                        icon: 'qr',
                                        semanticIdentifier: 'scan-qr',
                                        onPressed: () =>
                                            _openConnection(scan: true),
                                      ),
                                      PrototypeButton(
                                        label: '已连接相机 Wi-Fi？搜索相机',
                                        kind: PrototypeButtonKind.link,
                                        semanticIdentifier:
                                            'search-connected-wifi',
                                        onPressed: () =>
                                            _openConnection(search: true),
                                      ),
                                    ],
                                  );
                            final otherRows = <Widget>[
                              PrototypeRow(
                                icon: 'wifi',
                                title: '其他连接方式',
                                subtitle: '搜索附近的相机或输入 IP 地址',
                                bottomBorder: true,
                                semanticIdentifier: 'other-connections',
                                onTap: _showManual,
                              ),
                              PrototypeRow(
                                icon: 'calendar',
                                title: '浏览本机缓存',
                                subtitle: '查看上次同步的拍摄日期',
                                bottomBorder: false,
                                semanticIdentifier: 'browse-local-cache',
                                onTap: () {
                                  if (saved.isEmpty) {
                                    _tell('还没有已保存的相机，请先连接相机。');
                                    return;
                                  }
                                  _chooseCamera(manage: false);
                                },
                              ),
                            ];
                            final savedRows = [
                              for (final entry in saved)
                                PrototypeRow(
                                  icon: 'cam',
                                  title: entry.displayName,
                                  semanticIdentifier:
                                      'saved-camera-${semanticsIdPart(entry.id)}',
                                  subtitle: connected && profile?.id == entry.id
                                      ? '管理当前连接'
                                      : (_lastSeen(entry) ?? '点击重新连接'),
                                  onTap: connected && profile?.id == entry.id
                                      ? () => _showManage(entry)
                                      : () => _openConnection(saved: entry),
                                ),
                              PrototypeRow(
                                icon: 'options',
                                title: '管理连接',
                                subtitle: '查看设备与连接记录',
                                bottomBorder: false,
                                semanticIdentifier: 'manage-connections',
                                onTap: () => _chooseCamera(manage: true),
                              ),
                            ];
                            final left = Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (tabletWide) Expanded(child: hero) else hero,
                                actions,
                              ],
                            );
                            final sections = Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (saved.isNotEmpty) ...[
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      3,
                                      tabletWide ? 4 : 12,
                                      3,
                                      10,
                                    ),
                                    child: Text(
                                      '已保存的相机',
                                      style: AppTypography.style(
                                        fontSize: 14,
                                        fontWeight: 550,
                                        color: palette.foreground,
                                      ),
                                    ),
                                  ),
                                  _homeCard(savedRows, tabletWide),
                                  if (tabletWide) const SizedBox(height: 14),
                                ],
                                _homeCard(otherRows, tabletWide),
                              ],
                            );
                            final content = wide
                                ? Row(
                                    crossAxisAlignment: tabletWide
                                        ? CrossAxisAlignment.stretch
                                        : CrossAxisAlignment.start,
                                    children: [
                                      Expanded(child: left),
                                      const SizedBox(width: 20),
                                      Expanded(child: sections),
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [left, sections],
                                  );
                            final notice = runtime.cameraNetworkNotice;
                            final reconnecting =
                                runtime.autoReconnectPending &&
                                !runtime.autoReconnectExhausted;
                            final reconnectFailed =
                                runtime.autoReconnectExhausted;
                            final banner = notice != null
                                ? _HomeNetworkNotice(message: notice)
                                : reconnecting || reconnectFailed
                                ? _HomeReconnectNotice(
                                    inFlight: runtime.autoReconnectInFlight,
                                    exhausted: reconnectFailed,
                                    error: runtime.autoReconnectError,
                                    onRetry: _retryingReconnect
                                        ? null
                                        : _retryReconnect,
                                  )
                                : null;
                            final appVersion = widget.appVersion;
                            if (tabletWide) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (banner != null)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 26,
                                      ),
                                      child: banner,
                                    ),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 26,
                                      ),
                                      child: TweenAnimationBuilder<double>(
                                        key: ValueKey(connected),
                                        tween: Tween(begin: 0.35, end: 1),
                                        duration:
                                            MediaQuery.disableAnimationsOf(
                                              context,
                                            )
                                            ? Duration.zero
                                            : const Duration(milliseconds: 190),
                                        curve: Curves.easeOut,
                                        builder: (context, opacity, child) =>
                                            Opacity(
                                              opacity: opacity,
                                              child: child,
                                            ),
                                        child: content,
                                      ),
                                    ),
                                  ),
                                  appVersion == null
                                      ? const SizedBox(height: 12)
                                      : Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            26,
                                            10,
                                            26,
                                            12,
                                          ),
                                          child: _HomeVersionLabel(
                                            version: appVersion,
                                          ),
                                        ),
                                ],
                              );
                            }
                            return CustomScrollView(
                              slivers: [
                                SliverPadding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: inset,
                                  ),
                                  sliver: SliverToBoxAdapter(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        ?banner,
                                        TweenAnimationBuilder<double>(
                                          key: ValueKey(connected),
                                          tween: Tween(begin: 0.35, end: 1),
                                          duration:
                                              MediaQuery.disableAnimationsOf(
                                                context,
                                              )
                                              ? Duration.zero
                                              : const Duration(
                                                  milliseconds: 190,
                                                ),
                                          curve: Curves.easeOut,
                                          builder: (context, opacity, child) =>
                                              Opacity(
                                                opacity: opacity,
                                                child: child,
                                              ),
                                          child: content,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: appVersion == null
                                        ? SizedBox(height: wide ? 12 : 10)
                                        : Padding(
                                            padding: EdgeInsets.fromLTRB(
                                              inset,
                                              14,
                                              inset,
                                              wide ? 12 : 10,
                                            ),
                                            child: _HomeVersionLabel(
                                              version: appVersion,
                                            ),
                                          ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

Widget _homeCard(List<Widget> rows, bool stretch) {
  if (!stretch) {
    return PrototypeCard(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(children: rows),
    );
  }
  return Expanded(
    child: PrototypeCard(
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      child: LayoutBuilder(
        builder: (context, constraints) => ListView(
          primary: false,
          padding: EdgeInsets.zero,
          itemExtent: (constraints.maxHeight / rows.length).clamp(
            72.0,
            double.infinity,
          ),
          children: rows,
        ),
      ),
    ),
  );
}

class _HomeVersionLabel extends StatelessWidget {
  const _HomeVersionLabel({required this.version});

  final String version;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final normalized = version.trim();
    if (normalized.isEmpty) return const SizedBox.shrink();
    final label = RegExp(r'^[vV]').hasMatch(normalized)
        ? 'v${normalized.substring(1)}'
        : 'v$normalized';
    return Text(
      label,
      key: const ValueKey('home-version-label'),
      maxLines: 1,
      overflow: TextOverflow.fade,
      softWrap: false,
      textAlign: TextAlign.center,
      style: AppTypography.style(
        fontSize: 10,
        fontWeight: 400,
        height: 1.2,
        letterSpacing: 0.35,
        color: palette.dim.withValues(alpha: palette.dark ? 0.42 : 0.55),
      ),
    );
  }
}

class _HomeNetworkNotice extends StatelessWidget {
  const _HomeNetworkNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.subtle,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.wifi_off, size: 18, color: palette.dim),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: AppTypography.style(
                fontSize: 13,
                color: palette.foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeReconnectNotice extends StatelessWidget {
  const _HomeReconnectNotice({
    required this.inFlight,
    required this.exhausted,
    required this.error,
    required this.onRetry,
  });

  final bool inFlight;
  final bool exhausted;
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: palette.subtle,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            exhausted ? Icons.link_off : Icons.sync,
            size: 18,
            color: exhausted ? palette.danger : palette.accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  exhausted
                      ? '自动重连失败'
                      : inFlight
                      ? '正在重新连接相机…'
                      : '相机连接已断开，正在自动重连…',
                  style: AppTypography.style(
                    fontSize: 13,
                    fontWeight: 550,
                    color: palette.foreground,
                  ),
                ),
                if (exhausted && error != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    error!,
                    style: AppTypography.style(
                      fontSize: 12,
                      color: palette.danger,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Semantics(
            identifier: 'reconnect-now',
            container: true,
            child: TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                foregroundColor: palette.accent,
                minimumSize: const Size(44, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(exhausted ? '重试连接' : '立即重试'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({
    required this.connected,
    required this.model,
    required this.wide,
    this.expanded = false,
  });

  final bool connected;
  final String? model;
  final bool wide;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: expanded ? null : (wide ? 178 : 236),
      margin: const EdgeInsets.only(top: 4, bottom: 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF34495A),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            connectionCoverAsset,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: Color(0xFF34495A)),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x44101B29),
                  Color(0x00000000),
                  Color(0xDF091826),
                ],
                stops: [0, 0.28, 1],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const PrototypeIcon('cam', size: 29, color: Colors.white),
                const Spacer(),
                Text(
                  connected ? (model ?? '已连接相机') : '连接你的相机',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.style(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: 700,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  connected ? '已连接 · 相机 Wi-Fi' : '在相机上选择「发送到智能手机」',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.style(
                    color: Color(0xFFEFF5FF),
                    fontSize: 13,
                    fontWeight: 400,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _ManageAction { disconnect, reconnect, forget }

class _ManageSheet extends StatelessWidget {
  const _ManageSheet({required this.profile, required this.connected});

  final CameraProfile profile;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final config = profile.connectionConfiguration;
    final network =
        config['networkName'] ??
        config['wifiName'] ??
        config['ssid'] ??
        config['host'];
    final firmware = profile.firmware;
    final rows = <Widget>[
      PrototypeInfoRow(label: '连接状态', value: connected ? '已连接' : '未连接'),
      if (network != null && network.trim().isNotEmpty)
        PrototypeInfoRow(
          label: '网络',
          value: network,
          last: firmware == null || firmware.trim().isEmpty,
        ),
      if (firmware != null && firmware.trim().isNotEmpty)
        PrototypeInfoRow(label: '固件', value: firmware, last: true),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PrototypeSheetTitle(
          profile.displayName,
          onClose: () => Navigator.of(context).pop(),
        ),
        if (rows.isNotEmpty)
          PrototypeCard(
            color: context.prototype.background,
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: Column(children: rows),
          ),
        PrototypeButton(
          label: connected ? '断开连接' : '重新连接',
          semanticIdentifier: connected
              ? 'manage-disconnect'
              : 'manage-reconnect',
          onPressed: () => Navigator.of(
            context,
          ).pop(connected ? _ManageAction.disconnect : _ManageAction.reconnect),
        ),
        PrototypeButton(
          label: '忘记相机',
          kind: PrototypeButtonKind.dangerLink,
          semanticIdentifier: 'manage-forget',
          onPressed: () => Navigator.of(context).pop(_ManageAction.forget),
        ),
      ],
    );
  }
}

class _ManualConnectSheet extends StatefulWidget {
  const _ManualConnectSheet({required this.onSearch, required this.onConnect});

  final VoidCallback onSearch;
  final void Function(String host, String port) onConnect;

  @override
  State<_ManualConnectSheet> createState() => _ManualConnectSheetState();
}

class _ManualConnectSheetState extends State<_ManualConnectSheet> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '15740');

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final inputDecoration = InputDecoration(
      filled: true,
      fillColor: palette.background,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: palette.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: palette.accent, width: 1.4),
      ),
      hintText: '192.168.122.1',
      hintStyle: TextStyle(
        color: palette.dim.withValues(alpha: 0.72),
        fontSize: 15,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PrototypeSheetTitle(
          '其他连接方式',
          onClose: () => Navigator.of(context).pop(),
        ),
        PrototypeButton(
          label: '搜索附近的相机',
          kind: PrototypeButtonKind.secondary,
          semanticIdentifier: 'manual-search-nearby',
          onPressed: widget.onSearch,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 2),
          child: Text(
            '手动连接',
            style: TextStyle(fontSize: 13, height: 1.55, color: palette.dim),
          ),
        ),
        Text('相机 IP 地址', style: TextStyle(fontSize: 14, color: palette.dim)),
        const SizedBox(height: 6),
        TextField(
          key: const Key('camera-host'),
          controller: _host,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          style: TextStyle(color: palette.foreground, fontSize: 15),
          decoration: inputDecoration,
        ),
        const SizedBox(height: 14),
        Text('端口', style: TextStyle(fontSize: 14, color: palette.dim)),
        const SizedBox(height: 6),
        TextField(
          key: const Key('camera-port'),
          controller: _port,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: TextStyle(color: palette.foreground, fontSize: 15),
          decoration: inputDecoration.copyWith(hintText: '15740'),
        ),
        const SizedBox(height: 14),
        PrototypeButton(
          label: '连接相机',
          semanticIdentifier: 'manual-connect',
          onPressed: () =>
              widget.onConnect(_host.text.trim(), _port.text.trim()),
        ),
      ],
    );
  }
}
