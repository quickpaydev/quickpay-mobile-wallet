import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../crypto/quickpay_crypto.dart';
import '../models/quickpay_tx.dart';
import '../services/wallet_store.dart';

String _greetingForHour(int hour) {
  if (hour < 12) return 'Good Morning';
  if (hour < 17) return 'Good Afternoon';
  return 'Good Evening';
}

String _formatNetworkName(String net) {
  final s = net.trim();
  if (s.isEmpty) return 'Testnet';
  return '${s[0].toUpperCase()}${s.substring(1).toLowerCase()}';
}

String _shortAddr(String addr) {
  if (addr.length <= 18) return addr;
  return '${addr.substring(0, 10)}...${addr.substring(addr.length - 8)}';
}

const List<List<Color>> cardPalettes = [
  [Color(0xFF0A2540), Color(0xFF0369A1), Color(0xFF0284C7)], // Ocean Blue
  [Color(0xFF064E3B), Color(0xFF047857), Color(0xFF10B981)], // Emerald Teal
  [Color(0xFF312E81), Color(0xFF4338CA), Color(0xFF6366F1)], // Royal Indigo
  [Color(0xFF4C1D95), Color(0xFF6D28D9), Color(0xFF8B5CF6)], // Midnight Violet
  [Color(0xFF7C2D12), Color(0xFFC2410C), Color(0xFFF97316)], // Sunset Amber
  [Color(0xFF831843), Color(0xFFBE185D), Color(0xFFEC4899)], // Crimson Rose
  [Color(0xFF164E63), Color(0xFF0E7490), Color(0xFF06B6D4)], // Arctic Cyan
  [Color(0xFF1E293B), Color(0xFF334155), Color(0xFF0F766E)], // Slate Jade
];

List<Color> _cardColorsForAddress(String address, int index, Map<String, int> colorMap) {
  final saved = colorMap[address];
  if (saved != null && saved >= 0) {
    return cardPalettes[saved % cardPalettes.length];
  }
  return cardPalettes[index % cardPalettes.length];
}

const List<int> _qrAlphaMaxCharsLevelL = [
  25, 47, 77, 114, 154, 195, 224, 279, 335, 395,
  468, 535, 619, 667, 758, 854, 938, 1046, 1153, 1249,
  1352, 1460, 1588, 1704, 1853, 1990, 2132, 2223, 2369, 2520,
  2677, 2840, 3009, 3183, 3351, 3537, 3729, 3927, 4087, 4296,
];

final RegExp _qrAlphaNumRegex =
    RegExp(r'^[-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+./:]+$');

class PrecomputedQrMatrix {
  final int version;
  final int moduleCount;
  final Uint8List modules;

  const PrecomputedQrMatrix({
    required this.version,
    required this.moduleCount,
    required this.modules,
  });
}

QrCode _createQrCodeObject(String data) {
  if (_qrAlphaNumRegex.hasMatch(data) && data.length <= _qrAlphaMaxCharsLevelL.last) {
    var version = 40;
    for (var i = 0; i < _qrAlphaMaxCharsLevelL.length; i++) {
      if (data.length <= _qrAlphaMaxCharsLevelL[i]) {
        version = i + 1;
        break;
      }
    }
    while (version <= 40) {
      try {
        return QrCode(version, QrErrorCorrectLevel.L)..addAlphaNumeric(data);
      } on InputTooLongException {
        version++;
      }
    }
  }
  return QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.L);
}

PrecomputedQrMatrix buildPaymentQrMatrix(String data) {
  final qr = _createQrCodeObject(data);
  final img = QrImage(qr);
  final n = img.moduleCount;
  final modules = Uint8List(n * n);
  for (var r = 0; r < n; r++) {
    final rowOff = r * n;
    for (var c = 0; c < n; c++) {
      modules[rowOff + c] = img.isDark(r, c) ? 1 : 0;
    }
  }
  return PrecomputedQrMatrix(version: qr.typeNumber, moduleCount: n, modules: modules);
}

List<PrecomputedQrMatrix> buildFastScanQrFrames(String barcode, {int chunkChars = 420}) {
  if (barcode.length <= chunkChars) {
    return [buildPaymentQrMatrix(barcode)];
  }
  final crc4 = QuickPayCrypto.hash256HexUtf8(barcode).substring(0, 4).toUpperCase();
  final total = (barcode.length + chunkChars - 1) ~/ chunkChars;
  final frames = <PrecomputedQrMatrix>[];
  for (var i = 0; i < total; i++) {
    final start = i * chunkChars;
    final end = (start + chunkChars < barcode.length) ? start + chunkChars : barcode.length;
    final framePayload = 'QPQR-F:${i + 1}/$total/$crc4:${barcode.substring(start, end)}';
    frames.add(buildPaymentQrMatrix(framePayload));
  }
  return frames;
}

QrCode buildPaymentQrCode(String data) {
  final qr = _createQrCodeObject(data);
  QrImage(qr);
  return qr;
}

class _PrecomputedQrView extends StatelessWidget {
  final PrecomputedQrMatrix matrix;
  final double size;

  const _PrecomputedQrView({required this.matrix, this.size = 256});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(size),
        painter: _PrecomputedQrPainter(matrix),
      ),
    );
  }
}

class _PrecomputedQrPainter extends CustomPainter {
  final PrecomputedQrMatrix matrix;

  const _PrecomputedQrPainter(this.matrix);

