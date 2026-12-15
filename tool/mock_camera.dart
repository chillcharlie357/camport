import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:camport/data/protocol/ptp_codec.dart';
import 'package:image/image.dart' as img;

const _card = 0x10001;
const _jpeg = 0x3801;
final _u16 = ptpPackUint16;
final _u32 = ptpPackUint32;
final _u64 = ptpPackUint64;
final _str = ptpPackString;

List<int> _frame(int type, List<int> body) => [
  ..._u32(body.length + 8),
  ..._u32(type),
  ...body,
];

class _Photo {
  _Photo(this.bytes) {
    final image = img.decodeJpg(bytes)!;
    width = image.width;
    height = image.height;
    final small = img.copyResize(
      image,
      width: width >= height ? 320 : null,
      height: height > width ? 320 : null,
    );
    thumb = img.encodeJpg(small);
    tw = small.width;
    th = small.height;
  }
  final Uint8List bytes;
  late final Uint8List thumb;
  late final int width, height, tw, th;

  List<int> info(int handle, int count, DateTime today) {
    final day = DateTime.utc(
      today.year,
      today.month,
      today.day - (count - handle) ~/ 24,
    );
    final date = day.toIso8601String().substring(0, 10).replaceAll('-', '');
    final time =
        '${date}T${(23 - (count - handle) % 24).toString().padLeft(2, '0')}0000';
    return [
      ..._u32(_card),
      ..._u16(_jpeg),
      ..._u16(0),
      ..._u32(bytes.length),
      ..._u16(_jpeg),
      ..._u32(thumb.length),
      ..._u32(tw),
      ..._u32(th),
      ..._u32(width),
      ..._u32(height),
      ..._u32(24),
      ..._u32(0),
      ..._u16(0),
      ..._u32(0),
      ..._u32(0),
      ..._str('DSC${handle.toString().padLeft(5, '0')}.JPG'),
      ..._str(time),
      ..._str(time),
      ..._str(''),
    ];
  }
}

/// Read-only PTP/IP fixture. Only the six checked-in JPEGs are served.
class MockCamera {
  MockCamera._(
    this._server,
    this._photos,
    this.count,
    this.delay,
    this.partial,
    this.model,
    this.serial,
  ) {
    _server.listen(_accept);
  }
  final ServerSocket _server;
  final List<_Photo> _photos;
  final int count;
  final _today = DateTime.now();
  final Duration delay;
  final bool partial;
  final String model;
  final String serial;
  final requests = <int, int>{};
  final _clients = <Socket>{};
  int get port => _server.port;

  static Future<MockCamera> start({
    String host = '127.0.0.1',
    int port = 0,
    int count = 72,
    Duration delay = Duration.zero,
    bool partial = true,
    String model = 'ZV-E10 Mock',
    String serial = 'CAMPORTMOCK01',
  }) async {
    if (count < 0 ||
        count > 99999 ||
        delay.isNegative ||
        model.isEmpty ||
        serial.isEmpty) {
      throw ArgumentError('Invalid count or delay');
    }
    final photos = [
      for (final name in [
        'coast',
        'dunes',
        'forest',
        'lake',
        'mountain',
        'road',
      ])
        _Photo(
          await File('docs/design/sony-transfer/assets/$name.jpg')
              .readAsBytes(),
        ),
    ];
    return MockCamera._(
      await ServerSocket.bind(InternetAddress(host), port),
      photos,
      count,
      delay,
      partial,
      model,
      serial,
    );
  }

  Future<void> close() async {
    for (final socket in _clients.toList()) {
      socket.destroy();
    }
    await _server.close();
  }

