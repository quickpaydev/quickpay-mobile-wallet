import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../crypto/quickpay_crypto.dart';

class WalletAccount {
  String label;
  final String address;
  final String pubkeyHex;
  String privkeyHex;

  WalletAccount({
    required this.label,
    required this.address,
    required this.pubkeyHex,
    required this.privkeyHex,
  });

  String addressForNetwork(String network) {
    final prefixByte = QuickPayCrypto.addressPrefixByteForNetwork(network);
    if (pubkeyHex.isNotEmpty) {
      try {
        return QuickPayCrypto.deriveQkhAddress(
          QuickPayCrypto.hexToBytes(pubkeyHex),
          prefixByte: prefixByte,
        );
      } catch (_) {}
    }
    return address;
  }

  Map<String, dynamic> toJson() => {
        'label': label,
        'address': address,
        'pubkey': pubkeyHex,
        'privkey': privkeyHex,
      };

  Map<String, dynamic> toPublicJson() => {
        'label': label,
        'address': address,
        'pubkey': pubkeyHex,
      };

  factory WalletAccount.fromJson(Map<String, dynamic> j) => WalletAccount(
        label: j['label']?.toString() ?? '',
        address: j['address']?.toString() ?? '',
        pubkeyHex: j['pubkey']?.toString() ?? '',
        privkeyHex: j['privkey']?.toString() ?? '',
      );
}

class PassphraseStrength {
  final double progress;
  final int level;
  final String label;
  final Color color;

  const PassphraseStrength(this.progress, this.level, this.label, this.color);
}

PassphraseStrength evaluatePassphraseStrength(String pass) {
  if (pass.isEmpty) {
    return const PassphraseStrength(
      0.05,
      0,
      'Insecure (Empty passphrase - vulnerable to hacking)',
      Color(0xFFDC2626),
    );
  }
  var hasLower = false, hasUpper = false, hasDigit = false, hasSym = false;
  for (final code in pass.runes) {
    final ch = String.fromCharCode(code);
    if (RegExp(r'[a-z]').hasMatch(ch)) {
      hasLower = true;
    } else if (RegExp(r'[A-Z]').hasMatch(ch)) {
      hasUpper = true;
    } else if (RegExp(r'[0-9]').hasMatch(ch)) {
      hasDigit = true;
    } else {
      hasSym = true;
    }
  }
  final classes = (hasLower ? 1 : 0) + (hasUpper ? 1 : 0) + (hasDigit ? 1 : 0) + (hasSym ? 1 : 0);
  final len = pass.length;
  if (len < 8 || (classes <= 1 && len < 12)) {
    return PassphraseStrength(
      ((len * 3 + classes * 4) / 100.0).clamp(0.10, 0.35),
      0,
      'Weak / Insecure (Vulnerable to hacking - use 12+ mixed chars)',
      const Color(0xFFDC2626),
    );
  }
  if ((len >= 12 && classes >= 3) || (len >= 16 && classes >= 2)) {
    return PassphraseStrength(
      ((75 + (len - 12) * 2 + classes * 3) / 100.0).clamp(0.75, 1.0),
      2,
      'Strong (High level of security)',
      const Color(0xFF16A34A),
    );
  }
  return PassphraseStrength(
    ((45 + (len - 8) * 3 + classes * 5) / 100.0).clamp(0.45, 0.70),
    1,
    'Moderate (Add length and uppercase/digits/symbols)',
    const Color(0xFFCA8A04),
  );
}

class WalletStore {
  static const _storageKey = 'quickpay_wallet_v2';

