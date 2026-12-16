import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../domain/models/camera_capabilities.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/camera_page.dart';
import '../../domain/models/camera_profile.dart';
import '../../domain/models/transfer_progress.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/camera_metadata_source.dart';
import '../../domain/ports/camera_preview_source.dart';
import '../../domain/ports/camera_session.dart';
import '../../domain/ports/preview_range_source.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../embedded_preview.dart';
import '../png_orientation.dart';
import '../exif_orientation.dart';
import '../preview_codec.dart';
import '../protocol/ptp_codec.dart';
import '../protocol/ptp_ip_transport.dart';
import '../dev_log.dart';

const _ok = 0x2001;
const _chunkBytes = 1024 * 1024;
// Sony's contents-transfer download is a vendor opcode that differs from the
// standard PTP GetPartialObject. Different bodies and firmware advertise
// SDIO_GetPartialLargeObject (0x9219) or the same role as 0x9211. Support
// both, preferring the opcode the camera actually reports.
const _ocGetPartialLargeObject = 0x9219;
const _ocLegacyGetPartialObject = 0x9211;
const _ptpQueueWarnMs = 300;
const _ptpCommandWarnMs = 1500;
const _thumbnailWarnMs = 1500;
const _previewRangeWarnMs = 750;

const _orientationHeadBytes = 8 * 1024;
const _pcRemote =
    '相机没有提供存储卡内容传输。请关闭 PC Remote（电脑遥控），在相机上使用 Smartphone Connect（智能手机连接）后重试。';
const _noStorage = '相机已连接，但没有开放存储卡内容。请确认相机已插入存储卡，并处于“发送到智能手机”连接状态后重试。';

