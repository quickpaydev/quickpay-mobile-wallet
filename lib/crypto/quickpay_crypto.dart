import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

class QuickPayCrypto {
  static const List<int> _keccakRotc = [
    1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
    27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44,
  ];
  static const List<int> _keccakPiln = [
    10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
    15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1,
  ];
  static final List<BigInt> _keccakRndc = [
    BigInt.parse('0000000000000001', radix: 16),
    BigInt.parse('0000000000008082', radix: 16),
    BigInt.parse('800000000000808a', radix: 16),
    BigInt.parse('8000000080008000', radix: 16),
    BigInt.parse('000000000000808b', radix: 16),
    BigInt.parse('0000000080000001', radix: 16),
    BigInt.parse('8000000080008081', radix: 16),
    BigInt.parse('8000000000008009', radix: 16),
    BigInt.parse('000000000000008a', radix: 16),
    BigInt.parse('0000000000000088', radix: 16),
    BigInt.parse('0000000080008009', radix: 16),
    BigInt.parse('000000008000000a', radix: 16),
    BigInt.parse('000000008000808b', radix: 16),
    BigInt.parse('800000000000008b', radix: 16),
    BigInt.parse('8000000000008089', radix: 16),
    BigInt.parse('8000000000008003', radix: 16),
    BigInt.parse('8000000000008002', radix: 16),
    BigInt.parse('8000000000000080', radix: 16),
    BigInt.parse('000000000000800a', radix: 16),
    BigInt.parse('800000008000000a', radix: 16),
    BigInt.parse('8000000080008081', radix: 16),
    BigInt.parse('8000000000008080', radix: 16),
    BigInt.parse('0000000080000001', radix: 16),
    BigInt.parse('8000000080008008', radix: 16),
  ];
  static final BigInt _mask64 = BigInt.parse('ffffffffffffffff', radix: 16);

  static BigInt _rotl64(BigInt x, int n) {
    final s = n & 63;
    if (s == 0) return x & _mask64;
    return ((x << s) | (x >> (64 - s))) & _mask64;
  }

  static void _keccakF(List<BigInt> st) {
    final bc = List<BigInt>.filled(5, BigInt.zero);
    for (var round = 0; round < 24; round++) {
      for (var i = 0; i < 5; i++) {
        bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
      }
      for (var i = 0; i < 5; i++) {
        final t = bc[(i + 4) % 5] ^ _rotl64(bc[(i + 1) % 5], 1);
        for (var j = 0; j < 25; j += 5) {
          st[j + i] = (st[j + i] ^ t) & _mask64;
        }
      }
      var t = st[1];
      for (var i = 0; i < 24; i++) {
        final j = _keccakPiln[i];
        bc[0] = st[j];
        st[j] = _rotl64(t, _keccakRotc[i]);
        t = bc[0];
      }
      for (var j = 0; j < 25; j += 5) {
        for (var i = 0; i < 5; i++) {
          bc[i] = st[j + i];
        }
        for (var i = 0; i < 5; i++) {
          st[j + i] = (bc[i] ^ ((~bc[(i + 1) % 5]) & bc[(i + 2) % 5])) & _mask64;
        }
      }
      st[0] = (st[0] ^ _keccakRndc[round]) & _mask64;
    }
  }

  static Uint8List _sha3(Uint8List data, int outLenBytes) {
    final rate = 200 - 2 * outLenBytes;
    final st = List<BigInt>.filled(25, BigInt.zero);
    final block = Uint8List(rate);
    var offset = 0;
    while (offset + rate <= data.length) {
      for (var i = 0; i < rate ~/ 8; i++) {
        st[i] = (st[i] ^ _loadLe64(data, offset + i * 8)) & _mask64;
      }
      _keccakF(st);
      offset += rate;
    }
    final rem = data.length - offset;
    block.fillRange(0, rate, 0);
    if (rem > 0) {
      block.setRange(0, rem, data, offset);
    }
    block[rem] ^= 0x06;
    block[rate - 1] ^= 0x80;
    for (var i = 0; i < rate ~/ 8; i++) {
      st[i] = (st[i] ^ _loadLe64(block, i * 8)) & _mask64;
    }
    _keccakF(st);

    final out = Uint8List(outLenBytes);
    for (var i = 0; i < outLenBytes ~/ 8; i++) {
      _storeLe64(out, i * 8, st[i]);
    }
    return out;
  }

  static BigInt _loadLe64(Uint8List buf, int off) {
    var v = BigInt.zero;
    for (var i = 7; i >= 0; i--) {
      v = (v << 8) | BigInt.from(buf[off + i]);
    }
    return v;
  }

