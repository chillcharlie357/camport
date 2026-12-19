import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/dev_log.dart';
import '../platform/app_info.dart';
import 'app_runtime.dart';
import 'app_theme.dart';
import 'home_screen.dart';

class CameraTransferApp extends StatefulWidget {
  const CameraTransferApp({this.runtimeFactory, super.key});

  /// The factory creates the runtime owned by this app widget, not by a route.
  final Future<AppRuntime> Function()? runtimeFactory;

  @override
  State<CameraTransferApp> createState() => _CameraTransferAppState();
}

class _CameraTransferAppState extends State<CameraTransferApp> {
  AppRuntime? _runtime;
  String? _appVersion;
  Object? _error;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAppVersion());
    unawaited(_open());
  }

  Future<void> _loadAppVersion() async {
    try {
      final version = await const AppInfo().version();
      if (mounted && _appVersion != version) {
        setState(() => _appVersion = version);
      }
    } catch (_) {
      return;
    }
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
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      builder: kDebugMode
          ? (context, child) => _DebugCornerBadge(child: child)
          : null,
      home: _runtime != null
          ? CameraHomeScreen(runtime: _runtime!, appVersion: _appVersion)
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
                        fontFamily: AppTypography.family,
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
