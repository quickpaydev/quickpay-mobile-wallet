import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'crypto/quickpay_crypto.dart';
import 'models/quickpay_tx.dart';
import 'screens/payment_result_splash.dart';
import 'screens/splash_onboarding.dart';
import 'screens/wallet_views.dart';
import 'services/rpc_client.dart';
import 'services/tx_isolate_workers.dart';
import 'services/wallet_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const QuickPayApp());
}

class QuickPayApp extends StatefulWidget {
  const QuickPayApp({super.key});

  @override
  State<QuickPayApp> createState() => _QuickPayAppState();
}

class _QuickPayAppState extends State<QuickPayApp> {
  final ValueNotifier<bool> _darkMode = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getBool('dark_mode');
    if (saved != null && mounted) {
      _darkMode.value = saved;
    }
  }

  Future<void> _setDarkMode(bool v) async {
    _darkMode.value = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dark_mode', v);
  }

  @override
  void dispose() {
    _darkMode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lightScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0284C7),
      brightness: Brightness.light,
    );
    final darkScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF38BDF8),
      brightness: Brightness.dark,
    );
    return ValueListenableBuilder<bool>(
      valueListenable: _darkMode,
      builder: (_, isDark, __) => MaterialApp(
        title: 'QuickPay Wallet',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
          },
        ),
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(colorScheme: lightScheme, useMaterial3: true),
        darkTheme: ThemeData(colorScheme: darkScheme, useMaterial3: true),
        home: SplashGateScreen(
          homeBuilder: () => WalletHomeScreen(
            darkMode: _darkMode,
            onToggleDark: _setDarkMode,
          ),
        ),
      ),
    );
  }
}

class WalletHomeScreen extends StatefulWidget {
  final ValueNotifier<bool> darkMode;
  final ValueChanged<bool> onToggleDark;

  const WalletHomeScreen({
    super.key,
    required this.darkMode,
    required this.onToggleDark,
  });

  @override
  State<WalletHomeScreen> createState() => _WalletHomeScreenState();
}

class _WalletHomeScreenState extends State<WalletHomeScreen> with WidgetsBindingObserver {
  final WalletStore _store = WalletStore();
  final QuickPayRpcClient _rpc = QuickPayRpcClient();

  Timer? _pollTimer;
  bool _refreshInFlight = false;
  bool _refreshQueued = false;
  bool _showRpcToken = false;
  late final PageController _mainPageCtrl;

  int _tabIndex = 0; // 0: Home, 1: Activity, 2: QR-Pay, 3: Network, 4: Account
  int _selectedAccountIndex = 0;
  bool _syncing = true;
  bool _isOnline = false;
  bool _hideBalance = false;
  bool _sendingTx = false;
  bool _generatingQr = false;
  bool _acceptingQr = false;
  bool _switchingNetwork = false;
  bool _deductFeeFromAmount = true;

  String _balance = '0.00000000';
  String _immature = '0.00000000';
  BigInt _pendingDeltaUnits = BigInt.zero;
  int _nonce = 0;
  int _remainingPqLeaves = QuickPayCrypto.pqLeafCount;
  int _chainHeight = 0;
  String _networkName = 'testnet';
  String _selectedNetwork = 'testnet';
  int _peerCount = 0;
  String _dataSource = 'explorer';
  Map<String, dynamic> _overviewInfo = {};
  Map<String, dynamic> _mempoolInfo = {};
  List<Map<String, dynamic>> _txs = [];
  String _statusMsg = 'Connecting...';
  final Map<String, Map<String, bool>> _knownTxConfirmedByAddr = {};
  final List<WalletNotification> _notifications = [];
  int _unreadNotifications = 0;
  Map<String, int> _cardColorMap = {};

  final _sendToCtrl = TextEditingController();
  final _sendAmtCtrl = TextEditingController();
  final _sendFeeCtrl = TextEditingController(text: '0.00076000');

  final _qrToCtrl = TextEditingController();
  final _qrAmtCtrl = TextEditingController();
  String _generatedQrPayload = '';
  PrecomputedQrMatrix? _generatedQrMatrix;
  final _qrInputCtrl = TextEditingController();

