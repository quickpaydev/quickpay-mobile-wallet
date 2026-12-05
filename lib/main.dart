import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'crypto/quickpay_crypto.dart';
import 'models/quickpay_tx.dart';
import 'screens/splash_onboarding.dart';
import 'services/rpc_client.dart';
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
  bool _darkMode = true;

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
    return MaterialApp(
      title: 'QuickPay Wallet',
      debugShowCheckedModeBanner: false,
      themeMode: _darkMode ? ThemeMode.dark : ThemeMode.light,
      theme: ThemeData(colorScheme: lightScheme, useMaterial3: true),
      darkTheme: ThemeData(colorScheme: darkScheme, useMaterial3: true),
      home: SplashGateScreen(
        homeBuilder: () => WalletHomeScreen(
          darkMode: _darkMode,
          onToggleDark: (v) => setState(() => _darkMode = v),
        ),
      ),
    );
  }
}

class WalletHomeScreen extends StatefulWidget {
  final bool darkMode;
  final ValueChanged<bool> onToggleDark;

  const WalletHomeScreen({
    super.key,
    required this.darkMode,
    required this.onToggleDark,
  });

  @override
  State<WalletHomeScreen> createState() => _WalletHomeScreenState();
}

class _WalletHomeScreenState extends State<WalletHomeScreen> {
  final WalletStore _store = WalletStore();
  final QuickPayRpcClient _rpc = QuickPayRpcClient();

  int _tabIndex = 0;
  int _selectedAccountIndex = 0;
  bool _syncing = true;
  String _balance = '0.00000000';
  String _immature = '0.00000000';
  int _nonce = 0;
  int _chainHeight = 0;
  List<Map<String, dynamic>> _txs = [];
  String _statusMsg = '';

  final _sendToCtrl = TextEditingController();
  final _sendAmtCtrl = TextEditingController();
  final _sendFeeCtrl = TextEditingController(text: '0.00076000');

  final _qrToCtrl = TextEditingController();
  final _qrAmtCtrl = TextEditingController();
  String _generatedQrPayload = '';
  final _qrInputCtrl = TextEditingController();

  final _rpcUrlCtrl = TextEditingController(text: 'http://s4.natbox.io:11152/');
  final _rpcTokenCtrl = TextEditingController();
  final _explorerUrlCtrl = TextEditingController(text: 'http://s4.natbox.io:11154');

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    _rpc.rpcUrl = prefs.getString('rpc_url') ?? 'http://s4.natbox.io:11152/';
    _rpc.rpcToken = prefs.getString('rpc_token') ?? '';
    _rpc.explorerUrl = prefs.getString('explorer_url') ?? 'http://s4.natbox.io:11154';
    _rpcUrlCtrl.text = _rpc.rpcUrl;
    _rpcTokenCtrl.text = _rpc.rpcToken;
    _explorerUrlCtrl.text = _rpc.explorerUrl;

