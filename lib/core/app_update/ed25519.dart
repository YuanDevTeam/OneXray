import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Unified Base64-encoded 32-byte Ed25519 public key shared with macOS SE
/// Sparkle (`SUPublicEDKey` in `macos_se/Runner/Info.plist`).
const String appUpdateEd25519PublicKey =
    'XVm6F7BMbbOcFsF4weVlFe+3Tfwrgpc8jDg6gjEHd2c=';

/// Pure-Dart RFC 8032 Ed25519 signature verifier matching Sparkle 2's
/// `ed25519-sparkle` verification byte-for-byte.
abstract final class Ed25519Verifier {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l =
      (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d =
      (BigInt.from(-121665) * BigInt.from(121666).modInverse(_p)) % _p;
  static final BigInt _i = BigInt.two.modPow((_p - BigInt.one) >> 2, _p);
  static final BigInt _pPlus3Div8 = (_p + BigInt.from(3)) >> 3;
  static final _Point _identity = _Point(
    BigInt.zero,
    BigInt.one,
    BigInt.one,
    BigInt.zero,
  );
  static final _Point _basePoint = _buildBasePoint();

  static _Point _buildBasePoint() {
    final by = (BigInt.from(4) * BigInt.from(5).modInverse(_p)) % _p;
    final bx = _recoverX(by, 0)!;
    return _Point(bx, by, BigInt.one, (bx * by) % _p);
  }

  static bool isValidPublicKeyBase64(String encoded) {
    final bytes = _decodeBase64Strict(encoded, expectedLength: 32);
    if (bytes == null) return false;
    return _decodePoint(bytes) != null;
  }

  static bool isValidSignatureBase64(String encoded) =>
      _decodeBase64Strict(encoded, expectedLength: 64) != null;

  static bool verifyBytes(
    Uint8List message, {
    required String signatureBase64,
    required String publicKeyBase64,
  }) {
    final signature = _decodeBase64Strict(signatureBase64, expectedLength: 64);
    final publicKey = _decodeBase64Strict(publicKeyBase64, expectedLength: 32);
    if (signature == null || publicKey == null) return false;
    return verifyRawBytes(message, signature: signature, publicKey: publicKey);
  }

  static bool verifyRawBytes(
    Uint8List message, {
    required Uint8List signature,
    required Uint8List publicKey,
  }) {
    final parsed = _parseInputs(signature, publicKey);
    if (parsed == null) return false;

    final sink = _DigestCapture();
    final hasher = sha512.startChunkedConversion(sink);
    hasher.add(signature.sublist(0, 32));
    hasher.add(publicKey);
    hasher.add(message);
    hasher.close();

    return _verifyHash(parsed, Uint8List.fromList(sink.digest.bytes));
  }

  /// Streams [filePath] in an isolate (O(1) memory) to verify byte length,
  /// optional SHA-256 digest, and the Ed25519 signature.
  static Future<bool> verifyFile(
    String filePath, {
    required String signatureBase64,
    required String publicKeyBase64,
    int? expectedLength,
    String? expectedSha256Hex,
  }) {
    return Isolate.run(
      () => _verifyFileSync(
        filePath,
        signatureBase64: signatureBase64,
        publicKeyBase64: publicKeyBase64,
        expectedLength: expectedLength,
        expectedSha256Hex: expectedSha256Hex,
      ),
    );
  }

  static bool _verifyFileSync(
    String filePath, {
    required String signatureBase64,
    required String publicKeyBase64,
    int? expectedLength,
    String? expectedSha256Hex,
  }) {
    final signature = _decodeBase64Strict(signatureBase64, expectedLength: 64);
    final publicKey = _decodeBase64Strict(publicKeyBase64, expectedLength: 32);
    if (signature == null || publicKey == null) return false;

    final parsed = _parseInputs(signature, publicKey);
    if (parsed == null) return false;

    final file = File(filePath);
    if (!file.existsSync()) return false;
    final actualLength = file.lengthSync();
    if (expectedLength != null && actualLength != expectedLength) {
      return false;
    }

    final normalizedSha256 = expectedSha256Hex?.trim().toLowerCase();
    final sha512Sink = _DigestCapture();
    final sha512Hasher = sha512.startChunkedConversion(sha512Sink);
    sha512Hasher.add(signature.sublist(0, 32));
    sha512Hasher.add(publicKey);

    final sha256Sink = normalizedSha256 != null ? _DigestCapture() : null;
    final sha256Hasher = sha256Sink != null
        ? sha256.startChunkedConversion(sha256Sink)
        : null;

    final raf = file.openSync(mode: FileMode.read);
    try {
      final buffer = Uint8List(65536);
      var totalRead = 0;
      while (true) {
        final count = raf.readIntoSync(buffer);
        if (count == 0) break;
        totalRead += count;
        final chunk = count == buffer.length
            ? buffer
            : Uint8List.sublistView(buffer, 0, count);
        sha512Hasher.add(chunk);
        sha256Hasher?.add(chunk);
      }
      if (expectedLength != null && totalRead != expectedLength) {
        return false;
      }
    } finally {
      raf.closeSync();
    }

    sha512Hasher.close();
    sha256Hasher?.close();

    if (normalizedSha256 != null && sha256Sink != null) {
      final actualHex = sha256Sink.digest.toString().toLowerCase();
      if (actualHex != normalizedSha256) {
        return false;
      }
    }

    return _verifyHash(parsed, Uint8List.fromList(sha512Sink.digest.bytes));
  }

  static _ParsedInputs? _parseInputs(Uint8List signature, Uint8List publicKey) {
    if (signature.length != 64 || publicKey.length != 32) return null;
    final rPoint = _decodePoint(Uint8List.sublistView(signature, 0, 32));
    final aPoint = _decodePoint(publicKey);
    if (rPoint == null || aPoint == null) return null;
    final s = _fromLittleEndian(Uint8List.sublistView(signature, 32, 64));
    if (s >= _l) return null;
    return _ParsedInputs(rPoint: rPoint, aPoint: aPoint, s: s);
  }

  static bool _verifyHash(_ParsedInputs parsed, Uint8List digestBytes) {
    final k = _fromLittleEndian(digestBytes) % _l;
    final lhs = _scalarMul(parsed.s, _basePoint);
    final rhs = _pointAdd(parsed.rPoint, _scalarMul(k, parsed.aPoint));
    return _pointEqual(lhs, rhs);
  }

  static Uint8List? _decodeBase64Strict(
    String encoded, {
    required int expectedLength,
  }) {
    final trimmed = encoded.trim();
    if (trimmed.isEmpty) return null;
    try {
      final bytes = base64Decode(trimmed);
      return bytes.length == expectedLength ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  static BigInt _fromLittleEndian(Uint8List bytes) {
    var result = BigInt.zero;
    for (var index = bytes.length - 1; index >= 0; index--) {
      result = (result << 8) | BigInt.from(bytes[index]);
    }
    return result;
  }

  static BigInt? _recoverX(BigInt y, int sign) {
    if (y >= _p) return null;
    final y2 = (y * y) % _p;
    final u = (y2 - BigInt.one) % _p;
    final v = (_d * y2 + BigInt.one) % _p;
    final x2 = (u * v.modInverse(_p)) % _p;
    if (x2 == BigInt.zero) {
      return sign == 1 ? null : BigInt.zero;
    }
    var x = x2.modPow(_pPlus3Div8, _p);
    if ((x * x - x2) % _p != BigInt.zero) {
      x = (x * _i) % _p;
    }
    if ((x * x - x2) % _p != BigInt.zero) {
      return null;
    }
    if ((x.isOdd ? 1 : 0) != sign) {
      x = _p - x;
    }
    return x;
  }

  static _Point? _decodePoint(Uint8List encoded) {
    if (encoded.length != 32) return null;
    final sign = (encoded[31] >> 7) & 1;
    final yBytes = Uint8List.fromList(encoded);
    yBytes[31] &= 0x7f;
    final y = _fromLittleEndian(yBytes);
    final x = _recoverX(y, sign);
    if (x == null) return null;
    return _Point(x, y, BigInt.one, (x * y) % _p);
  }

  static _Point _pointAdd(_Point p1, _Point p2) {
    final a = ((p1.y - p1.x) * (p2.y - p2.x)) % _p;
    final b = ((p1.y + p1.x) * (p2.y + p2.x)) % _p;
    final c = (BigInt.two * p1.t * p2.t * _d) % _p;
    final d = (BigInt.two * p1.z * p2.z) % _p;
    final e = (b - a) % _p;
    final f = (d - c) % _p;
    final g = (d + c) % _p;
    final h = (b + a) % _p;
    return _Point((e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p);
  }

  static _Point _scalarMul(BigInt scalar, _Point point) {
    var result = _identity;
    var addend = point;
    var remaining = scalar;
    while (remaining > BigInt.zero) {
      if (remaining.isOdd) {
        result = _pointAdd(result, addend);
      }
      addend = _pointAdd(addend, addend);
      remaining >>= 1;
    }
    return result;
  }

  static bool _pointEqual(_Point p1, _Point p2) =>
      (p1.x * p2.z - p2.x * p1.z) % _p == BigInt.zero &&
      (p1.y * p2.z - p2.y * p1.z) % _p == BigInt.zero;
}

final class _Point {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;

  const _Point(this.x, this.y, this.z, this.t);
}

final class _ParsedInputs {
  final _Point rPoint;
  final _Point aPoint;
  final BigInt s;

  const _ParsedInputs({
    required this.rPoint,
    required this.aPoint,
    required this.s,
  });
}

final class _DigestCapture implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}
