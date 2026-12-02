import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../ssh/ssh_service.dart';

/// Pure-Dart RFB (VNC) 3.3 / 3.8 client supporting No-Auth and VNC-Auth (DES),
/// Raw and CopyRect encodings, pointer events, and key events.
class VncClient {
  VncClient({
    required this.host,
    required this.port,
    this.password,
    this.onFrame,
    this.onDisconnected,
  });

  final String host;
  final int port;
  final String? password;
  final void Function(ui.Image frame)? onFrame;
  final void Function(Object? error)? onDisconnected;

  Socket? _socket;
  StreamIterator<Uint8List>? _reader;
  final List<int> _buffer = [];
  bool _closed = false;

  int width = 0;
  int height = 0;
  String desktopName = '';
  Uint8List _rgba = Uint8List(0);

  Future<void> connect({Duration timeout = const Duration(seconds: 15)}) async {
    final socket = await connectTcpSocket(host, port, timeout: timeout);
    _socket = socket;
    _reader = StreamIterator<Uint8List>(socket);

    try {
      await _handshake(socket).timeout(timeout);
      unawaited(_readLoop());
      requestFramebufferUpdate(incremental: false);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  static const _maxDesktopNameBytes = 4096;
  static const _maxFramebufferDimension = 8192;
  static const _maxFramebufferPixels = 33554432; // 32 MP
  static const _maxCutTextBytes = 1024 * 1024;

  Future<void> _handshake(Socket socket) async {
    final serverVersion = ascii.decode(await _readExact(12));
    if (!serverVersion.startsWith('RFB ')) {
      throw FormatException('无效的 VNC 服务握手：$serverVersion');
    }
    final minor = int.tryParse(serverVersion.substring(8, 11)) ?? 3;
    final use38 = minor >= 8;
    socket.add(ascii.encode(use38 ? 'RFB 003.008\n' : 'RFB 003.003\n'));
    await socket.flush();

    final hasPassword = password != null && password!.isNotEmpty;
    if (use38) {
      final count = (await _readExact(1)).first;
      if (count == 0) {
        final reason = await _readReason();
        throw SocketException('VNC 服务器拒绝连接：$reason');
      }
      final types = await _readExact(count);
      if (types.contains(1) && !hasPassword) {
        socket.add([1]);
        await socket.flush();
        await _checkSecurityResult();
      } else if (types.contains(2)) {
        socket.add([2]);
        await socket.flush();
        await _performVncAuth(socket);
        await _checkSecurityResult();
      } else if (types.contains(1) && hasPassword) {
        throw const SocketException('VNC 服务器未启用密码认证，已拒绝降级为无认证连接');
      } else {
        throw SocketException('不支持的 VNC 认证方式：${types.join(", ")}');
      }
    } else {
      final secType = _readUint32(await _readExact(4), 0);
      if (secType == 0) {
        final reason = await _readReason();
        throw SocketException('VNC 服务器拒绝连接：$reason');
      } else if (secType == 2) {
        await _performVncAuth(socket);
        await _checkSecurityResult();
      } else if (secType == 1) {
        if (hasPassword) {
          throw const SocketException('VNC 服务器未启用密码认证，已拒绝降级为无认证连接');
        }
      } else {
        throw SocketException('不支持的 VNC 安全类型：$secType');
      }
    }

    // ClientInit (shared = 1)
    socket.add([1]);
    await socket.flush();

    // ServerInit
    final initHeader = await _readExact(24);
    width = _readUint16(initHeader, 0);
    height = _readUint16(initHeader, 2);
    final nameLength = _readUint32(initHeader, 20);
    if (nameLength > _maxDesktopNameBytes) {
      throw FormatException('VNC 桌面名称长度超出限制：$nameLength');
    }
    desktopName = nameLength > 0
        ? utf8.decode(await _readExact(nameLength), allowMalformed: true)
        : host;
    if (width <= 0 ||
        height <= 0 ||
        width > _maxFramebufferDimension ||
        height > _maxFramebufferDimension ||
        width * height > _maxFramebufferPixels) {
      throw FormatException('VNC 服务器返回了无效或过大的屏幕尺寸：${width}x$height');
    }
    _rgba = Uint8List(width * height * 4);

    // SetPixelFormat: 32bpp, depth 24, little-endian, true-color, RGBA8888
    socket.add([
      0, 0, 0, 0, // message-type 0 + padding
      32, // bits-per-pixel
      24, // depth
      0, // big-endian = 0 (little-endian)
      1, // true-color = 1
      0, 255, // red-max = 255
      0, 255, // green-max = 255
      0, 255, // blue-max = 255
      0, // red-shift = 0
      8, // green-shift = 8
      16, // blue-shift = 16
      0, 0, 0, // padding
    ]);

    // SetEncodings: CopyRect (1), Raw (0)
    socket.add([
      2, 0, // message-type 2 + padding
      0, 2, // 2 encodings
      0, 0, 0, 1, // CopyRect
      0, 0, 0, 0, // Raw
    ]);
    await socket.flush();
  }

  Future<void> _performVncAuth(Socket socket) async {
    final challenge = await _readExact(16);
    final response = vncEncryptChallenge(password ?? '', challenge);
    socket.add(response);
    await socket.flush();
  }

  Future<void> _checkSecurityResult() async {
    final result = _readUint32(await _readExact(4), 0);
    if (result != 0) {
      throw const SocketException('VNC 密码验证失败');
    }
  }

  Future<String> _readReason() async {
    final len = _readUint32(await _readExact(4), 0);
    if (len <= 0 || len > 4096) return '未知原因';
    return utf8.decode(await _readExact(len), allowMalformed: true);
  }

  void requestFramebufferUpdate({bool incremental = true}) {
    final socket = _socket;
    if (_closed || socket == null) return;
    socket.add([
      3,
      incremental ? 1 : 0,
      0,
      0,
      0,
      0,
      (width >> 8) & 0xff,
      width & 0xff,
      (height >> 8) & 0xff,
      height & 0xff,
    ]);
  }

  void sendPointerEvent(int buttonMask, int x, int y) {
    final socket = _socket;
    if (_closed || socket == null || width <= 0 || height <= 0) return;
    final cx = x.clamp(0, width - 1);
    final cy = y.clamp(0, height - 1);
    socket.add([
      5,
      buttonMask & 0xff,
      (cx >> 8) & 0xff,
      cx & 0xff,
      (cy >> 8) & 0xff,
      cy & 0xff,
    ]);
  }

  void sendKeyEvent(int keysym, {required bool down}) {
    final socket = _socket;
    if (_closed || socket == null) return;
    socket.add([
      4,
      down ? 1 : 0,
      0,
      0,
      (keysym >> 24) & 0xff,
      (keysym >> 16) & 0xff,
      (keysym >> 8) & 0xff,
      keysym & 0xff,
    ]);
  }

  Future<void> _readLoop() async {
    try {
      while (!_closed) {
        final msgType = (await _readExact(1)).first;
        switch (msgType) {
          case 0: // FramebufferUpdate
            await _readExact(1); // padding
            final numRects = _readUint16(await _readExact(2), 0);
            for (var i = 0; i < numRects; i++) {
              final rect = await _readExact(12);
              final rx = _readUint16(rect, 0);
              final ry = _readUint16(rect, 2);
              final rw = _readUint16(rect, 4);
              final rh = _readUint16(rect, 6);
              if (rw > width || rh > height || rw * rh > width * height) {
                throw FormatException('VNC 帧更新区域超出屏幕范围：${rw}x$rh');
              }
              final encoding = _readInt32(rect, 8);
              if (encoding == 0) {
                // Raw
                final raw = await _readExact(rw * rh * 4);
                _blitRaw(rx, ry, rw, rh, raw);
              } else if (encoding == 1) {
                // CopyRect
                final src = await _readExact(4);
                final sx = _readUint16(src, 0);
                final sy = _readUint16(src, 2);
                _copyRect(rx, ry, rw, rh, sx, sy);
              } else {
                throw FormatException('暂不支持的 VNC 编码格式：$encoding');
              }
            }
            await _emitFrame();
            requestFramebufferUpdate(incremental: true);
            break;
          case 1: // SetColourMapEntries
            await _readExact(3);
            final count = _readUint16(await _readExact(2), 0);
            await _readExact(count * 6);
            break;
          case 2: // Bell
            break;
          case 3: // ServerCutText
            await _readExact(3);
            final len = _readUint32(await _readExact(4), 0);
            if (len > _maxCutTextBytes) {
              throw FormatException('VNC 剪贴板消息过大：$len');
            }
            if (len > 0) await _readExact(len);
            break;
          default:
            throw FormatException('不支持的 VNC 服务端消息类型：$msgType');
        }
      }
    } on Object catch (error) {
      if (!_closed) {
        onDisconnected?.call(error);
      }
    }
  }

  void _blitRaw(int rx, int ry, int rw, int rh, List<int> raw) {
    for (var row = 0; row < rh; row++) {
      final dy = ry + row;
      if (dy < 0 || dy >= height) continue;
      for (var col = 0; col < rw; col++) {
        final dx = rx + col;
        if (dx < 0 || dx >= width) continue;
        final srcIdx = (row * rw + col) * 4;
        final dstIdx = (dy * width + dx) * 4;
        _rgba[dstIdx] = raw[srcIdx];
        _rgba[dstIdx + 1] = raw[srcIdx + 1];
        _rgba[dstIdx + 2] = raw[srcIdx + 2];
        _rgba[dstIdx + 3] = 255;
      }
    }
  }

  void _copyRect(int rx, int ry, int rw, int rh, int sx, int sy) {
    final copy = Uint8List(rw * rh * 4);
    for (var row = 0; row < rh; row++) {
      final y = sy + row;
      if (y < 0 || y >= height) continue;
      for (var col = 0; col < rw; col++) {
        final x = sx + col;
        if (x < 0 || x >= width) continue;
        final s = (y * width + x) * 4;
        final d = (row * rw + col) * 4;
        copy[d] = _rgba[s];
        copy[d + 1] = _rgba[s + 1];
        copy[d + 2] = _rgba[s + 2];
        copy[d + 3] = _rgba[s + 3];
      }
    }
    _blitRaw(rx, ry, rw, rh, copy);
  }

  Future<void> _emitFrame() async {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      _rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    if (!_closed) {
      onFrame?.call(image);
    } else {
      image.dispose();
    }
  }

  Future<List<int>> _readExact(int length) async {
    while (_buffer.length < length) {
      final reader = _reader;
      if (_closed || reader == null || !await reader.moveNext()) {
        throw const SocketException('VNC 连接已断开');
      }
      _buffer.addAll(reader.current);
    }
    final result = _buffer.sublist(0, length);
    _buffer.removeRange(0, length);
    return result;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _reader?.cancel();
    _socket?.destroy();
  }

  static int _readUint16(List<int> bytes, int offset) =>
      (bytes[offset] << 8) | bytes[offset + 1];

  static int _readUint32(List<int> bytes, int offset) =>
      (bytes[offset] << 24) |
      (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) |
      bytes[offset + 3];

  static int _readInt32(List<int> bytes, int offset) =>
      _readUint32(bytes, offset).toSigned(32);
}

/// Standard RFB VNC-Auth DES encryption (8-byte bit-reversed key, ECB on 16-byte challenge).
Uint8List vncEncryptChallenge(String password, List<int> challenge) {
  final keyBytes = List<int>.filled(8, 0);
  final pwBytes = utf8.encode(password);
  for (var i = 0; i < 8 && i < pwBytes.length; i++) {
    var b = pwBytes[i];
    var rev = 0;
    for (var bit = 0; bit < 8; bit++) {
      rev = (rev << 1) | ((b >> bit) & 1);
    }
    keyBytes[i] = rev;
  }
  final subkeys = _desSubkeys(keyBytes);
  final out = Uint8List(16);
  for (var block = 0; block < 2; block++) {
    final encrypted = _desEncryptBlock(
      challenge.sublist(block * 8, block * 8 + 8),
      subkeys,
    );
    out.setRange(block * 8, block * 8 + 8, encrypted);
  }
  return out;
}

const _ip = [
  58,
  50,
  42,
  34,
  26,
  18,
  10,
  2,
  60,
  52,
  44,
  36,
  28,
  20,
  12,
  4,
  62,
  54,
  46,
  38,
  30,
  22,
  14,
  6,
  64,
  56,
  48,
  40,
  32,
  24,
  16,
  8,
  57,
  49,
  41,
  33,
  25,
  17,
  9,
  1,
  59,
  51,
  43,
  35,
  27,
  19,
  11,
  3,
  61,
  53,
  45,
  37,
  29,
  21,
  13,
  5,
  63,
  55,
  47,
  39,
  31,
  23,
  15,
  7,
];
const _fp = [
  40,
  8,
  48,
  16,
  56,
  24,
  64,
  32,
  39,
  7,
  47,
  15,
  55,
  23,
  63,
  31,
  38,
  6,
  46,
  14,
  54,
  22,
  62,
  30,
  37,
  5,
  45,
  13,
  53,
  21,
  61,
  29,
  36,
  4,
  44,
  12,
  52,
  20,
  60,
  28,
  35,
  3,
  43,
  11,
  51,
  19,
  59,
  27,
  34,
  2,
  42,
  10,
  50,
  18,
  58,
  26,
  33,
  1,
  41,
  9,
  49,
  17,
  57,
  25,
];
const _e = [
  32,
  1,
  2,
  3,
  4,
  5,
  4,
  5,
  6,
  7,
  8,
  9,
  8,
  9,
  10,
  11,
  12,
  13,
  12,
  13,
  14,
  15,
  16,
  17,
  16,
  17,
  18,
  19,
  20,
  21,
  20,
  21,
  22,
  23,
  24,
  25,
  24,
  25,
  26,
  27,
  28,
  29,
  28,
  29,
  30,
  31,
  32,
  1,
];
const _p = [
  16,
  7,
  20,
  21,
  29,
  12,
  28,
  17,
  1,
  15,
  23,
  26,
  5,
  18,
  31,
  10,
  2,
  8,
  24,
  14,
  32,
  27,
  3,
  9,
  19,
  13,
  30,
  6,
  22,
  11,
  4,
  25,
];
const _pc1 = [
  57,
  49,
  41,
  33,
  25,
  17,
  9,
  1,
  58,
  50,
  42,
  34,
  26,
  18,
  10,
  2,
  59,
  51,
  43,
  35,
  27,
  19,
  11,
  3,
  60,
  52,
  44,
  36,
  63,
  55,
  47,
  39,
  31,
  23,
  15,
  7,
  62,
  54,
  46,
  38,
  30,
  22,
  14,
  6,
  61,
  53,
  45,
  37,
  29,
  21,
  13,
  5,
  28,
  20,
  12,
  4,
];
const _pc2 = [
  14,
  17,
  11,
  24,
  1,
  5,
  3,
  28,
  15,
  6,
  21,
  10,
  23,
  19,
  12,
  4,
  26,
  8,
  16,
  7,
  27,
  20,
  13,
  2,
  41,
  52,
  31,
  37,
  47,
  55,
  30,
  40,
  51,
  45,
  33,
  48,
  44,
  49,
  39,
  56,
  34,
  53,
  46,
  42,
  50,
  36,
  29,
  32,
];
const _shifts = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1];
const _sbox = [
  [
    14,
    4,
    13,
    1,
    2,
    15,
    11,
    8,
    3,
    10,
    6,
    12,
    5,
    9,
    0,
    7,
    0,
    15,
    7,
    4,
    14,
    2,
    13,
    1,
    10,
    6,
    12,
    11,
    9,
    5,
    3,
    8,
    4,
    1,
    14,
    8,
    13,
    6,
    2,
    11,
    15,
    12,
    9,
    7,
    3,
    10,
    5,
    0,
    15,
    12,
    8,
    2,
    4,
    9,
    1,
    7,
    5,
    11,
    3,
    14,
    10,
    0,
    6,
    13,
  ],
  [
    15,
    1,
    8,
    14,
    6,
    11,
    3,
    4,
    9,
    7,
    2,
    13,
    12,
    0,
    5,
    10,
    3,
    13,
    4,
    7,
    15,
    2,
    8,
    14,
    12,
    0,
    1,
    10,
    6,
    9,
    11,
    5,
    0,
    14,
    7,
    11,
    10,
    4,
    13,
    1,
    5,
    8,
    12,
    6,
    9,
    3,
    2,
    15,
    13,
    8,
    10,
    1,
    3,
    15,
    4,
    2,
    11,
    6,
    7,
    12,
    0,
    5,
    14,
    9,
  ],
  [
    10,
    0,
    9,
    14,
    6,
    3,
    15,
    5,
    1,
    13,
    12,
    7,
    11,
    4,
    2,
    8,
    13,
    7,
    0,
    9,
    3,
    4,
    6,
    10,
    2,
    8,
    5,
    14,
    12,
    11,
    15,
    1,
    13,
    6,
    4,
    9,
    8,
    15,
    3,
    0,
    11,
    1,
    2,
    12,
    5,
    10,
    14,
    7,
    1,
    10,
    13,
    0,
    6,
    9,
    8,
    7,
    4,
    15,
    14,
    3,
    11,
    5,
    2,
    12,
  ],
  [
    7,
    13,
    14,
    3,
    0,
    6,
    9,
    10,
    1,
    2,
    8,
    5,
    11,
    12,
    4,
    15,
    13,
    8,
    11,
    5,
    6,
    15,
    0,
    3,
    4,
    7,
    2,
    12,
    1,
    10,
    14,
    9,
    10,
    6,
    9,
    0,
    12,
    11,
    7,
    13,
    15,
    1,
    3,
    14,
    5,
    2,
    8,
    4,
    3,
    15,
    0,
    6,
    10,
    1,
    13,
    8,
    9,
    4,
    5,
    11,
    12,
    7,
    2,
    14,
  ],
  [
    2,
    12,
    4,
    1,
    7,
    10,
    11,
    6,
    8,
    5,
    3,
    15,
    13,
    0,
    14,
    9,
    14,
    11,
    2,
    12,
    4,
    7,
    13,
    1,
    5,
    0,
    15,
    10,
    3,
    9,
    8,
    6,
    4,
    2,
    1,
    11,
    10,
    13,
    7,
    8,
    15,
    9,
    12,
    5,
    6,
    3,
    0,
    14,
    11,
    8,
    12,
    7,
    1,
    14,
    2,
    13,
    6,
    15,
    0,
    9,
    10,
    4,
    5,
    3,
  ],
  [
    12,
    1,
    10,
    15,
    9,
    2,
    6,
    8,
    0,
    13,
    3,
    4,
    14,
    7,
    5,
    11,
    10,
    15,
    4,
    2,
    7,
    12,
    9,
    5,
    6,
    1,
    13,
    14,
    0,
    11,
    3,
    8,
    9,
    14,
    15,
    5,
    2,
    8,
    12,
    3,
    7,
    0,
    4,
    10,
    1,
    13,
    11,
    6,
    4,
    3,
    2,
    12,
    9,
    5,
    15,
    10,
    11,
    14,
    1,
    7,
    6,
    0,
    8,
    13,
  ],
  [
    4,
    11,
    2,
    14,
    15,
    0,
    8,
    13,
    3,
    12,
    9,
    7,
    5,
    10,
    6,
    1,
    13,
    0,
    11,
    7,
    4,
    9,
    1,
    10,
    14,
    3,
    5,
    12,
    2,
    15,
    8,
    6,
    1,
    4,
    11,
    13,
    12,
    3,
    7,
    14,
    10,
    15,
    6,
    8,
    0,
    5,
    9,
    2,
    6,
    11,
    13,
    8,
    1,
    4,
    10,
    7,
    9,
    5,
    0,
    15,
    14,
    2,
    3,
    12,
  ],
  [
    13,
    2,
    8,
    4,
    6,
    15,
    11,
    1,
    10,
    9,
    3,
    14,
    5,
    0,
    12,
    7,
    1,
    15,
    13,
    8,
    10,
    3,
    7,
    4,
    12,
    5,
    6,
    11,
    0,
    14,
    9,
    2,
    7,
    11,
    4,
    1,
    9,
    12,
    14,
    2,
    0,
    6,
    10,
    13,
    15,
    3,
    5,
    8,
    2,
    1,
    14,
    7,
    4,
    10,
    8,
    13,
    15,
    12,
    9,
    0,
    3,
    5,
    6,
    11,
  ],
];

int _getBit(List<int> data, int bitPos1Based) {
  final idx = bitPos1Based - 1;
  return (data[idx >> 3] >> (7 - (idx & 7))) & 1;
}

void _setBit(List<int> data, int bitPos1Based, int val) {
  final idx = bitPos1Based - 1;
  if (val != 0) {
    data[idx >> 3] |= 1 << (7 - (idx & 7));
  } else {
    data[idx >> 3] &= ~(1 << (7 - (idx & 7)));
  }
}

List<int> _permute(List<int> input, List<int> table) {
  final out = List<int>.filled((table.length + 7) >> 3, 0);
  for (var i = 0; i < table.length; i++) {
    _setBit(out, i + 1, _getBit(input, table[i]));
  }
  return out;
}

List<List<int>> _desSubkeys(List<int> key) {
  final cd = _permute(key, _pc1);
  var c = ((cd[0] << 20) | (cd[1] << 12) | (cd[2] << 4) | (cd[3] >> 4)) &
      0x0fffffff;
  var d = (((cd[3] & 0x0f) << 24) | (cd[4] << 16) | (cd[5] << 8) | cd[6]) &
      0x0fffffff;
  final keys = <List<int>>[];
  for (final shift in _shifts) {
    c = ((c << shift) | (c >> (28 - shift))) & 0x0fffffff;
    d = ((d << shift) | (d >> (28 - shift))) & 0x0fffffff;
    final combined = [
      (c >> 20) & 0xff,
      (c >> 12) & 0xff,
      (c >> 4) & 0xff,
      ((c & 0x0f) << 4) | ((d >> 24) & 0x0f),
      (d >> 16) & 0xff,
      (d >> 8) & 0xff,
      d & 0xff,
    ];
    keys.add(_permute(combined, _pc2));
  }
  return keys;
}

List<int> _desEncryptBlock(List<int> block, List<List<int>> subkeys) {
  final permuted = _permute(block, _ip);
  var left = permuted.sublist(0, 4);
  var right = permuted.sublist(4, 8);
  for (var round = 0; round < 16; round++) {
    final expanded = _permute(right, _e);
    final k = subkeys[round];
    final xored = List<int>.generate(6, (i) => expanded[i] ^ k[i]);
    final sOut = List<int>.filled(4, 0);
    for (var box = 0; box < 8; box++) {
      final bitOffset = box * 6;
      var six = 0;
      for (var b = 0; b < 6; b++) {
        six = (six << 1) | _getBit(xored, bitOffset + b + 1);
      }
      final row = ((six >> 4) & 0x02) | (six & 0x01);
      final col = (six >> 1) & 0x0f;
      final val = _sbox[box][row * 16 + col];
      if (box.isEven) {
        sOut[box >> 1] |= val << 4;
      } else {
        sOut[box >> 1] |= val;
      }
    }
    final f = _permute(sOut, _p);
    final nextRight = List<int>.generate(4, (i) => left[i] ^ f[i]);
    left = right;
    right = nextRight;
  }
  return _permute([...right, ...left], _fp);
}
