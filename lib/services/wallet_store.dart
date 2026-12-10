import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../crypto/quickpay_crypto.dart';

Future<Uint8List> buildPqTreeInIsolate(Uint8List priv) =>
    Isolate.run(() => QuickPayCrypto.buildPqMerkleTreeFlat(priv));

(Uint8List, Uint8List?) _syncDeriveAccountKey(Uint8List priv, bool quantumPq) {
  if (quantumPq) {
    final pair = QuickPayCrypto.derivePqKeyAndTree(priv);
    return (pair.$1, pair.$2);
  }
  return (QuickPayCrypto.derivePublicKey(priv), null);
}

Future<(Uint8List, Uint8List?)> deriveAccountKeyInIsolate(Uint8List priv, bool quantumPq) =>
    Isolate.run(() => _syncDeriveAccountKey(priv, quantumPq));

(String, String) _syncEncryptAccounts(
  String passphrase,
  Uint8List salt,
  Uint8List nonce,
  String accountsJson,
  int kdfRounds,
) {
  final keys = WalletStore._deriveKeys(passphrase, salt, rounds: kdfRounds);
  final pt = Uint8List.fromList(utf8.encode(accountsJson));
  final ct = WalletStore._xorStream(keys[0], nonce, pt);
  final mac = QuickPayCrypto.sha3_256([...keys[1], ...nonce, ...ct]);
  return (QuickPayCrypto.bytesToHex(ct), QuickPayCrypto.bytesToHex(mac));
}

Future<(String, String)> encryptAccountsInIsolate(
  String passphrase,
  Uint8List salt,
  Uint8List nonce,
  String accountsJson,
  int kdfRounds,
) =>
    Isolate.run(() => _syncEncryptAccounts(passphrase, salt, nonce, accountsJson, kdfRounds));