/// Read-only Sony contents/PTP adapter. No capture, delete, device-log or
/// short-video/transcoding operations are sent. Original destinations must be
/// caller-owned .part files; final rename/hash verification belongs to the queue.
class SonyPtpCameraAdapter
    implements
        CameraSession,
        CameraSessionLossListener,
        CameraMetadataSource,
        CameraMetadataIdentity,
        CameraMetadataActivity,
        PreviewRangeSource,
        PreviewPrefixCapability,
        RawPreviewSource,
        CameraPreviewSource {
  SonyPtpCameraAdapter({
    required Uint8List guid,
    PtpIpTransport? transport,
    int? pageSize,
    int Function()? pageSizeProvider,
  }) : _guid = Uint8List.fromList(guid),
       _pageSize = pageSizeProvider ?? (() => pageSize ?? 20),
       // GetObject-only cameras may send an entire large original in one
       // PTP/IP packet. The transport still pulls at most 64 KiB at a time,
       // while each command's maxDataBytes is the fresh source file size.
       _transport = transport ?? PtpIpTransport(maxPacketBytes: 0xffffffff) {
    final effective = _pageSize();
    if (guid.length != 16 || effective < 1 || effective > 200) {
      throw ArgumentError('Invalid Sony adapter configuration');
    }
  }

  final Uint8List _guid;
  final PtpIpTransport _transport;
  final int Function() _pageSize;
  DiagnosticContext _diagnostic = const DiagnosticContext();
  void Function(Object error)? _lossHandler;

  @override
  void setSessionLossHandler(void Function(Object error)? handler) {
    _lossHandler = handler;
    _transport.setLossHandler(handler == null ? null : _onTransportLost);
  }

  void _onTransportLost(Object error) {
    if (!_ready) return;
    _ready = false;
    _lossHandler?.call(error);
  }

  int get pageSize {
    final value = _pageSize();
    if (value < 1 || value > 200) {
      throw StateError('图库分页大小超出允许范围');
    }
    return value;
  }

  CameraProfile? _profile;
  String? _cacheNamespace;
  bool _verifiedSerial = false;
  String? _lastScanSignature;
  final _lastHandles = <String>{};
  bool _ready = false;
  bool _connecting = false;
  int _generation = 0;
  String _epoch = '';
  int _snapshot = 0;
  final Set<int> _operations = {};
  final Map<int, _Storage> _storages = {};
  final Map<String, CameraFile> _metadata = {};
  final Map<int, Set<int>> _handleSets = {};
  final Map<String, _DirectoryEntry> _directoryEntries = {};
  final Map<String, String?> _directoryPaths = {};
  String _previewMode = 'unknown';
  bool _cameraJpegSupported = false;

  /// EXIF orientation per file id, resolved only when its thumbnail is shown.
  final Map<String, int> _orientations = {};
  final Map<String, int> _orientationKeys = {};
  final _previewHeads = <(String, String?), Uint8List>{};
  // Keep up to eight large GetThumb responses (2 MiB each) for detail views.
  // The gallery only retains a downscaled copy. Never request the image twice.
  final _largeThumbnails = <(String, String?), Uint8List>{};
  final Map<String, _Expected> _expected = {};
  List<_ObjectRef>? _handles;
  _Download? _active;
  int _metadataScanDepth = 0;
  final _displayReads = <Future<void>>{};

  bool get _metadataScanActive => _metadataScanDepth > 0;

  Future<T> _displayRead<T>(Future<T> Function() read) async {
    final done = Completer<void>();
    _displayReads.add(done.future);
    try {
      return await read();
    } finally {
      _displayReads.remove(done.future);
      done.complete();
    }
  }

  @override
  bool get connected => _ready && _transport.connected;
  @override
  CameraProfile? get profile => _profile;

  /// Null means identity could not be verified; never reuse a persistent cache.
  @override
  String? get cacheNamespace => _cacheNamespace;
  @override
  Object? get metadataSession => connected ? _epoch : null;

  @override
  String? get metadataSignature =>
      connected && _verifiedSerial && _storages.isNotEmpty
      ? _storageSignature()
      : null;

  @override
  bool get metadataScanActive => _metadataScanActive;

  Set<int> get reportedOperations => Set<int>.unmodifiable(_operations);

  @override
  Future<CameraProfile> connect(CameraProfile profile) async {
    final config = profile.connectionConfiguration;
    final host = config['host'] ?? '';
    final port = int.tryParse(config['port'] ?? '15740');
    if (!_isLan(host) || port == null || port < 1 || port > 65535) {
      throw ArgumentError('请输入相机的局域网 IPv4 地址和有效端口');
    }
    if (_connecting || connected || _active != null) {
      throw StateError('相机正在连接或传输，请先关闭当前连接');
    }
    _connecting = true;
    final generation = ++_generation;
    _ready = false;
    _profile = null;
    _cacheNamespace = null;
    _verifiedSerial = false;
    _lastScanSignature = null;
    _lastHandles.clear();
    _expected.clear();
    _storages.clear();
    _metadata.clear();
    _handleSets.clear();
    _directoryEntries.clear();
    _directoryPaths.clear();
    _orientations.clear();
    _orientationKeys.clear();
    _previewHeads.clear();
    _largeThumbnails.clear();
    _operations.clear();
    _previewMode = 'unknown';
    _cameraJpegSupported = false;
    _handles = null;
    _epoch = _nonce();
    final diagnostic = DiagnosticContext(
      sessionId: DiagnosticIds.create('session'),
    );
    _diagnostic = diagnostic;
    final stopwatch = Stopwatch()..start();
    try {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionTransportStarted,
            context: diagnostic,
            fields: {'host': DiagnosticRedactor.host(host), 'port': port},
          ),
          verboseOnly: true,
        ),
      );
      await _transport.connect(
        host: host,
        port: port,
        guid: _guid,
        diagnostic: diagnostic,
      );
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionTransportConnected,
            context: diagnostic,
            fields: {'host': DiagnosticRedactor.host(host), 'port': port},
          ),
          verboseOnly: true,
        ),
      );
      _check(generation);
      final info = _DeviceInfo.parse(
        (await _call(0x1001, generation, transactionId: 0)).data,
      );
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionDeviceLoaded,
            context: diagnostic,
            fields: {
              'manufacturer': info.manufacturer,
              'model': info.model,
              'firmware': info.firmware,
              'operations_count': info.operations.length,
            },
          ),
        ),
      );
      _check(generation);
      if (!RegExp(
        r'\bsony\b',
        caseSensitive: false,
      ).hasMatch(info.manufacturer)) {
        throw UnsupportedError('此连接不是 Sony 相机');
      }
      _operations.addAll(info.operations);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionOperationsLoaded,
            context: diagnostic,
            fields: {
              'operations_count': _operations.length,
              'operation': _operations
                  .map((op) => op.toRadixString(16))
                  .join(','),
            },
          ),
          verboseOnly: true,
        ),
      );
      final manualZve10 =
          profile.id.startsWith('manual:') &&
          (profile.model ?? info.model).toUpperCase().replaceAll(
                RegExp('[^A-Z0-9]'),
                '',
              ) ==
              'ZVE10';
      final wantsContents =
          _operations.contains(0x9210) ||
          _operations.contains(0x9212) ||
          config['mediaServer'] == 'true' ||
          manualZve10;
      var standardSession = false;
      var sonySession = false;
      var contentsEnabled = false;
      if (_operations.contains(0x1002)) {
        try {
          await _call(0x1002, generation, parameters: [1], transactionId: 0);
          standardSession = true;
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.sessionOpened,
                context: diagnostic,
                fields: {'session': 'standard'},
              ),
              verboseOnly: true,
            ),
          );
        } on SonyPtpResponseException catch (e) {
          if (e.code == 0x201e) {
            standardSession = true;
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.sessionAlreadyOpen,
                  context: diagnostic,
                  fields: {'session': 'standard'},
                ),
                verboseOnly: true,
              ),
            );
          } else if (e.code != 0x2005) {
            rethrow;
          }
        }
      }

      // Start with ordinary PTP storage enumeration. Several Sony bodies
      // expose the card after OpenSession alone; forcing SDIO negotiation
      // first can leave older bodies reporting an empty storage list.
      var ids = standardSession
          ? await _readStorageIds(generation, 'standard PTP session')
          : <int>[];
      if (ids.isEmpty && wantsContents) {
        if (standardSession) {
          try {
            await _call(0x1003, generation);
          } on SonyPtpResponseException catch (e) {
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.sessionRetryCloseFailed,
                  status: DiagnosticStatus.error,
                  level: DiagnosticLogLevel.warning,
                  context: diagnostic,
                  fields: {'error_code': '0x${e.code.toRadixString(16)}'},
                  error: DiagnosticError.from(
                    e,
                    StackTrace.current,
                    stage: 'close_before_sony_retry',
                    retryable: true,
                  ),
                ),
              ),
            );
          }
          standardSession = false;
        }
        try {
          await _call(0x9210, generation, parameters: [1, 1], transactionId: 0);
          sonySession = true;
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.sessionContentsOpened,
                context: diagnostic,
                fields: {'contents': true},
              ),
              verboseOnly: true,
            ),
          );
        } on SonyPtpResponseException catch (e) {
          if (e.code != 0x2005) rethrow;
        }
        if (sonySession &&
            (_operations.contains(0x9201) && _operations.contains(0x9202))) {
          try {
            await _call(0x9201, generation, parameters: [1, 0, 0]);
            await _call(0x9201, generation, parameters: [2, 0, 0]);
            final ext = PtpReader(
              (await _call(0x9202, generation, parameters: [300])).data,
            );
            ext.uint16();
            ext.arrays16();
            ext.arrays16();
            if (ext.remaining != 0) {
              throw const FormatException('Invalid Sony extended device info');
            }
            // Extended arrays contain property/control codes, not operations.
            await _call(0x9201, generation, parameters: [3, 0, 0]);
            await _call(0x9212, generation, parameters: [2, 1, 0]);
            contentsEnabled = true;
          } on SonyPtpResponseException catch (e) {
            throw UnsupportedError('$_pcRemote（${e.code.toRadixString(16)}）');
          }
        }
        if (sonySession) {
          ids = await _readStorageIds(generation, 'Sony contents session');
        }
      }
      if (ids.isEmpty && !standardSession && !sonySession) {
        throw UnsupportedError(_pcRemote);
      }
      if (![0x1004, 0x1005, 0x1007, 0x1008].every(_operations.contains)) {
        throw UnsupportedError(_pcRemote);
      }
      if (ids.isEmpty) {
        throw const CameraStorageUnavailableException(_noStorage);
      }
      for (final id in ids) {
        if (id == 0 || id == 0xffffffff || _storages.containsKey(id)) {
          throw const FormatException('Invalid storage ID');
        }
        await _refreshStorage(id, generation);
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionStorageLoaded,
            context: diagnostic,
            fields: {'storage_count': ids.length, 'storage_ids': ids},
          ),
        ),
      );
      _previewMode = contentsEnabled
          ? 'sony-contents'
          : sonySession
          ? 'sony-session'
          : standardSession
          ? 'standard-ptp'
          : 'unknown';
      await _probeCameraJpegPreview(generation);
      _check(generation);
      final identity = _identity(info, profile);
      _verifiedSerial = _validSerial(info);
      _check(generation);
      final id = identity ?? 'sony:unverified:${_nonce()}';
      _cacheNamespace = identity == null ? null : 'sony-ptp-v1:$id';
      _profile = CameraProfile(
        id: id,
        displayName: info.model.isEmpty ? '相机' : info.model,
        model: info.model,
        firmware: info.firmware,
        connectionKind: profile.connectionKind,
        connectionConfiguration: {
          ...config,
          'adapter': 'sony-ptp',
          'host': host,
          'port': '$port',
          if (contentsEnabled) 'mediaServer': 'true',
          if (_udn(profile) != null) 'udn': _udn(profile)!,
          'identityVerified': '${identity != null}',
        },
      );
      _check(generation);
      _ready = true;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionReady,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {
              'model': info.model,
              'firmware': info.firmware,
              'resolved': identity != null,
              'contents': contentsEnabled,
              'storage_count': ids.length,
            },
          ),
        ),
      );
      return _profile!;
    } catch (error, stackTrace) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionFailed,
            status: error is TimeoutException
                ? DiagnosticStatus.timeout
                : DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: diagnostic,
            duration: stopwatch.elapsed,
            error: DiagnosticError.from(
              error,
              stackTrace,
              stage: 'adapter_connect',
            ),
          ),
        ),
      );
      if (_generation == generation) {
        _ready = false;
        await _transport.close();
      }
      if (error is SonyPtpResponseException &&
          (error.operation == 0x1004 || error.operation == 0x1005)) {
        throw CameraStorageUnavailableException(
          '$_noStorage（PTP 0x${error.code.toRadixString(16)}）',
        );
      }
      rethrow;
    } finally {
      _connecting = false;
    }
  }

  Future<void> _probeCameraJpegPreview(int generation) async {
    _cameraJpegSupported = false;
    if (!_operations.contains(0x9801) || !_operations.contains(0x9803)) {
      return;
    }
    try {
      final response = await _call(
        0x9801,
        generation,
        parameters: [0x3801],
        maxDataBytes: 64 * 1024,
      );
      final reader = PtpReader(response.data, maxArrayElements: 256);
      final properties = reader.arrays16();
      if (reader.remaining != 0) {
        throw const FormatException('Invalid supported properties response');
      }
      _check(generation);
      _cameraJpegSupported = properties.contains(0xd8b0);
    } on SonyPtpResponseException {
      _cameraJpegSupported = false;
    } on FormatException {
      _cameraJpegSupported = false;
      if (!_transport.connected) rethrow;
    } on TimeoutException {
      _cameraJpegSupported = false;
      rethrow;
    }
  }

  @override
  Future<CameraCapabilities> discoverCapabilities() async {
    _requireConnected();
    return CameraCapabilities(
      canListFiles: [
        0x1004,
        0x1005,
        0x1007,
        0x1008,
      ].every(_operations.contains),
      hasThumbnails: _operations.contains(0x100a),
      canDownloadOriginals: [
        _ocGetPartialLargeObject,
        _ocLegacyGetPartialObject,
        0x101b,
        0x1009,
      ].any(_operations.contains),
      canRemoteControl: false,
      hasLiveView: false,
    );
  }

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    _requireConnected();
    final generation = _generation;
    final snapshot = cursor == null ? ++_snapshot : _snapshot;
    void checkScan() {
      _check(generation);
      if (snapshot != _snapshot) throw StateError('图库分页已过期，请重新加载');
    }

    var index = 0;
    if (cursor == null) {
      _handles = null;
      _directoryEntries.clear();
      _directoryPaths.clear();
      var refs = await _readObjectRefs(generation);
      checkScan();
      // Match the gallery sort order: newest-first scans the newest handles
      // first, so recent photos and dates surface without a full-card scan.
      if (newestFirst) refs = refs.reversed.toList();
      _handles = refs;
    } else {
      final parts = cursor.split(':');
      if (parts.length != 3 ||
          parts[0] != _epoch ||
          parts[1] != '$_snapshot' ||
          _handles == null) {
        throw StateError('图库分页已过期，请重新加载');
      }
      final parsed = int.tryParse(parts[2]);
      if (parsed == null || parsed < 0 || parsed >= _handles!.length) {
        throw const FormatException('Invalid page cursor');
      }
      index = parsed;
    }
    final refs = _handles!;
    final items = <CameraFile>[];
    final refreshed = <int>{};
    final limit = cursor == null ? math.min(8, pageSize) : pageSize;
    while (index < refs.length && items.length < limit) {
      final ref = refs[index++];
      if (refreshed.add(ref.storage)) {
        await _refreshStorage(ref.storage, generation);
        checkScan();
      }
      final meta = await _describe(ref, generation);
      checkScan();
      if (!meta.association) {
        items.add(meta.file);
        _metadata[meta.file.id] = meta.file;
      }
    }
    return CameraPage(
      items: items,
      nextCursor: index < refs.length ? '$_epoch:$snapshot:$index' : null,
    );
  }

  @override
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  }) async {
    _requireConnected();
    _metadataScanDepth++;
    try {
      final generation = _generation;
      final scan = ++_snapshot;
      _handles = null;
      _directoryEntries.clear();
      _directoryPaths.clear();
      void checkScan() {
        _check(generation);
        if (!connected || scan != _snapshot) {
          throw StateError('相机扫描已过期');
        }
      }

      await _syncStorages(generation);
      checkScan();
      final layout = _storageSignature();
      final signature = metadataSignature;
      final refs = await _readObjectRefs(generation);
      checkScan();
      final currentIds = {for (final ref in refs) ref.id};
      final previousHandles = _lastScanSignature == signature
          ? _lastHandles
          : cached.keys.toSet();
      var canDiff =
          !forceFull &&
          signature != null &&
          cachedSignature == signature &&
          _canReuseHandles(cached, previousHandles);
      final described = <String, _ObjectMeta>{};
      if (canDiff) {
        // 0x1007 also lists association handles (directories) that are not
        // persisted in the media snapshot. Describe only handles absent from
        // both the snapshot and the in-memory handle set; if one of them is a
        // reused lower media handle, fall back to a full rebuild.
        final highest = <int, int>{};
        for (final id in previousHandles) {
          final previous = _ref(id);
          highest[previous.storage] = math.max(
            highest[previous.storage] ?? 0,
            previous.handle,
          );
        }
        for (final ref in refs) {
          if (cached.containsKey(ref.id) || _lastHandles.contains(ref.id)) {
            continue;
          }
          final meta = await _describe(ref, generation);
          checkScan();
          if (!meta.association && ref.handle <= (highest[ref.storage] ?? 0)) {
            canDiff = false;
            described.clear();
            break;
          }
          described[ref.id] = meta;
        }
      }
      _lastScanSignature = null;
      final removed = cached.keys
          .where((id) => !currentIds.contains(id))
          .toSet();
      if (forceFull || !canDiff) {
        _orientations.clear();
        _orientationKeys.clear();
        _previewHeads.clear();
        _largeThumbnails.clear();
        _metadata.clear();
      }
      final files = <CameraFile>[];
      final added = <String>{};
      final progressive = cached.isEmpty && onProgress != null;
      var nextProgress = math.min(8, pageSize);
      for (final ref in progressive ? refs.reversed : refs) {
        if (canDiff &&
            _lastHandles.contains(ref.id) &&
            !cached.containsKey(ref.id)) {
          continue;
        }
        final existing = canDiff ? cached[ref.id] : null;
        final CameraFile file;
        if (existing != null) {
          final parent = _cachedDirectoryParent(existing, ref);
          final directory = parent == null
              ? null
              : await _resolveDirectoryPath(ref.storage, parent, generation);
          checkScan();
          file = directory == null
              ? existing
              : CameraFile(
                  id: existing.id,
                  name: existing.name,
                  extension: existing.extension,
                  format: existing.format,
                  byteLength: existing.byteLength,
                  capturedAt: existing.capturedAt,
                  duration: existing.duration,
                  thumbnailKey: existing.thumbnailKey,
                  directory: directory,
                );
        } else {
          if (_displayReads.isNotEmpty) {
            await Future.wait(_displayReads.toList());
            checkScan();
          }
          final meta =
              (canDiff ? described[ref.id] : null) ??
              await _describe(ref, generation);
          checkScan();
          if (meta.association) {
            continue;
          }
          file = meta.file;
          added.add(file.id);
        }
        files.add(file);
        _metadata[file.id] = file;
        if (progressive && files.length >= nextProgress) {
          nextProgress += pageSize;
          onProgress(
            CameraMetadataRefresh(
              files: files,
              addedIds: added,
              complete: false,
              usedFullScan: !canDiff,
              handleStabilityVerified: canDiff,
              sourceSignature: signature,
            ),
          );
          // Give thumbnail, preview and import requests a chance to enter the
          // transport queue between metadata reads.
          await Future<void>.delayed(Duration.zero);
          checkScan();
        }
      }
      await _syncStorages(generation);
      checkScan();
      if (layout != _storageSignature()) {
        throw StateError('扫描时相机存储已变化，请重新同步');
      }
      final confirmed = await _readObjectRefs(generation);
      checkScan();
      if (confirmed.length != currentIds.length ||
          confirmed.any((ref) => !currentIds.contains(ref.id))) {
        throw StateError('扫描时相机文件已变化，请重新同步');
      }
      _lastScanSignature = signature;
      _lastHandles
        ..clear()
        ..addAll(currentIds);
      final present = {for (final file in files) file.id};
      _metadata.removeWhere((id, _) => !present.contains(id));
      _orientations.removeWhere((id, _) => !present.contains(id));
      final retainedOrientationKeys = {
        for (final file in files) _orientationKey(file),
      };
      _orientationKeys.removeWhere(
        (key, _) => !retainedOrientationKeys.contains(key),
      );
      _largeThumbnails.removeWhere((key, _) => !present.contains(key.$1));
      _previewHeads.removeWhere(
        (key, _) => _metadata[key.$1]?.thumbnailKey != key.$2,
      );
      return CameraMetadataRefresh(
        files: files,
        addedIds: added,
        removedIds: removed,
        usedFullScan: !canDiff,
        handleStabilityVerified: canDiff,
        sourceSignature: signature,
      );
    } finally {
      _metadataScanDepth--;
    }
  }

  @override
  Future<CameraFile> describeFile(String fileId) async {
    _requireConnected();
    final generation = _generation;
    final ref = _ref(fileId);
    await _refreshStorage(ref.storage, generation);
    final meta = await _describe(ref, generation);
    _check(generation);
    if (meta.association) throw UnsupportedError('该对象是目录，不能作为文件导入');
    _metadata[fileId] = meta.file;
    return meta.file;
  }

  /// Queue-provided source identity. Checked against fresh metadata before any
  /// part-file write, including resumed and already-complete temporary files.
  @override
  void expectFile(String fileId, {String? sourceVersion, int? byteLength}) {
    _ref(fileId);
    if (byteLength != null && byteLength < 0) {
      throw ArgumentError.value(byteLength);
    }
    _expected[fileId] = _Expected(sourceVersion, byteLength);
  }

  Future<_ObjectMeta> _describe(_ObjectRef ref, int generation) async {
    final info = await _readObjectInfo(ref, generation);
    final association = info.isAssociation;
    if (association) {
      _directoryEntries['${ref.storage}:${ref.handle}'] = _DirectoryEntry(
        info.name,
        info.parent,
      );
    }
    final directory = association
        ? null
        : await _resolveDirectoryPath(ref.storage, info.parent, generation);
    final revision = _hash([
      utf8.encode(_profile!.id),
      _storages[info.storage]!.fingerprint,
      if (!_verifiedSerial) utf8.encode(_epoch),
      info.rawBytes,
      ptpPackUint64(info.size),
    ]);
    final dot = info.name.lastIndexOf('.');
    final file = CameraFile(
      id: ref.id,
      name: info.name,
      extension: dot < 0 ? '' : info.name.substring(dot + 1).toUpperCase(),
      format: CameraFileFormat.fromFileName(info.name),
      byteLength: info.size,
      capturedAt: _date(info.captured),
      thumbnailKey: 'ptp-v1:$revision',
      directory:
          directory ?? '${_directoryScope(ref.storage)}${_hex(info.parent)}',
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.metadataFileLoaded,
          context: _diagnostic,
          fields: {
            'file_id': ref.id,
            'file_format': file.format.name,
            'image_width': info.imageWidth,
            'image_height': info.imageHeight,
            'thumbnail_width': info.thumbnailWidth,
            'thumbnail_height': info.thumbnailHeight,
            'thumbnail_bytes': info.thumbnailCompressedSize,
            'bit_depth': info.bitDepth,
          },
        ),
        verboseOnly: true,
      ),
    );
    return _ObjectMeta(file, association);
  }

  Future<_ObjectInfo> _readObjectInfo(
    _ObjectRef ref,
    int generation, {
    bool resolveSize = true,
  }) async {
    final bytes = (await _call(
      0x1008,
      generation,
      parameters: [ref.handle],
    )).data;
    final r = PtpReader(bytes);
    final storage = r.uint32();
    final format = r.uint16();
    r.uint16();
    var size = r.uint32();
    r.uint16(); // thumbnail format
    final thumbCompressedSize = r.uint32();
    final thumbW = r.uint32();
    final thumbH = r.uint32();
    final imageW = r.uint32();
    final imageH = r.uint32();
    final imageBitDepth = r.uint32();
    final parent = r.uint32();
    final association = r.uint16();
    r.uint32();
    r.uint32();
    final name = r.ptpString();
    final captured = r.ptpString();
    r.ptpString();
    r.ptpString();
    if (r.remaining != 0 ||
        storage != ref.storage ||
        name.isEmpty ||
        name.contains(RegExp(r'[/\\\x00]'))) {
      throw const FormatException('Invalid ObjectInfo');
    }
    if (size == 0xffffffff && resolveSize) {
      if (!_operations.contains(0x9803)) {
        throw UnsupportedError('相机没有提供可验证的大文件大小，无法安全导入');
      }
      final sizeReader = PtpReader(
        (await _call(
          0x9803,
          generation,
          parameters: [ref.handle, 0xdc04],
          maxDataBytes: 8,
        )).data,
      );
      size = sizeReader.uint64();
      if (sizeReader.remaining != 0) {
        throw const FormatException('Invalid ObjectSize');
      }
    }
    _check(generation);
    return _ObjectInfo(
      rawBytes: bytes,
      storage: storage,
      format: format,
      size: size,
      thumbnailCompressedSize: thumbCompressedSize,
      thumbnailWidth: thumbW,
      thumbnailHeight: thumbH,
      imageWidth: imageW,
      imageHeight: imageH,
      bitDepth: imageBitDepth,
      parent: parent,
      association: association,
      name: name,
      captured: captured,
    );
  }

  String _directoryScope(int storage) => '${_profile!.id}/${_hex(storage)}/';

  int? _cachedDirectoryParent(CameraFile file, _ObjectRef ref) {
    final prefix = _directoryScope(ref.storage);
    final directory = file.directory;
    if (directory == null ||
        !directory.startsWith(prefix) ||
        directory.length != prefix.length + 8) {
      return null;
    }
    final suffix = directory.substring(prefix.length);
    final parent = int.tryParse(suffix, radix: 16);
    return parent != null && parent >= 0 && _hex(parent) == suffix
        ? parent
        : null;
  }

  Future<String?> _resolveDirectoryPath(
    int storage,
    int parent,
    int generation,
  ) async {
    if (parent == 0) return null;
    final known = _handleSets[storage];
    if (known != null && !known.contains(parent)) return null;
    final key = '$storage:$parent';
    if (_directoryPaths.containsKey(key)) return _directoryPaths[key];
    final segments = <String>[];
    final visited = <int>{};
    var current = parent;
    String? resolved;
    while (current != 0) {
      if (segments.length >= 32 || !visited.add(current)) break;
      if (known != null && !known.contains(current)) break;
      final entry =
          _directoryEntries['$storage:$current'] ??
          await _readDirectoryEntry(_ObjectRef(storage, current), generation);
      if (entry == null || !_validDirectoryName(entry.name)) break;
      segments.insert(0, entry.name.trim());
      current = entry.parent;
      if (current == 0) resolved = segments.join('/');
    }
    _directoryPaths[key] = resolved;
    return resolved;
  }

  Future<_DirectoryEntry?> _readDirectoryEntry(
    _ObjectRef ref,
    int generation,
  ) async {
    late final _ObjectInfo info;
    try {
      info = await _readObjectInfo(ref, generation, resolveSize: false);
    } on SonyPtpResponseException {
      return null;
    } on FormatException {
      return null;
    } on UnsupportedError {
      return null;
    } on TimeoutException {
      return null;
    }
    if (!info.isAssociation) return null;
    final entry = _DirectoryEntry(info.name, info.parent);
    _directoryEntries['${ref.storage}:${ref.handle}'] = entry;
    return entry;
  }

  bool _needsOrientation(CameraFile file) =>
      file.format == CameraFileFormat.raw ||
      file.format == CameraFileFormat.jpeg;

  /// Resolves orientation only when a thumbnail or preview is actually shown.
  /// RAW/JPG pairs share a base name, so a pair reads the header at most once.
  Future<int> _orientationFor(
    String fileId,
    int generation, {
    int? embedded,
  }) async {
    final cached = _orientations[fileId];
    if (cached != null) return cached;
    final file = _metadata[fileId];
    if (file == null ||
        file.byteLength <= _orientationHeadBytes ||
        !_needsOrientation(file)) {
      _orientations[fileId] = 1;
      return 1;
    }
    final key = _orientationKey(file);
    final shared = _orientationKeys[key];
    if (shared != null) {
      _orientations[fileId] = shared;
      return shared;
    }
    if (embedded != null && embedded >= 2 && embedded <= 8) {
      _orientations[fileId] = embedded;
      _orientationKeys[key] = embedded;
      return embedded;
    }
    var orientation = 1;
    try {
      final ref = _ref(fileId);
      final head = await _readOriginalHead(
        ref.handle,
        _orientationHeadBytes,
        generation,
      );
      _check(generation);
      if (head != null) {
        orientation = readExifOrientation(head);
        if (head.length == _orientationHeadBytes && file.thumbnailKey != null) {
          _previewHeads[(file.id, file.thumbnailKey)] = head;
          if (_previewHeads.length > 32) {
            _previewHeads.remove(_previewHeads.keys.first);
          }
        }
      }
    } on SonyPtpResponseException catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.metadataOrientationFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {'file_id': fileId, 'file_format': file.format.name},
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'orientation_lazy',
            ),
          ),
          verboseOnly: true,
        ),
      );
    } on FormatException catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.metadataOrientationFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {'file_id': fileId, 'file_format': file.format.name},
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'orientation_lazy',
            ),
          ),
          verboseOnly: true,
        ),
      );
    }
    _check(generation);
    _orientations[fileId] = orientation;
    _orientationKeys[key] = orientation;
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.metadataOrientationResolved,
          context: _diagnostic,
          fields: {
            'file_id': fileId,
            'file_format': file.format.name,
            'orientation': orientation,
          },
        ),
        verboseOnly: true,
      ),
    );
    return orientation;
  }

  /// Orientation carried by the thumbnail itself, when it is unambiguous.
  /// Sony's GetThumb normally has none, which is why the original header is
  /// still read lazily as a fallback.
  int? _embeddedOrientation(Uint8List bytes) {
    if (bytes.isEmpty) return null;
    final orientation = bytes[0] == 0xff
        ? readExifOrientationOrNull(bytes) ?? 1
        : splitPngOrientation(bytes).orientation;
    return orientation >= 2 && orientation <= 8 ? orientation : null;
  }

  String _orientationKey(CameraFile file) {
    final name = file.name;
    final dot = name.lastIndexOf('.');
    final base = (dot < 0 ? name : name.substring(0, dot)).toLowerCase();
    return '${file.directory ?? ''}|$base';
  }

  /// Reads the first [length] bytes of an original file. Uses the same
  /// contents-transfer opcodes as download so a camera that only exposes the
  /// Sony partial read still works; returns null when none is supported.
  Future<Uint8List?> _readOriginalHead(
    int handle,
    int length,
    int generation,
  ) async {
    final operations = [
      _ocGetPartialLargeObject,
      _ocLegacyGetPartialObject,
      0x101b,
    ].where(_operations.contains).toList();
    for (final operation in operations) {
      try {
        return (await _call(
          operation,
          generation,
          parameters: [handle, 0, if (operation != 0x101b) 0, length],
          maxDataBytes: length,
        )).data;
      } on SonyPtpResponseException catch (error) {
        if (error.code != 0x2005) rethrow;
        _operations.remove(operation);
      }
    }
    return null;
  }

  Future<List<_ObjectRef>> _readObjectRefs(int generation) async {
    final refs = <_ObjectRef>[];
    _handleSets.clear();
    for (final id in _storages.keys.toList()) {
      final reader = PtpReader(
        (await _call(0x1007, generation, parameters: [id, 0, 0])).data,
        maxArrayElements: 200000,
      );
      _check(generation);
      final handles = reader.arrays32();
      if (reader.remaining != 0 || handles.toSet().length != handles.length) {
        throw const FormatException('Invalid object handle list');
      }
      _handleSets[id] = handles.toSet();
      for (final handle in handles) {
        if (handle == 0 || handle == 0xffffffff) {
          throw const FormatException('Invalid object handle');
        }
        refs.add(_ObjectRef(id, handle));
      }
      if (refs.length > 200000) {
        throw const FormatException('Too many camera objects');
      }
    }
    return refs;
  }

  Future<void> _syncStorages(int generation) async {
    final ids = await _readStorageIds(generation, 'metadata refresh');
    if (ids.isEmpty) {
      throw const CameraStorageUnavailableException(_noStorage);
    }
    if (ids.toSet().length != ids.length ||
        ids.any((id) => id == 0 || id == 0xffffffff)) {
      throw const FormatException('Invalid storage ID');
    }
    final next = <int, _Storage>{};
    for (final id in ids) {
      next[id] = await _readStorage(id, generation);
      _check(generation);
    }
    _storages
      ..clear()
      ..addAll(next);
  }

  bool _canReuseHandles(
    Map<String, CameraFile> cached,
    Set<String> previousHandles,
  ) {
    if (cached.isEmpty || previousHandles.isEmpty) return false;
    for (final entry in cached.entries) {
      if (!previousHandles.contains(entry.key)) return false;
      final current = _metadata[entry.key];
      if (current != null && current.thumbnailKey != entry.value.thumbnailKey) {
        return false;
      }
    }
    return true;
  }

  String _storageSignature() {
    final parts = <List<int>>[utf8.encode(_profile?.id ?? 'sony:unconnected')];
    final ids = _storages.keys.toList()..sort();
    for (final id in ids) {
      parts
        ..add(ptpPackUint32(id))
        ..add(_storages[id]!.fingerprint);
    }
    return _hash(parts);
  }

  Future<void> _refreshStorage(int id, int generation) async {
    final storage = await _readStorage(id, generation);
    _check(generation);
    _storages[id] = storage;
  }

  Future<_Storage> _readStorage(int id, int generation) async {
    final r = PtpReader(
      (await _call(0x1005, generation, parameters: [id])).data,
    );
    final type = r.uint16();
    final fileSystem = r.uint16();
    final access = r.uint16();
    // Capacity stays an exact pair of words, including PTP's unknown sentinel.
    // FreeSpace may also be UINT64_MAX, so skip its words without signed casts.
    final capacityLow = r.uint32();
    final capacityHigh = r.uint32();
    r.uint32();
    r.uint32();
    r.uint32(); // free bytes/images are deliberately excluded
    final description = r.ptpString();
    final label = r.ptpString();
    if (r.remaining != 0) throw const FormatException('Invalid StorageInfo');
    _check(generation);
    return _Storage(
      utf8.encode(
        jsonEncode([
          id,
          type,
          fileSystem,
          access,
          capacityLow,
          capacityHigh,
          description,
          label,
        ]),
      ),
    );
  }

  Future<List<int>> _readStorageIds(int generation, String session) async {
    final response = await _call(0x1004, generation, maxDataBytes: 4096);
    final reader = PtpReader(response.data, maxArrayElements: 256);
    final ids = reader.arrays32();
    if (reader.remaining != 0) {
      throw const FormatException('Invalid storage ID list');
    }
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.ptpStorageListLoaded,
          context: _diagnostic,
          fields: {
            'session': session,
            'storage_count': ids.length,
            'storage_ids': ids,
          },
        ),
        verboseOnly: true,
      ),
    );
    return ids;
  }

  @override
  Future<Uint8List?> loadThumbnail(String fileId) =>
      _displayRead(() => _loadThumbnail(fileId));

  Future<Uint8List?> _loadThumbnail(String fileId) async {
    _requireConnected();
    final generation = _generation;
    final scanActive = _metadataScanActive;
    final ref = _ref(fileId);
    if (!_operations.contains(0x100a)) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailUnavailable,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {
              'file_id': fileId,
              'reason': 'unsupported',
              'scan_active': scanActive,
            },
          ),
        ),
      );
      return null;
    }
    final file = _metadata[fileId];
    final key = (fileId, file?.thumbnailKey);
    _largeThumbnails.remove(key);
    final totalWatch = Stopwatch()..start();
    var getThumbMs = 0;
    var orientationMs = 0;
    var resizeMs = 0;
    try {
      final getThumbWatch = Stopwatch()..start();
      final response = await _call(
        0x100a,
        generation,
        parameters: [ref.handle],
        maxDataBytes: 2 * 1024 * 1024,
      );
      getThumbMs = getThumbWatch.elapsedMilliseconds;
      // Only GetThumb bytes reach image decoders. Never decode original RAW.
      final bytes = response.data;
      final dimensions = _previewHeader(bytes);
      if (dimensions == null) return null;
      const edge = CameraAdapter.maxThumbnailEdge;
      final orientationWatch = Stopwatch()..start();
      final orientation = await _orientationFor(
        fileId,
        generation,
        embedded: _embeddedOrientation(bytes),
      );
      orientationMs = orientationWatch.elapsedMilliseconds;
      _check(generation);
      final resizeWatch = Stopwatch()..start();
      final result = await _resizePreviewInIsolate(
        bytes,
        dimensions,
        edge,
        orientation,
      );
      resizeMs = resizeWatch.elapsedMilliseconds;
      _check(generation);
      if (result != null &&
          file?.format == CameraFileFormat.raw &&
          math.max(dimensions[0], dimensions[1]) > edge) {
        _largeThumbnails[key] = bytes;
        if (_largeThumbnails.length > 8) {
          _largeThumbnails.remove(_largeThumbnails.keys.first);
        }
      }
      final totalMs = totalWatch.elapsedMilliseconds;
      final slow = totalMs > _thumbnailWarnMs;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: result == null
                ? DiagnosticEvents.thumbnailUnavailable
                : DiagnosticEvents.thumbnailLoaded,
            status: result == null
                ? DiagnosticStatus.error
                : DiagnosticStatus.ok,
            level: result == null
                ? DiagnosticLogLevel.warning
                : slow
                ? DiagnosticLogLevel.warning
                : DiagnosticLogLevel.info,
            context: _diagnostic,
            fields: {
              'file_id': fileId,
              'thumbnail_bytes': result?.lengthInBytes ?? 0,
              'image_width': dimensions[0],
              'image_height': dimensions[1],
              'cached': false,
              'stage': 'adapter',
              'get_thumb_ms': getThumbMs,
              'orientation_ms': orientationMs,
              'resize_ms': resizeMs,
              'total_ms': totalMs,
              'scan_active': scanActive,
              if (slow) ...{'slow': true, 'threshold_ms': _thumbnailWarnMs},
            },
          ),
          verboseOnly: true,
        ),
      );
      return result;
    } on SonyPtpResponseException catch (error, stack) {
      if (error.code == 0x2009) {
        throw CameraFileMissingException(fileId);
      }
      final totalMs = totalWatch.elapsedMilliseconds;
      final slow = totalMs > _thumbnailWarnMs;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {
              'file_id': fileId,
              'stage': 'adapter',
              'get_thumb_ms': getThumbMs,
              'orientation_ms': orientationMs,
              'resize_ms': resizeMs,
              'total_ms': totalMs,
              'scan_active': scanActive,
              if (slow) ...{'slow': true, 'threshold_ms': _thumbnailWarnMs},
            },
            error: DiagnosticError.from(error, stack, stage: 'load_thumbnail'),
          ),
          verboseOnly: true,
        ),
      );
      return null;
    } on FormatException catch (error, stack) {
      final totalMs = totalWatch.elapsedMilliseconds;
      final slow = totalMs > _thumbnailWarnMs;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {
              'file_id': fileId,
              'stage': 'adapter',
              'get_thumb_ms': getThumbMs,
              'orientation_ms': orientationMs,
              'resize_ms': resizeMs,
              'total_ms': totalMs,
              'scan_active': scanActive,
              if (slow) ...{'slow': true, 'threshold_ms': _thumbnailWarnMs},
            },
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'decode_thumbnail_header',
            ),
          ),
          verboseOnly: true,
        ),
      );
      return null;
    }
  }

  Future<Uint8List?> readPreviewRange(
    CameraFile file,
    int offset,
    int length,
  ) => openPreviewRanges(file)(offset, length);

  @override
  bool get previewRequiresPrefixRead =>
      connected &&
      !_operations.contains(_ocGetPartialLargeObject) &&
      _operations.contains(_ocLegacyGetPartialObject);

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) {
    final generation = _generation;
    bool needed() => isNeeded?.call() ?? true;
    final ignoredOffsets = <int>{};
    Future<CameraFile>? verified;
    Uint8List? prefix;
    final legacyPrefix =
        !_operations.contains(_ocGetPartialLargeObject) &&
        _operations.contains(_ocLegacyGetPartialObject) &&
        (file.format == CameraFileFormat.raw ||
            file.format == CameraFileFormat.jpeg);
    var remaining = math.min(
      file.byteLength ~/ 4,
      EmbeddedPreviewReader.maxBytes,
    );
    bool reserve(int length) {
      if (length <= 0 || length > remaining) return false;
      remaining -= length;
      return true;
    }

    Future<Uint8List?> read(int offset, int length) => needed()
        ? _readPreviewRange(
            file,
            offset,
            length,
            generation,
            () => verified ??= describeFile(file.id),
            prefix,
            reserve,
            ignoredOffsets,
            isNeeded: needed,
          )
        : Future.value(null);

    Future<Uint8List?> extendPrefix(Uint8List current, int target) async {
      if (!needed()) return null;
      if (target <= current.length) return current;
      if (target > file.byteLength || target > remaining) return null;
      final block = await read(0, target);
      if (block == null ||
          block.length < current.length ||
          !listEquals(
            current,
            Uint8List.sublistView(block, 0, current.length),
          )) {
        return null;
      }
      return block;
    }

    return (offset, length) => _displayRead(() async {
      if (!needed() ||
          offset < 0 ||
          length <= 0 ||
          length > EmbeddedPreviewReader.chunkSize ||
          offset > file.byteLength - length) {
        return null;
      }
      if (offset > 0 && legacyPrefix) {
        var block = prefix;
        if (block == null) {
          final head = await read(
            0,
            math.min(_orientationHeadBytes, file.byteLength),
          );
          if (head == null) return null;
          block = head;
          prefix = head;
        }
        if (!needed()) return null;
        Uint8List current = block;
        if (file.format == CameraFileFormat.raw) {
          final end = EmbeddedPreviewReader.rawPreviewEnd(current);
          if (end != null &&
              offset <= end - length &&
              (end <= current.length || end <= remaining)) {
            final grown = await extendPrefix(current, end);
            if (grown == null) return null;
            current = grown;
            prefix = grown;
            if (!connected ||
                generation != _generation ||
                _metadata[file.id]?.thumbnailKey != file.thumbnailKey) {
              return null;
            }
            return Uint8List.sublistView(current, offset, offset + length);
          }
        } else {
          var scan = EmbeddedPreviewReader.scanJpegPrefix(current);
          var target = offset + length;
          while (true) {
            final location = scan.locations.isEmpty
                ? null
                : scan.locations.first;
            if (location != null) {
              final previewEnd = location.offset + location.length;
              if (offset >= location.offset && offset < previewEnd) {
                target = math.max(target, previewEnd);
              }
              break;
            }
            final required = scan.requiredBytes;
            if (required == null || required <= current.length) break;
            if (required > file.byteLength) return null;
            var next = math.max(required, current.length * 2);
            next = math.max(next, target);
            next = math.min(next, file.byteLength);
            if (next > remaining) {
              next = math.max(required, target);
              if (next > remaining) return null;
            }
            if (next <= current.length) break;
            final grown = await extendPrefix(current, next);
            if (grown == null) return null;
            current = grown;
            prefix = grown;
            scan = EmbeddedPreviewReader.scanJpegPrefix(current);
          }
          if (target > current.length) {
            final grown = await extendPrefix(current, target);
            if (grown == null) return null;
            current = grown;
            prefix = grown;
          }
          if (!needed()) return null;
          if (offset + length > current.length) return null;
          if (!connected ||
              generation != _generation ||
              _metadata[file.id]?.thumbnailKey != file.thumbnailKey) {
            return null;
          }
          return Uint8List.sublistView(current, offset, offset + length);
        }
      }
      final bytes = await read(offset, length);
      if (!needed()) return null;
      if (offset == 0) prefix = bytes;
      return bytes;
    });
  }

  Future<Uint8List?> _readPreviewRange(
    CameraFile file,
    int offset,
    int length,
    int generation,
    Future<CameraFile> Function() verify,
    Uint8List? prefix,
    bool Function(int) reserve,
    Set<int> ignoredOffsets, {
    required bool Function() isNeeded,
  }) async {
    if (!isNeeded() ||
        !connected ||
        generation != _generation ||
        !_needsOrientation(file) ||
        file.thumbnailKey == null ||
        offset < 0 ||
        length < 1 ||
        length > EmbeddedPreviewReader.maxBytes ||
        length > file.byteLength ~/ 4 ||
        offset > file.byteLength - length) {
      return null;
    }
    final operations = [
      _ocGetPartialLargeObject,
      _ocLegacyGetPartialObject,
      if (file.byteLength <= 0x100000000) 0x101b,
    ].where(_operations.contains).toList();
    if (!operations.any(
      (operation) => offset == 0 || !ignoredOffsets.contains(operation),
    )) {
      return null;
    }
    if (!reserve(length)) return null;
    final totalWatch = Stopwatch()..start();
    var describeMs = 0;
    var rangeMs = 0;
    var method = 'metadata';
    var result = 'miss';
    try {
      final describeWatch = Stopwatch()..start();
      final current = await verify();
      describeMs = describeWatch.elapsedMilliseconds;
      if (!isNeeded()) {
        result = 'cancelled';
        return null;
      }
      _check(generation);
      final ref = _ref(file.id);
      if (_metadata[file.id]?.thumbnailKey != current.thumbnailKey ||
          file.thumbnailKey != current.thumbnailKey ||
          file.byteLength != current.byteLength ||
          file.name != current.name ||
          (file.directory != current.directory &&
              _cachedDirectoryParent(file, ref) == null) ||
          file.format != current.format ||
          file.capturedAt != current.capturedAt) {
        result = 'stale';
        return null;
      }
      final head = _previewHeads[(file.id, file.thumbnailKey)];
      if (offset == 0 && head != null && length == head.length) {
        result = 'hit';
        return head.asUnmodifiableView();
      }
      final handle = ref.handle;
      for (final operation in operations) {
        if (!isNeeded()) {
          result = 'cancelled';
          return null;
        }
        if (!_operations.contains(operation)) continue;
        if (offset > 0 && ignoredOffsets.contains(operation)) continue;
        method = '0x${operation.toRadixString(16)}';
        try {
          final rangeWatch = Stopwatch()..start();
          final response = await _call(
            operation,
            generation,
            parameters: [
              handle,
              offset & 0xffffffff,
              if (operation != 0x101b) offset ~/ 0x100000000,
              length,
            ],
            maxDataBytes: length,
          );
          rangeMs += rangeWatch.elapsedMilliseconds;
          if (!isNeeded()) {
            result = 'cancelled';
            return null;
          }
          if (response.receivedBytes != length ||
              (response.parameters.isNotEmpty &&
                  response.parameters.first != length) ||
              _metadata[file.id]?.thumbnailKey != current.thumbnailKey) {
            result = 'invalid';
            return null;
          }
          if (offset > 0 &&
              prefix != null &&
              prefix.length >= 512 &&
              length >= prefix.length &&
              listEquals(
                prefix,
                Uint8List.sublistView(response.data, 0, prefix.length),
              )) {
            ignoredOffsets.add(operation);
            result = 'repeated_header';
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.previewRange,
                  level: DiagnosticLogLevel.warning,
                  context: _diagnostic,
                  fields: {
                    'file_id': file.id,
                    'offset': offset,
                    'length': length,
                    'method': method,
                    'result': result,
                  },
                ),
                verboseOnly: true,
              ),
            );
            continue;
          }
          result = 'hit';
          return response.data;
        } on SonyPtpResponseException catch (error) {
          if (error.code != 0x2005) rethrow;
          _operations.remove(operation);
        }
      }
    } on SonyPtpResponseException {
      result = 'error';
      return null;
    } on FormatException {
      result = 'error';
      return null;
    } on UnsupportedError {
      result = 'error';
      return null;
    } on ArgumentError {
      result = 'error';
      return null;
    } on StateError {
      result = 'error';
      return null;
    } finally {
      final totalMs = totalWatch.elapsedMilliseconds;
      final slow = totalMs > _previewRangeWarnMs;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.previewRange,
            level: slow || result == 'error'
                ? DiagnosticLogLevel.warning
                : DiagnosticLogLevel.trace,
            context: _diagnostic,
            duration: totalWatch.elapsed,
            fields: {
              'file_id': file.id,
              'offset': offset,
              'length': length,
              'method': method,
              'result': result,
              'describe_ms': describeMs,
              'range_ms': rangeMs,
              'total_ms': totalMs,
              if (slow) ...{'slow': true, 'threshold_ms': _previewRangeWarnMs},
            },
          ),
          verboseOnly: true,
        ),
      );
    }
    return null;
  }

  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) async {
    _requireConnected();
    final generation = _generation;
    final bytes = _largeThumbnails[(file.id, file.thumbnailKey)];
    if (bytes == null || file.format != CameraFileFormat.raw) return null;
    final dimensions = _previewHeader(bytes);
    if (dimensions == null) return null;
    final orientation = await _orientationFor(
      file.id,
      generation,
      embedded: _embeddedOrientation(bytes),
    );
    _check(generation);
    final image = await _resizePreviewInIsolate(
      bytes,
      dimensions,
      2048,
      orientation,
    );
    _check(generation);
    if (image == null) return null;
    // GetThumb alone cannot establish embedded-preview provenance.
    return RawPreview(bytes: image, quality: RawPreviewQuality.thumbnail);
  }

  @override
  PreviewDevice previewDevice(CameraFile file) => (
    model: _profile?.model ?? '',
    firmware: _profile?.firmware ?? '',
    mode: _previewMode,
    format: file.format,
  );

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) {
    final profile = _profile;
    if (!connected ||
        profile == null ||
        !_cameraJpegSupported ||
        !_operations.contains(0x9803) ||
        device.model != profile.model ||
        device.firmware != profile.firmware ||
        device.mode != _previewMode ||
        device.format != CameraFileFormat.jpeg) {
      return const [];
    }
    return const [PreviewMethod.cameraJpeg];
  }

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) => _displayRead(
    () =>
        _requestCameraJpeg(file, method, maxEdge: maxEdge, maxBytes: maxBytes),
  );

  Future<Uint8List?> _requestCameraJpeg(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async {
    if (method != PreviewMethod.cameraJpeg ||
        file.format != CameraFileFormat.jpeg ||
        maxEdge <= 0 ||
        maxBytes < 24 ||
        maxBytes > 0x7ffff000) {
      return null;
    }
    if (!verifiedPreviewMethods(previewDevice(file)).contains(method)) {
      return null;
    }
    try {
      _requireConnected();
      final generation = _generation;
      final ref = _ref(file.id);
      final known = _metadata[file.id];
      if (known != null && !_sameFileVersion(known, file)) return null;
      final current = await describeFile(file.id);
      _check(generation);
      if (!connected || !_sameFileVersion(file, current)) return null;
      final response = await _call(
        0x9803,
        generation,
        parameters: [ref.handle, 0xd8b0],
        maxDataBytes: maxBytes + 4,
      );
      _check(generation);
      final latest = _metadata[file.id];
      if (!connected ||
          latest == null ||
          !_sameFileVersion(latest, current) ||
          !_sameFileVersion(file, current)) {
        return null;
      }
      final data = response.data;
      if (data.length < 28) return null;
      final length = ByteData.sublistView(data).getUint32(0, Endian.little);
      if (length < 24 || length > maxBytes || data.length != length + 4) {
        return null;
      }
      final bytes = Uint8List.sublistView(data, 4);
      final preview = inspectPreview(bytes);
      if (preview == null ||
          preview.format != CameraFileFormat.jpeg ||
          preview.width < 1 ||
          preview.height < 1 ||
          preview.width > 16384 ||
          preview.height > 16384 ||
          preview.width * preview.height > 12 * 1024 * 1024) {
        return null;
      }
      return bytes;
    } on SonyPtpResponseException {
      return null;
    } on FormatException {
      return null;
    } on TimeoutException {
      return null;
    } on StateError {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  bool _sameFileVersion(CameraFile a, CameraFile b) =>
      a.id == b.id &&
      a.thumbnailKey == b.thumbnailKey &&
      a.byteLength == b.byteLength &&
      a.name == b.name &&
      a.directory == b.directory &&
      a.format == b.format &&
      a.capturedAt?.toUtc() == b.capturedAt?.toUtc();

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) {
    late StreamController<TransferProgress> controller;
    _Download? token;
    controller = StreamController<TransferProgress>(
      onListen: () {
        if (!connected || _active != null) {
          controller.addError(StateError('相机未连接或正在传输其他文件'));
          unawaited(controller.close());
          return;
        }
        token = _Download(_generation);
        _active = token;
        unawaited(_download(fileId, destinationPath, token!, controller));
      },
      onCancel: () async {
        final current = token;
        if (current == null || current.finished) return;
        current.cancelled = true;
        if (_generation == current.generation) await close();
        await current.done.future;
      },
    );
    return controller.stream;
  }

  Future<void> _download(
    String id,
    String path,
    _Download token,
    StreamController<TransferProgress> output,
  ) async {
    RandomAccessFile? file;
    var committed = 0;
    var mayRollback = false;
    try {
      final cached = _metadata[id];
      final queued = _expected.remove(id);
      final expected =
          queued ?? _Expected(cached?.thumbnailKey, cached?.byteLength);
      if (queued != null && queued.version == null) {
        throw StateError('无法核实原片版本，请重新加入导入队列');
      }
      final meta = await describeFile(id);
      _checkDownload(token);
      if ((expected.version != null && expected.version != meta.thumbnailKey) ||
          (expected.length != null && expected.length != meta.byteLength)) {
        throw StateError('相机中的源文件已变化，请重新加入导入队列');
      }
      if (!path.endsWith('.part')) throw ArgumentError('原片只能写入临时 .part 文件');
      final destination = File(path);
      final type = await FileSystemEntity.type(path, followLinks: false);
      _checkDownload(token);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw FileSystemException('临时文件不能是符号链接或目录', path);
      }
      file = await destination.open(mode: FileMode.append);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw FileSystemException('临时文件类型已变化', path);
      }
      committed = await file.length();
      _checkDownload(token);
      if (committed > meta.byteLength) {
        throw StateError('临时文件长度超过源文件，请重新创建导入任务');
      }
      var operation = _downloadOperation(meta.byteLength, committed);
      if (operation == 0x1009 &&
          committed != 0 &&
          committed < meta.byteLength) {
        await file.truncate(0);
        committed = 0;
      }
      mayRollback = true;
      final ref = _ref(id);
      var emitted = false;
      while (committed < meta.byteLength) {
        _checkDownload(token);
        await file.setPosition(committed);
        _checkDownload(token);
        final count = operation == 0x1009
            ? meta.byteLength
            : math.min(_chunkBytes, meta.byteLength - committed);
        final params =
            operation == _ocGetPartialLargeObject ||
                operation == _ocLegacyGetPartialObject
            ? [
                ref.handle,
                committed & 0xffffffff,
                committed ~/ 0x100000000,
                count,
              ]
            : operation == 0x101b
            ? [ref.handle, committed, count]
            : [ref.handle];
        final consumer = _PartConsumer(file, token, count);
        final sink = IOSink(consumer);
        // IOSink.done may report an error separately from flush(). Consume it.
        unawaited(
          sink.done.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
        SonyPtpResponseException? unsupported;
        try {
          final response = await _call(
            operation,
            token.generation,
            parameters: params,
            maxDataBytes: count,
            sink: sink,
          );
          await sink.flush();
          _checkDownload(token);
          if (response.receivedBytes != count ||
              consumer.written != count ||
              (operation != 0x1009 &&
                  response.parameters.isNotEmpty &&
                  response.parameters.first != count)) {
            throw const FormatException('原片数据块长度与源文件不符');
          }
        } on SonyPtpResponseException catch (e) {
          if (e.code == 0x2005 && operation != 0x1009) {
            unsupported = e;
          } else {
            rethrow;
          }
        } finally {
          await consumer.settle();
          try {
            await sink.close();
          } catch (_) {
            /* the operation reports the failure */
          }
        }
        _checkDownload(token);
        if (unsupported != null) {
          await file.truncate(committed);
          _operations.remove(operation);
          operation = _downloadOperation(meta.byteLength, committed);
          if (operation == 0x1009 && committed != 0) {
            await file.truncate(0);
            committed = 0;
          }
          continue;
        }
        await file.flush();
        _checkDownload(token);
        committed += count;
        emitted = true;
        output.add(
          TransferProgress(
            bytesTransferred: committed,
            totalBytes: meta.byteLength,
          ),
        );
      }
      if (!emitted) {
        await file.flush();
        _checkDownload(token);
        output.add(
          TransferProgress(
            bytesTransferred: committed,
            totalBytes: meta.byteLength,
          ),
        );
      }
    } catch (error, stack) {
      if (file != null && mayRollback) {
        try {
          await file.truncate(committed);
          await file.flush();
        } catch (_) {
          /* preserve primary failure */
        }
      }
      if (!token.cancelled && !output.isClosed) output.addError(error, stack);
    } finally {
      if (file != null) {
        try {
          await file.close();
        } catch (_) {}
      }
      token.finished = true;
      if (identical(_active, token)) _active = null;
      token.done.complete();
      unawaited(output.close());
    }
  }

  int _downloadOperation(int total, int offset) {
    if (_operations.contains(_ocGetPartialLargeObject)) {
      return _ocGetPartialLargeObject;
    }
    if (_operations.contains(_ocLegacyGetPartialObject)) {
      return _ocLegacyGetPartialObject;
    }
    if (_operations.contains(0x101b) &&
        total <= 0x100000000 &&
        offset <= 0xffffffff) {
      return 0x101b;
    }
    // PTP/IP packet length is a 32-bit field. GetObject may return the whole
    // file as a single EndData packet (header + transaction ID + payload).
    if (_operations.contains(0x1009) && total <= 0xffffffff - 12) {
      return 0x1009;
    }
    throw UnsupportedError('相机不支持此文件大小的原片传输或 64 位续传');
  }

  Future<PtpResponse> _call(
    int operation,
    int generation, {
    List<int> parameters = const [],
    int maxDataBytes = 1024 * 1024,
    IOSink? sink,
    int? transactionId,
  }) async {
    _check(generation);
    final stopwatch = Stopwatch()..start();
    final operationCode = '0x${operation.toRadixString(16)}';
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.ptpCommandStarted,
          context: _diagnostic,
          fields: {
            'operation': operationCode,
            'parameters_count': parameters.length,
            'data_limit': maxDataBytes,
            'sink': sink != null,
            'transaction_id': transactionId ?? -1,
          },
        ),
        verboseOnly: true,
      ),
    );
    late final PtpResponse response;
    try {
      response = await _transport.command(
        operation,
        parameters: parameters,
        maxDataBytes: maxDataBytes,
        sink: sink,
        transactionId: transactionId,
      );
    } catch (error, stack) {
      final elapsedMs = stopwatch.elapsedMilliseconds;
      final slow = elapsedMs > _ptpCommandWarnMs;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.ptpCommandFailed,
            status: error is TimeoutException
                ? DiagnosticStatus.timeout
                : DiagnosticStatus.error,
            level: slow ? DiagnosticLogLevel.error : DiagnosticLogLevel.warning,
            context: _diagnostic,
            duration: stopwatch.elapsed,
            fields: {
              'operation': operationCode,
              'elapsed_ms': elapsedMs,
              'scan_active': _metadataScanActive,
              if (slow) ...{'slow': true, 'threshold_ms': _ptpCommandWarnMs},
            },
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'ptp_command',
              retryable: error is TimeoutException,
            ),
          ),
          verboseOnly: true,
        ),
      );
      rethrow;
    }
    _check(generation);
    final elapsedMs = stopwatch.elapsedMilliseconds;
    final queueWaitMs = response.queueWait.inMilliseconds;
    final queueSlow = queueWaitMs > _ptpQueueWarnMs;
    final commandSlow = elapsedMs > _ptpCommandWarnMs;
    final slow = queueSlow || commandSlow;
    assert(
      devLog(
        () => DiagnosticEvent(
          event: response.code == _ok
              ? DiagnosticEvents.ptpCommandCompleted
              : DiagnosticEvents.ptpCommandFailed,
          status: response.code == _ok
              ? DiagnosticStatus.ok
              : DiagnosticStatus.error,
          level: response.code == _ok
              ? slow
                    ? DiagnosticLogLevel.warning
                    : DiagnosticLogLevel.trace
              : DiagnosticLogLevel.warning,
          context: _diagnostic,
          duration: stopwatch.elapsed,
          fields: {
            'operation': operationCode,
            'status_code': response.code,
            'received_bytes': response.receivedBytes,
            'queue_wait_ms': queueWaitMs,
            'command_ms': response.commandDuration.inMilliseconds,
            'elapsed_ms': elapsedMs,
            'scan_active': _metadataScanActive,
            if (slow) ...{
              'slow': true,
              'threshold_ms': queueSlow ? _ptpQueueWarnMs : _ptpCommandWarnMs,
            },
          },
        ),
        verboseOnly: true,
      ),
    );
    if (response.code != _ok) {
      throw SonyPtpResponseException(operation, response.code);
    }
    if (response.receivedBytes > maxDataBytes ||
        (sink == null &&
            (response.data.length > maxDataBytes ||
                response.receivedBytes != response.data.length))) {
      throw const FormatException('PTP response exceeds bounded data length');
    }
    return response;
  }

  _ObjectRef _ref(String id) {
    if (!RegExp(r'^[0-9a-fA-F]{8}:[0-9a-fA-F]{8}$').hasMatch(id)) {
      throw ArgumentError('Invalid camera file ID');
    }
    final parts = id.split(':');
    final storage = int.parse(parts[0], radix: 16);
    final handle = int.parse(parts[1], radix: 16);
    if (!_storages.containsKey(storage) ||
        handle == 0 ||
        handle == 0xffffffff) {
      throw StateError('文件不属于当前存储卡');
    }
    return _ObjectRef(storage, handle);
  }

  void _requireConnected() {
    if (!connected) throw StateError('相机未连接');
  }

  void _check(int generation) {
    if (_generation != generation) throw StateError('相机连接已取消或更换');
  }

  void _checkDownload(_Download token) {
    _check(token.generation);
    if (token.cancelled) throw StateError('原片传输已取消');
  }

  @override
  Future<void> close() async {
    final diagnostic = _diagnostic;
    ++_generation;
    _ready = false;
    _lossHandler = null;
    _transport.setLossHandler(null);
    _orientations.clear();
    _orientationKeys.clear();
    _previewHeads.clear();
    _largeThumbnails.clear();
    _previewMode = 'unknown';
    _cameraJpegSupported = false;
    _handles = null;
    _active?.cancelled = true;
    try {
      await _transport.close();
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionClosed,
            context: diagnostic,
          ),
        ),
      );
    } catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionCloseFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            error: DiagnosticError.from(error, stack, stage: 'adapter_close'),
          ),
        ),
      );
      rethrow;
    }
  }
}

