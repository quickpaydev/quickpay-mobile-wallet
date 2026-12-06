import 'dart:math' as math;

import 'package:flutter/material.dart';

Future<void> showPaymentResultSplash(
  BuildContext context, {
  required bool success,
  required String title,
  required String subtitle,
  String? amount,
  String? fee,
  String? toAddress,
  String? txId,
  String currencyUnit = 'QP',
  ValueChanged<String>? onCopyTxId,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, __, ___) => PaymentResultSplash(
        success: success,
        title: title,
        subtitle: subtitle,
        amount: amount,
        fee: fee,
        toAddress: toAddress,
        txId: txId,
        currencyUnit: currencyUnit,
        onCopyTxId: onCopyTxId,
      ),
      transitionsBuilder: (_, anim, __, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
        child: child,
      ),
    ),
  );
}

class PaymentResultSplash extends StatefulWidget {
  final bool success;
  final String title;
  final String subtitle;
  final String? amount;
  final String? fee;
  final String? toAddress;
  final String? txId;
  final String currencyUnit;
  final ValueChanged<String>? onCopyTxId;

  const PaymentResultSplash({
    super.key,
    required this.success,
    required this.title,
    required this.subtitle,
    this.amount,
    this.fee,
    this.toAddress,
    this.txId,
    this.currencyUnit = 'QP',
    this.onCopyTxId,
  });

  @override
  State<PaymentResultSplash> createState() => _PaymentResultSplashState();
}

