import 'dart:convert';
import 'dart:typed_data';
import '../crypto/quickpay_crypto.dart';

class P2PTxQKH {
  static const String qrMutualScript = '515201';
  static const String standardScript = '76a91400';
  static const String pqStandardScript = '76a91403';
  static const String qplUpgradeScript = '76a91451';

  final String from;
  final String to;
  final String amount;
  final String fee;
  final int nonce;
  final String script;
  final String pubkey;
  String sig;

  P2PTxQKH({
    required this.from,
    required this.to,
    required this.amount,
    required this.fee,
    required this.nonce,
    required this.script,
    required this.pubkey,
    this.sig = '',
  });

  bool get isQrMutual => script == qrMutualScript;

  static BigInt parseUnits(String input) {
    final s = input.trim();
    if (s.isEmpty) return BigInt.zero;
    final neg = s.startsWith('-');
    final clean = neg ? s.substring(1) : s;
    final parts = clean.split('.');
    if (parts.length > 2) throw const FormatException('Invalid decimal');
    final whole = BigInt.parse(parts[0].isEmpty ? '0' : parts[0]);
    final fracRaw = parts.length == 2 ? parts[1] : '';
    final fracPadded = fracRaw.padRight(8, '0').substring(0, 8);
    final units = whole * BigInt.from(100000000) + BigInt.parse(fracPadded);
    return neg ? -units : units;
  }

  static String formatUnits(BigInt units) {
    final neg = units.isNegative;
    final abs = units.abs();
    final scale = BigInt.from(100000000);
    final whole = abs ~/ scale;
    final frac = (abs % scale).toString().padLeft(8, '0');
    return '${neg ? '-' : ''}$whole.$frac';
  }

  static String formatFixed8(String input) {
    final s = input.trim();
    if (s.isEmpty) throw const FormatException('Empty decimal');
    final parts = s.split('.');
    if (parts.length > 2) throw const FormatException('Invalid decimal');
    final whole = BigInt.parse(parts[0].isEmpty ? '0' : parts[0]);
    final fracRaw = parts.length == 2 ? parts[1] : '';
    final fracPadded = fracRaw.padRight(8, '0').substring(0, 8);
    return '$whole.$fracPadded';
  }

  Map<String, dynamic> toSigningJson() => {
        'amount': amount,
        'fee': fee,
        'from': from,
        'nonce': nonce,
        'pubkey': pubkey,
        'script': script,
        'to': to,
      };

  String signingPayloadJson() => jsonEncode(toSigningJson());

  List<int> signingPayloadBytes() => utf8.encode(signingPayloadJson());

  Map<String, dynamic> toJson() => {
        'amount': amount,
        'fee': fee,
        'from': from,
        'nonce': nonce,
        'pubkey': pubkey,
        'script': script,
        'sig': sig,
        'to': to,
      };

  String canonicalJson() => jsonEncode(toJson());

  String txId() => QuickPayCrypto.hash256HexUtf8(canonicalJson());

  void sign(Uint8List privateKey, {int? senderLeafIdx, Uint8List? cachedTreeFlat}) {
    if (QuickPayCrypto.isPqPubkeyHex(pubkey)) {
      sig = QuickPayCrypto.signPqSha3(
        privateKey,
        signingPayloadBytes(),
        leafIdx: senderLeafIdx ?? nonce,
        cachedTreeFlat: cachedTreeFlat,
      );
      return;
    }
    sig = QuickPayCrypto.signEd25519Qp(privateKey, signingPayloadBytes());
  }