class SonyPtpResponseException implements Exception {
  SonyPtpResponseException(this.operation, this.code);
  final int operation;
  final int code;
  @override
  String toString() =>
      '相机拒绝操作 0x${operation.toRadixString(16)}（PTP 0x${code.toRadixString(16)}）';
}

class _Expected {
  _Expected(this.version, this.length);
  final String? version;
  final int? length;
}

class _Storage {
  _Storage(this.fingerprint);
  final List<int> fingerprint;
}

class _ObjectRef {
  _ObjectRef(this.storage, this.handle);
  final int storage;
  final int handle;
  String get id => '${_hex(storage)}:${_hex(handle)}';
}

class _ObjectMeta {
  _ObjectMeta(this.file, this.association);
  final CameraFile file;
  final bool association;
}

class _DirectoryEntry {
  _DirectoryEntry(this.name, this.parent);
  final String name;
  final int parent;
}

class _ObjectInfo {
  _ObjectInfo({
    required this.rawBytes,
    required this.storage,
    required this.format,
    required this.size,
    required this.thumbnailCompressedSize,
    required this.thumbnailWidth,
    required this.thumbnailHeight,
    required this.imageWidth,
    required this.imageHeight,
    required this.bitDepth,
    required this.parent,
    required this.association,
    required this.name,
    required this.captured,
  });