  @override
  void paint(Canvas canvas, Size size) {
    final n = matrix.moduleCount;
    if (n <= 0) return;
    final cell = size.shortestSide / n;
    final paint = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    final m = matrix.modules;
    for (var r = 0; r < n; r++) {
      final rowOff = r * n;
      final top = r * cell;
      final bottom = (r + 1) * cell;
      var c = 0;
      while (c < n) {
        if (m[rowOff + c] == 0) {
          c++;
          continue;
        }
        final start = c;
        while (c < n && m[rowOff + c] != 0) {
          c++;
        }
        canvas.drawRect(Rect.fromLTRB(start * cell, top, c * cell, bottom), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PrecomputedQrPainter oldDelegate) =>
      !identical(oldDelegate.matrix, matrix);
}

String _formatUnixTime(dynamic ts) {
  if (ts == null) return '-';
  final sec = (ts is num) ? ts.toInt() : int.tryParse(ts.toString()) ?? 0;
  if (sec <= 0) return '-';
  final dt = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}

String _formatBytes(dynamic bytesVal) {
  final b = (bytesVal is num) ? bytesVal.toDouble() : double.tryParse(bytesVal?.toString() ?? '0') ?? 0;
  if (b < 1024) return '${b.toInt()} B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
}

class HomeDashboardView extends StatelessWidget {
  final WalletAccount? activeAccount;
  final List<WalletAccount> accounts;
  final Map<String, int> cardColorMap;
  final int selectedAccountIndex;
  final String balance;
  final String immatureBalance;
  final BigInt pendingDeltaUnits;
  final int nonce;
  final int remainingPqLeaves;
  final int chainHeight;
  final String networkName;
  final String currencyUnit;
  final int peerCount;
  final bool hideBalance;
  final bool syncing;
  final bool isOnline;
  final String statusMsg;
  final List<Map<String, dynamic>> txs;
  final VoidCallback onToggleHideBalance;
  final ValueChanged<int> onSelectAccount;
  final Future<void> Function() onRefresh;
  final VoidCallback onOpenSend;
  final VoidCallback onOpenReceive;
  final VoidCallback onOpenQrPay;
  final VoidCallback onOpenActivity;
  final VoidCallback onOpenNetwork;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenImportKey;
  final VoidCallback onRenameActiveAccount;
  final VoidCallback? onSweepAndRotate;
  final VoidCallback? onOpenLeafRefill;
  final ValueChanged<String> onCopy;
  final ValueChanged<Map<String, dynamic>> onInspectTx;

  const HomeDashboardView({
    super.key,
    required this.activeAccount,
    required this.accounts,
    required this.cardColorMap,
    required this.selectedAccountIndex,
    required this.balance,
    required this.immatureBalance,
    required this.pendingDeltaUnits,
    required this.nonce,
    this.remainingPqLeaves = 128,
    required this.chainHeight,
    required this.networkName,
    this.currencyUnit = 'QP',
    required this.peerCount,
    required this.hideBalance,
    required this.syncing,
    required this.isOnline,
    required this.statusMsg,
    required this.txs,
    required this.onToggleHideBalance,
    required this.onSelectAccount,
    required this.onRefresh,
    required this.onOpenSend,
    required this.onOpenReceive,
    required this.onOpenQrPay,
    required this.onOpenActivity,
    required this.onOpenNetwork,
    required this.onOpenAccount,
    required this.onOpenImportKey,
    required this.onRenameActiveAccount,
    this.onSweepAndRotate,
    this.onOpenLeafRefill,
    required this.onCopy,
    required this.onInspectTx,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final acc = activeAccount;
    final greeting = _greetingForHour(DateTime.now().hour);
    final hasPending = pendingDeltaUnits != BigInt.zero;
    final pendingPrefix = pendingDeltaUnits > BigInt.zero ? '+' : '';
    final pendingFormatted = '$pendingPrefix${P2PTxQKH.formatUnits(pendingDeltaUnits)} $currencyUnit';
    final hasImmature = P2PTxQKH.parseUnits(immatureBalance) > BigInt.zero;

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          // 1. User Greeting & Network Status Pill
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$greeting,',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            acc?.label.isNotEmpty == true ? acc!.label : 'QP-User',
                            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                          tooltip: 'Rename wallet',
                          icon: Icon(Icons.edit_outlined, size: 17, color: cs.onSurfaceVariant),
                          onPressed: onRenameActiveAccount,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              InkWell(
                onTap: onOpenNetwork,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: (isOnline ? const Color(0xFF16A34A) : const Color(0xFFDC2626)).withOpacity(0.14),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: (isOnline ? const Color(0xFF16A34A) : const Color(0xFFDC2626)).withOpacity(0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 8,
                        color: isOnline ? const Color(0xFF22C55E) : const Color(0xFFEF4444),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isOnline ? _formatNetworkName(networkName) : 'Offline',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isOnline ? const Color(0xFF22C55E) : const Color(0xFFEF4444),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 2 & 3. Swipeable Active Balance Card + Odometer Animation + Hide Toggle
          _SwipeableBalanceCard(
            accounts: accounts,
            cardColorMap: cardColorMap,
            selectedAccountIndex: selectedAccountIndex,
            balance: balance,
            currencyUnit: currencyUnit,
            immatureBalance: immatureBalance,
            pendingDeltaUnits: pendingDeltaUnits,
            pendingFormatted: pendingFormatted,
            hasPending: hasPending,
            hasImmature: hasImmature,
            hideBalance: hideBalance,
            onToggleHideBalance: onToggleHideBalance,
            onSelectAccount: onSelectAccount,
            onCopy: onCopy,
          ),
          const SizedBox(height: 20),

          // 5. Service Menu Grid (myBCA style)
          Text(
            'QuickPay Services',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 14),
          if (acc != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: remainingPqLeaves <= 5
                    ? const Color(0xFF7F1D1D).withValues(alpha: 0.22)
                    : (remainingPqLeaves <= 20
                        ? const Color(0xFF78350F).withValues(alpha: 0.22)
                        : cs.surfaceContainerHighest.withValues(alpha: 0.45)),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: remainingPqLeaves <= 5
                      ? const Color(0xFFEF4444)
                      : (remainingPqLeaves <= 20
                          ? const Color(0xFFF59E0B)
                          : cs.outlineVariant.withValues(alpha: 0.5)),
                ),
              ),
              child: Builder(
                builder: (context) {
                  final barColor = remainingPqLeaves <= 5
                      ? const Color(0xFFEF4444)
                      : (remainingPqLeaves <= 20 ? const Color(0xFFF59E0B) : const Color(0xFF10B981));
                  final frac = (remainingPqLeaves / 128.0).clamp(0.0, 1.0);
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Expanded(
                              child: Container(
                                height: 34,
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: barColor.withValues(alpha: 0.7), width: 1.6),
                                ),
                                child: Stack(
                                  children: [
                                    FractionallySizedBox(
                                      widthFactor: frac,
                                      heightFactor: 1.0,
                                      alignment: Alignment.centerLeft,
                                      child: Container(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(6),
                                          gradient: LinearGradient(
                                            colors: [
                                              barColor.withValues(alpha: 0.75),
                                              barColor,
                                            ],
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: barColor.withValues(alpha: 0.35),
                                              blurRadius: 8,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Center(
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 10),
                                        child: Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            const Flexible(
                                              child: Text(
                                                '⚡ Leaf',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.white,
                                                  shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              '⚡ $remainingPqLeaves / 128',
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w900,
                                                color: Colors.white,
                                                shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Container(
                              width: 4,
                              height: 14,
                              margin: const EdgeInsets.only(left: 2),
                              decoration: BoxDecoration(
                                color: barColor.withValues(alpha: 0.8),
                                borderRadius: const BorderRadius.horizontal(right: Radius.circular(3)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (onSweepAndRotate != null && remainingPqLeaves <= 20) ...[
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: onSweepAndRotate,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Sweep'),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
          ],
          GridView.count(
            crossAxisCount: 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 0.95,
            children: [
              _ServiceTile(
                icon: Icons.north_east_rounded,
                label: 'Send',
                color: const Color(0xFF0284C7),
                onTap: onOpenSend,
              ),
              _ServiceTile(
                icon: Icons.south_west_rounded,
                label: 'Receive',
                color: const Color(0xFF16A34A),
                onTap: onOpenReceive,
              ),
              _ServiceTile(
                icon: Icons.qr_code_scanner_rounded,
                label: 'QR-Pay',
                color: const Color(0xFF0EA5E9),
                onTap: onOpenQrPay,
              ),
              _ServiceTile(
                icon: Icons.receipt_long_rounded,
                label: 'Activity',
                color: const Color(0xFFF59E0B),
                onTap: onOpenActivity,
              ),
              _ServiceTile(
                icon: Icons.hub_rounded,
                label: 'Network',
                color: const Color(0xFF8B5CF6),
                onTap: onOpenNetwork,
              ),
              _ServiceTile(
                icon: Icons.key_rounded,
                label: 'Import Key',
                color: const Color(0xFF14B8A6),
                onTap: onOpenImportKey,
              ),
              _ServiceTile(
                icon: Icons.manage_accounts_rounded,
                label: 'Account',
                color: const Color(0xFFEC4899),
                onTap: onOpenAccount,
              ),
              _ServiceTile(
                icon: Icons.local_gas_station_rounded,
                label: 'Leaf Refill',
                color: const Color(0xFFF59E0B),
                onTap: onOpenLeafRefill ?? onOpenAccount,
              ),
            ],
          ),
          const SizedBox(height: 22),

          // 4. Recent Transaction History (Activity Preview)
          Row(
            children: [
              Text(
                'Recent Activity',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              TextButton(onPressed: onOpenActivity, child: const Text('See All')),
            ],
          ),
          if (txs.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(Icons.history, color: cs.onSurfaceVariant),
                    const SizedBox(width: 12),
                    const Expanded(child: Text('No transactions recorded for this address yet.')),
                  ],
                ),
              ),
            )
          else
            ...txs.take(4).map((t) => _TxTileCard(tx: t, hideBalance: hideBalance, currencyUnit: currencyUnit, onTap: () => onInspectTx(t))),
        ],
      ),
    );
  }
}

class _SwipeableBalanceCard extends StatefulWidget {
  final List<WalletAccount> accounts;
  final Map<String, int> cardColorMap;
  final int selectedAccountIndex;
  final String balance;
  final String currencyUnit;
  final String immatureBalance;
  final BigInt pendingDeltaUnits;
  final String pendingFormatted;
  final bool hasPending;
  final bool hasImmature;
  final bool hideBalance;
  final VoidCallback onToggleHideBalance;
  final ValueChanged<int> onSelectAccount;
  final ValueChanged<String> onCopy;

  const _SwipeableBalanceCard({
    required this.accounts,
    required this.cardColorMap,
    required this.selectedAccountIndex,
    required this.balance,
    this.currencyUnit = 'QP',
    required this.immatureBalance,
    required this.pendingDeltaUnits,
    required this.pendingFormatted,
    required this.hasPending,
    required this.hasImmature,
    required this.hideBalance,
    required this.onToggleHideBalance,
    required this.onSelectAccount,
    required this.onCopy,
  });

  @override
  State<_SwipeableBalanceCard> createState() => _SwipeableBalanceCardState();
}

class _SwipeableBalanceCardState extends State<_SwipeableBalanceCard> {
  late PageController _pageCtrl;

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController(initialPage: widget.selectedAccountIndex);
  }

  @override
  void didUpdateWidget(covariant _SwipeableBalanceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedAccountIndex != oldWidget.selectedAccountIndex &&
        _pageCtrl.hasClients &&
        _pageCtrl.page?.round() != widget.selectedAccountIndex) {
      _pageCtrl.animateToPage(
        widget.selectedAccountIndex,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.accounts.isEmpty ? 1 : widget.accounts.length;
    final hasExtras = widget.hasPending || widget.hasImmature;
    final cardHeight = 168.0 + (hasExtras ? 34.0 : 0.0) + (count > 1 ? 18.0 : 0.0);

    return SizedBox(
      height: cardHeight,
      child: PageView.builder(
        controller: _pageCtrl,
        itemCount: count,
        onPageChanged: (idx) {
          if (idx != widget.selectedAccountIndex) {
            widget.onSelectAccount(idx);
          }
        },
        itemBuilder: (_, idx) {
          final acc = widget.accounts.isEmpty ? null : widget.accounts[idx];
          final netName = widget.currencyUnit == 'QPC' ? 'mainnet' : 'testnet';
          final displayAddr = acc?.addressForNetwork(netName) ?? '';
          final isActive = idx == widget.selectedAccountIndex;
          final colors = _cardColorsForAddress(acc?.address ?? '', idx, widget.cardColorMap);

          return _HoldToPayMeCard(
            colors: colors,
            onTriggered: acc == null
                ? null
                : () => _showPayMeQrDialog(
                      context,
                      account: acc,
                      displayAddress: displayAddr,
                      colors: colors,
                      onCopy: widget.onCopy,
                    ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      acc?.label.isNotEmpty == true ? 'Active ${widget.currencyUnit} Balance • ${acc!.label}' : 'Active ${widget.currencyUnit} Balance',
                      style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    const Spacer(),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: widget.hideBalance ? 'Show balance' : 'Hide balance',
                      icon: Icon(
                        widget.hideBalance ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                        color: Colors.white,
                        size: 20,
                      ),
                      onPressed: widget.onToggleHideBalance,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _SpeedometerBalanceText(
                  balance: isActive ? widget.balance : '0.00000000',
                  hideBalance: widget.hideBalance,
                  currencyUnit: widget.currencyUnit,
                ),
                if (isActive && hasExtras) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (widget.hasPending)
                        _BalancePill(
                          label: widget.hideBalance ? 'Pending: ••••' : 'Pending: ${widget.pendingFormatted}',
                          color: const Color(0xFFF59E0B),
                        ),
                      if (widget.hasImmature)
                        _BalancePill(
                          label: widget.hideBalance ? 'Immature: ••••' : 'Immature: ${widget.immatureBalance} ${widget.currencyUnit}',
                          color: const Color(0xFFA855F7),
                        ),
                    ],
                  ),
                ],
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.24),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.account_balance_wallet_outlined, color: Colors.white70, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          acc != null ? _shortAddr(displayAddr) : 'No Address',
                          style: const TextStyle(
                            color: Colors.white,
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                      if (acc != null)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Copy address',
                          icon: const Icon(Icons.copy_rounded, color: Colors.white, size: 17),
                          onPressed: () => widget.onCopy(displayAddr),
                        ),
                    ],
                  ),
                ),
                if (count > 1) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(
                      count,
                      (i) => AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        height: 5,
                        width: i == widget.selectedAccountIndex ? 16 : 5,
                        decoration: BoxDecoration(
                          color: i == widget.selectedAccountIndex ? Colors.white : Colors.white38,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _HoldToPayMeCard extends StatefulWidget {
  final List<Color> colors;
  final VoidCallback? onTriggered;
  final Widget child;

  const _HoldToPayMeCard({
    required this.colors,
    required this.onTriggered,
    required this.child,
  });

  @override
  State<_HoldToPayMeCard> createState() => _HoldToPayMeCardState();
}

class _HoldToPayMeCardState extends State<_HoldToPayMeCard> with SingleTickerProviderStateMixin {
  late final AnimationController _holdCtrl;
  Offset? _downPos;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _holdCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && !_fired) {
          _fired = true;
          HapticFeedback.mediumImpact();
          widget.onTriggered?.call();
          _holdCtrl.reset();
        }
      });
  }

  @override
  void dispose() {
    _holdCtrl.dispose();
    super.dispose();
  }

  void _startHold(Offset pos) {
    if (widget.onTriggered == null) return;
    _downPos = pos;
    _fired = false;
    _holdCtrl.forward(from: 0);
  }

  void _cancelHold() {
    _downPos = null;
    if (_holdCtrl.isAnimating || _holdCtrl.value > 0) {
      _holdCtrl.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _startHold(e.position),
      onPointerMove: (e) {
        if (_downPos != null && (e.position - _downPos!).distance > 14) {
          _cancelHold();
        }
      },
      onPointerUp: (_) => _cancelHold(),
      onPointerCancel: (_) => _cancelHold(),
      child: AnimatedBuilder(
        animation: _holdCtrl,
        builder: (_, child) {
          final p = _holdCtrl.value;
          final scale = 1.0 - (p * 0.025);
          return Transform.scale(
            scale: scale,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: widget.colors,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: widget.colors.last.withOpacity(0.30),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(18),
                    child: child,
                  ),
                  if (p > 0.01)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: p,
                        minHeight: 4,
                        backgroundColor: Colors.transparent,
                        valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
        child: widget.child,
      ),
    );
  }
}

Future<void> _showPayMeQrDialog(
  BuildContext context, {
  required WalletAccount account,
  required String displayAddress,
  required List<Color> colors,
  required ValueChanged<String> onCopy,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Pay Me',
    barrierColor: Colors.black.withOpacity(0.72),
    transitionDuration: const Duration(milliseconds: 340),
    pageBuilder: (ctx, _, __) {
      final cs = Theme.of(ctx).colorScheme;
      return Center(
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 24),
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: colors.last.withOpacity(0.45), width: 1.5),
                boxShadow: [
                  BoxShadow(
                    color: colors.last.withOpacity(0.35),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Pay Me 😊💸',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    account.label.isEmpty ? 'QP-User' : account.label,
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: colors.last.withOpacity(0.18),
                          blurRadius: 16,
                        ),
                      ],
                    ),
                    child: QrImageView(data: displayAddress, size: 210),
                  ),
                  const SizedBox(height: 14),
                  SelectableText(
                    displayAddress,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copy'),
                          onPressed: () => onCopy(displayAddress),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: colors.last),
                          onPressed: () => Navigator.of(ctx).pop(),
                          child: const Text('Close'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutBack);
      return FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.84, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _SpeedometerBalanceText extends StatefulWidget {
  final String balance;
  final bool hideBalance;
  final String currencyUnit;

  const _SpeedometerBalanceText({
    required this.balance,
    required this.hideBalance,
    this.currencyUnit = 'QP',
  });

  @override
  State<_SpeedometerBalanceText> createState() => _SpeedometerBalanceTextState();
}

class _SpeedometerBalanceTextState extends State<_SpeedometerBalanceText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late BigInt _fromUnits;
  late BigInt _toUnits;

  @override
  void initState() {
    super.initState();
    _fromUnits = P2PTxQKH.parseUnits(widget.balance);
    _toUnits = _fromUnits;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didUpdateWidget(covariant _SpeedometerBalanceText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextUnits = P2PTxQKH.parseUnits(widget.balance);
    if (nextUnits != _toUnits) {
      _fromUnits = _currentAnimatedUnits();
      _toUnits = nextUnits;
      _ctrl.forward(from: 0);
    }
  }

  BigInt _currentAnimatedUnits() {
    if (!_ctrl.isAnimating && _ctrl.value == 0) return _toUnits;
    final t = Curves.easeOutCubic.transform(_ctrl.value);
    final scaled = BigInt.from((t * 10000).round());
    return _fromUnits + ((_toUnits - _fromUnits) * scaled) ~/ BigInt.from(10000);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hideBalance) {
      return Text(
        '•••••••• ${widget.currencyUnit}',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 28,
          fontWeight: FontWeight.bold,
          letterSpacing: -0.5,
        ),
      );
    }
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        final units = _ctrl.isAnimating ? _currentAnimatedUnits() : _toUnits;
        return Text(
          '${P2PTxQKH.formatUnits(units)} ${widget.currencyUnit}',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.bold,
            letterSpacing: -0.5,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        );
      },
    );
  }
}

class _BalancePill extends StatelessWidget {
  final String label;
  final Color color;
  const _BalancePill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.6)),
      ),
      child: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _ServiceTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ServiceTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHighest.withOpacity(0.45),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: cs.outlineVariant.withOpacity(0.35)),
          ),
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TxTileCard extends StatelessWidget {
  final Map<String, dynamic> tx;
  final bool hideBalance;
  final String currencyUnit;
  final VoidCallback onTap;

  const _TxTileCard({required this.tx, required this.hideBalance, this.currencyUnit = 'QP', required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dir = tx['direction']?.toString() ?? 'receive';
    final isSend = dir == 'send';
    final isCoinbase = dir == 'coinbase';
    final inMempool = tx['in_mempool'] == true;
    final confs = (tx['confirmations'] as num?)?.toInt() ?? 0;
    final stateStr = tx['_state']?.toString() ?? '';

    final Color iconColor = isSend
        ? const Color(0xFFF97316)
        : (isCoinbase ? const Color(0xFF8B5CF6) : const Color(0xFF22C55E));
    final IconData iconData = isSend
        ? Icons.north_east_rounded
        : (isCoinbase ? Icons.bolt_rounded : Icons.south_west_rounded);

    final String statusText;
    final Color statusColor;
    if (inMempool || confs == 0) {
      statusText = 'Pending (Mempool)';
      statusColor = const Color(0xFFF59E0B);
    } else if (stateStr == 'immature') {
      statusText = 'Immature ($confs confs)';
      statusColor = const Color(0xFFA855F7);
    } else {
      statusText = 'Confirmed ($confs)';
      statusColor = const Color(0xFF22C55E);
    }

    final amt = tx['amount']?.toString() ?? '0.00000000';
    final sign = isSend ? '-' : '+';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: onTap,
        leading: CircleAvatar(
          backgroundColor: iconColor.withOpacity(0.15),
          child: Icon(iconData, color: iconColor, size: 20),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                hideBalance ? '$sign•••• $currencyUnit' : '$sign$amt $currencyUnit',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: isSend ? const Color(0xFFF97316) : const Color(0xFF22C55E),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: statusColor.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                statusText,
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: statusColor),
              ),
            ),
          ],
        ),
        subtitle: Text(
          '${isSend ? "To" : "From"}: ${_shortAddr((isSend ? tx['to'] : tx['from'])?.toString() ?? '')}  •  ${_formatUnixTime(tx['timestamp'])}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}

class SendPage extends StatefulWidget {
  final WalletAccount? activeAccount;
  final String balance;
  final String currencyUnit;
  final TextEditingController toCtrl;
  final TextEditingController amtCtrl;
  final TextEditingController feeCtrl;
  final bool busy;
  final bool deductFeeFromAmount;
  final ValueChanged<bool> onToggleDeductFee;
  final Future<void> Function() onEstimateFee;
  final Future<void> Function() onScanRecipient;
  final Future<void> Function() onSend;

  const SendPage({
    super.key,
    required this.activeAccount,
    required this.balance,
    this.currencyUnit = 'QP',
    required this.toCtrl,
    required this.amtCtrl,
    required this.feeCtrl,
    required this.busy,
    required this.deductFeeFromAmount,
    required this.onToggleDeductFee,
    required this.onEstimateFee,
    required this.onScanRecipient,
    required this.onSend,
  });

  @override
  State<SendPage> createState() => _SendPageState();
}

class _SendPageState extends State<SendPage> {
  bool _localBusy = false;

  @override
  Widget build(BuildContext context) {
    final busy = _localBusy || widget.busy;
    BigInt enteredUnits = BigInt.zero;
    BigInt feeUnits = BigInt.zero;
    try {
      enteredUnits = P2PTxQKH.parseUnits(widget.amtCtrl.text);
    } catch (_) {}
    try {
      feeUnits = P2PTxQKH.parseUnits(widget.feeCtrl.text);
    } catch (_) {}
    final availUnits = P2PTxQKH.parseUnits(widget.balance);
    final autoDeduct = widget.deductFeeFromAmount ||
        (enteredUnits > feeUnits && enteredUnits <= availUnits && (enteredUnits + feeUnits) > availUnits);
    final recvUnits = autoDeduct ? (enteredUnits - feeUnits) : enteredUnits;
    final totalUnits = recvUnits + feeUnits;

    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('Send ${widget.currencyUnit}')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          // Gradient Hero Source Wallet Card
          Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF0A2540), Color(0xFF0369A1), Color(0xFF0284C7)],
              ),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0284C7).withOpacity(0.28),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.north_east_rounded, color: Colors.white, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.activeAccount?.label.isNotEmpty == true
                            ? widget.activeAccount!.label
                            : 'QP-User',
                        style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${widget.balance} ${widget.currencyUnit}',
                        style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
                      ),
                      if (widget.activeAccount != null)
                        Text(
                          _shortAddr(widget.activeAccount!.addressForNetwork(
                            widget.currencyUnit == 'QPC' ? 'mainnet' : 'testnet',
                          )),
                          style: const TextStyle(color: Colors.white70, fontFamily: 'monospace', fontSize: 11),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Styled Transfer Form Card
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
                TextField(
                  controller: widget.toCtrl,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
                    labelText: 'Recipient Address (Qh...)',
                    filled: true,
                    fillColor: cs.surface.withOpacity(0.45),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18),
                          onPressed: () async {
                            final data = await Clipboard.getData('text/plain');
                            if (data?.text != null && mounted) {
                              setState(() => widget.toCtrl.text = data!.text!.trim());
                            }
                          },
                        ),
                        IconButton(
                          tooltip: 'Scan QR',
                          icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                          onPressed: widget.onScanRecipient,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: widget.amtCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.payments_outlined, size: 20),
                    labelText: 'Amount (${widget.currencyUnit})',
                    filled: true,
                    fillColor: cs.surface.withOpacity(0.45),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    suffixIcon: TextButton(
                      onPressed: () {
                        setState(() => widget.amtCtrl.text = widget.balance);
                        widget.onToggleDeductFee(true);
                      },
                      child: const Text('Max'),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: widget.feeCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.local_gas_station_outlined, size: 20),
                    labelText: 'Network Fee (${widget.currencyUnit})',
                    filled: true,
                    fillColor: cs.surface.withOpacity(0.45),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    suffixIcon: TextButton(
                      onPressed: () async {
                        await widget.onEstimateFee();
                        if (mounted) setState(() {});
                      },
                      child: const Text('Estimate'),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Material(
                  color: cs.surface.withOpacity(0.35),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: cs.outlineVariant.withOpacity(0.25)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Deduct fee from amount', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      subtitle: const Text('Pay fee from available coin balance', style: TextStyle(fontSize: 11)),
                      value: widget.deductFeeFromAmount,
                      onChanged: (v) {
                        widget.onToggleDeductFee(v);
                        setState(() {});
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (enteredUnits > BigInt.zero) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    const Color(0xFF0A2540).withOpacity(0.55),
                    const Color(0xFF0369A1).withOpacity(0.30),
                  ],
                ),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.4)),
              ),
              child: Column(
                children: [
                  _InfoRow(
                    label: 'Recipient receives',
                    value: recvUnits > BigInt.zero ? '${P2PTxQKH.formatUnits(recvUnits)} QP' : 'Invalid (<= fee)',
                  ),
                  const Divider(height: 1),
                  _InfoRow(label: 'Network fee', value: '${P2PTxQKH.formatUnits(feeUnits)} QP'),
                  const Divider(height: 1),
                  _InfoRow(label: 'Total from balance', value: '${P2PTxQKH.formatUnits(totalUnits)} QP'),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF0284C7),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.send_rounded),
            label: Text(busy ? 'Broadcasting...' : 'Sign & Broadcast'),
            onPressed: busy
                ? null
                : () async {
                    setState(() => _localBusy = true);
                    try {
                      await widget.onSend();
                    } finally {
                      if (mounted) setState(() => _localBusy = false);
                    }
                  },
          ),
        ],
      ),
    );
  }
}