    await _store.load();
    if (_store.accounts.isEmpty) {
      _store.createNewAccount(label: 'Mobile Main');
      await _store.save();
    }
    if (mounted) {
      setState(() {
        _statusMsg = 'Syncing with network...';
      });
    }
    await _refreshBalance();
    if (mounted) setState(() => _syncing = false);
  }

  WalletAccount? get _activeAccount {
    if (_store.accounts.isEmpty) return null;
    if (_selectedAccountIndex >= _store.accounts.length) _selectedAccountIndex = 0;
    return _store.accounts[_selectedAccountIndex];
  }

  Future<void> _refreshBalance() async {
    final acc = _activeAccount;
    if (acc == null) return;
    try {
      final info = await _rpc.getBlockchainInfo();
      final addrData = await _rpc.getAddressInfo(acc.address, page: 1, limit: 25);
      if (!mounted) return;
      setState(() {
        _chainHeight = (info['height'] as num?)?.toInt() ?? 0;
        _balance = addrData['balance']?.toString() ?? '0.00000000';
        _immature = addrData['immature_balance']?.toString() ?? '0.00000000';
        _nonce = (addrData['nonce'] as num?)?.toInt() ?? 0;
        _txs = (addrData['transactions'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _statusMsg = 'Synced height #$_chainHeight';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMsg = 'Offline / RPC error: $e');
    }
  }

  Future<bool> _ensureUnlocked() async {
    if (!_store.encrypted || !_store.locked) return true;
    final pass = await _promptPassphrase('Unlock Wallet', 'Enter your wallet passphrase:');
    if (pass == null || pass.isEmpty) return false;
    try {
      await _store.unlock(pass);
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

  void _showSnack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? const Color(0xFFDC2626) : null,
      ),
    );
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
            _keyCopyTile('QKH Address', acc.address),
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
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: value));
                  _showSnack('Copied $label');
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _sendStandardTx() async {
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    try {
      final toAddr = _sendToCtrl.text.trim();
      if (!QuickPayCrypto.isValidQkhAddress(toAddr)) {
        throw const FormatException('Invalid recipient QKH address');
      }
      final amt = P2PTxQKH.formatFixed8(_sendAmtCtrl.text);
      final fee = P2PTxQKH.formatFixed8(_sendFeeCtrl.text);
      final addrInfo = await _rpc.getAddressInfo(acc.address, page: 1, limit: 1);
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;

      final tx = P2PTxQKH(
        from: acc.address,
        to: toAddr,
        amount: amt,
        fee: fee,
        nonce: nextNonce,
        script: P2PTxQKH.standardScript,
        pubkey: acc.pubkeyHex,
      );
      tx.sign(QuickPayCrypto.hexToBytes(acc.privkeyHex));
      final txid = await _rpc.sendRawTransaction(tx);
      _showSnack('Broadcasted: $txid');
      await _refreshBalance();
    } catch (e) {
      _showSnack('Send failed: $e', error: true);
    }
  }

  Future<void> _generateQrPayment() async {
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    try {
      final toAddr = _qrToCtrl.text.trim();
      if (!QuickPayCrypto.isValidQkhAddress(toAddr)) {
        throw const FormatException('Invalid recipient QKH address');
      }
      final amt = P2PTxQKH.formatFixed8(_qrAmtCtrl.text);
      final fee = await _rpc.estimateFee(blocks: 1, weight: 380);
      final addrInfo = await _rpc.getAddressInfo(acc.address, page: 1, limit: 1);
      final nextNonce = (addrInfo['nonce'] as num?)?.toInt() ?? _nonce;

      final tx = P2PTxQKH(
        from: acc.address,
        to: toAddr,
        amount: amt,
        fee: fee,
        nonce: nextNonce,
        script: P2PTxQKH.qrMutualScript,
        pubkey: acc.pubkeyHex,
      );
      tx.sign(QuickPayCrypto.hexToBytes(acc.privkeyHex));
      setState(() => _generatedQrPayload = tx.toQrPayload());
    } catch (e) {
      _showSnack('QR Error: $e', error: true);
    }
  }

  Future<void> _scanQrWithCamera() async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const _QrScannerPage()),
    );
    if (scanned != null && scanned.isNotEmpty) {
      setState(() => _qrInputCtrl.text = scanned);
    }
  }

  Future<void> _acceptAndBroadcastQr() async {
    if (!await _ensureUnlocked()) return;
    final acc = _activeAccount;
    if (acc == null) return;
    try {
      final tx = P2PTxQKH.fromQrPayload(_qrInputCtrl.text);
      tx.counterSignRecipient(QuickPayCrypto.hexToBytes(acc.privkeyHex), acc.pubkeyHex);
      final txid = await _rpc.sendRawTransaction(tx);
      _showSnack('Quick Pay accepted & broadcast: $txid');
      await _refreshBalance();
    } catch (e) {
      _showSnack('QR Accept failed: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildOverviewTab(),
      _buildSendTab(),
      _buildQrTab(),
      _buildSettingsTab(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('QuickPay Core Mobile'),
        bottom: _syncing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshBalance,
          ),
        ],
      ),
      body: pages[_tabIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.account_balance_wallet), label: 'Overview'),
          NavigationDestination(icon: Icon(Icons.send), label: 'Send'),
          NavigationDestination(icon: Icon(Icons.qr_code_2), label: 'Quick Pay'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }

  Widget _buildOverviewTab() {
    final acc = _activeAccount;
    final secText = !_store.encrypted
        ? 'Unencrypted (Insecure)'
        : (_store.locked ? 'Encrypted & Locked' : 'Encrypted (Unlocked)');
    final secColor = !_store.encrypted
        ? const Color(0xFFDC2626)
        : (_store.locked ? const Color(0xFF16A34A) : const Color(0xFF0284C7));

    return RefreshIndicator(
      onRefresh: _refreshBalance,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (acc != null) ...[
            DropdownButtonFormField<int>(
              value: _selectedAccountIndex,
              decoration: const InputDecoration(
                labelText: 'Active QKH Address',
                border: OutlineInputBorder(),
              ),
              items: List.generate(
                _store.accounts.length,
                (i) => DropdownMenuItem(
                  value: i,
                  child: Text(
                    _store.accounts[i].label.isEmpty
                        ? _store.accounts[i].address
                        : '${_store.accounts[i].label} (${_store.accounts[i].address})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              onChanged: (v) async {
                if (v == null) return;
                setState(() => _selectedAccountIndex = v);
                await _refreshBalance();
              },
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$_balance QP', style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: 4),
                    Text('Immature: $_immature QP  |  Nonce: $_nonce'),
                    const SizedBox(height: 4),
                    Text('Security: $secText', style: TextStyle(color: secColor, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(_statusMsg, style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copy Addr'),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: acc.address));
                            _showSnack('Address copied');
                          },
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.vpn_key, size: 16),
                          label: const Text('Dump Key'),
                          onPressed: _exportKeys,
                        ),
                        FilledButton.tonalIcon(
                          icon: Icon(_store.locked ? Icons.lock_open : Icons.lock, size: 16),
                          label: Text(!_store.encrypted
                              ? 'Encrypt & Lock'
                              : (_store.locked ? 'Unlock' : 'Lock')),
                          onPressed: _openEncryptOrLockDialog,
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('New Addr'),
                          onPressed: () async {
                            if (!await _ensureUnlocked()) return;
                            _store.createNewAccount(label: 'Addr ${_store.accounts.length + 1}');
                            await _store.save();
                            setState(() => _selectedAccountIndex = _store.accounts.length - 1);
                            await _refreshBalance();
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text('Recent Transactions', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            if (_txs.isEmpty)
              const Card(child: Padding(padding: EdgeInsets.all(14), child: Text('No transactions yet.')))
            else
              ..._txs.map((t) => Card(
                    child: ListTile(
                      leading: Icon(
                        t['direction'] == 'send' ? Icons.north_east : Icons.south_west,
                        color: t['direction'] == 'send' ? Colors.orange : Colors.green,
                      ),
                      title: Text('${t['amount']} QP (${t['direction']})'),
                      subtitle: Text('Block #${t['block_height']} • ${t['tx_id']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  )),
          ],
        ],
      ),
    );
  }

  Widget _buildSendTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _sendToCtrl,
          decoration: const InputDecoration(labelText: 'Recipient (Qh...)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _sendAmtCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Amount (QP)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _sendFeeCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Fee (QP)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          icon: const Icon(Icons.send),
          label: const Text('Sign & Broadcast'),
          onPressed: _sendStandardTx,
        ),
      ],
    );
  }

  Widget _buildQrTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Create Quick Pay Barcode (Payer)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        TextField(
          controller: _qrToCtrl,
          decoration: const InputDecoration(labelText: 'Recipient (Qh...)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _qrAmtCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Amount (QP)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 10),
        FilledButton(onPressed: _generateQrPayment, child: const Text('Generate QPQR1 Barcode')),
        if (_generatedQrPayload.isNotEmpty) ...[
          const SizedBox(height: 12),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: _generatedQrPayload, size: 220),
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(_generatedQrPayload, style: const TextStyle(fontFamily: 'monospace', fontSize: 10)),
        ],
        const Divider(height: 32),
        Text('Accept Quick Pay Barcode (Recipient)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.camera_alt),
          label: const Text('Scan with iPhone Camera'),
          onPressed: _scanQrWithCamera,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _qrInputCtrl,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'QPQR1:... Payload', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 10),
        FilledButton.tonal(
          onPressed: _acceptAndBroadcastQr,
          child: const Text('Counter-Sign & Broadcast'),
        ),
      ],
    );
  }

  Widget _buildSettingsTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          title: const Text('Dark Mode'),
          value: widget.darkMode,
          onChanged: widget.onToggleDark,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _rpcUrlCtrl,
          decoration: const InputDecoration(labelText: 'Node RPC URL', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _rpcTokenCtrl,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'RPC Bearer Token', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _explorerUrlCtrl,
          decoration: const InputDecoration(labelText: 'Explorer API URL', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 14),
        FilledButton(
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
          child: const Text('Save & Reconnect'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          icon: const Icon(Icons.replay),
          label: const Text('Replay Welcome / Onboarding'),
          onPressed: () async {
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
    );
  }
}

class _QrScannerPage extends StatelessWidget {
  const _QrScannerPage();

  @override
  Widget build(BuildContext context) {
    var popped = false;
    return Scaffold(
      appBar: AppBar(title: const Text('Scan QPQR1 Barcode')),
      body: MobileScanner(
        onDetect: (capture) {
          if (popped) return;
          for (final b in capture.barcodes) {
            final val = b.rawValue ?? '';
            if (val.startsWith('QPQR1:')) {
              popped = true;
              Navigator.pop(context, val);
              return;
            }
          }
        },
      ),
    );
  }
}
