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
import '../../domain/ports/camera_session.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../png_orientation.dart';
import '../exif_orientation.dart';
import '../protocol/ptp_codec.dart';
import '../protocol/ptp_ip_transport.dart';
import '../dev_log.dart';

const _ok = 0x2001;
const _chunkBytes = 1024 * 1024;
// Sony's contents-transfer (Smartphone Connect) download is a vendor opcode
// that differs from the standard PTP GetPartialObject. Creators' App and the
// ZV-E10 use SDIO_GetPartialLargeObject (0x9219); older Imaging Edge Mobile
// builds advertised the same role as 0x9211. Support both, preferring the
// opcode the camera actually reports.
const _ocGetPartialLargeObject = 0x9219;
const _ocLegacyGetPartialObject = 0x9211;

/// Header bytes fetched per original while prefetching EXIF orientation.
/// Sony writes orientation near the front (IFD0), so a small batch read is
/// enough and avoids pulling a second copy of the full image.
const _orientationHeadBytes = 8 * 1024;
const _pcRemote =
    '相机没有提供存储卡内容传输。请关闭 PC Remote（电脑遥控），在相机上使用 Smartphone Connect（智能手机连接）后重试。';
const _noStorage = '相机已连接，但没有开放存储卡内容。请确认相机已插入存储卡，并处于“发送到智能手机”连接状态后重试。';

/// Read-only Sony contents/PTP adapter. No capture, delete, device-log or
/// short-video/transcoding operations are sent. Original destinations must be
/// caller-owned .part files; final rename/hash verification belongs to the queue.
class SonyPtpCameraAdapter implements CameraSession, RawPreviewSource {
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

  int get pageSize {
    final value = _pageSize();
    if (value < 1 || value > 200) {
      throw StateError('图库分页大小超出允许范围');
    }
    return value;
  }

  CameraProfile? _profile;
  String? _cacheNamespace;
  bool _ready = false;
  bool _connecting = false;
  int _generation = 0;
  String _epoch = '';
  int _snapshot = 0;
  final Set<int> _operations = {};
  final Map<int, _Storage> _storages = {};
  final Map<String, CameraFile> _metadata = {};

  /// EXIF orientation per file id, prefetched once per gallery page so every
  /// thumbnail reuses it instead of re-reading the original.
  final Map<String, int> _orientations = {};
  // Keep up to eight large GetThumb responses (2 MiB each) for detail views.
  // The gallery only retains a downscaled copy. Never request the image twice.
  final _largeThumbnails = <(String, String?), Uint8List>{};
  final Map<String, _Expected> _expected = {};
  List<_ObjectRef>? _handles;
  _Download? _active;

  @override
  bool get connected => _ready && _transport.connected;
  @override
  CameraProfile? get profile => _profile;