  final Uint8List rawBytes;
  final int storage;
  final int format;
  final int size;
  final int thumbnailCompressedSize;
  final int thumbnailWidth;
  final int thumbnailHeight;
  final int imageWidth;
  final int imageHeight;
  final int bitDepth;
  final int parent;
  final int association;
  final String name;
  final String captured;

  bool get isAssociation => format == 0x3001 || association != 0;
}

class _Download {
  _Download(this.generation);
  final int generation;
  bool cancelled = false;
  bool finished = false;
  final done = Completer<void>();
}

/// One bounded data block written through a single already-open file handle.
/// No reopening by path between blocks, and cancellation is checked before
/// each write. In-flight disk writes finish before rollback truncates the file.
class _PartConsumer implements StreamConsumer<List<int>> {
  _PartConsumer(this.file, this.token, this.limit);
  final RandomAccessFile file;
  final _Download token;
  final int limit;
  int written = 0;
  Future<void>? _pending;
  @override
  Future<void> addStream(Stream<List<int>> stream) {
    final work = _write(stream);
    _pending = work;
    return work;
  }

  Future<void> _write(Stream<List<int>> stream) async {
    await for (final bytes in stream) {
      if (token.cancelled) throw StateError('传输已取消');
      if (bytes.length > limit - written) {
        throw const FormatException('Data block overflow');
      }
      await file.writeFrom(bytes);
      written += bytes.length;
    }
  }