  Future<void> _accept(Socket socket) async {
    _clients.add(socket);

    final pending = <int>[];
    var contents = false;
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
      await for (final chunk in socket) {
        pending.addAll(chunk);
        while (pending.length >= 8) {
          final size = PtpReader(Uint8List.fromList(pending.take(4).toList()))
              .uint32();
          if (size < 8 || size > 4096) return;
          if (pending.length < size) break;
          final reader = PtpReader(
            Uint8List.fromList(pending.sublist(4, size)),
          );
          pending.removeRange(0, size);
          switch (reader.uint32()) {
            case 1:
              socket.add(
                _frame(2, [
                  ..._u32(1),
                  ...List.filled(16, 42),
                  ...'CamPort Mock'.codeUnits.expand(_u16),
                  0,
                  0,
                  ..._u32(0x10000),
                ]),
              );
            case 3:
              socket.add(_frame(4, []));
            case 13:
              socket.add(_frame(14, []));
            case 6:
              reader.uint32(); // Data phase
              final op = reader.uint16();
              final tid = reader.uint32();
              final args = [for (; reader.remaining > 0;) reader.uint32()];
              requests.update(op, (n) => n + 1, ifAbsent: () => 1);
              if (delay != Duration.zero) await Future<void>.delayed(delay);
              if (op == 0x9212) contents = true;
              if (op == 0x1003) contents = false;
              _respond(socket, op, tid, args, contents);
            default:
              return;
          }
          await socket.flush();
        }
      }
    } on IOException {
      // Client disconnected mid-transfer.
    } on FormatException {
      // Truncated request. Drop only this connection.
    } finally {
      _clients.remove(socket);
      socket.destroy();
    }
  }

  void _respond(Socket socket, int op, int tid, List<int> args, bool contents) {
    void reply(int code, [List<int> params = const []]) => socket.add(
      _frame(7, [..._u16(code), ..._u32(tid), ...params.expand(_u32)]),
    );
    final ops = [
      0x1001,
      0x1002,
      0x1003,
      0x1004,
      0x1005,
      0x1007,
      0x1008,
      0x1009,
      0x100a,
      if (partial) 0x101b,
      0x9210,
      0x9201,
      0x9202,
      0x9212,
    ];
    if (!ops.contains(op)) return reply(0x2005);
    final List<int> data;
    switch (op) {
      case 0x1001:
        data = [
          ..._u16(100),
          ..._u32(6),
          ..._u16(100),
          ..._str('Sony'),
          ..._u16(0),
          ..._u32(ops.length),
          ...ops.expand(_u16),
          ...List.filled(16, 0),
          ..._str('Sony Corporation'),
          ..._str(model),
          ..._str('1.00'),
          ..._str(serial),
        ];
      case 0x9202:
        data = [..._u16(300), ..._u32(0), ..._u32(0)];
      case 0x1004:
        // Exercise Sony contents negotiation before exposing the card.
        data = contents ? [..._u32(1), ..._u32(_card)] : _u32(0);
      case 0x1005:
        data = [
          ..._u16(3),
          ..._u16(2),
          ..._u16(1),
          ..._u64(64000000000),
          ..._u64(32000000000),
          ..._u32(100),
          ..._str('SD Card'),
          ..._str(
            'CAFE-${_today.toIso8601String().substring(0, 10).replaceAll('-', '')}${count.toRadixString(16)}',
          ),
        ];
      case 0x1007:
        data = [..._u32(count), for (var i = 1; i <= count; i++) ..._u32(i)];
      case 0x1008 || 0x1009 || 0x100a || 0x101b:
        if (args.isEmpty || args.first < 1 || args.first > count) {
          return reply(0x2009);
        }
        final handle = args.first;
        final photo = _photos[(handle - 1) % _photos.length];
        if (op == 0x101b) {
          if (args.length != 3 || args[1] > photo.bytes.length) {
            return reply(0x201d);
          }
          data = Uint8List.sublistView(
            photo.bytes,
            args[1],
            min(args[1] + args[2], photo.bytes.length),
          );
        } else {
          data = switch (op) {
            0x1008 => photo.info(handle, count, _today),
            0x100a => photo.thumb,
            _ => photo.bytes,
          };
        }
      default:
        return reply(0x2001);
    }
    socket.add(_frame(9, [..._u32(tid), ..._u64(data.length)]));
    socket.add([..._u32(12 + data.length), ..._u32(12), ..._u32(tid)]);
    socket.add(data);
    reply(0x2001, [if (op == 0x101b) data.length]);
  }
}

Future<void> main(List<String> args) async {
  String option(String name, String fallback) => args
      .firstWhere(
        (s) => s.startsWith('--$name='),
        orElse: () => '--$name=$fallback',
      )
      .split('=')
      .last;
  final host = option('host', '127.0.0.1');
  final camera = await MockCamera.start(
    host: host,
    port: int.parse(option('port', '15740')),
    count: int.parse(option('count', '72')),
    delay: Duration(milliseconds: int.parse(option('delay-ms', '0'))),
    partial: !args.contains('--no-partial'),
    model: option('model', 'ZV-E10 Mock'),
    serial: option('serial', 'CAMPORTMOCK01'),
  );
  stdout.writeln(
    'CamPort Mock PTP/IP $host:${camera.port} (${camera.count} JPEG)',
  );
}