  void counterSignRecipient(
    Uint8List recipientPrivKey,
    String recipientPubkeyHex, {
    int? recipientLeafIdx,
    Uint8List? cachedTreeFlat,
    bool allowUpgradedRecipient = false,
  }) {
    if (!isQrMutual) {
      throw StateError('Transaction is not a 2-party QR mutual payment');
    }
    final payerOk = QuickPayCrypto.isPqPubkeyHex(pubkey)
        ? QuickPayCrypto.verifyPqSha3(pubkey, signingPayloadBytes(), sig)
        : QuickPayCrypto.verifyEd25519Qp(pubkey, signingPayloadBytes(), sig);
    if (!payerOk) {
      throw StateError('Payer signature in QR is invalid');
    }
    if (!allowUpgradedRecipient &&
        !QuickPayCrypto.pubkeyMatchesQkhAddress(QuickPayCrypto.hexToBytes(recipientPubkeyHex), to)) {
      throw StateError('Recipient pubkey does not match transaction destination');
    }
    final aTxId = txId();
    final msg = utf8.encode(aTxId);
    final bSig = QuickPayCrypto.isPqPubkeyHex(recipientPubkeyHex)
        ? QuickPayCrypto.signPqSha3(
            recipientPrivKey,
            msg,
            leafIdx: recipientLeafIdx,
            cachedTreeFlat: cachedTreeFlat,
          )
        : QuickPayCrypto.signEd25519Qp(recipientPrivKey, msg);
    sig = '$sig$recipientPubkeyHex$bSig';
  }

  bool verifySignature() {
    final payerPq = QuickPayCrypto.isPqPubkeyHex(pubkey);
    if (!isQrMutual) {
      return payerPq
          ? QuickPayCrypto.verifyPqSha3(pubkey, signingPayloadBytes(), sig)
          : QuickPayCrypto.verifyEd25519Qp(pubkey, signingPayloadBytes(), sig);
    }
    final aSigLen = payerPq ? QuickPayCrypto.pqSigHexLen : 128;
    if (sig.length <= aSigLen + 66) return false;
    final aSig = sig.substring(0, aSigLen);
    final payerOk = payerPq
        ? QuickPayCrypto.verifyPqSha3(pubkey, signingPayloadBytes(), aSig)
        : QuickPayCrypto.verifyEd25519Qp(pubkey, signingPayloadBytes(), aSig);
    if (!payerOk) return false;

    final rest = sig.substring(aSigLen);
    var bPubLen = 0;
    for (final cand in const [66, 64, 130]) {
      if (rest.length > cand) {
        final candPub = rest.substring(0, cand);
        final candSig = rest.substring(cand);
        final expectLen = QuickPayCrypto.isPqPubkeyHex(candPub) ? QuickPayCrypto.pqSigHexLen : 128;
        if (candSig.length == expectLen) {
          bPubLen = cand;
          break;
        }
      }
    }
    if (bPubLen == 0) return false;
    final bPub = rest.substring(0, bPubLen);
    final bSig = rest.substring(bPubLen);
    try {
      if (!QuickPayCrypto.pubkeyMatchesQkhAddress(QuickPayCrypto.hexToBytes(bPub), to)) {
        return false;
      }
    } catch (_) {
      return false;
    }
    final txA = P2PTxQKH(
      from: from,
      to: to,
      amount: amount,
      fee: fee,
      nonce: nonce,
      script: script,
      pubkey: pubkey,
      sig: aSig,
    );
    final msg = utf8.encode(txA.txId());
    return QuickPayCrypto.isPqPubkeyHex(bPub)
        ? QuickPayCrypto.verifyPqSha3(bPub, msg, bSig)
        : QuickPayCrypto.verifyEd25519Qp(bPub, msg, bSig);
  }

  String toQrPayload() {
    String tlv(String tag, String val) {
      if (val.length > 99999) {
        throw ArgumentError('TLV field exceeds 99999 bytes for tag $tag');
      }
      return '$tag${val.length.toString().padLeft(5, '0')}$val';
    }

    final body = tlv('00', '01') +
        tlv('01', amount) +
        tlv('02', fee) +
        tlv('03', from) +
        tlv('04', nonce.toString()) +
        tlv('05', pubkey) +
        tlv('06', script) +
        tlv('07', sig) +
        tlv('08', to);
    final crc = QuickPayCrypto.hash256HexUtf8('${body}6300004').substring(0, 4);
    return 'QPQR-R:$body${tlv('63', crc)}';
  }

  static const _base45Alphabet = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ \$%*+-./:';