class ReceivePage extends StatelessWidget {
  final List<WalletAccount> accounts;
  final int selectedAccountIndex;
  final String network;
  final ValueChanged<int> onSelectAccount;
  final ValueChanged<String> onCopy;

  const ReceivePage({
    super.key,
    required this.accounts,
    required this.selectedAccountIndex,
    required this.network,
    required this.onSelectAccount,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final acc = accounts.isEmpty ? null : accounts[selectedAccountIndex.clamp(0, accounts.length - 1)];
    final displayAddr = acc?.addressForNetwork(network) ?? '';
    final unit = network == 'mainnet' ? 'QPC' : 'QP';
    return Scaffold(
      appBar: AppBar(title: Text('Receive $unit')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          // Gradient Hero Header
          Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF064E3B), Color(0xFF047857), Color(0xFF10B981)],
              ),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF10B981).withOpacity(0.26),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.south_west_rounded, color: Colors.white, size: 26),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Receive QuickPay',
                        style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Share your QKH address or QR code to receive QP',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          if (accounts.length > 1) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withOpacity(0.32),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: cs.outlineVariant.withOpacity(0.35)),
              ),
              child: DropdownButtonFormField<int>(
                value: selectedAccountIndex,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.account_balance_wallet_outlined, size: 20),
                  labelText: 'Receiving Wallet',
                  border: InputBorder.none,
                ),
                items: List.generate(
                  accounts.length,
                  (i) => DropdownMenuItem(
                    value: i,
                    child: Text(
                      '${accounts[i].label.isEmpty ? 'QP-User' : accounts[i].label} (${_shortAddr(accounts[i].addressForNetwork(network))})',
                    ),
                  ),
                ),
                onChanged: (v) {
                  if (v != null) onSelectAccount(v);
                },
              ),
            ),
            const SizedBox(height: 16),
          ],

          if (acc != null) ...[
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withOpacity(0.32),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFF10B981).withOpacity(0.38)),
              ),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withOpacity(0.16),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      acc.label.isEmpty ? 'QP-User' : acc.label,
                      style: const TextStyle(
                        color: Color(0xFF10B981),
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF10B981).withOpacity(0.22),
                          blurRadius: 18,
                        ),
                      ],
                    ),
                    child: QrImageView(data: displayAddr, size: 220),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.surface.withOpacity(0.45),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cs.outlineVariant.withOpacity(0.3)),
                    ),
                    child: SelectableText(
                      displayAddr,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF10B981),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copy Wallet Address'),
                      onPressed: () => onCopy(displayAddr),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class QrPayTabView extends StatefulWidget {
  final TextEditingController qrToCtrl;
  final TextEditingController qrAmtCtrl;
  final TextEditingController qrInputCtrl;
  final String balance;
  final String currencyUnit;
  final bool deductFeeFromAmount;
  final ValueChanged<bool> onToggleDeductFee;
  final String generatedQrPayload;
  final PrecomputedQrMatrix? generatedQrMatrix;
  final Future<void> Function() onGenerateQr;
  final Future<void> Function() onScanCamera;
  final Future<void> Function() onAcceptBroadcast;
  final ValueChanged<String> onCopy;
  final bool generatingQr;
  final bool acceptingQr;

  const QrPayTabView({
    super.key,
    required this.qrToCtrl,
    required this.qrAmtCtrl,
    required this.qrInputCtrl,
    required this.balance,
    this.currencyUnit = 'QP',
    required this.deductFeeFromAmount,
    required this.onToggleDeductFee,
    required this.generatedQrPayload,
    this.generatedQrMatrix,
    required this.onGenerateQr,
    required this.onScanCamera,
    required this.onAcceptBroadcast,
    required this.onCopy,
    this.generatingQr = false,
    this.acceptingQr = false,
  });

  @override
  State<QrPayTabView> createState() => _QrPayTabViewState();
}