  static void _storeLe64(Uint8List buf, int off, BigInt v) {
    var cur = v;
    for (var i = 0; i < 8; i++) {
      buf[off + i] = (cur & BigInt.from(0xff)).toInt();
      cur >>= 8;
    }
  }

  static Uint8List sha3_256(List<int> data) => _sha3(Uint8List.fromList(data), 32);
  static Uint8List sha3_512(List<int> data) => _sha3(Uint8List.fromList(data), 64);

  static Uint8List hash256(List<int> data) => sha3_256(sha3_256(data));
  static String hash256Hex(List<int> data) => bytesToHex(hash256(data));
  static String hash256HexUtf8(String s) => hash256Hex(utf8.encode(s));

  static String bytesToHex(List<int> bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static Uint8List hexToBytes(String hex) {
    final clean = hex.trim();
    if (clean.length.isOdd) {
      throw const FormatException('Hex string must have even length');
    }
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static const String _base58Alphabet =
      '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

  static String base58Encode(Uint8List data) {
    var leadingZeros = 0;
    while (leadingZeros < data.length && data[leadingZeros] == 0) {
      leadingZeros++;
    }
    var val = BigInt.zero;
    for (var i = leadingZeros; i < data.length; i++) {
      val = (val << 8) | BigInt.from(data[i]);
    }
    final chars = <String>[];
    final base = BigInt.from(58);
    while (val > BigInt.zero) {
      final rem = (val % base).toInt();
      val = val ~/ base;
      chars.add(_base58Alphabet[rem]);
    }
    for (var i = 0; i < leadingZeros; i++) {
      chars.add('1');
    }
    return chars.reversed.join();
  }

  static Uint8List? base58Decode(String input) {
    if (input.isEmpty) return null;
    var leadingZeros = 0;
    while (leadingZeros < input.length && input[leadingZeros] == '1') {
      leadingZeros++;
    }
    var val = BigInt.zero;
    final base = BigInt.from(58);
    for (var i = 0; i < input.length; i++) {
      final idx = _base58Alphabet.indexOf(input[i]);
      if (idx < 0) return null;
      val = val * base + BigInt.from(idx);
    }
    final bytes = <int>[];
    while (val > BigInt.zero) {
      bytes.add((val & BigInt.from(0xff)).toInt());
      val >>= 8;
    }
    final out = Uint8List(leadingZeros + bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      out[leadingZeros + i] = bytes[bytes.length - 1 - i];
    }
    return out;
  }

  static bool isValidQkhAddress(String addr) {
    if (addr.length < 26 || addr.length > 64) return false;
    if (!addr.startsWith('Qh')) return false;
    final raw = base58Decode(addr.substring(2));
    if (raw == null || raw.length != 24) return false;
    final p20 = raw.sublist(0, 20);
    final expected = hash256(p20);
    for (var i = 0; i < 4; i++) {
      if (raw[20 + i] != expected[i]) return false;
    }
    return true;
  }

  static String deriveQkhAddress(Uint8List pubkeyBytes) {
    if (pubkeyBytes.isEmpty) {
      throw ArgumentError('Public key bytes cannot be empty');
    }
    final h = hash256(pubkeyBytes);
    final p20 = h.sublist(0, 20);
    final csum = hash256(p20);
    final payload = Uint8List(24);
    payload.setRange(0, 20, p20);
    payload.setRange(20, 24, csum.sublist(0, 4));
    return 'Qh${base58Encode(payload)}';
  }

  // Ed25519-QP (uses SHA3-512 and 0x02 compressed prefix)
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _L =
      (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d =
      (BigInt.from(-121665) * BigInt.from(121666).modInverse(_p)) % _p;
  static final BigInt _i = BigInt.from(2).modPow((_p - BigInt.one) ~/ BigInt.from(4), _p);
  static final _EdPoint _B = _basePoint();

  static _EdPoint _basePoint() {
    final by = (BigInt.from(4) * BigInt.from(5).modInverse(_p)) % _p;
    final bx = _xRecover(by);
    return _EdPoint(bx, by, BigInt.one, (bx * by) % _p);
  }

  static BigInt _xRecover(BigInt y) {
    final y2 = (y * y) % _p;
    final xx = ((y2 - BigInt.one) * ((_d * y2 + BigInt.one) % _p).modInverse(_p)) % _p;
    var x = xx.modPow((_p + BigInt.from(3)) ~/ BigInt.from(8), _p);
    if ((x * x - xx) % _p != BigInt.zero) {
      x = (x * _i) % _p;
    }
    if (x.isOdd) x = _p - x;
    return x;
  }

  static _EdPoint _pointAdd(_EdPoint p1, _EdPoint p2) {
    final a = ((p1.y - p1.x) * (p2.y - p2.x)) % _p;
    final b = ((p1.y + p1.x) * (p2.y + p2.x)) % _p;
    final c = (BigInt.two * p1.t * p2.t * _d) % _p;
    final d = (BigInt.two * p1.z * p2.z) % _p;
    final e = (b - a) % _p;
    final f = (d - c) % _p;
    final g = (d + c) % _p;
    final h = (b + a) % _p;
    return _EdPoint((e * f) % _p, (g * h) % _p, (f * g) % _p, (e * h) % _p);
  }

  static _EdPoint _scalarMult(_EdPoint pt, BigInt s) {
    var r = _EdPoint(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);
    var cur = pt;
    var k = s;
    while (k > BigInt.zero) {
      if (k.isOdd) r = _pointAdd(r, cur);
      cur = _pointAdd(cur, cur);
      k >>= 1;
    }
    return r;
  }

  static Uint8List _encodeIntLe(BigInt v, int len) {
    final out = Uint8List(len);
    var cur = v;
    for (var i = 0; i < len; i++) {
      out[i] = (cur & BigInt.from(0xff)).toInt();
      cur >>= 8;
    }
    return out;
  }

  static BigInt _decodeIntLe(Uint8List b) {
    var v = BigInt.zero;
    for (var i = b.length - 1; i >= 0; i--) {
      v = (v << 8) | BigInt.from(b[i]);
    }
    return v;
  }

  static Uint8List _encodePoint(_EdPoint pt) {
    final zInv = pt.z.modInverse(_p);
    final x = (pt.x * zInv) % _p;
    final y = (pt.y * zInv) % _p;
    final out = _encodeIntLe(y, 32);
    if (x.isOdd) out[31] |= 0x80;
    return out;
  }

  static _EdPoint? _decodePoint(Uint8List b) {
    if (b.length != 32) return null;
    final copy = Uint8List.fromList(b);
    final sign = (copy[31] & 0x80) != 0;
    copy[31] &= 0x7f;
    final y = _decodeIntLe(copy);
    if (y >= _p) return null;
    final y2 = (y * y) % _p;
    final u = (y2 - BigInt.one) % _p;
    final v = (_d * y2 + BigInt.one) % _p;
    var x = (u * v.modInverse(_p)).modPow((_p + BigInt.from(3)) ~/ BigInt.from(8), _p);
    if ((v * x * x - u) % _p != BigInt.zero) {
      x = (x * _i) % _p;
      if ((v * x * x - u) % _p != BigInt.zero) return null;
    }
    if (x == BigInt.zero && sign) return null;
    if (x.isOdd != sign) x = _p - x;
    return _EdPoint(x, y, BigInt.one, (x * y) % _p);
  }

  static Uint8List generatePrivateKey() {
    final rng = Random.secure();
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }

  static Uint8List derivePublicKey(Uint8List privateKey) {
    if (privateKey.length != 32) {
      throw ArgumentError('Private key must be 32 bytes');
    }
    final d = sha3_512(privateKey);
    d[0] &= 248;
    d[31] &= 127;
    d[31] |= 64;
    final s = _decodeIntLe(d.sublist(0, 32));
    final pk = _encodePoint(_scalarMult(_B, s));
    final out = Uint8List(33);
    out[0] = 0x02;
    out.setRange(1, 33, pk);
    return out;
  }

  static String signEd25519Qp(Uint8List privateKey, List<int> message) {
    if (privateKey.length != 32) {
      throw ArgumentError('Ed25519 private key must be 32 bytes');
    }
    final d = sha3_512(privateKey);
    d[0] &= 248;
    d[31] &= 127;
    d[31] |= 64;
    final s = _decodeIntLe(d.sublist(0, 32));
    final aBytes = _encodePoint(_scalarMult(_B, s));

    final rIn = <int>[...d.sublist(32, 64), ...message];
    final r = _decodeIntLe(sha3_512(rIn)) % _L;
    final rBytes = _encodePoint(_scalarMult(_B, r));

    final kIn = <int>[...rBytes, ...aBytes, ...message];
    final k = _decodeIntLe(sha3_512(kIn)) % _L;
    final sVal = (r + k * s) % _L;
    final sig = Uint8List(64);
    sig.setRange(0, 32, rBytes);
    sig.setRange(32, 64, _encodeIntLe(sVal, 32));
    return bytesToHex(sig);
  }

  static bool verifyEd25519Qp(String pubkeyHex, List<int> message, String sigHex) {
    if (message.isEmpty || sigHex.length != 128) return false;
    try {
      final pkRaw = hexToBytes(pubkeyHex);
      final Uint8List aBytes;
      if (pkRaw.length == 33 && pkRaw[0] == 0x02) {
        aBytes = pkRaw.sublist(1, 33);
      } else if (pkRaw.length == 32) {
        aBytes = pkRaw;
      } else {
        return false;
      }
      final sig = hexToBytes(sigHex);
      if (sig.length != 64) return false;
      final sVal = _decodeIntLe(sig.sublist(32, 64));
      if (sVal >= _L) return false;

      final aPt = _decodePoint(aBytes);
      final rPt = _decodePoint(sig.sublist(0, 32));
      if (aPt == null || rPt == null) return false;

      final kIn = <int>[...sig.sublist(0, 32), ...aBytes, ...message];
      final k = _decodeIntLe(sha3_512(kIn)) % _L;
      final lhs = _encodePoint(_scalarMult(_B, sVal));
      final rhs = _encodePoint(_pointAdd(rPt, _scalarMult(aPt, k)));
      for (var i = 0; i < 32; i++) {
        if (lhs[i] != rhs[i]) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  // QP-PQ-SHA3 (Pure QuickPay Post-Quantum WOTS+ w=16 + 7-level SHA3-256 Merkle Tree)
  static const int pqWotsChains = 67;
  static const int pqWotsMaxSteps = 15;
  static const int pqTreeDepth = 7;
  static const int pqLeafCount = 128;
  static const int pqSigHexLen = 8 + (pqWotsChains * 64) + (pqTreeDepth * 64); // 4744

  static bool isPqPubkeyHex(String pubkeyHex) {
    if (pubkeyHex.length != 66 || !pubkeyHex.startsWith('03')) return false;
    try {
      hexToBytes(pubkeyHex);
      return true;
    } catch (_) {
      return false;
    }
  }

  static void _pqWriteLe32(Uint8List dst, int off, int v) {
    dst[off] = v & 0xFF;
    dst[off + 1] = (v >> 8) & 0xFF;
    dst[off + 2] = (v >> 16) & 0xFF;
    dst[off + 3] = (v >> 24) & 0xFF;
  }

  static int _pqReadLe32(Uint8List src, int off) {
    return src[off] | (src[off + 1] << 8) | (src[off + 2] << 16) | (src[off + 3] << 24);
  }

  static List<int> _pqMessageNibbles(List<int> message) {
    final msgHash = sha3_256(message);
    final nibs = List<int>.filled(pqWotsChains, 0);
    var checksum = 0;
    for (var i = 0; i < 32; i++) {
      final hi = (msgHash[i] >> 4) & 0x0F;
      final lo = msgHash[i] & 0x0F;
      nibs[i * 2] = hi;
      nibs[i * 2 + 1] = lo;
      checksum += (15 - hi) + (15 - lo);
    }
    nibs[64] = (checksum >> 8) & 0x0F;
    nibs[65] = (checksum >> 4) & 0x0F;
    nibs[66] = checksum & 0x0F;
    return nibs;
  }

  static Uint8List _pqChainStep(Uint8List cur, int leafIdx, int chainIdx, int step) {
    final buf = Uint8List(48);
    buf.setRange(0, 10, utf8.encode('QP-PQ-STEP'));
    _pqWriteLe32(buf, 10, leafIdx);
    buf[14] = chainIdx & 0xFF;
    buf[15] = step & 0xFF;
    buf.setRange(16, 48, cur);
    return sha3_256(buf);
  }

  static Uint8List _pqOtsSecret(Uint8List privateKey, int leafIdx, int chainIdx) {
    final buf = Uint8List(46);
    buf.setRange(0, 9, utf8.encode('QP-PQ-OTS'));
    buf.setRange(9, 41, privateKey);
    _pqWriteLe32(buf, 41, leafIdx);
    buf[45] = chainIdx & 0xFF;
    return sha3_256(buf);
  }

  static Uint8List _pqMerkleNode(Uint8List left, Uint8List right) {
    final buf = Uint8List(74);
    buf.setRange(0, 10, utf8.encode('QP-PQ-NODE'));
    buf.setRange(10, 42, left);
    buf.setRange(42, 74, right);
    return sha3_256(buf);
  }

  static Uint8List _pqLeafHash(Uint8List privateKey, int leafIdx) {
    final buf = Uint8List(14 + pqWotsChains * 32);
    buf.setRange(0, 10, utf8.encode('QP-PQ-LEAF'));
    _pqWriteLe32(buf, 10, leafIdx);
    var off = 14;
    for (var c = 0; c < pqWotsChains; c++) {
      var cur = _pqOtsSecret(privateKey, leafIdx, c);
      for (var s = 0; s < pqWotsMaxSteps; s++) {
        cur = _pqChainStep(cur, leafIdx, c, s);
      }
      buf.setRange(off, off + 32, cur);
      off += 32;
    }
    return sha3_256(buf);
  }

  static List<Uint8List> _pqBuildMerkleTree(Uint8List privateKey) {
    final nodes = List<Uint8List>.filled(2 * pqLeafCount, Uint8List(32));
    for (var i = 0; i < pqLeafCount; i++) {
      nodes[pqLeafCount + i] = _pqLeafHash(privateKey, i);
    }
    for (var i = pqLeafCount - 1; i >= 1; i--) {
      nodes[i] = _pqMerkleNode(nodes[2 * i], nodes[2 * i + 1]);
    }
    return nodes;
  }

  static Uint8List derivePqPublicKey(Uint8List privateKey) {
    if (privateKey.length != 32) {
      throw ArgumentError('QuickPay PQ private key must be 32 bytes');
    }
    final tree = _pqBuildMerkleTree(privateKey);
    final out = Uint8List(33);
    out[0] = 0x03;
    out.setRange(1, 33, tree[1]);
    return out;
  }

  static String signPqSha3(Uint8List privateKey, List<int> message, {int? leafIdx}) {
    if (privateKey.length != 32) {
      throw ArgumentError('QuickPay PQ private key must be 32 bytes');
    }
    final idxVal = (leafIdx ?? _pqReadLe32(sha3_256(message), 0)) % pqLeafCount;
    final nibs = _pqMessageNibbles(message);
    final tree = _pqBuildMerkleTree(privateKey);

    final out = Uint8List(4 + pqWotsChains * 32 + pqTreeDepth * 32);
    _pqWriteLe32(out, 0, idxVal);
    var off = 4;
    for (var c = 0; c < pqWotsChains; c++) {
      var cur = _pqOtsSecret(privateKey, idxVal, c);
      for (var s = 0; s < nibs[c]; s++) {
        cur = _pqChainStep(cur, idxVal, c, s);
      }
      out.setRange(off, off + 32, cur);
      off += 32;
    }

    var nodeIdx = pqLeafCount + idxVal;
    for (var level = 0; level < pqTreeDepth; level++) {
      final sib = nodeIdx ^ 1;
      out.setRange(off, off + 32, tree[sib]);
      off += 32;
      nodeIdx >>= 1;
    }
    return bytesToHex(out);
  }

  static bool verifyPqSha3(String pubkeyHex, List<int> message, String sigHex) {
    if (message.isEmpty || !isPqPubkeyHex(pubkeyHex) || sigHex.length != pqSigHexLen) {
      return false;
    }
    try {
      final pk = hexToBytes(pubkeyHex);
      final sig = hexToBytes(sigHex);
      if (pk.length != 33 || pk[0] != 0x03 || sig.length != pqSigHexLen ~/ 2) {
        return false;
      }
      final leafIdx = _pqReadLe32(sig, 0);
      if (leafIdx >= pqLeafCount) return false;

      final nibs = _pqMessageNibbles(message);
      final leafBuf = Uint8List(14 + pqWotsChains * 32);
      leafBuf.setRange(0, 10, utf8.encode('QP-PQ-LEAF'));
      leafBuf.setRange(10, 14, sig.sublist(0, 4));
      var ptr = 4;
      var lOff = 14;
      for (var c = 0; c < pqWotsChains; c++) {
        var cur = Uint8List.fromList(sig.sublist(ptr, ptr + 32));
        ptr += 32;
        for (var s = nibs[c]; s < pqWotsMaxSteps; s++) {
          cur = _pqChainStep(cur, leafIdx, c, s);
        }
        leafBuf.setRange(lOff, lOff + 32, cur);
        lOff += 32;
      }

      var curNode = sha3_256(leafBuf);
      var pos = leafIdx;
      for (var level = 0; level < pqTreeDepth; level++) {
        final sib = Uint8List.fromList(sig.sublist(ptr, ptr + 32));
        ptr += 32;
        curNode = ((pos & 1) == 0) ? _pqMerkleNode(curNode, sib) : _pqMerkleNode(sib, curNode);
        pos >>= 1;
      }

      var diff = 0;
      for (var i = 0; i < 32; i++) {
        diff |= (curNode[i] ^ pk[1 + i]);
      }
      return diff == 0;
    } catch (_) {
      return false;
    }
  }
}

class _EdPoint {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
  const _EdPoint(this.x, this.y, this.z, this.t);
}