  static String _base45Encode(Uint8List data) {
    final buf = StringBuffer();
    for (var i = 0; i < data.length; i += 2) {
      if (i + 1 < data.length) {
        var v = (data[i] << 8) | data[i + 1];
        final c = v % 45;
        v ~/= 45;
        final d = v % 45;
        final e = v ~/ 45;
        buf.write(_base45Alphabet[c]);
        buf.write(_base45Alphabet[d]);
        buf.write(_base45Alphabet[e]);
      } else {
        final v = data[i];
        buf.write(_base45Alphabet[v % 45]);
        buf.write(_base45Alphabet[v ~/ 45]);
      }
    }
    return buf.toString();
  }

  String toQrBarcodeString() {
    final usePqQr = QuickPayCrypto.isPqPubkeyHex(pubkey) ||
        sig.length > 999 ||
        pubkey.length > 999 ||
        from.length > 999 ||
        to.length > 999 ||
        script.length > 999;
    if (!usePqQr) return toQrPayload();

    final out = <int>[0x01];
    void pushStr(String s) {
      final b = utf8.encode(s);
      if (b.length > 255) throw ArgumentError('Field exceeds compact QR limit');
      out.add(b.length);
      out.addAll(b);
    }
    void pushBytes1(Uint8List b) {
      if (b.length > 255) throw ArgumentError('Bytes field exceeds compact QR limit');
      out.add(b.length);
      out.addAll(b);
    }
    pushStr(from);
    pushStr(to);
    pushStr(amount);
    pushStr(fee);
    for (var i = 0; i < 8; i++) {
      out.add((nonce >> (8 * i)) & 0xFF);
    }
    pushBytes1(QuickPayCrypto.hexToBytes(script));
    pushBytes1(QuickPayCrypto.hexToBytes(pubkey));
    final sigBytes = QuickPayCrypto.hexToBytes(sig);
    if (sigBytes.length > 65535) throw ArgumentError('Signature exceeds compact QR limit');
    out.add(sigBytes.length & 0xFF);
    out.add((sigBytes.length >> 8) & 0xFF);
    out.addAll(sigBytes);
    final h = QuickPayCrypto.hash256(out);
    out.addAll(h.sublist(0, 4));
    return 'QPQR-R:B${_base45Encode(Uint8List.fromList(out))}';
  }

  static Uint8List _base45Decode(String s) {
    final out = <int>[];
    var i = 0;
    while (i < s.length) {
      final rem = s.length - i;
      if (rem >= 3) {
        final c = _base45Alphabet.indexOf(s[i]);
        final d = _base45Alphabet.indexOf(s[i + 1]);
        final e = _base45Alphabet.indexOf(s[i + 2]);
        if (c < 0 || d < 0 || e < 0) throw const FormatException('Invalid Base45 char');
        final v = c + 45 * d + 2025 * e;
        if (v > 65535) throw const FormatException('Base45 overflow');
        out.add((v >> 8) & 0xFF);
        out.add(v & 0xFF);
        i += 3;
      } else if (rem == 2) {
        final c = _base45Alphabet.indexOf(s[i]);
        final d = _base45Alphabet.indexOf(s[i + 1]);
        if (c < 0 || d < 0) throw const FormatException('Invalid Base45 char');
        final v = c + 45 * d;
        if (v > 255) throw const FormatException('Base45 byte overflow');
        out.add(v);
        i += 2;
      } else {
        throw const FormatException('Invalid Base45 length');
      }
    }
    return Uint8List.fromList(out);
  }