  List<WalletAccount> accounts = [];
  bool encrypted = false;
  bool locked = false;
  String _activePassphrase = '';
  String _saltHex = '';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      accounts = [];
      encrypted = false;
      locked = false;
      return;
    }
    final root = jsonDecode(raw) as Map<String, dynamic>;
    if (root['encrypted'] == true) {
      encrypted = true;
      locked = true;
      _saltHex = root['salt']?.toString() ?? '';
      final pubList = (root['addresses'] as List? ?? []);
      accounts = pubList.map((e) => WalletAccount.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } else {
      encrypted = false;
      locked = false;
      final list = (root['keys'] as List? ?? []);
      accounts = list.map((e) => WalletAccount.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    }
  }

  Future<void> save() async {
    if (encrypted && (locked || _activePassphrase.isEmpty)) return;
    if (encrypted) {
      await _saveEncrypted(_activePassphrase);
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey,
        jsonEncode({
          'version': 1,
          'encrypted': false,
          'keys': accounts.map((a) => a.toJson()).toList(),
        }),
      );
    }
  }

  WalletAccount createNewAccount({String label = '', bool quantumPq = true}) {
    final priv = QuickPayCrypto.generatePrivateKey();
    final pub = quantumPq
        ? QuickPayCrypto.derivePqPublicKey(priv)
        : QuickPayCrypto.derivePublicKey(priv);
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: QuickPayCrypto.bytesToHex(pub),
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    return acc;
  }

  Future<WalletAccount> createNewAccountAsync({String label = '', bool quantumPq = true}) async {
    final priv = QuickPayCrypto.generatePrivateKey();
    final pub = await Isolate.run(() => quantumPq
        ? QuickPayCrypto.derivePqPublicKey(priv)
        : QuickPayCrypto.derivePublicKey(priv));
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: QuickPayCrypto.bytesToHex(pub),
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    return acc;
  }

  void renameAccount(int index, String newLabel) {
    if (index < 0 || index >= accounts.length) return;
    accounts[index].label = newLabel.trim();
  }

  WalletAccount importPrivateKey(String privHex, {String label = '', bool quantumPq = true}) {
    final priv = QuickPayCrypto.hexToBytes(privHex);
    if (priv.length != 32 || priv.every((b) => b == 0)) {
      throw const FormatException('Private key must be 32 non-zero bytes (64 hex chars)');
    }
    final pub = quantumPq
        ? QuickPayCrypto.derivePqPublicKey(priv)
        : QuickPayCrypto.derivePublicKey(priv);
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final existing = accounts.where((a) => a.address == addr).toList();
    if (existing.isNotEmpty) return existing.first;
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: QuickPayCrypto.bytesToHex(pub),
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    return acc;
  }

  Future<WalletAccount> importPrivateKeyAsync(String privHex, {String label = '', bool quantumPq = true}) async {
    final priv = QuickPayCrypto.hexToBytes(privHex);
    if (priv.length != 32 || priv.every((b) => b == 0)) {
      throw const FormatException('Private key must be 32 non-zero bytes (64 hex chars)');
    }
    final pub = await Isolate.run(() => quantumPq
        ? QuickPayCrypto.derivePqPublicKey(priv)
        : QuickPayCrypto.derivePublicKey(priv));
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final existing = accounts.where((a) => a.address == addr).toList();
    if (existing.isNotEmpty) return existing.first;
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: QuickPayCrypto.bytesToHex(pub),
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    return acc;
  }

  Future<void> purgeWallet() async {
    accounts.clear();
    encrypted = false;
    locked = false;
    _activePassphrase = '';
    _saltHex = '';
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    await prefs.remove('qp_card_colors');
    createNewAccount(label: 'QP-User', quantumPq: true);
    await save();
  }

  Future<void> encryptAndLock(String passphrase) async {
    encrypted = true;
    _activePassphrase = passphrase;
    locked = false;
    await _saveEncrypted(passphrase);
    lockNow();
  }

  void lockNow() {
    if (!encrypted) return;
    for (final a in accounts) {
      a.privkeyHex = '';
    }
    _activePassphrase = '';
    locked = true;
  }

  Future<void> unlock(String passphrase) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null) throw StateError('No wallet data stored');
    final root = jsonDecode(raw) as Map<String, dynamic>;
    final dec = _decryptRoot(root, passphrase);
    accounts = dec;
    _activePassphrase = passphrase;
    locked = false;
  }

  Future<WalletAccount> verifyPassphraseForExport(String passphrase, String address) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null) throw StateError('No wallet data stored');
    final root = jsonDecode(raw) as Map<String, dynamic>;
    final dec = _decryptRoot(root, passphrase);
    return dec.firstWhere(
      (a) =>
          a.address == address ||
          a.addressForNetwork('mainnet') == address ||
          a.addressForNetwork('testnet') == address,
      orElse: () => throw StateError('Address not found in encrypted wallet'),
    );
  }

  static const String _usedLeavesKey = 'qp_used_pq_leaves';

  Future<Set<int>> usedLeavesFor(String pubkeyHex) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_usedLeavesKey);
    if (raw == null || raw.isEmpty) return <int>{};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final list = map[pubkeyHex] as List?;
      if (list == null) return <int>{};
      return list.map((e) => (e as num).toInt()).toSet();
    } catch (_) {
      return <int>{};
    }
  }

  Future<void> recordUsedLeaf(String pubkeyHex, int leafIdx) async {
    final normalized = leafIdx % QuickPayCrypto.pqLeafCount;
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> map = {};
    final raw = prefs.getString(_usedLeavesKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
    }
    final cur = ((map[pubkeyHex] as List?) ?? const []).map((e) => (e as num).toInt()).toSet();
    cur.add(normalized);
    map[pubkeyHex] = cur.toList()..sort();
    await prefs.setString(_usedLeavesKey, jsonEncode(map));
  }

  Future<void> mergeUsedLeaves(String pubkeyHex, Iterable<int> leaves) async {
    final normalized = leaves.map((e) => e % QuickPayCrypto.pqLeafCount).where((e) => e >= 0).toSet();
    if (normalized.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> map = {};
    final raw = prefs.getString(_usedLeavesKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
    }
    final cur = ((map[pubkeyHex] as List?) ?? const []).map((e) => (e as num).toInt()).toSet();
    final before = cur.length;
    cur.addAll(normalized);
    if (cur.length == before) return;
    map[pubkeyHex] = cur.toList()..sort();
    await prefs.setString(_usedLeavesKey, jsonEncode(map));
  }

  Future<int?> nextUnusedLeaf(String pubkeyHex) async {
    final used = await usedLeavesFor(pubkeyHex);
    for (var i = 0; i < QuickPayCrypto.pqLeafCount; i++) {
      if (!used.contains(i)) return i;
    }
    return null;
  }

  static List<Uint8List> _deriveKeys(String passphrase, Uint8List salt, {int rounds = 100000}) {
    final passBytes = utf8.encode(passphrase);
    var st = QuickPayCrypto.sha3_512([...salt, ...passBytes]);
    for (var i = 0; i < rounds; i++) {
      st = QuickPayCrypto.sha3_512([...st, ...salt, ...passBytes]);
    }
    return [Uint8List.fromList(st.sublist(0, 32)), Uint8List.fromList(st.sublist(32, 64))];
  }

  static Uint8List _xorStream(Uint8List encKey, Uint8List nonce, Uint8List input) {
    final out = Uint8List(input.length);
    var counter = 0;
    var off = 0;
    while (off < input.length) {
      final ctr = [
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];
      final ks = QuickPayCrypto.sha3_256([...encKey, ...nonce, ...ctr]);
      final chunk = (input.length - off < 32) ? input.length - off : 32;
      for (var i = 0; i < chunk; i++) {
        out[off + i] = input[off + i] ^ ks[i];
      }
      off += chunk;
      counter++;
    }
    return out;
  }

  Future<void> _saveEncrypted(String passphrase) async {
    const kdfRounds = 100000;
    final salt = QuickPayCrypto.generatePrivateKey().sublist(0, 16);
    final nonce = QuickPayCrypto.generatePrivateKey().sublist(0, 16);
    final keys = _deriveKeys(passphrase, Uint8List.fromList(salt), rounds: kdfRounds);
    final pt = Uint8List.fromList(utf8.encode(jsonEncode(accounts.map((a) => a.toJson()).toList())));
    final ct = _xorStream(keys[0], Uint8List.fromList(nonce), pt);
    final mac = QuickPayCrypto.sha3_256([...keys[1], ...nonce, ...ct]);
    _saltHex = QuickPayCrypto.bytesToHex(salt);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode({
        'version': 2,
        'encrypted': true,
        'kdf': 'QP-SHA3-512-100K',
        'kdf_rounds': kdfRounds,
        'salt': _saltHex,
        'nonce': QuickPayCrypto.bytesToHex(nonce),
        'mac': QuickPayCrypto.bytesToHex(mac),
        'ciphertext': QuickPayCrypto.bytesToHex(ct),
        'addresses': accounts.map((a) => a.toPublicJson()).toList(),
      }),
    );
  }

  List<WalletAccount> _decryptRoot(Map<String, dynamic> root, String passphrase) {
    final salt = QuickPayCrypto.hexToBytes(root['salt'].toString());
    final nonce = QuickPayCrypto.hexToBytes(root['nonce'].toString());
    final ct = QuickPayCrypto.hexToBytes(root['ciphertext'].toString());
    final expectedMac = QuickPayCrypto.hexToBytes(root['mac'].toString());
    final rounds = ((root['kdf_rounds'] as num?)?.toInt() ?? 20000).clamp(1000, 1000000);
    final keys = _deriveKeys(passphrase, salt, rounds: rounds);
    final actualMac = QuickPayCrypto.sha3_256([...keys[1], ...nonce, ...ct]);
    var diff = expectedMac.length == 32 ? 0 : 1;
    if (expectedMac.length == 32) {
      for (var i = 0; i < 32; i++) {
        diff |= (actualMac[i] ^ expectedMac[i]);
      }
    }
    if (diff != 0) throw const FormatException('Incorrect wallet passphrase');
    final pt = _xorStream(keys[0], nonce, ct);
    final list = jsonDecode(utf8.decode(pt)) as List;
    _saltHex = root['salt'].toString();
    return list.map((e) => WalletAccount.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }
}
