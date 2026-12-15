import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../features/connection/connect_screen.dart';
import '../features/import_queue/import_queue_screen.dart';
import 'app_runtime.dart';
import 'app_theme.dart';
import '../data/dev_log.dart';

class CameraTransferApp extends StatefulWidget {
  const CameraTransferApp({this.runtimeFactory, super.key});

  /// The factory creates the runtime owned by this app widget, not by a route.
  final Future<AppRuntime> Function()? runtimeFactory;

  @override
  State<CameraTransferApp> createState() => _CameraTransferAppState();
}

class _CameraTransferAppState extends State<CameraTransferApp> {
  AppRuntime? _runtime;
  Object? _error;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    AppRuntime? created;
    try {
      created = await (widget.runtimeFactory ?? AppRuntime.open)();
      if (!mounted) {
        await _closeOwned(created);
        return;
      }
      setState(() => _runtime = created);
    } catch (error) {
      if (created != null) await _closeOwned(created);
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _closeOwned(AppRuntime runtime) async {
    try {
      await runtime.close();
    } catch (error, stack) {
      // dispose cannot return a Future. Observe cleanup failure explicitly.
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.appClosed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            error: DiagnosticError.from(error, stack, stage: 'runtime_cleanup'),
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    final runtime = _runtime;
    _runtime = null;
    if (runtime != null) unawaited(_closeOwned(runtime));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CamPort',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      builder: kDebugMode
          ? (context, child) => _DebugCornerBadge(child: child)
          : null,
      home: _runtime != null
          ? _ConnectHome(runtime: _runtime!)
          : Scaffold(
              body: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_opening) ...[
                            const CircularProgressIndicator(),
                            const SizedBox(height: 20),
                            const Text('正在恢复连接记录与导入队列…'),
                          ] else ...[
                            const Icon(Icons.folder_off_outlined, size: 40),
                            const SizedBox(height: 20),
                            Text(
                              '初始化失败',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(height: 12),
                            Text('$_error', textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            const Text('现有导入文件与队列记录会保留。请检查存储权限和可用空间后重试。'),
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: _open,
                              child: const Text('重试初始化'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _DebugCornerBadge extends StatelessWidget {
  const _DebugCornerBadge({required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final bottom = (MediaQuery.maybeOf(context)?.viewPadding.bottom ?? 0) + 6;
    return Stack(
      fit: StackFit.expand,
      children: [
        child ?? const SizedBox.shrink(),
        Positioned(
          right: 6,
          bottom: bottom,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Opacity(
                opacity: 0.62,
                child: DecoratedBox(
                  key: const ValueKey('debug-corner-badge'),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFFFF).withValues(alpha: 0.62),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: const Color(0xFF66717E).withValues(alpha: 0.26),
                      width: 0.7,
                    ),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    child: Text(
                      'DEBUG',
                      style: TextStyle(
                        color: Color(0xFF4B5662),
                        fontSize: 8,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.1,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ConnectHome extends StatelessWidget {
  const _ConnectHome({required this.runtime});

  final AppRuntime runtime;

  void _connect(BuildContext context) => Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => ConnectScreen(runtime: runtime)),
  );

  void _scanConnect(BuildContext context) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ConnectScreen(runtime: runtime, scanOnOpen: true),
    ),
  );

  void _openQueue(BuildContext context) => Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => ImportQueueScreen(runtime: runtime)),
  );

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) => Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 720;
              final sideInset = switch (constraints.maxWidth) {
                < 440 => 24.0,
                < 900 => 36.0,
                _ => 56.0,
              };

              return Align(
                alignment: Alignment.topCenter,
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(sideInset, 20, sideInset, 24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _TopBar(onOpenQueue: () => _openQueue(context)),
                        SizedBox(height: isCompact ? 36 : 56),
                        _MainContent(
                          runtime: runtime,
                          onConnect: () => _connect(context),
                          onScanConnect: () => _scanConnect(context),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onOpenQueue});

  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Row(
      children: [
        ExcludeSemantics(
          child: Icon(Icons.photo_camera_outlined, color: colors.primary),
        ),
        const SizedBox(width: 10),
        Text('CamPort', style: Theme.of(context).textTheme.titleMedium),
        const Spacer(),
        TextButton.icon(
          onPressed: onOpenQueue,
          icon: const Icon(Icons.downloading_outlined, size: 18),
          label: const Text('导入队列'),
        ),
      ],
    );
  }
}

class _MainContent extends StatelessWidget {
  const _MainContent({
    required this.runtime,
    required this.onConnect,
    required this.onScanConnect,
  });

  final AppRuntime runtime;
  final VoidCallback onConnect;
  final VoidCallback onScanConnect;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final compact = MediaQuery.sizeOf(context).width < 720;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '导入相机照片',
          style: compact ? textTheme.headlineMedium : textTheme.displaySmall,
        ),
        const SizedBox(height: 24),
        _CameraCard(
          runtime: runtime,
          onConnect: onConnect,
          onScanConnect: onScanConnect,
        ),
      ],
    );
  }
}

class _CameraCard extends StatelessWidget {
  const _CameraCard({
    required this.runtime,
    required this.onConnect,
    required this.onScanConnect,
  });

  final AppRuntime runtime;
  final VoidCallback onConnect;
  final VoidCallback onScanConnect;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final profile = runtime.connected ? runtime.profile : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: AppTheme.raisedSurface,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(
                      Icons.photo_camera_outlined,
                      color: colors.onSurface,
                      size: 23,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile?.displayName ?? '未连接相机',
                        style: textTheme.titleLarge,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _ConnectionStatus(connected: runtime.connected),
              ],
            ),
            const SizedBox(height: 20),
            const Divider(height: 1),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onScanConnect,
                icon: const Icon(Icons.qr_code_scanner, size: 19),
                label: const Text('扫码连接'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: OutlinedButton.icon(
                onPressed: onConnect,
                icon: const Icon(Icons.wifi_tethering_rounded, size: 19),
                label: Text(runtime.connected ? '管理连接与浏览图库' : '连接相机'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectionStatus extends StatelessWidget {
  const _ConnectionStatus({required this.connected});
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Semantics(
      label: connected ? '相机已连接' : '相机尚未连接',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: AppTheme.raisedSurface,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(color: AppTheme.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.circle,
              size: 7,
              color: connected ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 7),
            Text(
              connected ? '已连接' : '未连接',
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: colors.onSurfaceVariant, letterSpacing: 0),
            ),
          ],
        ),
      ),
    );
  }
}