  static P2PTxQKH fromQrPayload(String qrPayload) {
    final raw = qrPayload.trim();
    if (raw.startsWith('QPQR-R:B') && raw.length > 8) {
      final bytes = _base45Decode(raw.substring(8));
      if (bytes.length < 16 || bytes[0] != 0x01) {
        throw const FormatException('Invalid compact QPQR-R binary payload');
      }
      final body = bytes.sublist(0, bytes.length - 4);
      final expected = QuickPayCrypto.hash256(body);
      for (var i = 0; i < 4; i++) {
        if (bytes[bytes.length - 4 + i] != expected[i]) {
          throw const FormatException('Compact QPQR-R checksum mismatch');
        }
      }
      var pos = 1;
      final end = bytes.length - 4;
      String readStr() {
        if (pos >= end) throw const FormatException('Truncated compact QPQR-R');
        final n = bytes[pos++];
        if (pos + n > end) throw const FormatException('Truncated compact QPQR-R field');
        final s = utf8.decode(bytes.sublist(pos, pos + n));
        pos += n;
        return s;
      }
      Uint8List readBytes1() {
        if (pos >= end) throw const FormatException('Truncated compact QPQR-R');
        final n = bytes[pos++];
        if (pos + n > end) throw const FormatException('Truncated compact QPQR-R bytes');
        final b = bytes.sublist(pos, pos + n);
        pos += n;
        return Uint8List.fromList(b);
      }
      final fromAddr = readStr();
      final toAddr = readStr();
      final amt = readStr();
      final feeStr = readStr();
      if (pos + 8 > end) throw const FormatException('Truncated compact QPQR-R nonce');
      var nonceVal = 0;
      for (var i = 0; i < 8; i++) {
        nonceVal |= (bytes[pos++] << (8 * i));
      }
      final scriptHex = QuickPayCrypto.bytesToHex(readBytes1());
      final pubHex = QuickPayCrypto.bytesToHex(readBytes1());
      if (pos + 2 > end) throw const FormatException('Truncated compact QPQR-R sig length');
      final sigLen = bytes[pos] | (bytes[pos + 1] << 8);
      pos += 2;
      if (pos + sigLen != end) throw const FormatException('Compact QPQR-R sig length mismatch');
      final sigHex = QuickPayCrypto.bytesToHex(bytes.sublist(pos, pos + sigLen));
      return P2PTxQKH(
        from: fromAddr,
        to: toAddr,
        amount: amt,
        fee: feeStr,
        nonce: nonceVal,
        script: scriptHex,
        pubkey: pubHex,
        sig: sigHex,
      );
    }

    var isPqQr = false;
    late final String body;
    if (raw.startsWith('QPQR-R:') && raw.length > 7) {
      isPqQr = true;
      body = raw.substring(7);
    } else if (raw.startsWith('QPQR1:') && raw.length > 6) {
      body = raw.substring(6);
    } else {
      throw const FormatException('Invalid QuickPay QR payload prefix');
    }
    final lenDigits = isPqQr ? 5 : 3;
    final hdrLen = 2 + lenDigits;
    final fields = <String, String>{};
    var pos = 0;
    var crcPos = -1;
    while (pos < body.length) {
      if (pos + hdrLen > body.length) throw const FormatException('Truncated TLV');
      final tag = body.substring(pos, pos + 2);
      final lenStr = body.substring(pos + 2, pos + hdrLen);
      final len = int.parse(lenStr);
      if (pos + hdrLen + len > body.length) throw const FormatException('TLV out of bounds');
      if (fields.containsKey(tag)) throw FormatException('Duplicate TLV tag: $tag');
      if (tag == '63') crcPos = pos;
      fields[tag] = body.substring(pos + hdrLen, pos + hdrLen + len);
      pos += hdrLen + len;
    }
    for (final req in ['00', '01', '02', '03', '04', '05', '06', '07', '08', '63']) {
      if (!fields.containsKey(req)) throw FormatException('Missing tag: $req');
    }
    if (fields['00'] != '01') throw const FormatException('Unsupported QPQR version');
    if (crcPos < 0 || crcPos + hdrLen + 4 != body.length) {
      throw const FormatException('Tag 63 must be final 4-byte field');
    }
    final crcTagStub = isPqQr ? '6300004' : '63004';
    final expectedCrc =
        QuickPayCrypto.hash256HexUtf8('${body.substring(0, crcPos)}$crcTagStub').substring(0, 4);
    if (fields['63'] != expectedCrc) {
      throw const FormatException('QPQR checksum mismatch');
    }
    return P2PTxQKH(
      from: fields['03']!,
      to: fields['08']!,
      amount: fields['01']!,
      fee: fields['02']!,
      nonce: int.parse(fields['04']!),
      script: fields['06']!,
      pubkey: fields['05']!,
      sig: fields['07']!,
    );
  }
}