  Future<void> settle() async {
    try {
      await _pending;
    } catch (_) {}
    // IOSink completes its flush binding after addStream's completion callback.
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> close() async {}
}

class _DeviceInfo {
  _DeviceInfo(
    this.operations,
    this.manufacturer,
    this.model,
    this.firmware,
    this.serial,
  );
  final List<int> operations;
  final String manufacturer, model, firmware, serial;
  factory _DeviceInfo.parse(Uint8List bytes) {
    final r = PtpReader(bytes);
    r.uint16();
    r.uint32();
    r.uint16();
    r.ptpString();
    r.uint16();
    final operations = r.arrays16();
    r.arrays16();
    r.arrays16();
    r.arrays16();
    r.arrays16();
    final result = _DeviceInfo(
      operations,
      r.ptpString().trim(),
      r.ptpString().trim(),
      r.ptpString(),
      r.ptpString().trim(),
    );
    if (r.remaining != 0) throw const FormatException('Invalid DeviceInfo');
    return result;
  }
}

bool _isLan(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254);
}

bool _validSerial(_DeviceInfo info) {
  final serial = info.serial;
  final invalid = {
    'unknown',
    'none',
    'null',
    'n/a',
    'serialnumber',
    '1234567890',
  };
  return info.model.isNotEmpty &&
      serial.length >= 4 &&
      serial.length <= 128 &&
      !invalid.contains(serial.toLowerCase()) &&
      !RegExp(r'^(.)\1+$').hasMatch(serial);
}