class _QrPayTabViewState extends State<QrPayTabView> {
  int _mode = 0; // 0 = Scan / Accept TLV, 1 = Create TLV
  String _cachedPayload = '';
  PrecomputedQrMatrix? _cachedMatrix;
  List<PrecomputedQrMatrix> _fastFrames = const [];
  bool _fastScan = true;
  int _frameIdx = 0;
  Timer? _frameTimer;
  String? _cachedQrError;
  String _lastRawIn = '';
  P2PTxQKH? _cachedParsedPreview;
  String? _cachedParseError;

  @override
  void dispose() {
    _frameTimer?.cancel();
    super.dispose();
  }

  void _syncFrameTimer() {
    _frameTimer?.cancel();
    _frameTimer = null;
    if (_fastScan && _fastFrames.length > 1) {
      _frameTimer = Timer.periodic(const Duration(milliseconds: 220), (_) {
        if (!mounted || !_fastScan || _fastFrames.length <= 1) return;
        setState(() {
          _frameIdx = (_frameIdx + 1) % _fastFrames.length;
        });
      });
    }
  }

  void _ensureQrPrepared(String rawPayload) {
    if (rawPayload.isEmpty) {
      _cachedPayload = '';
      _cachedMatrix = null;
      _fastFrames = const [];
      _cachedQrError = null;
      _frameTimer?.cancel();
      _frameTimer = null;
      return;
    }
    if (rawPayload == _cachedPayload && (_cachedMatrix != null || _cachedQrError != null)) {
      return;
    }
    _cachedPayload = rawPayload;
    _frameIdx = 0;
    try {
      final barcode = P2PTxQKH.fromQrPayload(rawPayload).toQrBarcodeString();
      _cachedMatrix = widget.generatedQrMatrix ?? buildPaymentQrMatrix(barcode);
      _fastFrames = buildFastScanQrFrames(barcode);
      _cachedQrError = null;
      _syncFrameTimer();
    } catch (e) {
      _cachedMatrix = widget.generatedQrMatrix;
      _fastFrames = const [];
      _cachedQrError = widget.generatedQrMatrix == null ? e.toString() : null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rawIn = widget.qrInputCtrl.text.trim();
    if (rawIn != _lastRawIn) {
      _lastRawIn = rawIn;
      if (rawIn.isEmpty) {
        _cachedParsedPreview = null;
        _cachedParseError = null;
      } else {
        try {
          _cachedParsedPreview = P2PTxQKH.fromQrPayload(rawIn);
          _cachedParseError = null;
        } catch (e) {
          _cachedParsedPreview = null;
          _cachedParseError = e.toString();
        }
      }
    }
    final parsedPreview = _cachedParsedPreview;
    final parseError = _cachedParseError;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        // Hero Header Card matching Home aesthetic
        Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF0A2540), Color(0xFF0369A1), Color(0xFF0EA5E9)],
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF0EA5E9).withOpacity(0.26),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'QR-Pay',
                      style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _mode == 0
                          ? 'Scan or paste a QPQR-R payload to counter-sign & settle'
                          : 'Generate a signed QPQR-R barcode for instant payment',
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, icon: Icon(Icons.qr_code_scanner), label: Text('Accept QR-Pay')),
            ButtonSegment(value: 1, icon: Icon(Icons.qr_code_2), label: Text('Create QR-Pay')),
          ],
          selected: {_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
        const SizedBox(height: 16),

        AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: _mode == 0
              ? Column(
                  key: const ValueKey('qr_accept'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Accept QR-Pay',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0EA5E9).withOpacity(0.14),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Text(
                            '2-Party Mutual',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF38BDF8)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _QrActionCard(
                            icon: Icons.qr_code_scanner_rounded,
                            label: 'Scan Camera',
                            subtitle: 'Point at QR',
                            color: const Color(0xFF0EA5E9),
                            onTap: widget.onScanCamera,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _QrActionCard(
                            icon: Icons.content_paste_rounded,
                            label: 'Paste Code',
                            subtitle: 'From clipboard',
                            color: const Color(0xFF14B8A6),
                            onTap: () async {
                              final d = await Clipboard.getData('text/plain');
                              if (d?.text != null && mounted) {
                                setState(() => widget.qrInputCtrl.text = d!.text!.trim());
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHighest.withOpacity(0.32),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: cs.outlineVariant.withOpacity(0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: widget.qrInputCtrl,
                            maxLines: 3,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: 'QPQR-R:... Payment Code',
                              hintText: 'Paste QPQR-R:... code here',
                              filled: true,
                              fillColor: cs.surface.withOpacity(0.5),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                              suffixIcon: widget.qrInputCtrl.text.isNotEmpty
                                  ? IconButton(
                                      tooltip: 'Clear',
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () => setState(() => widget.qrInputCtrl.clear()),
                                    )
                                  : null,
                            ),
                          ),
                          if (parsedPreview != null) ...[
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    const Color(0xFF064E3B).withOpacity(0.55),
                                    const Color(0xFF047857).withOpacity(0.35),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: const Color(0xFF22C55E).withOpacity(0.55)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.verified_rounded, color: Color(0xFF22C55E), size: 18),
                                      const SizedBox(width: 6),
                                      const Text(
                                        'Verified QPQR-R Receipt',
                                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                      ),
                                      const Spacer(),
                                      Text(
                                        'Nonce #${parsedPreview.nonce}',
                                        style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '${parsedPreview.amount} QP',
                                    style: const TextStyle(
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  _InfoRow(label: 'Network Fee', value: '${parsedPreview.fee} QP'),
                                  _InfoRow(label: 'From Payer', value: _shortAddr(parsedPreview.from)),
                                  _InfoRow(label: 'To Recipient', value: _shortAddr(parsedPreview.to)),
                                ],
                              ),
                            ),
                          ] else if (parseError != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFEF4444).withOpacity(0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: const Color(0xFFEF4444).withOpacity(0.4)),
                              ),
                              child: Text(
                                parseError,
                                style: const TextStyle(color: Color(0xFFEF4444), fontSize: 12),
                              ),
                            ),
                          ],
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF0EA5E9),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            icon: widget.acceptingQr
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.verified_user_outlined),
                            label: Text(widget.acceptingQr ? 'Counter-Signing...' : 'Counter-Sign & Broadcast'),
                            onPressed: widget.acceptingQr ? null : widget.onAcceptBroadcast,
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : Column(
                  key: const ValueKey('qr_create'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Create QR-Pay',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF22C55E).withOpacity(0.14),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            'Avail: ${widget.balance} QP',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF22C55E)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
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
                          TextField(
                            controller: widget.qrToCtrl,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
                              labelText: 'Recipient (Qh...)',
                              filled: true,
                              fillColor: cs.surface.withOpacity(0.45),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                              suffixIcon: IconButton(
                                tooltip: 'Paste address',
                                icon: const Icon(Icons.content_paste_rounded, size: 18),
                                onPressed: () async {
                                  final d = await Clipboard.getData('text/plain');
                                  if (d?.text != null && mounted) {
                                    setState(() => widget.qrToCtrl.text = d!.text!.trim());
                                  }
                                },
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: widget.qrAmtCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.payments_outlined, size: 20),
                              labelText: 'Amount (${widget.currencyUnit})',
                              filled: true,
                              fillColor: cs.surface.withOpacity(0.45),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                              suffixIcon: TextButton(
                                onPressed: () {
                                  widget.qrAmtCtrl.text = widget.balance;
                                  widget.onToggleDeductFee(true);
                                },
                                child: const Text('Max'),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Material(
                            color: cs.surface.withOpacity(0.35),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(color: cs.outlineVariant.withOpacity(0.25)),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                              child: SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Deduct fee from amount', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                subtitle: const Text('Pay fee from available coin balance', style: TextStyle(fontSize: 11)),
                                value: widget.deductFeeFromAmount,
                                onChanged: widget.onToggleDeductFee,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF0EA5E9),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            icon: widget.generatingQr
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.qr_code_2_rounded),
                            label: Text(widget.generatingQr ? 'Signing QR-Pay...' : 'Generate QR-Pay'),
                            onPressed: widget.generatingQr ? null : widget.onGenerateQr,
                          ),
                          if (widget.generatedQrPayload.isNotEmpty) ...[
                            Builder(builder: (_) {
                              _ensureQrPrepared(widget.generatedQrPayload);
                              return const SizedBox(height: 18);
                            }),
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    const Color(0xFF0A2540).withOpacity(0.65),
                                    const Color(0xFF0369A1).withOpacity(0.40),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.45)),
                              ),
                              child: Column(
                                children: [
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      const Icon(Icons.qr_code_2_rounded, color: Color(0xFF38BDF8), size: 18),
                                      Text(
                                        _fastScan && _fastFrames.length > 1
                                            ? 'Fast Scan • Frame ${(_frameIdx % _fastFrames.length) + 1}/${_fastFrames.length}'
                                            : 'Ready to Scan (Static)',
                                        style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 13),
                                      ),
                                      if (_fastFrames.length > 1)
                                        ActionChip(
                                          visualDensity: VisualDensity.compact,
                                          backgroundColor: _fastScan
                                              ? const Color(0xFF0EA5E9).withValues(alpha: 0.25)
                                              : Colors.white12,
                                          side: BorderSide(
                                            color: _fastScan ? const Color(0xFF38BDF8) : Colors.white30,
                                          ),
                                          label: Text(
                                            _fastScan ? 'Switch to Static' : 'Switch to Fast Scan',
                                            style: const TextStyle(fontSize: 11, color: Colors.white),
                                          ),
                                          onPressed: () {
                                            setState(() {
                                              _fastScan = !_fastScan;
                                              _frameIdx = 0;
                                            });
                                            _syncFrameTimer();
                                          },
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Builder(builder: (context) {
                                    final activeMatrix = (_fastScan && _fastFrames.length > 1)
                                        ? _fastFrames[_frameIdx % _fastFrames.length]
                                        : _cachedMatrix;
                                    return Container(
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(16),
                                        boxShadow: [
                                          BoxShadow(
                                            color: const Color(0xFF0EA5E9).withValues(alpha: 0.24),
                                            blurRadius: 18,
                                          ),
                                        ],
                                      ),
                                      padding: const EdgeInsets.all(18),
                                      child: activeMatrix != null
                                          ? _PrecomputedQrView(
                                              matrix: activeMatrix,
                                              size: 288,
                                            )
                                          : SizedBox(
                                              width: 288,
                                              child: Text(
                                                'QR unavailable (${_cachedQrError ?? 'encoding error'}). Use Copy Payment Code below.',
                                                style: const TextStyle(color: Colors.black87, fontSize: 12),
                                                textAlign: TextAlign.center,
                                              ),
                                            ),
                                    );
                                  }),
                                  const SizedBox(height: 12),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: BorderSide(color: Colors.white.withOpacity(0.45)),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                    ),
                                    icon: const Icon(Icons.copy_rounded, size: 16),
                                    label: const Text('Copy Payment Code'),
                                    onPressed: () => widget.onCopy(widget.generatedQrPayload),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