  final _rpcUrlCtrl = TextEditingController(text: 'http://s4.natbox.io:11152/');
  final _rpcTokenCtrl = TextEditingController();
  final _explorerUrlCtrl = TextEditingController(text: 'http://s4.natbox.io:11154');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mainPageCtrl = PageController(initialPage: _tabIndex);
    _init();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused || state == AppLifecycleState.hidden) &&
        _store.encrypted &&
        !_store.locked) {
      _store.lockNow();
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _mainPageCtrl.dispose();
    _sendToCtrl.dispose();
    _sendAmtCtrl.dispose();
    _sendFeeCtrl.dispose();
    _qrToCtrl.dispose();
    _qrAmtCtrl.dispose();
    _qrInputCtrl.dispose();
    _rpcUrlCtrl.dispose();
    _rpcTokenCtrl.dispose();
    _explorerUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final savedNet = prefs.getString('qp_network');
    if (savedNet == 'mainnet' || savedNet == 'testnet') {
      _selectedNetwork = savedNet!;
      _networkName = savedNet;
    }
    final savedRpc = prefs.getString('rpc_url');
    final savedToken = prefs.getString('rpc_token');
    final savedExplorer = prefs.getString('explorer_url');
    if (savedRpc != null && savedRpc.isNotEmpty) {
      _rpc.rpcUrl = savedRpc;
    } else if (_selectedNetwork == 'mainnet') {
      _rpc.rpcUrl = 'http://127.0.0.1:18401/';
    }
    if (savedToken != null) _rpc.rpcToken = savedToken;
    if (savedExplorer != null) {
      _rpc.explorerUrl = savedExplorer;
    } else if (_selectedNetwork == 'mainnet') {
      _rpc.explorerUrl = '';
    }

    _hideBalance = prefs.getBool('hide_balance') ?? false;
    _selectedAccountIndex = prefs.getInt('selected_account_index') ?? 0;
    final rawColors = prefs.getString('card_color_map');
    if (rawColors != null && rawColors.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawColors) as Map<String, dynamic>;
        _cardColorMap = decoded.map((k, v) => MapEntry(k, (v as num).toInt()));
      } catch (_) {}
    }

    _rpcUrlCtrl.text = _rpc.rpcUrl;
    _rpcTokenCtrl.text = _rpc.rpcToken;
    _explorerUrlCtrl.text = _rpc.explorerUrl;

    await _store.load();
    if (_store.accounts.isEmpty) {
      await _store.createNewAccountAsync(label: 'QP-User');
      await _store.save();
    }
    await _ensureCardColorsForAccounts(prefs);
    if (_selectedAccountIndex >= _store.accounts.length) {
      _selectedAccountIndex = 0;
    }
    _warmActivePqTree();

    if (mounted) {
      setState(() {
        _statusMsg = 'Syncing with network...';
      });
    }
    await _refreshBalance();
    if (mounted) setState(() => _syncing = false);

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) _refreshBalance(silent: true);
    });
  }

  Future<void> _ensureCardColorsForAccounts([SharedPreferences? existingPrefs]) async {
    var changed = false;
    final rng = math.Random();
    for (final acc in _store.accounts) {
      if (!_cardColorMap.containsKey(acc.address)) {
        final used = _cardColorMap.values.toSet();
        final available = List.generate(cardPalettes.length, (i) => i)
            .where((i) => !used.contains(i))
            .toList();
        final pool = available.isNotEmpty
            ? available
            : List.generate(cardPalettes.length, (i) => i);
        _cardColorMap[acc.address] = pool[rng.nextInt(pool.length)];
        changed = true;
      }
    }
    if (changed) {
      final prefs = existingPrefs ?? await SharedPreferences.getInstance();
      await prefs.setString('card_color_map', jsonEncode(_cardColorMap));
    }
  }

  String get _unit => _selectedNetwork == 'mainnet' ? 'QPC' : 'QP';
  String _addrFor(WalletAccount acc) => acc.addressForNetwork(_selectedNetwork);

  WalletAccount? get _activeAccount {
    if (_store.accounts.isEmpty) return null;
    if (_selectedAccountIndex >= _store.accounts.length) _selectedAccountIndex = 0;
    return _store.accounts[_selectedAccountIndex];
  }

  BigInt _computePendingDeltaUnits(List<Map<String, dynamic>> txs) {
    var delta = BigInt.zero;
    for (final tx in txs) {
      final inMempool = tx['in_mempool'] == true;
      final confs = (tx['confirmations'] as num?)?.toInt() ?? 0;
      if (!inMempool && confs > 0) continue;
      final dir = tx['direction']?.toString() ?? '';
      final amtUnits = P2PTxQKH.parseUnits(tx['amount']?.toString() ?? '0');
      if (dir == 'send') {
        final feeUnits = P2PTxQKH.parseUnits(tx['fee']?.toString() ?? '0');
        delta -= (amtUnits + feeUnits);
      } else {
        delta += amtUnits;
      }
    }
    return delta;
  }

  Future<void> _refreshBalance({bool silent = false}) async {
    final acc = _activeAccount;
    if (acc == null) return;
    if (_refreshInFlight) {
      _refreshQueued = true;
      return;
    }
    _refreshInFlight = true;
    try {
      Map<String, dynamic>? overview;
      Map<String, dynamic>? addrData;
      String? lastErr;

      await Future.wait([
        _rpc.getNetworkOverview().then((v) => overview = v).catchError((e) {
          lastErr = e.toString();
          return <String, dynamic>{};
        }),
        _rpc.getAddressInfo(_addrFor(acc), page: 1, limit: 50).then((v) => addrData = v).catchError((e) {
          lastErr = e.toString();
          return <String, dynamic>{};
        }),
      ]);

      if (!mounted) return;

      bool networkMatched = false;
      bool wrongNetwork = false;
      if (overview != null && overview!.isNotEmpty) {
        final info = Map<String, dynamic>.from(overview!['info'] as Map? ?? {});
        final mempool = Map<String, dynamic>.from(overview!['mempool'] as Map? ?? {});
        final expectedTag = _selectedNetwork == 'mainnet' ? '00' : '01';
        final liveTag = info['version_tag']?.toString() ?? '';
        final liveNet = info['network']?.toString().toLowerCase() ?? '';
        if (liveTag == expectedTag || (liveTag.isEmpty && liveNet == _selectedNetwork)) {
          networkMatched = true;
          _overviewInfo = info;
          _mempoolInfo = mempool;
          _chainHeight = (info['height'] as num?)?.toInt() ?? _chainHeight;
          _networkName = info['network']?.toString() ?? _networkName;
          _peerCount = (info['peer_count'] as num?)?.toInt() ?? _peerCount;
          _dataSource = overview!['source']?.toString() ?? _dataSource;
        } else {
          wrongNetwork = true;
        }
      }

      if (networkMatched && addrData != null && addrData!.isNotEmpty) {
        var resolvedAcc = acc;
        var txList = (addrData!['transactions'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        var balStr = P2PTxQKH.formatFixed8(addrData!['balance']?.toString() ?? '0');
        var curNonce = (addrData!['nonce'] as num?)?.toInt() ?? 0;
        if (balStr == '0.00000000' &&
            curNonce == 0 &&
            txList.isEmpty &&
            QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex)) {
          final owner = await _rpc.resolvePubkeyOwner(acc.pubkeyHex);
          if (owner != null && owner.isNotEmpty && owner != _addrFor(acc)) {
            _store.repairAccountAddress(acc.pubkeyHex, owner);
            await _store.save();
            resolvedAcc = _activeAccount ?? acc;
            try {
              addrData = await _rpc.getAddressInfo(owner, page: 1, limit: 50);
              txList = (addrData!['transactions'] as List? ?? [])
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList();
              balStr = P2PTxQKH.formatFixed8(addrData!['balance']?.toString() ?? '0');
              curNonce = (addrData!['nonce'] as num?)?.toInt() ?? 0;
            } catch (_) {}
          }
        }
        _balance = balStr;
        _immature = P2PTxQKH.formatFixed8(addrData!['immature_balance']?.toString() ?? '0');
        _nonce = curNonce;
        final onChainActivePk = addrData!['active_pq_pubkey']?.toString() ?? '';
        if (onChainActivePk.isNotEmpty && onChainActivePk != resolvedAcc.pubkeyHex) {
          if (_store.accounts.any((a) => a.pubkeyHex == onChainActivePk)) {
            _store.repairAccountAddress(onChainActivePk, _addrFor(resolvedAcc));
            await _store.save();
            resolvedAcc = _activeAccount ?? resolvedAcc;
          }
        }
        final onChainEpoch = (addrData!['pq_epoch'] as num?)?.toInt() ?? 0;
        final hasPendingQpl = txList.any((t) =>
            (t['in_mempool'] == true || ((t['confirmations'] as num?)?.toInt() ?? 0) == 0) &&
            (t['to']?.toString().startsWith('QPL-UPGRADE:') ?? false));
        final hasPendingOutgoing = txList.any((t) =>
            (t['in_mempool'] == true || ((t['confirmations'] as num?)?.toInt() ?? 0) == 0) &&
            t['direction']?.toString() == 'send');
        final keyMatchesChain = onChainActivePk.isNotEmpty
            ? (onChainActivePk == resolvedAcc.pubkeyHex)
            : (!hasPendingQpl && onChainEpoch == 0);
        final chainLeaves = addrData!['used_pq_leaves'];
        if (keyMatchesChain && chainLeaves is List) {
          final parsedLeaves = chainLeaves.whereType<num>().map((n) => n.toInt()).toList();
          if (!hasPendingOutgoing) {
            await _store.setUsedLeaves(resolvedAcc.pubkeyHex, parsedLeaves);
          } else {
            await _store.mergeUsedLeaves(resolvedAcc.pubkeyHex, parsedLeaves);
          }
        }
        _remainingPqLeaves = await _store.remainingLeavesCount(resolvedAcc.pubkeyHex);
        _txs = txList;
        _pendingDeltaUnits = _computePendingDeltaUnits(txList);
        _processTxNotifications(_addrFor(resolvedAcc), txList);
      } else if (!networkMatched) {
        _overviewInfo = const {};
        _mempoolInfo = const {};
        _chainHeight = 0;
        _peerCount = 0;
        _balance = '0.00000000';
        _immature = '0.00000000';
        _nonce = 0;
        _txs = const [];
        _pendingDeltaUnits = BigInt.zero;
      }

      setState(() {
        _isOnline = networkMatched;
        _statusMsg = networkMatched
            ? 'Synced #$_chainHeight'
            : (wrongNetwork
                ? 'Wrong network node (expected ${_selectedNetwork.toUpperCase()})'
                : 'Offline (${lastErr ?? "No response"})');
      });
    } finally {
      _refreshInFlight = false;
      if (_refreshQueued && mounted) {
        _refreshQueued = false;
        _refreshBalance(silent: true);
      }
    }
  }

  Future<void> _toggleHideBalance() async {
    final next = !_hideBalance;
    setState(() => _hideBalance = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('hide_balance', next);
  }

  void _warmActivePqTree() {
    final acc = _activeAccount;
    if (acc != null && !_store.locked && acc.privkeyHex.isNotEmpty) {
      unawaited(_store.ensurePqTreeCached(acc));
    }
  }

  Future<void> _selectAccount(int index) async {
    setState(() => _selectedAccountIndex = index);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('selected_account_index', index);
    _warmActivePqTree();
    await _refreshBalance();
  }

  Future<bool> _ensureUnlocked() async {
    if (!_store.encrypted || !_store.locked) return true;
    final pass = await _promptPassphrase('Unlock Wallet', 'Enter your wallet passphrase:');
    if (pass == null || pass.isEmpty) return false;
    try {
      await _store.unlock(pass);
      _warmActivePqTree();
      if (mounted) setState(() {});
      return true;
    } catch (e) {
      _showSnack('Unlock failed: $e', error: true);
      return false;
    }
  }

  Future<String?> _promptPassphrase(String title, String hint) async {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: InputDecoration(labelText: hint, border: const OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('OK')),
        ],
      ),
    );
  }

  void _pushNotification(WalletNotification n) {
    _notifications.insert(0, n);
    if (_notifications.length > 30) {
      _notifications.removeLast();
    }
    _unreadNotifications++;
    if (mounted) {
      showTopNotificationPopup(
        context,
        title: n.title,
        message: n.message,
        icon: n.icon,
        accentColor: n.color,
        onTap: n.tx != null ? () => _inspectTx(n.tx!) : null,
      );
    }
  }

  void _processTxNotifications(String addr, List<Map<String, dynamic>> txList) {
    final known = _knownTxConfirmedByAddr[addr];
    if (known == null) {
      _knownTxConfirmedByAddr[addr] = {
        for (final tx in txList)
          if (tx['tx_id'] != null)
            tx['tx_id'].toString(): (tx['in_mempool'] != true && ((tx['confirmations'] as num?)?.toInt() ?? 0) > 0),
      };
      return;
    }

    for (final tx in txList) {
      final id = tx['tx_id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final isConfirmed = tx['in_mempool'] != true && ((tx['confirmations'] as num?)?.toInt() ?? 0) > 0;
      final dir = tx['direction']?.toString() ?? 'receive';
      final amt = tx['amount']?.toString() ?? '0.00000000';

      if (!known.containsKey(id)) {
        known[id] = isConfirmed;
        final isSend = dir == 'send';
        _pushNotification(
          WalletNotification(
            title: isSend ? 'Sent -$amt $_unit' : 'Received +$amt $_unit',
            message: isConfirmed ? 'Confirmed in block #${tx['block_height'] ?? '-'}' : 'Pending in mempool',
            time: DateTime.now(),
            icon: isSend ? Icons.north_east_rounded : Icons.south_west_rounded,
            color: isSend ? const Color(0xFFF97316) : const Color(0xFF22C55E),
            tx: tx,
          ),
        );
      } else if (known[id] == false && isConfirmed) {
        known[id] = true;
        _pushNotification(
          WalletNotification(
            title: 'Transaction Confirmed',
            message: '${dir == 'send' ? '-' : '+'}$amt $_unit • Block #${tx['block_height'] ?? '-'}',
            time: DateTime.now(),
            icon: Icons.verified_rounded,
            color: const Color(0xFF22C55E),
            tx: tx,
          ),
        );
      }
    }
  }

  void _openNotificationsSheet() {
    setState(() => _unreadNotifications = 0);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text('Notifications', style: Theme.of(ctx).textTheme.titleLarge),
                  const Spacer(),
                  if (_notifications.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        setState(() => _notifications.clear());
                        setSheetState(() {});
                      },
                      child: const Text('Clear All'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (_notifications.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Text('No notifications yet.'),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _notifications.length,
                    itemBuilder: (_, i) {
                      final n = _notifications[i];
                      final hh = n.time.hour.toString().padLeft(2, '0');
                      final mm = n.time.minute.toString().padLeft(2, '0');
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: n.color.withOpacity(0.16),
                          child: Icon(n.icon, color: n.color, size: 18),
                        ),
                        title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        subtitle: Text('${n.message} • $hh:$mm', style: const TextStyle(fontSize: 12)),
                        onTap: n.tx != null
                            ? () {
                                Navigator.pop(ctx);
                                _inspectTx(n.tx!);
                              }
                            : null,
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSnack(String msg, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showTopNotificationPopup(
        context,
        title: 'QuickPay Alert',
        message: msg,
        icon: Icons.error_outline_rounded,
        accentColor: const Color(0xFFEF4444),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }

  void _copyText(String text, [String label = 'Copied to clipboard']) {
    Clipboard.setData(ClipboardData(text: text));
    _showSnack(label);
  }

  Future<void> _openEncryptOrLockDialog() async {
    if (_store.encrypted && !_store.locked) {
      await _store.save();
      _store.lockNow();
      setState(() {});
      _showSnack('Wallet encrypted and locked.');
      return;
    }
    if (_store.encrypted && _store.locked) {
      await _ensureUnlocked();
      return;
    }

    final pass1 = TextEditingController();
    final pass2 = TextEditingController();
    var showPass = false;

    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final st = evaluatePassphraseStrength(pass1.text);
          return AlertDialog(
            title: const Text('Encrypt & Lock Wallet'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: pass1,
                    obscureText: !showPass,
                    onChanged: (_) => setDlgState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Passphrase',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pass2,
                    obscureText: !showPass,
                    decoration: const InputDecoration(
                      labelText: 'Confirm Passphrase',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: showPass,
                    title: const Text('Show passphrase'),
                    onChanged: (v) => setDlgState(() => showPass = v ?? false),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: st.progress,
                      minHeight: 10,
                      color: st.color,
                      backgroundColor: Colors.black26,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    st.label,
                    style: TextStyle(color: st.color, fontWeight: FontWeight.w600, fontSize: 12),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  if (pass1.text.isEmpty || pass1.text != pass2.text) {
                    _showSnack('Passphrases must be non-empty and match.', error: true);
                    return;
                  }
                  Navigator.pop(ctx, pass1.text);
                },
                child: const Text('Encrypt & Lock'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == null) return;
    await _store.encryptAndLock(confirmed);
    setState(() {});
    _showSnack('Wallet encrypted and locked.');
  }

  Future<void> _exportKeys() async {
    final acc = _activeAccount;
    if (acc == null) return;
    var pubHex = acc.pubkeyHex;
    var privHex = acc.privkeyHex;

    if (_store.encrypted) {
      final pass = await _promptPassphrase(
        'Passphrase Required',
        'Enter passphrase to export private key:',
      );
      if (pass == null || pass.isEmpty) return;
      try {
        final verified = await _store.verifyPassphraseForExport(pass, acc.address);
        pubHex = verified.pubkeyHex;
        privHex = verified.privkeyHex;
      } catch (e) {
        _showSnack('Incorrect passphrase: $e', error: true);
        return;
      }
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export / Dump Keys'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _keyCopyTile('QKH Address', _addrFor(acc)),
            const SizedBox(height: 10),
            _keyCopyTile('Compressed Public Key', pubHex),
            const SizedBox(height: 10),
            _keyCopyTile('Private Key (Hex)', privHex),
          ],
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _keyCopyTile(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.blueGrey.withOpacity(0.4)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Expanded(
                child: SelectableText(
                  value,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () => _copyText(value, 'Copied $label'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String get _versionTag {
    final live = _overviewInfo['version_tag']?.toString();
    if (live != null && live.isNotEmpty) return live;
    return _selectedNetwork == 'mainnet' ? '00' : '01';
  }
  int get _p2pPort => (_overviewInfo['p2p_port'] as num?)?.toInt() ?? (_selectedNetwork == 'mainnet' ? 18400 : 11151);

  (String, String) _resolveFeeInclusiveAmount(String rawAmt, String rawFee) {
    final enteredUnits = P2PTxQKH.parseUnits(P2PTxQKH.formatFixed8(rawAmt));
    final feeUnits = P2PTxQKH.parseUnits(P2PTxQKH.formatFixed8(rawFee));
    final availUnits = P2PTxQKH.parseUnits(_balance);
    final shouldDeduct = _deductFeeFromAmount ||
        (enteredUnits > feeUnits && enteredUnits <= availUnits && (enteredUnits + feeUnits) > availUnits);
    final sendUnits = shouldDeduct ? (enteredUnits - feeUnits) : enteredUnits;
    if (sendUnits <= BigInt.zero) {
      throw const FormatException('Amount must be greater than the network fee');
    }
    if (availUnits > BigInt.zero && (sendUnits + feeUnits) > availUnits) {
      throw FormatException('Insufficient balance (available: $_balance $_unit)');
    }
    return (P2PTxQKH.formatUnits(sendUnits), P2PTxQKH.formatUnits(feeUnits));
  }

  Future<int?> _allocatePqLeaf(
    String pubkeyHex, [
    Map<String, dynamic>? addrInfo,
    bool reserveLastForSweep = true,
  ]) async {
    final chainLeaves = addrInfo?['used_pq_leaves'];
    if (chainLeaves is List) {
      await _store.mergeUsedLeaves(
        pubkeyHex,
        chainLeaves.whereType<num>().map((n) => n.toInt()),
      );
    }
    final leaf = await _store.nextUnusedLeaf(
      pubkeyHex,
      reserveLastForSweep: reserveLastForSweep,
    );
    _remainingPqLeaves = await _store.remainingLeavesCount(pubkeyHex);
    return leaf;
  }

  Future<void> _openLeafRefillDialog() async {
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    final fromAddr = _addrFor(acc);
    try {
      final ov = await _rpc.getNetworkOverview();
      final qplHeight = (ov['qpl_activation_height'] as num?)?.toInt() ?? 22450;
      final curHeight = (ov['height'] as num?)?.toInt() ?? _chainHeight;
      final qplActive = ov.containsKey('qpl_active')
          ? (ov['qpl_active'] == true)
          : (curHeight >= qplHeight);
      if (!qplActive) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('QPL-Upgrade activates at height #$qplHeight (current #$curHeight)'),
          ),
        );
        return;
      }

      final addrInfo = await _rpc.getAddressInfo(fromAddr, page: 1, limit: 50);
      final epoch = (addrInfo['pq_epoch'] as num?)?.toInt() ?? 0;
      final onChainActivePk = addrInfo['active_pq_pubkey']?.toString() ?? '';
      if (onChainActivePk.isNotEmpty && onChainActivePk != acc.pubkeyHex) {
        throw StateError(
          'Wallet key is out of sync with on-chain Epoch $epoch active pubkey '
          '(already upgraded on another device). Import the Epoch $epoch private key first.',
        );
      }
      final chainLeaves = (addrInfo['used_pq_leaves'] as List? ?? [])
          .whereType<num>()
          .map((e) => e.toInt())
          .toList();
      if (chainLeaves.length < 13) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Leaf Refill requires at least 10% (13/128) leaves used on-chain (${chainLeaves.length}/128 used).',
            ),
          ),
        );
        return;
      }

      String? refTxid;
      final rpcRef = addrInfo['qpl_ref_txid']?.toString() ?? '';
      if (rpcRef.length == 64) {
        refTxid = rpcRef;
      }
      if (refTxid == null) {
        final txs = (addrInfo['transactions'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        for (final t in txs) {
          final confs = (t['confirmations'] as num?)?.toInt() ?? 0;
          final dir = t['direction']?.toString() ?? '';
          final to = t['to']?.toString() ?? '';
          if (confs > 0 && (dir == 'coinbase' || dir == 'receive' || to == fromAddr)) {
            final cand = t['tx_id']?.toString() ?? '';
            if (cand.length == 64) {
              refTxid = cand;
              break;
            }
          }
        }
      }
      if (refTxid == null) {
        throw StateError('No confirmed incoming or coinbase txid available for QPL-Upgrade reference.');
      }

      final liveBalStr = (addrInfo['balance'] ?? _balance).toString();
      final liveAvail = P2PTxQKH.parseUnits(liveBalStr);
      final costUnits = P2PTxQKH.parseUnits('256.00000000');
      // QPL-Upgrade weight = ~4744 (WOTS+ sig) + ~355 (QPL1 payload) + ~226 (JSON+bonus) = ~5325 bytes; use 5600 margin
      final feeUnits = BigInt.from(100) * BigInt.from(5600);
      if (liveAvail < costUnits + feeUnits) {
        throw FormatException(
          'Insufficient balance for Leaf Refill (need 256.00000000 $_unit + fee, have $liveBalStr $_unit)',
        );
      }
      if (!mounted) return;
      final confirmed = await showLeafRefillDialog(
        context,
        address: fromAddr,
        epoch: epoch,
        usedLeaves: chainLeaves.length,
        unit: _unit,
      );
      if (confirmed != true) return;

      setState(() => _sendingTx = true);
      final pqLeaf = await _allocatePqLeaf(acc.pubkeyHex, addrInfo, false);
      if (pqLeaf == null) {
        throw StateError('No unused WOTS+ leaf available to sign QPL-Upgrade.');
      }
      final newPriv = QuickPayCrypto.generatePrivateKey();
      final derived = await deriveAccountKeyInIsolate(newPriv, true);
      final newPubHex = QuickPayCrypto.bytesToHex(derived.$1);
      final newPrivHex = QuickPayCrypto.bytesToHex(newPriv);
      final toField = QuickPayCrypto.buildQplUpgradeToField(
        networkVersion: _versionTag,
        fromAddr: fromAddr,
        currentPubkeyHex: acc.pubkeyHex,
        epoch: epoch,
        newPubkeyHex: newPubHex,
        refTxid: refTxid,
      );
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;
      final feeStr = P2PTxQKH.formatUnits(feeUnits);
      final tx = P2PTxQKH(
        from: fromAddr,
        to: toField,
        amount: '256.00000000',
        fee: feeStr,
        nonce: nextNonce,
        script: P2PTxQKH.qplUpgradeScript,
        pubkey: acc.pubkeyHex,
      );
      final privBytes = QuickPayCrypto.hexToBytes(acc.privkeyHex);
      final cachedTree = _store.getCachedPqTree(acc.pubkeyHex);
      final signRes = await signStandardTxInIsolate(
        from: tx.from,
        to: tx.to,
        amount: tx.amount,
        fee: tx.fee,
        nonce: tx.nonce,
        script: tx.script,
        pubkey: tx.pubkey,
        privBytes: privBytes,
        isPq: true,
        pqLeaf: pqLeaf,
        cachedTree: cachedTree,
      );
      tx.sig = signRes.$1;
      final txid = await _rpc.sendRawTransaction(tx, versionTag: _versionTag, p2pPort: _p2pPort);
      await _store.rotateAccountKeys(acc.address, newPubHex, newPrivHex, cachedTreeFlat: derived.$2);
      await _store.clearUsedLeaves(newPubHex);
      await _store.save();
      if (mounted) {
        setState(() => _remainingPqLeaves = QuickPayCrypto.pqLeafCount);
      }
      await _refreshBalance();
      if (mounted) {
        await showPaymentResultSplash(
          context,
          success: true,
          title: 'Leaf Refill Complete',
          subtitle: 'QPL-Upgrade broadcast! 128 fresh WOTS+ leaves activated for Epoch ${epoch + 1}.',
          amount: '256.00000000',
          fee: feeStr,
          toAddress: 'Miner (QPL-Upgrade)',
          txId: txid,
          currencyUnit: _unit,
          onCopyTxId: (id) => _copyText(id, 'TX ID copied'),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Leaf Refill failed: $e'), backgroundColor: Colors.redAccent),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingTx = false);
    }
  }

  Future<void> _sweepAndRotateAddress() async {
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    setState(() => _sendingTx = true);
    try {
      final fromAddr = _addrFor(acc);
      final addrInfo = await _rpc.getAddressInfo(fromAddr, page: 1, limit: 1);
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;
      final liveBalStr = (addrInfo['balance'] ?? _balance).toString();
      final liveAvailUnits = P2PTxQKH.parseUnits(liveBalStr);
      final isPq = QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex);
      final estWeight = isPq ? 5000 : 380;
      final feeUnits = BigInt.from(100) * BigInt.from(estWeight);
      if (liveAvailUnits <= feeUnits) {
        throw FormatException('Spendable balance ($liveBalStr $_unit) does not cover sweep fee.');
      }
      int? pqLeaf;
      if (isPq) {
        pqLeaf = await _allocatePqLeaf(acc.pubkeyHex, addrInfo, false);
        if (pqLeaf == null) {
          throw StateError('All ${QuickPayCrypto.pqLeafCount} WOTS+ leaves are exhausted for this key.');
        }
      }
      final newAcc = await _store.createNewAccountAsync(label: 'Rotated Account', quantumPq: true);
      final toAddr = _addrFor(newAcc);
      final sweepUnits = liveAvailUnits - feeUnits;
      final amtStr = P2PTxQKH.formatUnits(sweepUnits);
      final feeStr = P2PTxQKH.formatUnits(feeUnits);
      final scriptStr = isPq ? P2PTxQKH.pqStandardScript : P2PTxQKH.standardScript;
      final tx = P2PTxQKH(
        from: fromAddr,
        to: toAddr,
        amount: amtStr,
        fee: feeStr,
        nonce: nextNonce,
        script: scriptStr,
        pubkey: acc.pubkeyHex,
      );
      final privBytes = QuickPayCrypto.hexToBytes(acc.privkeyHex);
      final cachedTree = _store.getCachedPqTree(acc.pubkeyHex);
      final signRes = await signStandardTxInIsolate(
        from: tx.from,
        to: tx.to,
        amount: tx.amount,
        fee: tx.fee,
        nonce: tx.nonce,
        script: tx.script,
        pubkey: tx.pubkey,
        privBytes: privBytes,
        isPq: isPq,
        pqLeaf: pqLeaf,
        cachedTree: cachedTree,
      );
      tx.sig = signRes.$1;
      if (signRes.$2 != null) {
        await _store.cachePqTree(acc.pubkeyHex, signRes.$2!);
      }
      if (isPq && pqLeaf != null) {
        await _store.recordUsedLeaf(acc.pubkeyHex, pqLeaf);
      }
      await _rpc.sendRawTransaction(tx, versionTag: _versionTag, p2pPort: _p2pPort);
      final newIdx = _store.accounts.indexWhere((a) => a.pubkeyHex == newAcc.pubkeyHex);
      if (newIdx >= 0) _selectedAccountIndex = newIdx;
      await _refreshBalance();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Swept $amtStr $_unit to rotated address')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sweep failed: $e'), backgroundColor: Colors.redAccent),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingTx = false);
    }
  }

  Future<bool> _sendStandardTx() async {
    if (!await _ensureUnlocked()) return false;
    final acc = _activeAccount;
    if (acc == null) return false;
    setState(() => _sendingTx = true);
    try {
      final toAddr = _sendToCtrl.text.trim();
      if (!QuickPayCrypto.isValidQkhAddress(toAddr, network: _selectedNetwork)) {
        throw FormatException('Invalid $_selectedNetwork QKH address');
      }
      final fromAddr = _addrFor(acc);
      final (amt, fee) = _resolveFeeInclusiveAmount(_sendAmtCtrl.text, _sendFeeCtrl.text);
      final addrInfo = await _rpc.getAddressInfo(fromAddr, page: 1, limit: 1);
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;
      final liveBalStr = (addrInfo['balance'] ?? _balance).toString();
      final liveAvailUnits = P2PTxQKH.parseUnits(liveBalStr);
      final sendUnits = P2PTxQKH.parseUnits(amt);
      final feeUnits = P2PTxQKH.parseUnits(fee);
      if (sendUnits + feeUnits > liveAvailUnits) {
        throw FormatException('Insufficient spendable balance ($liveBalStr $_unit)');
      }
      final isPq = QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex);
      final estWeight = isPq ? 5000 : 380;
      final minFeeUnits = BigInt.from(100) * BigInt.from(estWeight);
      if (feeUnits < minFeeUnits) {
        throw FormatException(
          'Fee $fee $_unit is below minimum network fee (${P2PTxQKH.formatUnits(minFeeUnits)} $_unit)',
        );
      }

      int? pqLeaf;
      if (isPq) {
        pqLeaf = await _allocatePqLeaf(acc.pubkeyHex, addrInfo, true);
        if (pqLeaf == null) {
          final hasSweepLeaf = await _store.nextUnusedLeaf(acc.pubkeyHex, reserveLastForSweep: false) != null;
          throw StateError(
            hasSweepLeaf
                ? 'Only the reserved sweep leaf (#127) remains. Use Sweep & Rotate to move your funds to a fresh address.'
                : 'All ${QuickPayCrypto.pqLeafCount} WOTS+ one-time leaves for this key are exhausted. Create a new quantum address.',
          );
        }
      }

      final tx = P2PTxQKH(
        from: fromAddr,
        to: toAddr,
        amount: amt,
        fee: fee,
        nonce: nextNonce,
        script: isPq
            ? P2PTxQKH.pqStandardScript
            : P2PTxQKH.standardScript,
        pubkey: acc.pubkeyHex,
      );
      final privBytes = QuickPayCrypto.hexToBytes(acc.privkeyHex);
      final cachedTree = _store.getCachedPqTree(acc.pubkeyHex);
      final signRes = await signStandardTxInIsolate(
        from: tx.from,
        to: tx.to,
        amount: tx.amount,
        fee: tx.fee,
        nonce: tx.nonce,
        script: tx.script,
        pubkey: tx.pubkey,
        privBytes: privBytes,
        isPq: isPq,
        pqLeaf: pqLeaf,
        cachedTree: cachedTree,
      );
      tx.sig = signRes.$1;
      if (signRes.$2 != null) {
        await _store.cachePqTree(acc.pubkeyHex, signRes.$2!);
      }
      if (pqLeaf != null) {
        await _store.recordUsedLeaf(acc.pubkeyHex, pqLeaf);
      }
      final txid = await _rpc.sendRawTransaction(tx, versionTag: _versionTag, p2pPort: _p2pPort);
      if (mounted) {
        await showPaymentResultSplash(
          context,
          success: true,
          title: 'Payment Sent',
          subtitle: 'Your transaction has been broadcast to the QuickPay network.',
          amount: amt,
          fee: fee,
          toAddress: toAddr,
          txId: txid,
          currencyUnit: _unit,
          onCopyTxId: (id) => _copyText(id, 'TX ID copied'),
        );
      }
      await _refreshBalance();
      return true;
    } catch (e) {
      if (mounted) {
        await showPaymentResultSplash(
          context,
          success: false,
          title: 'Payment Failed',
          subtitle: e.toString().replaceFirst('Exception: ', ''),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _sendingTx = false);
    }
  }

  String? _cachedQrFeeEstimate(int weight) {
    final fees = _overviewInfo['fees'];
    if (fees is Map && fees['1'] != null && fees['1'] != '-') {
      final rawFee = fees['1'].toString();
      if (weight <= 360) return rawFee;
      final baseUnits = P2PTxQKH.parseUnits(rawFee);
      final scaledUnits = (baseUnits * BigInt.from(weight) + BigInt.from(359)) ~/ BigInt.from(360);
      final minUnits = BigInt.from(100) * BigInt.from(weight);
      return P2PTxQKH.formatUnits(scaledUnits > minUnits ? scaledUnits : minUnits);
    }
    return null;
  }

  Future<void> _generateQrPayment() async {
    if (_generatingQr) return;
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    setState(() => _generatingQr = true);
    try {
      final toAddr = _qrToCtrl.text.trim();
      if (!QuickPayCrypto.isValidQkhAddress(toAddr, network: _selectedNetwork)) {
        throw FormatException('Invalid $_selectedNetwork QKH address');
      }
      final fromAddr = _addrFor(acc);
      final isPq = QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex);
      final weight = isPq ? 9800 : 380;
      final cachedEstFee = _cachedQrFeeEstimate(weight);
      late final String estFee;
      late final Map<String, dynamic> addrInfo;
      if (cachedEstFee != null) {
        estFee = cachedEstFee;
        addrInfo = await _rpc.getAddressInfo(fromAddr, page: 1, limit: 1);
      } else {
        final results = await Future.wait<dynamic>([
          _rpc.estimateFee(blocks: 1, weight: weight),
          _rpc.getAddressInfo(fromAddr, page: 1, limit: 1),
        ]);
        estFee = results[0] as String;
        addrInfo = results[1] as Map<String, dynamic>;
      }
      final (amt, fee) = _resolveFeeInclusiveAmount(_qrAmtCtrl.text, estFee);
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;
      final liveBalStr = (addrInfo['balance'] ?? _balance).toString();
      final liveAvailUnits = P2PTxQKH.parseUnits(liveBalStr);
      final sendUnits = P2PTxQKH.parseUnits(amt);
      final feeUnits = P2PTxQKH.parseUnits(fee);
      if (sendUnits + feeUnits > liveAvailUnits) {
        throw FormatException('Insufficient spendable balance ($liveBalStr $_unit)');
      }

      int? pqLeaf;
      if (isPq) {
        pqLeaf = await _allocatePqLeaf(acc.pubkeyHex, addrInfo, true);
        if (pqLeaf == null) {
          final hasSweepLeaf = await _store.nextUnusedLeaf(acc.pubkeyHex, reserveLastForSweep: false) != null;
          throw StateError(
            hasSweepLeaf
                ? 'Only the reserved sweep leaf (#127) remains. Use Sweep & Rotate to move your funds to a fresh address.'
                : 'All ${QuickPayCrypto.pqLeafCount} WOTS+ one-time leaves for this key are exhausted. Create a new quantum address.',
          );
        }
      }

      final tx = P2PTxQKH(
        from: fromAddr,
        to: toAddr,
        amount: amt,
        fee: fee,
        nonce: nextNonce,
        script: P2PTxQKH.qrMutualScript,
        pubkey: acc.pubkeyHex,
      );
      final privBytes = QuickPayCrypto.hexToBytes(acc.privkeyHex);
      final cachedTree = _store.getCachedPqTree(acc.pubkeyHex);
      final qrResult = await generateQrTxInIsolate(
        from: tx.from,
        to: tx.to,
        amount: tx.amount,
        fee: tx.fee,
        nonce: tx.nonce,
        script: tx.script,
        pubkey: tx.pubkey,
        privBytes: privBytes,
        isPq: isPq,
        pqLeaf: pqLeaf,
        cachedTree: cachedTree,
      );
      tx.sig = qrResult.$1;
      if (qrResult.$4 != null) {
        await _store.cachePqTree(acc.pubkeyHex, qrResult.$4!);
      }
      if (pqLeaf != null) {
        await _store.recordUsedLeaf(acc.pubkeyHex, pqLeaf);
      }
      if (mounted) {
        setState(() {
          _generatedQrPayload = qrResult.$2;
          _generatedQrMatrix = qrResult.$3;
        });
      }
    } catch (e) {
      _showSnack('QR Error: $e', error: true);
    } finally {
      if (mounted) setState(() => _generatingQr = false);
    }
  }

  Future<void> _scanQrWithCamera({bool addressMode = false}) async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => _QrScannerPage(addressMode: addressMode)),
    );
    if (scanned != null && scanned.isNotEmpty) {
      setState(() {
        if (addressMode) {
          _sendToCtrl.text = scanned;
        } else {
          _qrInputCtrl.text = scanned;
        }
      });
    }
  }

  Future<void> _acceptAndBroadcastQr() async {
    if (_acceptingQr) return;
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    setState(() => _acceptingQr = true);
    try {
      final rawIn = _qrInputCtrl.text;
      final recAddr = _addrFor(acc);
      final tx = await verifyIncomingQrInIsolate(rawIn: rawIn, recAddr: recAddr);
      if (!QuickPayCrypto.pubkeyMatchesQkhAddress(QuickPayCrypto.hexToBytes(tx.pubkey), tx.from)) {
        final payerInfo = await _rpc.getAddressInfo(tx.from, page: 1, limit: 1);
        final activePayerPk = payerInfo['active_pq_pubkey']?.toString() ?? '';
        if (activePayerPk.isEmpty || activePayerPk != tx.pubkey) {
          throw StateError('Payer pubkey does not match active Epoch key for ${tx.from}');
        }
      }

      final recPq = QuickPayCrypto.isPqPubkeyHex(acc.pubkeyHex);
      int? recLeaf;
      bool allowUpgradedRec = false;
      if (recPq) {
        Map<String, dynamic>? addrInfo;
        try {
          addrInfo = await _rpc.getAddressInfo(recAddr, page: 1, limit: 1);
        } catch (_) {}
        if (!QuickPayCrypto.pubkeyMatchesQkhAddress(QuickPayCrypto.hexToBytes(acc.pubkeyHex), recAddr)) {
          final activeRecPk = addrInfo?['active_pq_pubkey']?.toString() ?? '';
          if (activeRecPk.isEmpty || activeRecPk != acc.pubkeyHex) {
            throw StateError('Recipient pubkey does not match active Epoch key for $recAddr');
          }
          allowUpgradedRec = true;
        }
        recLeaf = await _allocatePqLeaf(acc.pubkeyHex, addrInfo);
        if (recLeaf == null) {
          throw StateError(
            'All ${QuickPayCrypto.pqLeafCount} WOTS+ one-time leaves for this key are exhausted. Create a new quantum address.',
          );
        }
      }
      final recPrivBytes = QuickPayCrypto.hexToBytes(acc.privkeyHex);
      final recPubHex = acc.pubkeyHex;
      final cachedRecTree = _store.getCachedPqTree(recPubHex);
      final counterRes = await counterSignQrInIsolate(
        from: tx.from,
        to: tx.to,
        amount: tx.amount,
        fee: tx.fee,
        nonce: tx.nonce,
        script: tx.script,
        pubkey: tx.pubkey,
        sig: tx.sig,
        recPrivBytes: recPrivBytes,
        recPubHex: recPubHex,
        recPq: recPq,
        recLeaf: recLeaf,
        cachedRecTree: cachedRecTree,
        allowUpgradedRecipient: allowUpgradedRec,
      );
      tx.sig = counterRes.$1;
      if (counterRes.$2 != null) {
        await _store.cachePqTree(recPubHex, counterRes.$2!);
      }
      if (recLeaf != null) {
        await _store.recordUsedLeaf(acc.pubkeyHex, recLeaf);
      }
      final txid = await _rpc.sendRawTransaction(tx, versionTag: _versionTag, p2pPort: _p2pPort);
      if (mounted) {
        await showPaymentResultSplash(
          context,
          success: true,
          title: 'QR-Pay Accepted',
          subtitle: 'Counter-signed and broadcast to the QuickPay network.',
          amount: tx.amount,
          fee: tx.fee,
          toAddress: tx.to,
          txId: txid,
          currencyUnit: _unit,
          onCopyTxId: (id) => _copyText(id, 'TX ID copied'),
        );
      }
      await _refreshBalance();
    } catch (e) {
      if (mounted) {
        await showPaymentResultSplash(
          context,
          success: false,
          title: 'QR-Pay Failed',
          subtitle: e.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _acceptingQr = false);
    }
  }

  void _goToTab(int index) {
    if (_tabIndex != index) {
      setState(() => _tabIndex = index);
    }
    if (_mainPageCtrl.hasClients && _mainPageCtrl.page?.round() != index) {
      _mainPageCtrl.animateToPage(
        index,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutQuint,
      );
    }
  }

  Future<void> _pushServicePage(WidgetBuilder builder) {
    return Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 340),
        reverseTransitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (ctx, _, __) => _SwipeRightBackWrapper(
          child: builder(ctx),
        ),
        transitionsBuilder: (_, anim, __, child) {
          final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.08, 0),
                end: Offset.zero,
              ).animate(curved),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }

  void _openSendPage() {
    final isPq = _activeAccount != null && QuickPayCrypto.isPqPubkeyHex(_activeAccount!.pubkeyHex);
    if (isPq && _sendFeeCtrl.text.trim() == '0.00076000') {
      _sendFeeCtrl.text = '0.00520000';
    } else if (!isPq && _sendFeeCtrl.text.trim() == '0.00520000') {
      _sendFeeCtrl.text = '0.00076000';
    }
    _pushServicePage(
      (_) => StatefulBuilder(
        builder: (ctx, setPageState) => SendPage(
          activeAccount: _activeAccount,
          balance: _balance,
          currencyUnit: _unit,
          toCtrl: _sendToCtrl,
          amtCtrl: _sendAmtCtrl,
          feeCtrl: _sendFeeCtrl,
          busy: _sendingTx,
          deductFeeFromAmount: _deductFeeFromAmount,
          onToggleDeductFee: (v) {
            setState(() => _deductFeeFromAmount = v);
            setPageState(() {});
          },
          onEstimateFee: () async {
            final pq = _activeAccount != null && QuickPayCrypto.isPqPubkeyHex(_activeAccount!.pubkeyHex);
            final fee = await _rpc.estimateFee(blocks: 1, weight: pq ? 5000 : 360);
            _sendFeeCtrl.text = fee;
            setPageState(() {});
          },
          onScanRecipient: () => _scanQrWithCamera(addressMode: true),
          onSend: () async {
            setPageState(() {});
            final ok = await _sendStandardTx();
            if (ok && ctx.mounted) Navigator.pop(ctx);
          },
        ),
      ),
    );
  }

  void _openReceivePage() {
    _pushServicePage(
      (_) => StatefulBuilder(
        builder: (ctx, setPageState) => ReceivePage(
          accounts: _store.accounts,
          selectedAccountIndex: _selectedAccountIndex,
          network: _selectedNetwork,
          onSelectAccount: (i) async {
            await _selectAccount(i);
            setPageState(() {});
          },
          onCopy: (addr) => _copyText(addr, 'Address copied'),
        ),
      ),
    );
  }

  Future<void> _renameAccountDialog(int index) async {
    if (index < 0 || index >= _store.accounts.length) return;
    if (!await _ensureUnlocked()) return;
    final acc = _store.accounts[index];
    final ctrl = TextEditingController(text: acc.label.isEmpty ? 'QP-User' : acc.label);
    if (!mounted) return;
    final nextLabel = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Wallet'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Wallet Name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (nextLabel == null || nextLabel.isEmpty) return;
    _store.renameAccount(index, nextLabel);
    await _store.save();
    if (mounted) setState(() {});
    _showSnack('Wallet renamed to "$nextLabel"');
  }

  Future<void> _importPrivateKeyDialog() async {
    if (!await _ensureUnlocked()) return;
    final labelCtrl = TextEditingController(text: 'Imported ${_store.accounts.length + 1}');
    final privCtrl = TextEditingController();
    var obscure = true;
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Import Private Key'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Wallet Name (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: privCtrl,
                  obscureText: obscure,
                  decoration: InputDecoration(
                    labelText: 'Private Key (64-char Hex)',
                    border: const OutlineInputBorder(),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: obscure ? 'Show' : 'Hide',
                          icon: Icon(obscure ? Icons.visibility : Icons.visibility_off, size: 18),
                          onPressed: () => setDlgState(() => obscure = !obscure),
                        ),
                        IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.paste, size: 18),
                          onPressed: () async {
                            final d = await Clipboard.getData('text/plain');
                            if (d?.text != null) {
                              privCtrl.text = d!.text!.trim();
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Import'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      var acc = await _store.importPrivateKeyAsync(
        privCtrl.text.trim(),
        label: labelCtrl.text.trim().isEmpty ? 'Imported' : labelCtrl.text.trim(),
      );
      final owner = await _rpc.resolvePubkeyOwner(acc.pubkeyHex);
      if (owner != null && owner.isNotEmpty && owner != _addrFor(acc)) {
        _store.repairAccountAddress(acc.pubkeyHex, owner);
      }
      await _store.save();
      await _ensureCardColorsForAccounts();
      final idx = _store.accounts.indexWhere((a) => a.pubkeyHex == acc.pubkeyHex);
      if (idx >= 0) {
        acc = _store.accounts[idx];
        await _selectAccount(idx);
      }
      _showSnack('Imported address: ${_addrFor(acc)}');
    } catch (e) {
      _showSnack('Import failed: $e', error: true);
    }
  }

  Future<void> _confirmAndPurgeWallet() async {
    var doubleChecked = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444)),
              SizedBox(width: 8),
              Text('Purge Wallet?'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This will permanently erase ALL private keys, addresses, and encryption settings stored on this device, and generate a fresh 0x03 Quantum-Resistant wallet.\n\n'
                'Make sure you have double-checked your balances and backed up every private key before continuing.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                value: doubleChecked,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'I have double-checked everything and backed up my private keys',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                onChanged: (v) => setDlgState(() => doubleChecked = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
              onPressed: doubleChecked ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Purge Wallet'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _store.purgeWallet();
    _cardColorMap.clear();
    await _ensureCardColorsForAccounts();
    setState(() {
      _selectedAccountIndex = 0;
      _balance = '0.00000000';
      _immature = '0.00000000';
      _nonce = 0;
      _txs = [];
      _generatedQrPayload = '';
      _sendFeeCtrl.text = '0.00520000';
    });
    await _refreshBalance();
    _showSnack('Wallet purged. Fresh 0x03 quantum-resistant address created.');
  }

  void _inspectTx(Map<String, dynamic> tx) {
    showTransactionDetailsSheet(
      context,
      tx: tx,
      onCopy: (v) => _copyText(v, 'Copied to clipboard'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeDashboardView(
        activeAccount: _activeAccount,
        accounts: _store.accounts,
        cardColorMap: _cardColorMap,
        selectedAccountIndex: _selectedAccountIndex,
        balance: _balance,
        immatureBalance: _immature,
        pendingDeltaUnits: _pendingDeltaUnits,
        nonce: _nonce,
        remainingPqLeaves: _remainingPqLeaves,
        chainHeight: _chainHeight,
        networkName: _networkName,
        currencyUnit: _unit,
        peerCount: _peerCount,
        hideBalance: _hideBalance,
        syncing: _syncing,
        isOnline: _isOnline,
        statusMsg: _statusMsg,
        txs: _txs,
        onToggleHideBalance: _toggleHideBalance,
        onSelectAccount: _selectAccount,
        onRefresh: () => _refreshBalance(),
        onOpenSend: _openSendPage,
        onOpenReceive: _openReceivePage,
        onOpenQrPay: () => _goToTab(2),
        onOpenActivity: () => _goToTab(1),
        onOpenNetwork: () => _goToTab(3),
        onOpenAccount: () => _goToTab(4),
        onOpenImportKey: _importPrivateKeyDialog,
        onRenameActiveAccount: () => _renameAccountDialog(_selectedAccountIndex),
        onSweepAndRotate: _sweepAndRotateAddress,
        onOpenLeafRefill: _openLeafRefillDialog,
        onCopy: (addr) => _copyText(addr, 'Address copied'),
        onInspectTx: _inspectTx,
      ),
      ActivityTabView(
        txs: _txs,
        hideBalance: _hideBalance,
        onRefresh: () => _refreshBalance(),
        onInspectTx: _inspectTx,
      ),
      QrPayTabView(
        qrToCtrl: _qrToCtrl,
        qrAmtCtrl: _qrAmtCtrl,
        qrInputCtrl: _qrInputCtrl,
        balance: _balance,
        currencyUnit: _unit,
        deductFeeFromAmount: _deductFeeFromAmount,
        onToggleDeductFee: (v) => setState(() => _deductFeeFromAmount = v),
        generatedQrPayload: _generatedQrPayload,
        generatedQrMatrix: _generatedQrMatrix,
        onGenerateQr: _generateQrPayment,
        onScanCamera: () => _scanQrWithCamera(addressMode: false),
        onAcceptBroadcast: _acceptAndBroadcastQr,
        onCopy: (v) => _copyText(v, 'QPQR-R payload copied'),
        generatingQr: _generatingQr,
        acceptingQr: _acceptingQr,
      ),
      NetworkTabView(
        overviewInfo: _overviewInfo,
        mempoolInfo: _mempoolInfo,
        dataSource: _dataSource,
        rpcUrl: _rpc.rpcUrl,
        explorerUrl: _rpc.explorerUrl,
        isOnline: _isOnline,
        onRefresh: () => _refreshBalance(),
      ),
      _buildAccountTab(),
    ];

    const titles = ['QuickPay', 'Activity', 'QR-Pay', 'Network', 'Account'];

    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_tabIndex]),
        bottom: _syncing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
        actions: [
          IconButton(
            tooltip: 'Notifications',
            icon: Badge(
              isLabelVisible: _unreadNotifications > 0,
              label: Text('$_unreadNotifications'),
              child: const Icon(Icons.notifications_outlined),
            ),
            onPressed: _openNotificationsSheet,
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refreshBalance(),
          ),
        ],
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: _mainPageCtrl,
            physics: const BouncingScrollPhysics(),
            itemCount: pages.length,
            onPageChanged: (i) {
              if (_tabIndex != i) setState(() => _tabIndex = i);
            },
            itemBuilder: (_, i) => AnimatedBuilder(
              animation: _mainPageCtrl,
              builder: (ctx, child) {
                var delta = 0.0;
                if (_mainPageCtrl.hasClients && _mainPageCtrl.position.haveDimensions) {
                  final page = _mainPageCtrl.page ?? _tabIndex.toDouble();
                  delta = (page - i).abs().clamp(0.0, 1.0);
                }
                final eased = Curves.easeOutCubic.transform(delta);
                final opacity = (1.0 - eased * 0.50).clamp(0.40, 1.0);
                final scale = 1.0 - eased * 0.025;
                return Transform.scale(
                  scale: scale,
                  child: Opacity(opacity: opacity, child: child),
                );
              },
              child: pages[i],
            ),
          ),
          IgnorePointer(
            ignoring: !_switchingNetwork,
            child: AnimatedOpacity(
              opacity: _switchingNetwork ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: Container(
                color: Colors.black.withValues(alpha: 0.62),
                alignment: Alignment.center,
                child: AnimatedScale(
                  scale: _switchingNetwork ? 1.0 : 0.92,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.45)),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF0EA5E9).withValues(alpha: 0.25),
                          blurRadius: 24,
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 34,
                          height: 34,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Switching to ${_selectedNetwork == 'mainnet' ? 'Mainnet' : 'Testnet'}...',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: _goToTab,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Activity'),
          NavigationDestination(icon: Icon(Icons.qr_code_scanner), label: 'QR-Pay'),
          NavigationDestination(icon: Icon(Icons.hub_outlined), selectedIcon: Icon(Icons.hub), label: 'Network'),
          NavigationDestination(icon: Icon(Icons.manage_accounts_outlined), selectedIcon: Icon(Icons.manage_accounts), label: 'Account'),
        ],
      ),
    );
  }

  Widget _buildAccountTab() {
    final cs = Theme.of(context).colorScheme;
    final acc = _activeAccount;
    final activeColors = cardPalettes[(_cardColorMap[acc?.address ?? ''] ?? 0) % cardPalettes.length];
    final secText = !_store.encrypted
        ? 'Unencrypted (Insecure)'
        : (_store.locked ? 'Encrypted & Locked' : 'Encrypted (Unlocked)');
    final secColor = !_store.encrypted
        ? const Color(0xFFEF4444)
        : (_store.locked ? const Color(0xFF22C55E) : const Color(0xFF38BDF8));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        // Hero Wallet & Security Card matching Home
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: activeColors,
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: activeColors.last.withOpacity(0.28),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_store.locked ? Icons.lock : Icons.shield_outlined, color: Colors.white, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          acc?.label.isNotEmpty == true ? acc!.label : 'QP-User',
                          style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          secText,
                          style: TextStyle(color: secColor, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  if (acc != null)
                    IconButton(
                      tooltip: 'Rename wallet',
                      icon: const Icon(Icons.edit_outlined, color: Colors.white70, size: 19),
                      onPressed: () => _renameAccountDialog(_selectedAccountIndex),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    icon: Icon(_store.locked ? Icons.lock_open : Icons.lock, size: 16),
                    label: Text(!_store.encrypted
                        ? 'Encrypt & Lock'
                        : (_store.locked ? 'Unlock' : 'Lock')),
                    onPressed: _openEncryptOrLockDialog,
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withOpacity(0.45)),
                    ),
                    icon: const Icon(Icons.vpn_key, size: 16),
                    label: const Text('Export Keys'),
                    onPressed: _exportKeys,
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withOpacity(0.45)),
                    ),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('New Address'),
                    onPressed: () async {
                      if (!await _ensureUnlocked()) return;
                      await _store.createNewAccountAsync(label: 'Addr ${_store.accounts.length + 1}');
                      await _store.save();
                      await _ensureCardColorsForAccounts();
                      await _selectAccount(_store.accounts.length - 1);
                    },
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withOpacity(0.45)),
                    ),
                    icon: const Icon(Icons.key, size: 16),
                    label: const Text('Import Key'),
                    onPressed: _importPrivateKeyDialog,
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFCA5A5),
                      side: BorderSide(color: const Color(0xFFEF4444).withOpacity(0.7)),
                    ),
                    icon: const Icon(Icons.delete_forever_rounded, size: 16),
                    label: const Text('Purge Wallet'),
                    onPressed: _confirmAndPurgeWallet,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),

        Text(
          'Wallet Addresses',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        ...List.generate(_store.accounts.length, (i) {
          final a = _store.accounts[i];
          final active = i == _selectedAccountIndex;
          final pal = cardPalettes[(_cardColorMap[a.address] ?? i) % cardPalettes.length];
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withOpacity(active ? 0.55 : 0.30),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: active ? pal.last.withOpacity(0.7) : cs.outlineVariant.withOpacity(0.35),
                width: active ? 1.4 : 1,
              ),
            ),
            child: ListTile(
              leading: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: pal),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  active ? Icons.check_rounded : Icons.account_balance_wallet_outlined,
                  color: Colors.white,
                  size: 18,
                ),
              ),
              title: Text(
                a.label.isEmpty ? 'QP-User' : a.label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(_addrFor(a), style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Rename',
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: () => _renameAccountDialog(i),
                  ),
                  IconButton(
                    tooltip: 'Copy address',
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () => _copyText(_addrFor(a), 'Address copied'),
                  ),
                ],
              ),
              onTap: () => _selectAccount(i),
            ),
          );
        }),
        const SizedBox(height: 18),

        Text(
          'Preferences',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withOpacity(0.32),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: cs.outlineVariant.withOpacity(0.35)),
          ),
          child: Column(
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: widget.darkMode,
                builder: (_, isDark, __) => SwitchListTile(
                  secondary: CircleAvatar(
                    radius: 18,
                    backgroundColor: const Color(0xFF6366F1).withOpacity(0.16),
                    child: Icon(
                      isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                      color: const Color(0xFF818CF8),
                      size: 18,
                    ),
                  ),
                  title: const Text('Dark Mode', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  subtitle: Text(
                    isDark ? 'Deep OLED night theme' : 'Clean daylight theme',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                  value: isDark,
                  onChanged: widget.onToggleDark,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: CircleAvatar(
                  radius: 18,
                  backgroundColor: const Color(0xFF0EA5E9).withOpacity(0.16),
                  child: const Icon(Icons.auto_awesome_rounded, color: Color(0xFF38BDF8), size: 18),
                ),
                title: const Text('Replay Welcome Tour', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                subtitle: Text(
                  'Preview splash & onboarding screens',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setBool('onboarding_completed', false);
                  if (!mounted) return;
                  Navigator.of(context).pushReplacement(
                    MaterialPageRoute<void>(
                      builder: (_) => OnboardingScreen(
                        homeBuilder: () => WalletHomeScreen(
                          darkMode: widget.darkMode,
                          onToggleDark: widget.onToggleDark,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),

        Text(
          'Node & Explorer Endpoints',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withOpacity(0.32),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: cs.outlineVariant.withOpacity(0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'testnet', label: Text('Testnet')),
                  ButtonSegment(value: 'mainnet', label: Text('Mainnet')),
                ],
                selected: {_selectedNetwork},
                onSelectionChanged: (sel) async {
                  final nextNet = sel.first;
                  if (nextNet == _selectedNetwork) return;
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString('qp_network', nextNet);
                  var nextRpc = _rpcUrlCtrl.text.trim();
                  var nextExp = _explorerUrlCtrl.text.trim();
                  if (nextNet == 'mainnet') {
                    if (nextRpc.contains(':11152') || nextRpc.contains(':11752')) {
                      nextRpc = 'http://127.0.0.1:18401/';
                    }
                    if (nextExp.contains('11154') || nextExp.contains('11754')) nextExp = '';
                  } else if (nextNet == 'testnet') {
                    if (nextRpc.contains(':18401')) nextRpc = 'http://s4.natbox.io:11152/';
                    if (nextExp.isEmpty) nextExp = 'http://s4.natbox.io:11154';
                  }
                  await prefs.setString('rpc_url', nextRpc);
                  await prefs.setString('explorer_url', nextExp);
                  if (!mounted) return;
                  Navigator.of(context).pushReplacement(
                    PageRouteBuilder<void>(
                      transitionDuration: const Duration(milliseconds: 450),
                      pageBuilder: (_, __, ___) => SplashGateScreen(
                        subtitleOverride:
                            'Switching to ${nextNet == 'mainnet' ? 'Mainnet' : 'Testnet'}...',
                        splashDuration: const Duration(milliseconds: 1600),
                        homeBuilder: () => WalletHomeScreen(
                          darkMode: widget.darkMode,
                          onToggleDark: widget.onToggleDark,
                        ),
                      ),
                      transitionsBuilder: (_, anim, __, child) {
                        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
                        return FadeTransition(
                          opacity: curved,
                          child: ScaleTransition(
                            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
                            child: child,
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _rpcUrlCtrl,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.dns_outlined, size: 20),
                  labelText: 'Node RPC URL',
                  filled: true,
                  fillColor: cs.surface.withOpacity(0.45),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _rpcTokenCtrl,
                obscureText: !_showRpcToken,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.vpn_key_outlined, size: 20),
                  labelText: 'RPC Bearer Token',
                  filled: true,
                  fillColor: cs.surface.withOpacity(0.45),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  suffixIcon: IconButton(
                    tooltip: _showRpcToken ? 'Hide token' : 'Show token',
                    icon: Icon(_showRpcToken ? Icons.visibility_off : Icons.visibility, size: 18),
                    onPressed: () => setState(() => _showRpcToken = !_showRpcToken),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _explorerUrlCtrl,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.travel_explore_outlined, size: 20),
                  labelText: 'Explorer API URL',
                  filled: true,
                  fillColor: cs.surface.withOpacity(0.45),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.sync_rounded),
                label: const Text('Save & Reconnect'),
                onPressed: () async {
                  final prefs = await SharedPreferences.getInstance();
                  _rpc.rpcUrl = _rpcUrlCtrl.text.trim();
                  _rpc.rpcToken = _rpcTokenCtrl.text.trim();
                  _rpc.explorerUrl = _explorerUrlCtrl.text.trim();
                  await prefs.setString('rpc_url', _rpc.rpcUrl);
                  await prefs.setString('rpc_token', _rpc.rpcToken);
                  await prefs.setString('explorer_url', _rpc.explorerUrl);
                  _showSnack('Settings saved');
                  await _refreshBalance();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QrScannerPage extends StatefulWidget {
  final bool addressMode;
  const _QrScannerPage({this.addressMode = false});

  @override
  State<_QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<_QrScannerPage> {
  late final MobileScannerController _ctrl;
  bool _popped = false;
  String? _statusHint;
  double _zoom = 0.25;
  String? _frameCrc;
  int _frameTotal = 0;
  final Map<int, String> _frameChunks = {};

  @override
  void initState() {
    super.initState();
    _ctrl = MobileScannerController(
      detectionSpeed: DetectionSpeed.unrestricted,
      formats: const [BarcodeFormat.qrCode],
      cameraResolution: const Size(1440, 1080),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ctrl.setZoomScale(_zoom);
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.addressMode ? 'Scan QKH Address' : 'Scan QPQR-R Barcode'),
        actions: [
          IconButton(
            tooltip: 'Toggle Flash',
            icon: const Icon(Icons.flash_on_rounded),
            onPressed: () => _ctrl.toggleTorch(),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _ctrl,
            onDetect: (capture) {
              if (_popped) return;
              for (final b in capture.barcodes) {
                var val = (b.rawValue ?? '').trim();
                if (val.isEmpty && b.rawBytes != null) {
                  val = utf8.decode(b.rawBytes!, allowMalformed: true).trim();
                }
                if (val.isEmpty) continue;
                if (!widget.addressMode && val.startsWith('QPQR-F:')) {
                  final body = val.substring(7);
                  final colonIdx = body.indexOf(':');
                  if (colonIdx > 0) {
                    final headerParts = body.substring(0, colonIdx).split('/');
                    final chunk = body.substring(colonIdx + 1);
                    if (headerParts.length == 3) {
                      final idx = int.tryParse(headerParts[0]);
                      final total = int.tryParse(headerParts[1]);
                      final crc = headerParts[2].toUpperCase();
                      if (idx != null && total != null && total > 0 && idx >= 1 && idx <= total && crc.length == 4) {
                        if (_frameCrc != crc || _frameTotal != total) {
                          _frameCrc = crc;
                          _frameTotal = total;
                          _frameChunks.clear();
                        }
                        if (!_frameChunks.containsKey(idx)) {
                          _frameChunks[idx] = chunk;
                          if (_frameChunks.length == _frameTotal) {
                            final full = List.generate(_frameTotal, (i) => _frameChunks[i + 1] ?? '').join();
                            final actualCrc = QuickPayCrypto.hash256HexUtf8(full).substring(0, 4).toUpperCase();
                            if (actualCrc == crc && (full.startsWith('QPQR1:') || full.startsWith('QPQR-R:'))) {
                              _popped = true;
                              Navigator.pop(context, full);
                              return;
                            } else {
                              _frameChunks.clear();
                              if (mounted) {
                                setState(() => _statusHint = 'Frame checksum mismatch — rescanning...');
                              }
                            }
                          } else if (mounted) {
                            setState(() {
                              _statusHint = 'Fast Scan: ${_frameChunks.length} / $_frameTotal frames';
                            });
                          }
                        }
                        continue;
                      }
                    }
                  }
                }
                final match = widget.addressMode
                    ? QuickPayCrypto.isValidQkhAddress(val)
                    : (val.startsWith('QPQR1:') || val.startsWith('QPQR-R:'));
                if (match) {
                  _popped = true;
                  Navigator.pop(context, val);
                  return;
                }
                if (mounted) {
                  setState(() {
                    _statusHint = widget.addressMode
                        ? 'QR read (${val.length} chars) — not a valid QKH address'
                        : 'QR read (${val.length} chars) — expected QPQR1:/QPQR-R:';
                  });
                }
              }
            },
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _QrCrosshairPainter(),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 24,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.zoom_in_rounded, color: Colors.white70, size: 18),
                      Expanded(
                        child: Slider(
                          value: _zoom,
                          min: 0.0,
                          max: 0.85,
                          onChanged: (v) {
                            setState(() => _zoom = v);
                            _ctrl.setZoomScale(v);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Text(
                    _statusHint ??
                        (widget.addressMode
                            ? 'Point camera at a QKH Address QR code'
                            : 'Hold ~25cm away & use zoom slider so camera stays in focus'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QrCrosshairPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final side = (size.width < size.height ? size.width : size.height) * 0.68;
    final left = (size.width - side) / 2;
    final top = (size.height - side) / 2 - 24;
    final rect = Rect.fromLTWH(left, top, side, side);

    // Subtle darkened outer vignette outside the scan box
    final outer = Path()..addRect(Offset.zero & size);
    final inner = Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)));
    final mask = Path.combine(PathOperation.difference, outer, inner);
    canvas.drawPath(mask, Paint()..color = Colors.black.withValues(alpha: 0.48));

    // 4 crisp corner brackets + center dot matching user's crosshair guide
    final bracketPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 4.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;
    final cornerLen = side * 0.22;

    // Top-left
    canvas.drawLine(Offset(rect.left, rect.top + cornerLen), Offset(rect.left, rect.top), bracketPaint);
    canvas.drawLine(Offset(rect.left, rect.top), Offset(rect.left + cornerLen, rect.top), bracketPaint);
    // Top-right
    canvas.drawLine(Offset(rect.right - cornerLen, rect.top), Offset(rect.right, rect.top), bracketPaint);
    canvas.drawLine(Offset(rect.right, rect.top), Offset(rect.right, rect.top + cornerLen), bracketPaint);
    // Bottom-left
    canvas.drawLine(Offset(rect.left, rect.bottom - cornerLen), Offset(rect.left, rect.bottom), bracketPaint);
    canvas.drawLine(Offset(rect.left, rect.bottom), Offset(rect.left + cornerLen, rect.bottom), bracketPaint);
    // Bottom-right
    canvas.drawLine(Offset(rect.right - cornerLen, rect.bottom), Offset(rect.right, rect.bottom), bracketPaint);
    canvas.drawLine(Offset(rect.right, rect.bottom), Offset(rect.right, rect.bottom - cornerLen), bracketPaint);

    // Center dot
    canvas.drawCircle(
      rect.center,
      4.5,
      Paint()..color = Colors.white.withValues(alpha: 0.92),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _SwipeRightBackWrapper extends StatefulWidget {
  final Widget child;
  const _SwipeRightBackWrapper({required this.child});

  @override
  State<_SwipeRightBackWrapper> createState() => _SwipeRightBackWrapperState();
}

class _SwipeRightBackWrapperState extends State<_SwipeRightBackWrapper> {
  double _dragDx = 0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _dragDx = 0,
      onHorizontalDragUpdate: (d) {
        if (d.delta.dx > 0) _dragDx += d.delta.dx;
      },
      onHorizontalDragEnd: (d) {
        final vel = d.primaryVelocity ?? 0;
        if (vel > 280 || _dragDx > 72) {
          Navigator.of(context).maybePop();
        }
        _dragDx = 0;
      },
      child: widget.child,
    );
  }
}