String? _identity(_DeviceInfo info, CameraProfile profile) {
  if (_validSerial(info)) {
    return 'sony:${_hash([
      utf8.encode(jsonEncode(['serial', info.model, info.serial])),
    ])}';
  }
  final udn = _udn(profile);
  if (udn != null) {
    return 'sony:${_hash([
      utf8.encode(jsonEncode(['udn', udn, info.model])),
    ])}';
  }
  return null;
}

String? _udn(CameraProfile profile) {
  final udn = (profile.connectionConfiguration['udn'] ?? profile.id)
      .toLowerCase();
  if (RegExp(
        r'^uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        caseSensitive: false,
      ).hasMatch(udn) &&
      !udn.endsWith('00000000-0000-0000-0000-000000000000')) {
    return udn;
  }
  return null;
}

String _hash(List<List<int>> parts) =>
    sha256.convert(parts.expand((b) => b).toList()).toString();
String _hex(int value) => value.toRadixString(16).padLeft(8, '0');
bool _validDirectoryName(String name) {
  final trimmed = name.trim();
  return trimmed.isNotEmpty &&
      trimmed != '.' &&
      trimmed != '..' &&
      !trimmed.contains(RegExp(r'[/\\\x00]'));
}

String _nonce() => List.generate(
  16,
  (_) => math.Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
DateTime? _date(String value) {
  final match = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z)?$')
      .firstMatch(value);
  if (match == null) return null;
  final n = List.generate(6, (i) => int.parse(match.group(i + 1)!));
  if (n[1] < 1 ||
      n[1] > 12 ||
      n[2] < 1 ||
      n[2] > 31 ||
      n[3] > 23 ||
      n[4] > 59 ||
      n[5] > 59) {
    return null;
  }
  return match.group(7) == null
      ? DateTime(n[0], n[1], n[2], n[3], n[4], n[5])
      : DateTime.utc(n[0], n[1], n[2], n[3], n[4], n[5]);
}