class ActivityTabView extends StatefulWidget {
  final List<Map<String, dynamic>> txs;
  final bool hideBalance;
  final Future<void> Function() onRefresh;
  final ValueChanged<Map<String, dynamic>> onInspectTx;

  const ActivityTabView({
    super.key,
    required this.txs,
    required this.hideBalance,
    required this.onRefresh,
    required this.onInspectTx,
  });

  @override
  State<ActivityTabView> createState() => _ActivityTabViewState();
}

class _ActivityTabViewState extends State<ActivityTabView> {
  String _filter = 'all';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.txs.where((t) {
      if (_filter == 'all') return true;
      if (_filter == 'pending') return t['in_mempool'] == true || ((t['confirmations'] as num?)?.toInt() ?? 0) == 0;
      if (_filter == 'receive') return t['direction'] == 'receive' || t['direction'] == 'coinbase';
      if (_filter == 'send') return t['direction'] == 'send';
      return true;
    }).toList();

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final f in const [
                ('all', 'All'),
                ('receive', 'Received'),
                ('send', 'Sent'),
                ('pending', 'Pending'),
              ])
                ChoiceChip(
                  label: Text(f.$2),
                  selected: _filter == f.$1,
                  onSelected: (_) => setState(() => _filter = f.$1),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (filtered.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(18),
                child: Text('No transactions match this filter.'),
              ),
            )
          else
            ...filtered.map(
              (t) => _TxTileCard(
                tx: t,
                hideBalance: widget.hideBalance,
                onTap: () => widget.onInspectTx(t),
              ),
            ),
        ],
      ),
    );
  }
}

