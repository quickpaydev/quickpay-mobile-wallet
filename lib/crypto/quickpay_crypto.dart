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
  static const List<int> _keccakRndcLo = [
    0x00000001, 0x00008082, 0x0000808a, 0x80008000,
    0x0000808b, 0x80000001, 0x80008081, 0x00008009,
    0x0000008a, 0x00000088, 0x80008009, 0x8000000a,
    0x8000808b, 0x0000008b, 0x00008089, 0x00008003,
    0x00008002, 0x00000080, 0x0000800a, 0x8000000a,
    0x80008081, 0x00008080, 0x80000001, 0x80008008,
  ];
  static const List<int> _keccakRndcHi = [
    0x00000000, 0x00000000, 0x80000000, 0x80000000,
    0x00000000, 0x00000000, 0x80000000, 0x80000000,
    0x00000000, 0x00000000, 0x00000000, 0x00000000,
    0x00000000, 0x80000000, 0x80000000, 0x80000000,
    0x80000000, 0x80000000, 0x00000000, 0x80000000,
    0x80000000, 0x80000000, 0x00000000, 0x80000000,
  ];

  // Zero-allocation 64-bit split-lane Keccak (lo, hi uint32 pairs in st[0..49]).
  static void _keccakF(Uint32List st, Uint32List bc) {
    for (var round = 0; round < 24; round++) {
      for (var i = 0; i < 5; i++) {
        final p = i * 2;
        bc[p] = st[p] ^ st[p + 10] ^ st[p + 20] ^ st[p + 30] ^ st[p + 40];
        bc[p + 1] = st[p + 1] ^ st[p + 11] ^ st[p + 21] ^ st[p + 31] ^ st[p + 41];
      }
      for (var i = 0; i < 5; i++) {
        final prev = ((i + 4) % 5) * 2;
        final next = ((i + 1) % 5) * 2;
        final nLo = bc[next];
        final nHi = bc[next + 1];
        final tLo = bc[prev] ^ ((nLo << 1) | (nHi >>> 31));
        final tHi = bc[prev + 1] ^ ((nHi << 1) | (nLo >>> 31));
        for (var j = i * 2; j < 50; j += 10) {
          st[j] ^= tLo;
          st[j + 1] ^= tHi;
        }
      }
      var tLo = st[2];
      var tHi = st[3];
      for (var i = 0; i < 24; i++) {
        final j = _keccakPiln[i] * 2;
        final bLo = st[j];
        final bHi = st[j + 1];
        final s = _keccakRotc[i];
        if (s < 32) {
          st[j] = (tLo << s) | (tHi >>> (32 - s));
          st[j + 1] = (tHi << s) | (tLo >>> (32 - s));
        } else {
          final k = s - 32;
          if (k == 0) {
            st[j] = tHi;
            st[j + 1] = tLo;
          } else {
            st[j] = (tHi << k) | (tLo >>> (32 - k));
            st[j + 1] = (tLo << k) | (tHi >>> (32 - k));
          }
        }
        tLo = bLo;
        tHi = bHi;
      }
      for (var j = 0; j < 50; j += 10) {
        for (var i = 0; i < 10; i++) {
          bc[i] = st[j + i];
        }
        for (var i = 0; i < 5; i++) {
          final i0 = i * 2;
          final i1 = ((i + 1) % 5) * 2;
          final i2 = ((i + 2) % 5) * 2;
          st[j + i0] = bc[i0] ^ ((~bc[i1]) & bc[i2]);
          st[j + i0 + 1] = bc[i0 + 1] ^ ((~bc[i1 + 1]) & bc[i2 + 1]);
        }
      }
      st[0] ^= _keccakRndcLo[round];
      st[1] ^= _keccakRndcHi[round];
    }
  }

  static void _sha3Into(
    List<int> data,
    int outLenBytes,
    Uint8List out,
    int outOff, [
    Uint32List? st,
    Uint32List? bc,
    Uint8List? block,
  ]) {
    final rate = 200 - 2 * outLenBytes;
    final state = st ?? Uint32List(50);
    if (st != null) state.fillRange(0, 50, 0);
    final scratch = bc ?? Uint32List(10);
    final blk = block ?? Uint8List(rate);
    final rateWords = rate >> 3;
    var offset = 0;
    while (offset + rate <= data.length) {
      for (var i = 0; i < rateWords; i++) {
        final b = offset + i * 8;
        final w = i * 2;
        state[w] ^= data[b] |
            (data[b + 1] << 8) |
            (data[b + 2] << 16) |
            (data[b + 3] << 24);
        state[w + 1] ^= data[b + 4] |
            (data[b + 5] << 8) |
            (data[b + 6] << 16) |
            (data[b + 7] << 24);
      }
      _keccakF(state, scratch);
      offset += rate;
    }
    final rem = data.length - offset;
    if (block != null) blk.fillRange(0, rate, 0);
    for (var i = 0; i < rem; i++) {
      blk[i] = data[offset + i];
    }
    blk[rem] ^= 0x06;
    blk[rate - 1] ^= 0x80;
    for (var i = 0; i < rateWords; i++) {
      final b = i * 8;
      final w = i * 2;
      state[w] ^= blk[b] |
          (blk[b + 1] << 8) |
          (blk[b + 2] << 16) |
          (blk[b + 3] << 24);
      state[w + 1] ^= blk[b + 4] |
          (blk[b + 5] << 8) |
          (blk[b + 6] << 16) |
          (blk[b + 7] << 24);
    }
    _keccakF(state, scratch);

    final outWords = outLenBytes >> 3;
    for (var i = 0; i < outWords; i++) {
      final w = i * 2;
      final lo = state[w];
      final hi = state[w + 1];
      final b = outOff + i * 8;
      out[b] = lo & 0xFF;
      out[b + 1] = (lo >> 8) & 0xFF;
      out[b + 2] = (lo >> 16) & 0xFF;
      out[b + 3] = (lo >> 24) & 0xFF;
      out[b + 4] = hi & 0xFF;
      out[b + 5] = (hi >> 8) & 0xFF;
      out[b + 6] = (hi >> 16) & 0xFF;
      out[b + 7] = (hi >> 24) & 0xFF;
    }
  }

  static Uint8List _sha3(List<int> data, int outLenBytes) {
    final out = Uint8List(outLenBytes);
    _sha3Into(data, outLenBytes, out, 0);
    return out;
  }

  static Uint8List sha3_256(List<int> data) => _sha3(data, 32);
  static Uint8List sha3_512(List<int> data) => _sha3(data, 64);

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

  static const int mainnetAddressPrefixByte = 0x3a;
  static const int testnetAddressPrefixByte = 0x78;

  static int addressPrefixByteForNetwork(String network) =>
      network == 'mainnet' ? mainnetAddressPrefixByte : testnetAddressPrefixByte;

  static int _rotr32(int x, int n) => ((x & 0xffffffff) >>> n) | ((x << (32 - n)) & 0xffffffff);
  static int _rotl32(int x, int n) => ((x << n) & 0xffffffff) | ((x & 0xffffffff) >>> (32 - n));

  static int _loadLe32(Uint8List b, int off) =>
      (b[off] & 0xff) |
      ((b[off + 1] & 0xff) << 8) |
      ((b[off + 2] & 0xff) << 16) |
      ((b[off + 3] & 0xff) << 24);

  static void _storeLe32(Uint8List b, int off, int v) {
    b[off] = v & 0xff;
    b[off + 1] = (v >> 8) & 0xff;
    b[off + 2] = (v >> 16) & 0xff;
    b[off + 3] = (v >> 24) & 0xff;
  }

  static void _blake2sCompress(List<int> h, Uint8List block, int t, bool last) {
    const iv = [
      0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
      0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ];
    const sigma = [
      [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
      [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
      [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
      [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
      [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
      [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
      [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
      [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
      [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
      [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    ];
    final m = List<int>.generate(16, (i) => _loadLe32(block, i * 4));
    final v = List<int>.filled(16, 0);
    for (var i = 0; i < 8; i++) {
      v[i] = h[i];
      v[i + 8] = iv[i];
    }
    v[12] ^= t & 0xffffffff;
    v[13] ^= (t ~/ 0x100000000) & 0xffffffff;
    if (last) v[14] = (~v[14]) & 0xffffffff;

    void g(int a, int b, int c, int d, int x, int y) {
      v[a] = (v[a] + v[b] + x) & 0xffffffff;
      v[d] = _rotr32(v[d] ^ v[a], 16);
      v[c] = (v[c] + v[d]) & 0xffffffff;
      v[b] = _rotr32(v[b] ^ v[c], 12);
      v[a] = (v[a] + v[b] + y) & 0xffffffff;
      v[d] = _rotr32(v[d] ^ v[a], 8);
      v[c] = (v[c] + v[d]) & 0xffffffff;
      v[b] = _rotr32(v[b] ^ v[c], 7);
    }

    for (var r = 0; r < 10; r++) {
      final s = sigma[r];
      g(0, 4, 8, 12, m[s[0]], m[s[1]]);
      g(1, 5, 9, 13, m[s[2]], m[s[3]]);
      g(2, 6, 10, 14, m[s[4]], m[s[5]]);
      g(3, 7, 11, 15, m[s[6]], m[s[7]]);
      g(0, 5, 10, 15, m[s[8]], m[s[9]]);
      g(1, 6, 11, 12, m[s[10]], m[s[11]]);
      g(2, 7, 8, 13, m[s[12]], m[s[13]]);
      g(3, 4, 9, 14, m[s[14]], m[s[15]]);
    }
    for (var i = 0; i < 8; i++) {
      h[i] = (h[i] ^ v[i] ^ v[i + 8]) & 0xffffffff;
    }
  }

  static Uint8List blake2s256(Uint8List data) {
    final h = [
      0x6A09E667 ^ 0x01010020,
      0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
      0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ];
    var t = 0;
    var offset = 0;
    while (data.length - offset > 64) {
      t += 64;
      _blake2sCompress(h, data.sublist(offset, offset + 64), t, false);
      offset += 64;
    }
    final lastBlock = Uint8List(64);
    final rem = data.length - offset;
    if (rem > 0) lastBlock.setRange(0, rem, data, offset);
    t += rem;
    _blake2sCompress(h, lastBlock, t, true);
    final out = Uint8List(32);
    for (var i = 0; i < 8; i++) _storeLe32(out, i * 4, h[i]);
    return out;
  }

  static Uint8List ripemd160(Uint8List data) {
    const rl = [
      0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
      7,4,13,1,10,6,15,3,12,0,9,5,2,14,11,8,
      3,10,14,4,9,15,8,1,2,7,0,6,13,11,5,12,
      1,9,11,10,0,8,12,4,13,3,7,15,14,5,6,2,
      4,0,5,9,7,12,2,10,14,1,3,8,11,6,15,13,
    ];
    const rr = [
      5,14,7,0,9,2,11,4,13,6,15,8,1,10,3,12,
      6,11,3,7,0,13,5,10,14,15,8,12,4,9,1,2,
      15,5,1,3,7,14,6,9,11,8,12,2,10,0,4,13,
      8,6,4,1,3,11,15,0,5,12,2,13,9,7,10,14,
      12,15,10,4,1,5,8,7,6,2,13,14,0,3,9,11,
    ];
    const sl = [
      11,14,15,12,5,8,7,9,11,13,14,15,6,7,9,8,
      7,6,8,13,11,9,7,15,7,12,15,9,11,7,13,12,
      11,13,6,7,14,9,13,15,14,8,13,6,5,12,7,5,
      11,12,14,15,14,15,9,8,9,14,5,6,8,6,5,12,
      9,15,5,11,6,8,13,12,5,12,13,14,11,8,5,6,
    ];
    const sr = [
      8,9,9,11,13,15,15,5,7,7,8,11,14,14,12,6,
      9,13,15,7,12,8,9,11,7,7,12,7,6,15,13,11,
      9,7,15,11,8,6,6,14,12,13,5,14,13,13,7,5,
      15,5,8,11,14,14,6,14,6,9,12,9,12,5,15,8,
      8,5,12,9,12,5,14,6,8,13,6,5,15,13,11,11,
    ];
    const kl = [0x00000000, 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xA953FD4E];
    const kr = [0x50A28BE6, 0x5C4DD124, 0x6D703EF3, 0x7A6D76E9, 0x00000000];
    int f(int r, int a, int b, int c) {
      if (r == 0) return a ^ b ^ c;
      if (r == 1) return (a & b) | ((~a) & c);
      if (r == 2) return (a | (~b)) ^ c;
      if (r == 3) return (a & c) | (b & (~c));
      return a ^ (b | (~c));
    }

    final padLen = ((data.length + 9 + 63) ~/ 64) * 64;
    final buf = Uint8List(padLen);
    buf.setRange(0, data.length, data);
    buf[data.length] = 0x80;
    final bitLen = data.length * 8;
    _storeLe32(buf, padLen - 8, bitLen & 0xffffffff);
    _storeLe32(buf, padLen - 4, (bitLen ~/ 0x100000000) & 0xffffffff);

    final state = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0];
    for (var off = 0; off < padLen; off += 64) {
      final x = List<int>.generate(16, (i) => _loadLe32(buf, off + i * 4));
      var al = state[0], bl = state[1], cl = state[2], dl = state[3], el = state[4];
      var ar = state[0], br = state[1], cr = state[2], dr = state[3], er = state[4];
      for (var j = 0; j < 80; j++) {
        final r = j ~/ 16;
        final tl = (_rotl32((al + f(r, bl, cl, dl) + x[rl[j]] + kl[r]) & 0xffffffff, sl[j]) + el) & 0xffffffff;
        al = el; el = dl; dl = _rotl32(cl, 10); cl = bl; bl = tl;
        final tr = (_rotl32((ar + f(4 - r, br, cr, dr) + x[rr[j]] + kr[r]) & 0xffffffff, sr[j]) + er) & 0xffffffff;
        ar = er; er = dr; dr = _rotl32(cr, 10); cr = br; br = tr;
      }
      final t = (state[1] + cl + dr) & 0xffffffff;
      state[1] = (state[2] + dl + er) & 0xffffffff;
      state[2] = (state[3] + el + ar) & 0xffffffff;
      state[3] = (state[4] + al + br) & 0xffffffff;
      state[4] = (state[0] + bl + cr) & 0xffffffff;
      state[0] = t;
    }
    final out = Uint8List(20);
    for (var i = 0; i < 5; i++) _storeLe32(out, i * 4, state[i]);
    return out;
  }

  static bool _isLegacyQhFormat(String addr) {
    if (addr.length < 26 || addr.length > 64 || !addr.startsWith('Qh')) return false;
    final raw = base58Decode(addr.substring(2));
    if (raw == null || raw.length != 24) return false;
    final p20 = raw.sublist(0, 20);
    final expected = hash256(p20);
    for (var i = 0; i < 4; i++) {
      if (raw[20 + i] != expected[i]) return false;
    }
    return true;
  }

  static bool isValidQkhAddress(String addr, {String? network}) {
    if (addr.length < 26 || addr.length > 64) return false;
    if (network == 'mainnet') {
      final raw = base58Decode(addr);
      return raw != null && raw.length == 25 && raw[0] == mainnetAddressPrefixByte;
    }
    if (_isLegacyQhFormat(addr)) return true;
    final raw = base58Decode(addr);
    if (raw == null || raw.length != 25) return false;
    if (network == 'testnet') return raw[0] == testnetAddressPrefixByte || raw[0] == 0x02;
    return raw[0] == mainnetAddressPrefixByte || raw[0] == testnetAddressPrefixByte || raw[0] == 0x02;
  }

  static String deriveQkhAddress(Uint8List pubkeyBytes, {int prefixByte = testnetAddressPrefixByte}) {
    if (pubkeyBytes.isEmpty) {
      throw ArgumentError('Public key bytes cannot be empty');
    }
    if (prefixByte != mainnetAddressPrefixByte && prefixByte != testnetAddressPrefixByte && prefixByte != 0x02) {
      throw ArgumentError('QKH address prefix byte must be 0x3a (Mainnet) or 0x78/0x02 (Testnet)');
    }
    final d1 = blake2s256(pubkeyBytes);
    final d2 = blake2s256(d1);
    final r160 = ripemd160(d2);
    final raw25b = Uint8List(25);
    raw25b[0] = prefixByte;
    raw25b.setRange(1, 21, r160);
    raw25b.setRange(21, 25, d2.sublist(0, 4));
    return base58Encode(raw25b);
  }

  static String deriveLegacyQhAddress(Uint8List pubkeyBytes) {
    final h = hash256(pubkeyBytes);
    final p20 = h.sublist(0, 20);
    final csum = hash256(p20);
    final payload = Uint8List(24);
    payload.setRange(0, 20, p20);
    payload.setRange(20, 24, csum.sublist(0, 4));
    return 'Qh${base58Encode(payload)}';
  }

  static bool pubkeyMatchesQkhAddress(Uint8List pubkeyBytes, String addr, {String? network}) {
    if (!isValidQkhAddress(addr, network: network)) return false;
    if (_isLegacyQhFormat(addr)) {
      return deriveLegacyQhAddress(pubkeyBytes) == addr;
    }
    final raw = base58Decode(addr);
    if (raw == null || raw.length != 25) return false;
    return deriveQkhAddress(pubkeyBytes, prefixByte: raw[0]) == addr;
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

  static final Uint8List _pqStepTag = Uint8List.fromList(utf8.encode('QP-PQ-STEP'));
  static final Uint8List _pqOtsTag = Uint8List.fromList(utf8.encode('QP-PQ-OTS'));
  static final Uint8List _pqNodeTag = Uint8List.fromList(utf8.encode('QP-PQ-NODE'));
  static final Uint8List _pqLeafTag = Uint8List.fromList(utf8.encode('QP-PQ-LEAF'));

  static Uint8List _pqChainStep(Uint8List cur, int leafIdx, int chainIdx, int step) {
    final buf = Uint8List(48);
    buf.setRange(0, 10, _pqStepTag);
    _pqWriteLe32(buf, 10, leafIdx);
    buf[14] = chainIdx & 0xFF;
    buf[15] = step & 0xFF;
    buf.setRange(16, 48, cur);
    return sha3_256(buf);
  }

  static Uint8List _pqMerkleNode(Uint8List left, Uint8List right) {
    final buf = Uint8List(74);
    buf.setRange(0, 10, _pqNodeTag);
    buf.setRange(10, 42, left);
    buf.setRange(42, 74, right);
    return sha3_256(buf);
  }

  static const int pqTreeFlatBytes = 2 * pqLeafCount * 32; // 8192 bytes

  static Uint8List buildPqMerkleTreeFlat(Uint8List privateKey) {
    if (privateKey.length != 32) {
      throw ArgumentError('QuickPay PQ private key must be 32 bytes');
    }
    final flat = Uint8List(pqTreeFlatBytes);
    final otsBuf = Uint8List(46)..setRange(0, 9, _pqOtsTag)..setRange(9, 41, privateKey);
    final stepBuf = Uint8List(48)..setRange(0, 10, _pqStepTag);
    final leafBuf = Uint8List(14 + pqWotsChains * 32)..setRange(0, 10, _pqLeafTag);
    final nodeBuf = Uint8List(74)..setRange(0, 10, _pqNodeTag);
    final st = Uint32List(50);
    final bc = Uint32List(10);
    final blk = Uint8List(136);

    for (var i = 0; i < pqLeafCount; i++) {
      _pqWriteLe32(otsBuf, 41, i);
      _pqWriteLe32(stepBuf, 10, i);
      _pqWriteLe32(leafBuf, 10, i);
      var off = 14;
      for (var c = 0; c < pqWotsChains; c++) {
        otsBuf[45] = c & 0xFF;
        _sha3Into(otsBuf, 32, stepBuf, 16, st, bc, blk);
        stepBuf[14] = c & 0xFF;
        for (var s = 0; s < pqWotsMaxSteps; s++) {
          stepBuf[15] = s & 0xFF;
          _sha3Into(stepBuf, 32, stepBuf, 16, st, bc, blk);
        }
        leafBuf.setRange(off, off + 32, stepBuf, 16);
        off += 32;
      }
      _sha3Into(leafBuf, 32, flat, (pqLeafCount + i) * 32, st, bc, blk);
    }
    for (var i = pqLeafCount - 1; i >= 1; i--) {
      final lOff = (2 * i) * 32;
      final rOff = (2 * i + 1) * 32;
      nodeBuf.setRange(10, 42, flat, lOff);
      nodeBuf.setRange(42, 74, flat, rOff);
      _sha3Into(nodeBuf, 32, flat, i * 32, st, bc, blk);
    }
    return flat;
  }

  static Uint8List derivePqPublicKey(Uint8List privateKey) {
    final flat = buildPqMerkleTreeFlat(privateKey);
    final out = Uint8List(33);
    out[0] = 0x03;
    out.setRange(1, 33, flat, 32);
    return out;
  }

  static (Uint8List pubkey, Uint8List treeFlat) derivePqKeyAndTree(Uint8List privateKey) {
    final flat = buildPqMerkleTreeFlat(privateKey);
    final pub = Uint8List(33);
    pub[0] = 0x03;
    pub.setRange(1, 33, flat, 32);
    return (pub, flat);
  }

  static String signPqSha3(
    Uint8List privateKey,
    List<int> message, {
    int? leafIdx,
    Uint8List? cachedTreeFlat,
  }) {
    if (privateKey.length != 32) {
      throw ArgumentError('QuickPay PQ private key must be 32 bytes');
    }
    final int idxVal;
    if (leafIdx != null) {
      if (leafIdx < 0 || leafIdx >= pqLeafCount) {
        throw RangeError.range(leafIdx, 0, pqLeafCount - 1, 'leafIdx');
      }
      idxVal = leafIdx;
    } else {
      idxVal = _pqReadLe32(sha3_256(message), 0) % pqLeafCount;
    }
    final nibs = _pqMessageNibbles(message);
    final flat = (cachedTreeFlat != null && cachedTreeFlat.length == pqTreeFlatBytes)
        ? cachedTreeFlat
        : buildPqMerkleTreeFlat(privateKey);

    final out = Uint8List(4 + pqWotsChains * 32 + pqTreeDepth * 32);
    _pqWriteLe32(out, 0, idxVal);

    final otsBuf = Uint8List(46)..setRange(0, 9, _pqOtsTag)..setRange(9, 41, privateKey);
    _pqWriteLe32(otsBuf, 41, idxVal);
    final stepBuf = Uint8List(48)..setRange(0, 10, _pqStepTag);
    _pqWriteLe32(stepBuf, 10, idxVal);
    final st = Uint32List(50);
    final bc = Uint32List(10);
    final blk = Uint8List(136);

    var off = 4;
    for (var c = 0; c < pqWotsChains; c++) {
      otsBuf[45] = c & 0xFF;
      _sha3Into(otsBuf, 32, stepBuf, 16, st, bc, blk);
      stepBuf[14] = c & 0xFF;
      for (var s = 0; s < nibs[c]; s++) {
        stepBuf[15] = s & 0xFF;
        _sha3Into(stepBuf, 32, stepBuf, 16, st, bc, blk);
      }
      out.setRange(off, off + 32, stepBuf, 16);
      off += 32;
    }

    var nodeIdx = pqLeafCount + idxVal;
    for (var level = 0; level < pqTreeDepth; level++) {
      final sib = nodeIdx ^ 1;
      out.setRange(off, off + 32, flat, sib * 32);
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

  static const String qplTagUpgrade =
      'f676076dc59417166c164a3a012d586708cdbfdfe0b7c4dae21c8dd17ef8a239';
  static const String qplTag256 =
      'c24dc3ffca42b79432e7cb27adaead3510c4713db557d98da298f54109b4686a';

  static Uint8List sha256(List<int> data) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    int rotr(int x, int n) => ((x & 0xffffffff) >>> n) | ((x << (32 - n)) & 0xffffffff);
    final st = <int>[
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    final msg = <int>[...data, 0x80];
    while (msg.length % 64 != 56) {
      msg.add(0);
    }
    final bitLen = data.length * 8;
    for (var i = 7; i >= 0; i--) {
      msg.add((bitLen >> (i * 8)) & 0xff);
    }
    final w = List<int>.filled(64, 0);
    for (var off = 0; off < msg.length; off += 64) {
      for (var i = 0; i < 16; i++) {
        final j = off + i * 4;
        w[i] = ((msg[j] << 24) | (msg[j + 1] << 16) | (msg[j + 2] << 8) | msg[j + 3]) & 0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ ((w[i - 15] & 0xffffffff) >>> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ ((w[i - 2] & 0xffffffff) >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }
      var a = st[0], b = st[1], c = st[2], d = st[3];
      var e = st[4], f = st[5], g = st[6], h = st[7];
      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }
      st[0] = (st[0] + a) & 0xffffffff;
      st[1] = (st[1] + b) & 0xffffffff;
      st[2] = (st[2] + c) & 0xffffffff;
      st[3] = (st[3] + d) & 0xffffffff;
      st[4] = (st[4] + e) & 0xffffffff;
      st[5] = (st[5] + f) & 0xffffffff;
      st[6] = (st[6] + g) & 0xffffffff;
      st[7] = (st[7] + h) & 0xffffffff;
    }
    final out = Uint8List(32);
    for (var i = 0; i < 8; i++) {
      out[i * 4] = (st[i] >>> 24) & 0xff;
      out[i * 4 + 1] = (st[i] >>> 16) & 0xff;
      out[i * 4 + 2] = (st[i] >>> 8) & 0xff;
      out[i * 4 + 3] = st[i] & 0xff;
    }
    return out;
  }

  static String buildQplUpgradeToField({
    required String networkVersion,
    required String fromAddr,
    required String currentPubkeyHex,
    required int epoch,
    required String newPubkeyHex,
    required String refTxid,
  }) {
    final curLower = currentPubkeyHex.toLowerCase();
    final newLower = newPubkeyHex.toLowerCase();
    final refLower = refTxid.toLowerCase();
    final chkBytes = sha256(utf8.encode(curLower));
    final chk8 = bytesToHex(chkBytes.sublist(0, 4));
    final pre = 'QPL-UPGRADE-V1|$networkVersion|$fromAddr|$epoch|$newLower|$refLower|256.00000000';
    final bind = bytesToHex(sha3_256(utf8.encode(pre)));
    return 'QPL-UPGRADE:QPL1.$qplTagUpgrade.$chk8.$qplTag256.$epoch.$newLower.$refLower.$bind';
  }
}

class _EdPoint {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
  const _EdPoint(this.x, this.y, this.z, this.t);
}