class _PaymentResultSplashState extends State<PaymentResultSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final List<_ConfettiParticle> _particles;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.success ? 2400 : 1400),
    )..forward();

    final rng = math.Random(42);
    const palette = [
      Color(0xFF38BDF8),
      Color(0xFF22C55E),
      Color(0xFFFACC15),
      Color(0xFFA855F7),
      Color(0xFFFFFFFF),
    ];
    _particles = List.generate(48, (i) {
      final angle = -math.pi / 2 + (rng.nextDouble() - 0.5) * 1.9;
      final speed = 260 + rng.nextDouble() * 440;
      return _ConfettiParticle(
        vx: math.cos(angle) * speed,
        vy: math.sin(angle) * speed,
        size: 5 + rng.nextDouble() * 6,
        isCircle: i % 4 == 0,
        spinSpeed: (rng.nextDouble() - 0.5) * 10,
        phase: rng.nextDouble() * math.pi * 2,
        color: palette[i % palette.length],
      );
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _shortAddr(String addr) {
    if (addr.length <= 20) return addr;
    return '${addr.substring(0, 10)}...${addr.substring(addr.length - 8)}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = widget.success ? const Color(0xFF22C55E) : const Color(0xFFEF4444);

    return Scaffold(
      backgroundColor: (widget.success ? const Color(0xFF06131F) : const Color(0xFF180A0D))
          .withOpacity(0.94),
      body: SafeArea(
        child: Stack(
          children: [
            if (widget.success)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _ctrl,
                    builder: (_, __) => CustomPaint(
                      painter: _ConfettiPainter(
                        progress: _ctrl.value,
                        particles: _particles,
                      ),
                    ),
                  ),
                ),
              ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                  child: AnimatedBuilder(
                    animation: _ctrl,
                    builder: (ctx, _) {
                      final t = _ctrl.value;
                      final cardReveal = Curves.easeOutCubic.transform(
                        ((t - (widget.success ? 0.25 : 0.20)) / 0.35).clamp(0.0, 1.0),
                      );
                      return Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            height: 190,
                            width: 240,
                            child: widget.success
                                ? _SuccessCoinLaunch(progress: t, currencyUnit: widget.currencyUnit)
                                : _FailedBrokenCoin(progress: t),
                          ),
                          const SizedBox(height: 8),
                          Opacity(
                            opacity: cardReveal,
                            child: Transform.translate(
                              offset: Offset(0, (1 - cardReveal) * 18),
                              child: Column(
                                children: [
                                  Text(
                                    widget.title,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                        ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    widget.subtitle,
                                    textAlign: TextAlign.center,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withOpacity(0.76),
                                      fontSize: 13,
                                    ),
                                  ),
                                  if (widget.amount != null || widget.txId != null) ...[
                                    const SizedBox(height: 18),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: cs.surface.withOpacity(0.55),
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(color: accent.withOpacity(0.35)),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          if (widget.amount != null)
                                            _DetailLine(label: 'Amount', value: '${widget.amount} ${widget.currencyUnit}'),
                                          if (widget.fee != null)
                                            _DetailLine(label: 'Fee', value: '${widget.fee} ${widget.currencyUnit}'),
                                          if (widget.toAddress != null)
                                            _DetailLine(label: 'To', value: _shortAddr(widget.toAddress!)),
                                          if (widget.txId != null) ...[
                                            const SizedBox(height: 6),
                                            const Text(
                                              'Transaction ID',
                                              style: TextStyle(fontSize: 11, color: Colors.white60),
                                            ),
                                            const SizedBox(height: 2),
                                            SelectableText(
                                              widget.txId!,
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 11,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 22),
                                  Row(
                                    children: [
                                      if (widget.txId != null && widget.onCopyTxId != null) ...[
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            icon: const Icon(Icons.copy, size: 16),
                                            label: const Text('Copy TX ID'),
                                            onPressed: () => widget.onCopyTxId!(widget.txId!),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                      ],
                                      Expanded(
                                        child: FilledButton(
                                          style: FilledButton.styleFrom(
                                            backgroundColor: accent,
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(vertical: 14),
                                          ),
                                          onPressed: () => Navigator.of(context).pop(),
                                          child: Text(widget.success ? 'Done' : 'Close'),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailLine extends StatelessWidget {
  final String label;
  final String value;
  const _DetailLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: Colors.white60)),
          const Spacer(),
          Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
        ],
      ),
    );
  }
}

class _SuccessCoinLaunch extends StatelessWidget {
  final double progress;
  final String currencyUnit;
  const _SuccessCoinLaunch({required this.progress, this.currencyUnit = 'QP'});

  @override
  Widget build(BuildContext context) {
    // Phase 1 (0..0.28): coin pops in; Phase 2 (0.28..0.80): coin pushes smoothly to top & fades.
    final pop = Curves.easeOutBack.transform((progress / 0.28).clamp(0.0, 1.0));
    final launchT = Curves.easeInOutCubic.transform(((progress - 0.24) / 0.52).clamp(0.0, 1.0));
    final coinOpacity = (1.0 - ((progress - 0.56) / 0.24).clamp(0.0, 1.0));
    final badgeT = Curves.easeOutBack.transform(((progress - 0.34) / 0.32).clamp(0.0, 1.0));

    return Stack(
      alignment: Alignment.center,
      children: [
        // Expanding success ring + checkmark settled at center
        Transform.scale(
          scale: 0.5 + badgeT * 0.5,
          child: Opacity(
            opacity: badgeT.clamp(0.0, 1.0),
            child: Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF22C55E).withOpacity(0.16),
                border: Border.all(color: const Color(0xFF22C55E), width: 2.5),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF22C55E).withOpacity(0.32),
                    blurRadius: 24,
                  ),
                ],
              ),
              child: const Icon(Icons.check_rounded, color: Color(0xFF22C55E), size: 46),
            ),
          ),
        ),
        // Coin pushed smoothly upward toward the top
        if (coinOpacity > 0.01)
          Transform.translate(
            offset: Offset(0, 26 - launchT * 170),
            child: Transform.scale(
              scale: pop * (1.0 - launchT * 0.25),
              child: Opacity(
                opacity: coinOpacity,
                child: SizedBox(
                  width: 84,
                  height: 84,
                  child: CustomPaint(painter: _QuickPayCoinPainter(currencyUnit: currencyUnit)),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FailedBrokenCoin extends StatelessWidget {
  final double progress;
  const _FailedBrokenCoin({required this.progress});

  @override
  Widget build(BuildContext context) {
    final pop = Curves.easeOutBack.transform((progress / 0.25).clamp(0.0, 1.0));
    final split = Curves.easeOutCubic.transform(((progress - 0.22) / 0.45).clamp(0.0, 1.0));
    final shakePhase = ((progress - 0.18) / 0.35).clamp(0.0, 1.0);
    final shakeX = math.sin(shakePhase * math.pi * 6) * (1 - shakePhase) * 8;

    return Transform.translate(
      offset: Offset(shakeX, 0),
      child: Transform.scale(
        scale: pop,
        child: SizedBox(
          width: 140,
          height: 140,
          child: CustomPaint(
            painter: _BrokenCoinSadPainter(split: split),
          ),
        ),
      ),
    );
  }
}

class _QuickPayCoinPainter extends CustomPainter {
  final String currencyUnit;
  const _QuickPayCoinPainter({this.currencyUnit = 'QP'});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;

    final rimGrad = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFFDE047), Color(0xFFF59E0B), Color(0xFFB45309)],
    ).createShader(Rect.fromCircle(center: c, radius: r));

    canvas.drawCircle(c, r, Paint()..shader = rimGrad);

    final innerGrad = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0EA5E9), Color(0xFF0369A1)],
    ).createShader(Rect.fromCircle(center: c, radius: r * 0.78));

    canvas.drawCircle(c, r * 0.78, Paint()..shader = innerGrad);
    canvas.drawCircle(
      c,
      r * 0.78,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white.withOpacity(0.45),
    );

    final tp = TextPainter(
      text: TextSpan(
        text: currencyUnit,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _BrokenCoinSadPainter extends CustomPainter {
  final double split;
  const _BrokenCoinSadPainter({required this.split});

  void _drawHalf(Canvas canvas, Size size, bool left) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width * 0.34;
    final dx = (left ? -1 : 1) * split * 14.0;
    final dy = split * 5.0;
    final angle = (left ? -1 : 1) * split * 0.16;

    canvas.save();
    canvas.translate(c.dx + dx, c.dy + dy);
    canvas.rotate(angle);
    canvas.translate(-c.dx, -c.dy);

    final clip = Path();
    if (left) {
      clip.moveTo(0, 0);
      clip.lineTo(c.dx + 4, 0);
      clip.lineTo(c.dx - 5, c.dy - 14);
      clip.lineTo(c.dx + 6, c.dy + 2);
      clip.lineTo(c.dx - 4, c.dy + 18);
      clip.lineTo(c.dx + 3, size.height);
      clip.lineTo(0, size.height);
    } else {
      clip.moveTo(size.width, 0);
      clip.lineTo(c.dx + 4, 0);
      clip.lineTo(c.dx - 5, c.dy - 14);
      clip.lineTo(c.dx + 6, c.dy + 2);
      clip.lineTo(c.dx - 4, c.dy + 18);
      clip.lineTo(c.dx + 3, size.height);
      clip.lineTo(size.width, size.height);
    }
    clip.close();

    canvas.clipPath(clip);
    canvas.drawCircle(
      c,
      r,
      Paint()..color = const Color(0xFF7F1D1D),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = const Color(0xFFEF4444),
    );

    // Sad eyes & frown inside the coin
    final facePaint = Paint()
      ..color = Colors.white.withOpacity(0.92)
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // Eyes
    canvas.drawCircle(Offset(c.dx - 14, c.dy - 9), 3.2, Paint()..color = Colors.white);
    canvas.drawCircle(Offset(c.dx + 14, c.dy - 9), 3.2, Paint()..color = Colors.white);

    // Sad mouth arc
    final mouthRect = Rect.fromCenter(center: Offset(c.dx, c.dy + 16), width: 28, height: 18);
    canvas.drawArc(mouthRect, math.pi + 0.35, math.pi - 0.7, false, facePaint);

    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    canvas.drawCircle(
      c,
      size.width * 0.42,
      Paint()..color = const Color(0xFFEF4444).withOpacity(0.10),
    );
    _drawHalf(canvas, size, true);
    _drawHalf(canvas, size, false);
  }

  @override
  bool shouldRepaint(covariant _BrokenCoinSadPainter old) => old.split != split;
}

class _ConfettiParticle {
  final double vx;
  final double vy;
  final double size;
  final bool isCircle;
  final double spinSpeed;
  final double phase;
  final Color color;

  const _ConfettiParticle({
    required this.vx,
    required this.vy,
    required this.size,
    required this.isCircle,
    required this.spinSpeed,
    required this.phase,
    required this.color,
  });
}

class _ConfettiPainter extends CustomPainter {
  final double progress;
  final List<_ConfettiParticle> particles;

  const _ConfettiPainter({required this.progress, required this.particles});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || progress >= 1.0) return;
    final t = progress * 2.4;
    const gravity = 520.0;
    final origin = Offset(size.width / 2, size.height * 0.42);
    final fade = (1.0 - ((progress - 0.65) / 0.35).clamp(0.0, 1.0));

    for (final p in particles) {
      final drag = 1.0 - (t * 0.22).clamp(0.0, 0.55);
      final x = origin.dx + p.vx * t * drag + math.sin(t * 5 + p.phase) * 10;
      final y = origin.dy + p.vy * t + 0.5 * gravity * t * t;
      if (y > size.height + 20) continue;

      final paint = Paint()..color = p.color.withOpacity(fade * 0.92);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.phase + p.spinSpeed * t);
      if (p.isCircle) {
        canvas.drawCircle(Offset.zero, p.size * 0.45, paint);
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset.zero, width: p.size, height: p.size * 0.52),
            const Radius.circular(1.5),
          ),
          paint,
        );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter old) => old.progress != progress;
}