Future<List<WalletAccount>> decryptRootInIsolate(Map<String, dynamic> root, String passphrase) =>
    Isolate.run(() => WalletStore._decryptRoot(root, passphrase));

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
    if (address.isNotEmpty && !address.startsWith('Qh')) {
      final raw = QuickPayCrypto.base58Decode(address);
      if (raw != null &&
          raw.length == 25 &&
          (raw[0] == QuickPayCrypto.mainnetAddressPrefixByte ||
              raw[0] == QuickPayCrypto.testnetAddressPrefixByte ||
              raw[0] == 0x02)) {
        if (raw[0] == prefixByte) return address;
        final converted = Uint8List.fromList(raw);
        converted[0] = prefixByte;
        return QuickPayCrypto.base58Encode(converted);
      }
    }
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
  static const _pqTreesKey = 'qp_pq_trees_v1';

  List<WalletAccount> accounts = [];
  bool encrypted = false;
  bool locked = false;
  String _activePassphrase = '';
  String _saltHex = '';
  final Map<String, Uint8List> _pqTrees = {};
  final Map<String, Future<Uint8List?>> _warmingTrees = {};

  Uint8List? getCachedPqTree(String pubkeyHex) {
    final flat = _pqTrees[pubkeyHex];
    if (flat == null || flat.length != QuickPayCrypto.pqTreeFlatBytes) return null;
    if (!_treeMatchesPubkey(flat, pubkeyHex)) return null;
    return flat;
  }

  static bool _treeMatchesPubkey(Uint8List flat, String pubkeyHex) {
    if (flat.length != QuickPayCrypto.pqTreeFlatBytes ||
        !QuickPayCrypto.isPqPubkeyHex(pubkeyHex)) {
      return false;
    }
    try {
      final pk = QuickPayCrypto.hexToBytes(pubkeyHex);
      if (pk.length != 33 || pk[0] != 0x03) return false;
      for (var i = 0; i < 32; i++) {
        if (flat[32 + i] != pk[1 + i]) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> cachePqTree(String pubkeyHex, Uint8List flat) async {
    if (!_treeMatchesPubkey(flat, pubkeyHex)) return;
    _pqTrees[pubkeyHex] = flat;
    await _savePqTrees();
  }

  Future<Uint8List?> ensurePqTreeCached(WalletAccount acc) {
    if (!QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex) || acc.privkeyHex.isEmpty) {
      return Future.value(null);
    }
    final existing = getCachedPqTree(acc.pubkeyHex);
    if (existing != null) return Future.value(existing);
    final inflight = _warmingTrees[acc.pubkeyHex];
    if (inflight != null) return inflight;

    final privHex = acc.privkeyHex;
    final pubHex = acc.pubkeyHex;
    final fut = () async {
      try {
        final priv = QuickPayCrypto.hexToBytes(privHex);
        final flat = await buildPqTreeInIsolate(priv);
        await cachePqTree(pubHex, flat);
        return getCachedPqTree(pubHex);
      } catch (_) {
        return null;
      } finally {
        _warmingTrees.remove(pubHex);
      }
    }();
    _warmingTrees[pubHex] = fut;
    return fut;
  }

  Future<void> _loadPqTrees(SharedPreferences prefs) async {
    final raw = prefs.getString(_pqTreesKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      map.forEach((pubHex, b64) {
        if (b64 is String && b64.isNotEmpty) {
          final bytes = base64Decode(b64);
          if (_treeMatchesPubkey(bytes, pubHex)) {
            _pqTrees[pubHex] = bytes;
          }
        }
      });
    } catch (_) {}
  }

  Future<void> _savePqTrees() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, String>{};
    _pqTrees.forEach((k, v) {
      if (v.length == QuickPayCrypto.pqTreeFlatBytes) {
        encoded[k] = base64Encode(v);
      }
    });
    await prefs.setString(_pqTreesKey, jsonEncode(encoded));
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    await _loadPqTrees(prefs);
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
    final res = await deriveAccountKeyInIsolate(priv, quantumPq);
    final pub = res.$1;
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final pubHex = QuickPayCrypto.bytesToHex(pub);
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: pubHex,
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    if (res.$2 != null) {
      await cachePqTree(pubHex, res.$2!);
    }
    return acc;
  }

  void renameAccount(int index, String newLabel) {
    if (index < 0 || index >= accounts.length) return;
    accounts[index].label = newLabel.trim();
  }

  Future<void> rotateAccountKeys(
    String address,
    String newPubkeyHex,
    String newPrivkeyHex, {
    Uint8List? cachedTreeFlat,
  }) async {
    final idx = accounts.indexWhere((a) =>
        a.address == address ||
        a.addressForNetwork('mainnet') == address ||
        a.addressForNetwork('testnet') == address);
    if (idx < 0) return;
    final old = accounts[idx];
    final preservedAddr = old.address.startsWith('Qh')
        ? old.addressForNetwork('testnet')
        : old.address;
    accounts[idx] = WalletAccount(
      label: old.label,
      address: preservedAddr,
      pubkeyHex: newPubkeyHex,
      privkeyHex: newPrivkeyHex,
    );
    if (cachedTreeFlat != null) {
      await cachePqTree(newPubkeyHex, cachedTreeFlat);
    }
    await clearUsedLeaves(newPubkeyHex);
  }

  void repairAccountAddress(String pubkeyHex, String canonicalAddress) {
    final idx = accounts.indexWhere((a) => a.pubkeyHex == pubkeyHex);
    if (idx < 0 || canonicalAddress.isEmpty) return;
    final src = accounts[idx];
    final dupIdx = accounts.indexWhere((a) =>
        a.pubkeyHex != pubkeyHex &&
        (a.address == canonicalAddress ||
            a.addressForNetwork('mainnet') == canonicalAddress ||
            a.addressForNetwork('testnet') == canonicalAddress));
    if (dupIdx >= 0) {
      final target = accounts[dupIdx];
      accounts[dupIdx] = WalletAccount(
        label: target.label.isNotEmpty ? target.label : src.label,
        address: canonicalAddress,
        pubkeyHex: src.pubkeyHex,
        privkeyHex: src.privkeyHex,
      );
      accounts.removeAt(idx);
      return;
    }
    if (src.address == canonicalAddress) return;
    accounts[idx] = WalletAccount(
      label: src.label,
      address: canonicalAddress,
      pubkeyHex: src.pubkeyHex,
      privkeyHex: src.privkeyHex,
    );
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
    final res = await deriveAccountKeyInIsolate(priv, quantumPq);
    final pub = res.$1;
    final addr = QuickPayCrypto.deriveQkhAddress(pub);
    final pubHex = QuickPayCrypto.bytesToHex(pub);
    if (res.$2 != null) {
      await cachePqTree(pubHex, res.$2!);
    }
    final existing = accounts.where((a) => a.address == addr).toList();
    if (existing.isNotEmpty) return existing.first;
    final acc = WalletAccount(
      label: label,
      address: addr,
      pubkeyHex: pubHex,
      privkeyHex: QuickPayCrypto.bytesToHex(priv),
    );
    accounts.add(acc);
    return acc;
  }

  Future<void> purgeWallet() async {
    accounts.clear();
    _pqTrees.clear();
    _warmingTrees.clear();
    encrypted = false;
    locked = false;
    _activePassphrase = '';
    _saltHex = '';
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    await prefs.remove(_pqTreesKey);
    await prefs.remove('qp_card_colors');
    await createNewAccountAsync(label: 'QP-User', quantumPq: true);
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
    final dec = await decryptRootInIsolate(root, passphrase);
    accounts = dec;
    _saltHex = root['salt'].toString();
    _activePassphrase = passphrase;
    locked = false;
  }

  Future<WalletAccount> verifyPassphraseForExport(String passphrase, String address) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null) throw StateError('No wallet data stored');
    final root = jsonDecode(raw) as Map<String, dynamic>;
    final dec = await decryptRootInIsolate(root, passphrase);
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

  Future<void> clearUsedLeaves(String pubkeyHex) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_usedLeavesKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (map.remove(pubkeyHex) != null) {
        await prefs.setString(_usedLeavesKey, jsonEncode(map));
      }
    } catch (_) {}
  }

  Future<void> setUsedLeaves(String pubkeyHex, Iterable<int> leaves) async {
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> map = {};
    final raw = prefs.getString(_usedLeavesKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
    }
    final normalized = leaves.map((e) => e % QuickPayCrypto.pqLeafCount).toSet().toList()..sort();
    if (normalized.isEmpty) {
      map.remove(pubkeyHex);
    } else {
      map[pubkeyHex] = normalized;
    }
    await prefs.setString(_usedLeavesKey, jsonEncode(map));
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

  Future<int> remainingLeavesCount(String pubkeyHex) async {
    final used = await usedLeavesFor(pubkeyHex);
    final rem = QuickPayCrypto.pqLeafCount - used.length;
    return rem > 0 ? rem : 0;
  }

  Future<int?> nextUnusedLeaf(
    String pubkeyHex, {
    bool reserveLastForSweep = true,
  }) async {
    final used = await usedLeavesFor(pubkeyHex);
    final limit = (reserveLastForSweep && QuickPayCrypto.pqLeafCount > 1)
        ? (QuickPayCrypto.pqLeafCount - 1)
        : QuickPayCrypto.pqLeafCount;
    for (var i = 0; i < limit; i++) {
      if (!used.contains(i)) return i;
    }
    return null;
  }

  static List<Uint8List> _deriveKeys(String passphrase, Uint8List salt, {int rounds = 100000}) {
    final passBytes = utf8.encode(passphrase);
    final initBuf = Uint8List(salt.length + passBytes.length)
      ..setRange(0, salt.length, salt)
      ..setRange(salt.length, salt.length + passBytes.length, passBytes);
    var st = QuickPayCrypto.sha3_512(initBuf);
    final roundBuf = Uint8List(64 + salt.length + passBytes.length)
      ..setRange(64, 64 + salt.length, salt)
      ..setRange(64 + salt.length, 64 + salt.length + passBytes.length, passBytes);
    for (var i = 0; i < rounds; i++) {
      roundBuf.setRange(0, 64, st);
      st = QuickPayCrypto.sha3_512(roundBuf);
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
    final accountsJson = jsonEncode(accounts.map((a) => a.toJson()).toList());
    final payload = await encryptAccountsInIsolate(
      passphrase,
      Uint8List.fromList(salt),
      Uint8List.fromList(nonce),
      accountsJson,
      kdfRounds,
    );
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
        'mac': payload.$2,
        'ciphertext': payload.$1,
        'addresses': accounts.map((a) => a.toPublicJson()).toList(),
      }),
    );
  }

  static List<WalletAccount> _decryptRoot(Map<String, dynamic> root, String passphrase) {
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
    return list.map((e) => WalletAccount.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }
}