class NetworkTabView extends StatelessWidget {
  final Map<String, dynamic> overviewInfo;
  final Map<String, dynamic> mempoolInfo;
  final String dataSource;
  final String rpcUrl;
  final String explorerUrl;
  final bool isOnline;
  final Future<void> Function() onRefresh;

  const NetworkTabView({
    super.key,
    required this.overviewInfo,
    required this.mempoolInfo,
    required this.dataSource,
    required this.rpcUrl,
    required this.explorerUrl,
    required this.isOnline,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final height = overviewInfo['height']?.toString() ?? '0';
    final net = overviewInfo['network']?.toString() ?? 'testnet';
    final peers = overviewInfo['peer_count']?.toString() ?? '0';
    final diffPrefix = overviewInfo['difficulty_prefix']?.toString() ?? '-';
    final memSize = (mempoolInfo['size'] ?? overviewInfo['mempool_size'] ?? 0).toString();
    final tipHash = overviewInfo['tip_hash']?.toString() ?? '-';
    final lastBlockTime = _formatUnixTime(overviewInfo['last_block_time']);
    final syncingChain = overviewInfo['syncing'] == true;
    final protoName = overviewInfo['protocol_name']?.toString() ?? 'QKH-TLV-3S';

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: (isOnline ? const Color(0xFF22C55E) : const Color(0xFFEF4444)).withOpacity(0.16),
                    child: Icon(
                      isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                      color: isOnline ? const Color(0xFF22C55E) : const Color(0xFFEF4444),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isOnline ? 'Connected to QuickPay ${net.toUpperCase()}' : 'Node Unreachable',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                        Text(
                          'Source: ${dataSource.toUpperCase()}  •  ${syncingChain ? "Syncing Blocks" : "Up to Date"}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                _InfoRow(label: 'Block Height', value: '#$height'),
                const Divider(height: 1),
                _InfoRow(label: 'Last Block Time', value: lastBlockTime),
                const Divider(height: 1),
                _InfoRow(label: 'Mining Difficulty Prefix', value: diffPrefix),
                const Divider(height: 1),
                _InfoRow(label: 'Mempool Transactions', value: memSize),
                const Divider(height: 1),
                _InfoRow(label: 'Connected Peers', value: peers),
                const Divider(height: 1),
                _InfoRow(label: 'Protocol', value: protoName),
                const Divider(height: 1),
                _InfoRow(
                  label: 'Traffic (Recv / Sent)',
                  value: '${_formatBytes(overviewInfo['bytes_recv'])} / ${_formatBytes(overviewInfo['bytes_sent'])}',
                ),
                const Divider(height: 1),
                _InfoRow(label: 'Tip Hash', value: _shortAddr(tipHash)),
                const Divider(height: 1),
                _InfoRow(label: 'Explorer API', value: explorerUrl),
                const Divider(height: 1),
                _InfoRow(label: 'Node RPC', value: rpcUrl),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  const _InfoRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey)),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class WalletNotification {
  final String title;
  final String message;
  final DateTime time;
  final IconData icon;
  final Color color;
  final Map<String, dynamic>? tx;

  WalletNotification({
    required this.title,
    required this.message,
    required this.time,
    required this.icon,
    required this.color,
    this.tx,
  });
}

void showTopNotificationPopup(
  BuildContext context, {
  required String title,
  required String message,
  IconData icon = Icons.notifications_active_rounded,
  Color accentColor = const Color(0xFF0EA5E9),
  VoidCallback? onTap,
}) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  late OverlayEntry entry;
  var removed = false;

  void dismiss() {
    if (removed) return;
    removed = true;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (ctx) => _TopNotificationBanner(
      title: title,
      message: message,
      icon: icon,
      accentColor: accentColor,
      onTap: () {
        dismiss();
        onTap?.call();
      },
      onDismiss: dismiss,
    ),
  );
  overlay.insert(entry);
}

class _TopNotificationBanner extends StatefulWidget {
  final String title;
  final String message;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  const _TopNotificationBanner({
    required this.title,
    required this.message,
    required this.icon,
    required this.accentColor,
    required this.onTap,
    required this.onDismiss,
  });

  @override
  State<_TopNotificationBanner> createState() => _TopNotificationBannerState();
}

class _TopNotificationBannerState extends State<_TopNotificationBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<Offset> _slide;
  late final Animation<double> _fade;
  Timer? _autoTimer;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 280));
    _slide = Tween<Offset>(begin: const Offset(0, -1), end: Offset.zero)
        .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _ctrl.forward();
    _autoTimer = Timer(const Duration(milliseconds: 4200), _close);
  }

  Future<void> _close() async {
    _autoTimer?.cancel();
    if (!mounted) return;
    await _ctrl.reverse();
    widget.onDismiss();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: SlideTransition(
            position: _slide,
            child: FadeTransition(
              opacity: _fade,
              child: Material(
                elevation: 8,
                borderRadius: BorderRadius.circular(16),
                color: cs.surfaceContainerHigh,
                child: InkWell(
                  onTap: widget.onTap,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: widget.accentColor.withOpacity(0.45)),
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 18,
                          backgroundColor: widget.accentColor.withOpacity(0.16),
                          child: Icon(widget.icon, color: widget.accentColor, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.title,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.message,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: _close,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showBroadcastSuccessDialog(
  BuildContext context, {
  required String title,
  required String amount,
  required String fee,
  required String toAddress,
  required String txId,
  required ValueChanged<String> onCopyTxId,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.check_circle_rounded, color: Color(0xFF22C55E), size: 42),
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InfoRow(label: 'Amount', value: '$amount QP'),
          _InfoRow(label: 'Fee', value: '$fee QP'),
          _InfoRow(label: 'To', value: _shortAddr(toAddress)),
          const SizedBox(height: 8),
          const Text('Transaction ID', style: TextStyle(fontSize: 11, color: Colors.grey)),
          const SizedBox(height: 4),
          SelectableText(txId, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
        ],
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy TX ID'),
          onPressed: () => onCopyTxId(txId),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}

class _QrActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  const _QrActionCard({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHighest.withOpacity(0.42),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: color.withOpacity(0.35)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                    Text(subtitle, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showTransactionDetailsSheet(
  BuildContext context, {
  required Map<String, dynamic> tx,
  required ValueChanged<String> onCopy,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Transaction Details',
    barrierColor: Colors.black.withOpacity(0.68),
    transitionDuration: const Duration(milliseconds: 340),
    pageBuilder: (ctx, _, __) => _TxDetailsDialog(tx: tx, onCopy: onCopy),
    transitionBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.10), end: Offset.zero).animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}

class _TxDetailsDialog extends StatefulWidget {
  final Map<String, dynamic> tx;
  final ValueChanged<String> onCopy;

  const _TxDetailsDialog({required this.tx, required this.onCopy});

  @override
  State<_TxDetailsDialog> createState() => _TxDetailsDialogState();
}

class _TxDetailsDialogState extends State<_TxDetailsDialog> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 420))..forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tx = widget.tx;
    final dir = tx['direction']?.toString() ?? 'receive';
    final isSend = dir == 'send';
    final isCoinbase = dir == 'coinbase';
    final inMempool = tx['in_mempool'] == true;
    final confs = (tx['confirmations'] as num?)?.toInt() ?? 0;
    final amt = tx['amount']?.toString() ?? '0.00000000';
    final fee = tx['fee']?.toString() ?? '0.00000000';
    final txId = tx['tx_id']?.toString() ?? '-';
    final fromAddr = tx['from']?.toString() ?? '-';
    final toAddr = tx['to']?.toString() ?? '-';

    final Color accent = isSend
        ? const Color(0xFFF97316)
        : (isCoinbase ? const Color(0xFF8B5CF6) : const Color(0xFF22C55E));
    final IconData icon = isSend
        ? Icons.north_east_rounded
        : (isCoinbase ? Icons.bolt_rounded : Icons.south_west_rounded);
    final String dirTitle = isSend ? 'Outgoing Transfer' : (isCoinbase ? 'Mining Reward' : 'Incoming Transfer');
    final String statusLabel = inMempool || confs == 0
        ? 'Pending in Mempool'
        : 'Confirmed • $confs ${confs == 1 ? "confirmation" : "confirmations"}';

    return Center(
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: accent.withOpacity(0.35), width: 1.4),
              boxShadow: [
                BoxShadow(
                  color: accent.withOpacity(0.22),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [accent.withOpacity(0.22), accent.withOpacity(0.06)],
                    ),
                  ),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: 26,
                        backgroundColor: accent.withOpacity(0.18),
                        child: Icon(icon, color: accent, size: 28),
                      ),
                      const SizedBox(height: 10),
                      Text(dirTitle, style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(
                        '${isSend ? "-" : "+"}$amt QP',
                        style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: accent),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: (inMempool || confs == 0 ? const Color(0xFFF59E0B) : const Color(0xFF22C55E))
                              .withOpacity(0.16),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: inMempool || confs == 0 ? const Color(0xFFF59E0B) : const Color(0xFF22C55E),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedBuilder(
                  animation: _ctrl,
                  builder: (_, child) {
                    final t = Curves.easeOutCubic.transform(_ctrl.value);
                    return Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, (1 - t) * 14),
                        child: child,
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _InfoRow(label: 'Block Height', value: '#${tx['block_height'] ?? 'Pending'}'),
                        const Divider(height: 1),
                        _InfoRow(label: 'Timestamp', value: _formatUnixTime(tx['timestamp'])),
                        const Divider(height: 1),
                        _InfoRow(label: 'Network Fee', value: '$fee QP'),
                        const Divider(height: 1),
                        _InfoRow(label: 'Nonce', value: '${tx['nonce'] ?? '-'}'),
                        const Divider(height: 1),
                        _CopyableDetailRow(label: 'From', value: fromAddr, onCopy: () => widget.onCopy(fromAddr)),
                        const Divider(height: 1),
                        _CopyableDetailRow(label: 'To', value: toAddr, onCopy: () => widget.onCopy(toAddr)),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest.withOpacity(0.45),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Transaction ID', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                              const SizedBox(height: 4),
                              SelectableText(txId, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.copy, size: 16),
                                label: const Text('Copy TX ID'),
                                onPressed: () => widget.onCopy(txId),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('Close'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CopyableDetailRow extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onCopy;

  const _CopyableDetailRow({required this.label, required this.value, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onCopy,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _shortAddr(value),
                textAlign: TextAlign.right,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.copy_rounded, size: 14, color: Colors.grey),
          ],
        ),
      ),
    );
  }
}

Future<bool?> showLeafRefillDialog(
  BuildContext context, {
  required String address,
  required int epoch,
  required int usedLeaves,
  required String unit,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _LeafRefillDialog(
      address: address,
      epoch: epoch,
      usedLeaves: usedLeaves,
      unit: unit,
    ),
  );
}

class _LeafRefillDialog extends StatefulWidget {
  final String address;
  final int epoch;
  final int usedLeaves;
  final String unit;

  const _LeafRefillDialog({
    required this.address,
    required this.epoch,
    required this.usedLeaves,
    required this.unit,
  });

  @override
  State<_LeafRefillDialog> createState() => _LeafRefillDialogState();
}

class _LeafRefillDialogState extends State<_LeafRefillDialog>
    with TickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final AnimationController _fillCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _fillCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: false);
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _fillCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rem = (128 - widget.usedLeaves).clamp(0, 128);
    return Dialog(
      backgroundColor: const Color(0xFF0F172A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: const Color(0xFFF59E0B).withValues(alpha: 0.4)),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: AnimatedBuilder(
                animation: _pulseCtrl,
                builder: (context, child) {
                  final t = _pulseCtrl.value;
                  return Container(
                    width: 82,
                    height: 82,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          const Color(0xFFF59E0B).withValues(alpha: 0.25 + 0.2 * t),
                          const Color(0xFF10B981).withValues(alpha: 0.08 + 0.1 * t),
                          Colors.transparent,
                        ],
                      ),
                      border: Border.all(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.45 + 0.35 * t),
                        width: 1.8,
                      ),
                    ),
                    child: Transform.scale(
                      scale: 0.96 + 0.08 * t,
                      child: const Icon(
                        Icons.local_gas_station_rounded,
                        size: 38,
                        color: Color(0xFFFBBF24),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: AnimatedBuilder(
                animation: _pulseCtrl,
                builder: (context, _) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF34D399)
                              .withValues(alpha: 0.45 + 0.55 * _pulseCtrl.value),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Flexible(
                        child: Text(
                          'GAS STATION · READY TO FILL',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.6,
                            color: Color(0xFF34D399),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'QPL-Upgrade: Leaf Refill',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Refill 128 fresh WOTS+ leaves (Epoch ${widget.epoch} → ${widget.epoch + 1})',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            AnimatedBuilder(
              animation: _fillCtrl,
              builder: (context, _) {
                final startFrac = (rem / 128.0).clamp(0.05, 0.9);
                final curFrac = startFrac + (1.0 - startFrac) * Curves.easeInOut.transform(_fillCtrl.value);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Current: $rem / 128',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFFF59E0B), fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Flexible(
                          child: Text(
                            'Refilled: 128 / 128',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: Color(0xFF34D399), fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: curFrac,
                        minHeight: 8,
                        backgroundColor: const Color(0xFF1E293B),
                        valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFF59E0B)),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B).withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                children: [
                  _InfoRow(label: 'Address', value: _shortAddr(widget.address)),
                  const Divider(height: 12),
                  _InfoRow(label: 'Upgrade Cost', value: '256.00000000 ${widget.unit}'),
                  const Divider(height: 12),
                  const _InfoRow(label: 'Miner Credit', value: 'Immediate Spendable'),
                  const Divider(height: 12),
                  const _InfoRow(label: 'Old Leaves', value: 'Burned (128 Fresh)'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.pop(context, true),
                    icon: const Icon(Icons.local_gas_station_rounded, size: 18),
                    label: const Text(
                      'Refill 128 Leaves',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFF59E0B),
                      foregroundColor: const Color(0xFF0F172A),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      textStyle: const TextStyle(fontWeight: FontWeight.w800),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