/// Header-only checks precede image-package parsing or allocation. Only JPEG
/// and PNG previews are accepted; TIFF/ARW/RAW and animation are never decoded.
List<int>? _previewHeader(Uint8List bytes) {
  if (bytes.length > 2 * 1024 * 1024) return null;
  int width = 0, height = 0;
  if (bytes.length >= 24 &&
      bytes[0] == 137 &&
      bytes[1] == 80 &&
      bytes[2] == 78 &&
      bytes[3] == 71 &&
      bytes[12] == 73 &&
      bytes[13] == 72 &&
      bytes[14] == 68 &&
      bytes[15] == 82) {
    final view = ByteData.sublistView(bytes);
    width = view.getUint32(16);
    height = view.getUint32(20);
  } else if (bytes.length >= 4 && bytes[0] == 0xff && bytes[1] == 0xd8) {
    var pos = 2;
    while (pos + 4 <= bytes.length) {
      if (bytes[pos++] != 0xff) return null;
      while (pos < bytes.length && bytes[pos] == 0xff) {
        pos++;
      }
      if (pos + 3 > bytes.length) return null;
      final marker = bytes[pos++];
      if (marker == 0xda || marker == 0xd9) break;
      final length = bytes[pos] * 256 + bytes[pos + 1];
      if (length < 2 || pos + length > bytes.length) return null;
      if ({0xc0, 0xc1, 0xc2}.contains(marker)) {
        if (length < 8) return null;
        height = bytes[pos + 3] * 256 + bytes[pos + 4];
        width = bytes[pos + 5] * 256 + bytes[pos + 6];
        break;
      }
      pos += length;
    }
  }
  if (width < 1 ||
      height < 1 ||
      width > 8192 ||
      height > 8192 ||
      width * height > 8 * 1024 * 1024) {
    return null;
  }
  return [width, height];
}