  /// Null means identity could not be verified; never reuse a persistent cache.
  @override
  String? get cacheNamespace => _cacheNamespace;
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
    _storages.clear();
    _metadata.clear();
    _orientations.clear();
    _largeThumbnails.clear();
    _operations.clear();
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
            fields: {'operations_count': _operations.length},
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
      final identity = _identity(info, profile);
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
      var refs = <_ObjectRef>[];
      for (final id in _storages.keys.toList()) {
        final r = PtpReader(
          (await _call(0x1007, generation, parameters: [id, 0, 0])).data,
          maxArrayElements: 200000,
        );
        checkScan();
        final handles = r.arrays32();
        if (r.remaining != 0 || handles.toSet().length != handles.length) {
          throw const FormatException('Invalid object handle list');
        }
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
    final orientedRefs = <_ObjectRef>[];
    final orientedFiles = <CameraFile>[];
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
        if (_needsOrientation(meta.file)) {
          orientedRefs.add(ref);
          orientedFiles.add(meta.file);
        }
      }
    }
    // One prefetch pass per returned page. Orientation is cached per handle,
    // so later pages, thumbnail retries and detail views never re-read the
    // original just to know which way it was shot.
    await _prefetchOrientations(orientedRefs, orientedFiles, generation);
    checkScan();
    return CameraPage(
      items: items,
      nextCursor: index < refs.length ? '$_epoch:$snapshot:$index' : null,
    );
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
    if (size == 0xffffffff) {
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
    final revision = _hash([
      utf8.encode(_profile!.id),
      _storages[storage]!.fingerprint,
      bytes,
      ptpPackUint64(size),
    ]);
    final dot = name.lastIndexOf('.');
    final file = CameraFile(
      id: ref.id,
      name: name,
      extension: dot < 0 ? '' : name.substring(dot + 1).toUpperCase(),
      format: CameraFileFormat.fromFileName(name),
      byteLength: size,
      capturedAt: _date(captured),
      thumbnailKey: 'ptp-v1:$revision',
      directory: '${_profile!.id}/${_hex(storage)}/${_hex(parent)}',
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.metadataFileLoaded,
          context: _diagnostic,
          fields: {
            'file_id': ref.id,
            'file_format': file.format.name,
            'image_width': imageW,
            'image_height': imageH,
            'thumbnail_width': thumbW,
            'thumbnail_height': thumbH,
            'thumbnail_bytes': thumbCompressedSize,
            'bit_depth': imageBitDepth,
          },
        ),
        verboseOnly: true,
      ),
    );
    return _ObjectMeta(file, format == 0x3001 || association != 0);
  }

  bool _needsOrientation(CameraFile file) =>
      file.format == CameraFileFormat.raw ||
      file.format == CameraFileFormat.jpeg;

  /// Reads orientation for one page of originals in a single sequential pass
  /// and caches it per file. Best-effort: a header that cannot be read or
  /// parsed falls back to 1 (normal) instead of failing the whole page.
  Future<void> _prefetchOrientations(
    List<_ObjectRef> refs,
    List<CameraFile> files,
    int generation,
  ) async {
    // RAW/JPG pairs share a base name and orientation; read each pair once.
    final byBaseName = <String, int>{};
    final stopwatch = Stopwatch()..start();
    var resolved = 0;
    var failed = 0;
    for (var i = 0; i < refs.length; i++) {
      final id = files[i].id;
      if (_orientations.containsKey(id)) continue;
      final key = _orientationKey(files[i]);
      final shared = byBaseName[key];
      if (shared != null) {
        _orientations[id] = shared;
        resolved++;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.metadataOrientationResolved,
              context: _diagnostic,
              fields: {
                'file_id': id,
                'file_format': files[i].format.name,
                'orientation': shared,
                'source': 'raw_jpeg_pair',
              },
            ),
            verboseOnly: true,
          ),
        );
        continue;
      }
      var orientation = 1;
      try {
        final head = await _readOriginalHead(
          refs[i].handle,
          _orientationHeadBytes,
          generation,
        );
        if (head != null) orientation = readExifOrientation(head);
      } on SonyPtpResponseException catch (error, stack) {
        orientation = 1;
        failed++;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.metadataOrientationFailed,
              status: DiagnosticStatus.error,
              level: DiagnosticLogLevel.warning,
              context: _diagnostic,
              fields: {'file_id': id, 'file_format': files[i].format.name},
              error: DiagnosticError.from(
                error,
                stack,
                stage: 'orientation_prefetch',
              ),
            ),
            verboseOnly: true,
          ),
        );
      } on FormatException catch (error, stack) {
        orientation = 1;
        failed++;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.metadataOrientationFailed,
              status: DiagnosticStatus.error,
              level: DiagnosticLogLevel.warning,
              context: _diagnostic,
              fields: {'file_id': id, 'file_format': files[i].format.name},
              error: DiagnosticError.from(
                error,
                stack,
                stage: 'orientation_prefetch',
              ),
            ),
            verboseOnly: true,
          ),
        );
      }
      _check(generation);
      resolved++;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.metadataOrientationResolved,
            context: _diagnostic,
            fields: {
              'file_id': id,
              'file_format': files[i].format.name,
              'orientation': orientation,
            },
          ),
          verboseOnly: true,
        ),
      );
      byBaseName[key] = orientation;
      _orientations[id] = orientation;
    }
    if (resolved > 0 || failed > 0) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.metadataOrientationBatch,
            status: failed == 0 ? DiagnosticStatus.ok : DiagnosticStatus.error,
            level: failed == 0
                ? DiagnosticLogLevel.info
                : DiagnosticLogLevel.warning,
            context: _diagnostic,
            duration: stopwatch.elapsed,
            fields: {
              'count': refs.length,
              'resolved': resolved,
              'failed_count': failed,
            },
          ),
        ),
      );
    }
  }

  String _orientationKey(CameraFile file) {
    final name = file.name;
    final dot = name.lastIndexOf('.');
    final base = (dot < 0 ? name : name.substring(0, dot)).toLowerCase();
    return '${file.directory ?? ''}|$base';
  }

  /// Reads the first [length] bytes of an original file. Uses the same
  /// contents-transfer opcodes as download so a camera that only exposes the
  /// Sony partial read still works; returns null when neither is supported.
  Future<Uint8List?> _readOriginalHead(
    int handle,
    int length,
    int generation,
  ) async {
    if (_operations.contains(_ocLegacyGetPartialObject)) {
      return (await _call(
        _ocLegacyGetPartialObject,
        generation,
        parameters: [handle, 0, 0, length],
        maxDataBytes: length,
      )).data;
    }
    if (_operations.contains(0x101b)) {
      return (await _call(
        0x101b,
        generation,
        parameters: [handle, 0, length],
        maxDataBytes: length,
      )).data;
    }
    return null;
  }

  Future<void> _refreshStorage(int id, int generation) async {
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
    _storages[id] = _Storage(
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
  Future<Uint8List?> loadThumbnail(String fileId) async {
    _requireConnected();
    final generation = _generation;
    final ref = _ref(fileId);
    if (!_operations.contains(0x100a)) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailUnavailable,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {'file_id': fileId, 'reason': 'unsupported'},
          ),
        ),
      );
      return null;
    }
    final file = _metadata[fileId];
    final key = (fileId, file?.thumbnailKey);
    _largeThumbnails.remove(key);
    try {
      final response = await _call(
        0x100a,
        generation,
        parameters: [ref.handle],
        maxDataBytes: 2 * 1024 * 1024,
      );
      // Only GetThumb bytes reach image decoders. Never decode original RAW.
      final bytes = response.data;
      final dimensions = _previewHeader(bytes);
      if (dimensions == null) return null;
      const edge = CameraAdapter.maxThumbnailEdge;
      final orientation = _orientations[fileId] ?? 1;
      final result = await _resizePreviewInIsolate(
        bytes,
        dimensions,
        edge,
        orientation,
      );
      _check(generation);
      if (result != null &&
          file?.format == CameraFileFormat.raw &&
          math.max(dimensions[0], dimensions[1]) > edge) {
        _largeThumbnails[key] = bytes;
        if (_largeThumbnails.length > 8) {
          _largeThumbnails.remove(_largeThumbnails.keys.first);
        }
      }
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
                : DiagnosticLogLevel.info,
            context: _diagnostic,
            fields: {
              'file_id': fileId,
              'thumbnail_bytes': result?.lengthInBytes ?? 0,
              'image_width': dimensions[0],
              'image_height': dimensions[1],
              'cached': false,
            },
          ),
          verboseOnly: true,
        ),
      );
      return result;
    } on SonyPtpResponseException catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {'file_id': fileId},
            error: DiagnosticError.from(error, stack, stage: 'load_thumbnail'),
          ),
          verboseOnly: true,
        ),
      );
      return null;
    } on FormatException catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: _diagnostic,
            fields: {'file_id': fileId},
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

  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) async {
    _requireConnected();
    final generation = _generation;
    final bytes = _largeThumbnails[(file.id, file.thumbnailKey)];
    if (bytes == null || file.format != CameraFileFormat.raw) return null;
    final dimensions = _previewHeader(bytes);
    if (dimensions == null) return null;
    final orientation = _orientations[file.id] ?? 1;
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
      final expected =
          _expected[id] ?? _Expected(cached?.thumbnailKey, cached?.byteLength);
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
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.ptpCommandFailed,
            status: error is TimeoutException
                ? DiagnosticStatus.timeout
                : DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: _diagnostic,
            duration: stopwatch.elapsed,
            fields: {'operation': operationCode},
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
              ? DiagnosticLogLevel.trace
              : DiagnosticLogLevel.warning,
          context: _diagnostic,
          duration: stopwatch.elapsed,
          fields: {
            'operation': operationCode,
            'status_code': response.code,
            'received_bytes': response.receivedBytes,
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
    _orientations.clear();
    _largeThumbnails.clear();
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

String? _identity(_DeviceInfo info, CameraProfile profile) {
  final serial = info.serial;
  final invalid = {
    'unknown',
    'none',
    'null',
    'n/a',
    'serialnumber',
    '1234567890',
  };
  if (info.model.isNotEmpty &&
      serial.length >= 4 &&
      serial.length <= 128 &&
      !invalid.contains(serial.toLowerCase()) &&
      !RegExp(r'^(.)\1+$').hasMatch(serial)) {
    return 'sony:${_hash([
      utf8.encode(jsonEncode(['serial', info.model, serial])),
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