Future<Uint8List?> _resizePreviewInIsolate(
  Uint8List bytes,
  List<int> dimensions,
  int maxEdge,
  int orientation,
) {
  return Isolate.run(
    () => _resizePreview(bytes, dimensions, maxEdge, orientation),
  );
}

Uint8List? _resizePreview(
  Uint8List bytes,
  List<int> dimensions,
  int maxEdge,
  int orientation,
) {
  try {
    const maxPixels = 8 * 1024 * 1024;
    img.Image? decoded;
    if (bytes[0] == 0xff) {
      final edge = math.max(dimensions[0], dimensions[1]);
      var scale = 1;
      while (scale < 8 && edge ~/ (scale * 2) >= maxEdge) {
        scale *= 2;
      }
      decoded = img.JpegDecoder(
        maxPixels: maxPixels,
        scale: scale,
      ).decode(bytes);
      // The image decoder already bakes any EXIF orientation carried by the
      // thumbnail. Sony's GetThumb carries none, so fall back to the
      // orientation read once from the original during the page scan.
      final embedded = orientation > 1 ? readExifOrientation(bytes) : 1;
      if (decoded != null &&
          embedded == 1 &&
          orientation > 1 &&
          orientation <= 8) {
        decoded.exif.imageIfd.orientation = orientation;
        decoded = img.bakeOrientation(decoded);
      }
    } else {
      final png = splitPngOrientation(bytes);
      final decoder = img.PngDecoder(maxPixels: maxPixels);
      if (decoder.startDecode(png.bytes) == null || decoder.numFrames() != 1) {
        return null;
      }
      decoded = decoder.decodeFrame(0);
      final effective = png.orientation != 1 ? png.orientation : orientation;
      if (decoded != null && effective > 1 && effective <= 8) {
        decoded.exif.imageIfd.orientation = effective;
        decoded = img.bakeOrientation(decoded);
      }
    }
    if (decoded == null) return null;
    if (decoded.width > maxEdge || decoded.height > maxEdge) {
      decoded = img.copyResize(
        decoded,
        width: decoded.width >= decoded.height ? maxEdge : null,
        height: decoded.height > decoded.width ? maxEdge : null,
      );
    }
    return img.encodeJpg(decoded, quality: 85);
  } catch (_) {
    return null;
  }
}
