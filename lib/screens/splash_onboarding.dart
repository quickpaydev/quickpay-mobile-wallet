import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SplashGateScreen extends StatefulWidget {
  final Widget Function() homeBuilder;
  final String? subtitleOverride;
  final Duration splashDuration;

  const SplashGateScreen({
    super.key,
    required this.homeBuilder,
    this.subtitleOverride,
    this.splashDuration = const Duration(milliseconds: 2400),
  });

  @override
  State<SplashGateScreen> createState() => _SplashGateScreenState();
}

class _SplashGateScreenState extends State<SplashGateScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();
    _proceedAfterSplash();
  }

  Future<void> _proceedAfterSplash() async {
    final prefs = await SharedPreferences.getInstance();
    final onboarded = prefs.getBool('onboarding_completed') ?? false;
    await Future<void>.delayed(widget.splashDuration);
    if (!mounted || _navigated) return;
    _navigated = true;

    final Widget target = onboarded
        ? widget.homeBuilder()
        : OnboardingScreen(homeBuilder: widget.homeBuilder);

    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 650),
        pageBuilder: (_, __, ___) => target,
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
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF03050A),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedBuilder(
            animation: _ctrl,
            builder: (context, _) => CustomPaint(
              painter: _FloatingCubesPainter(_ctrl.value),
              size: Size.infinite,
            ),
          ),
          SafeArea(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Spacer(flex: 3),
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0284C7), Color(0xFF38BDF8)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                        blurRadius: 28,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: const Icon(Icons.qr_code_2, color: Colors.white, size: 42),
                ),
                const SizedBox(height: 24),
                const Text(
                  'QuickPay',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.subtitleOverride ?? 'Fastest QR Payment Solutions.',
                  style: const TextStyle(
                    color: Color(0xFF7DD3FC),
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.3,
                  ),
                ),
                const Spacer(flex: 3),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CubeParticle {
  final double dirX;
  final double dirY;
  final double speed;
  final double size;
  final double phase;
  final double rotSpeedX;
  final double rotSpeedY;
  final bool isCube;
  final Color color;

  const _CubeParticle({
    required this.dirX,
    required this.dirY,
    required this.speed,
    required this.size,
    required this.phase,
    required this.rotSpeedX,
    required this.rotSpeedY,
    required this.isCube,
    required this.color,
  });
}

class _FloatingCubesPainter extends CustomPainter {
  final double t;

  _FloatingCubesPainter(this.t);

  static final List<_CubeParticle> _particles = List.generate(26, (i) {
    final rng = math.Random(42 + i * 17);
    final angle = rng.nextDouble() * math.pi * 2;
    final radius = 0.25 + rng.nextDouble() * 0.95;
    final colors = [
      const Color(0xFF38BDF8),
      const Color(0xFF0EA5E9),
      const Color(0xFF22D3EE),
      const Color(0xFF60A5FA),
    ];
    return _CubeParticle(
      dirX: math.cos(angle) * radius,
      dirY: math.sin(angle) * radius,
      speed: 0.35 + rng.nextDouble() * 0.65,
      size: 12.0 + rng.nextDouble() * 20.0,
      phase: rng.nextDouble(),
      rotSpeedX: (rng.nextDouble() - 0.5) * 4.0,
      rotSpeedY: (rng.nextDouble() - 0.5) * 4.0,
      isCube: i % 3 != 0,
      color: colors[i % colors.length],
    );
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height * 0.42;

    for (final p in _particles) {
      final life = (t * p.speed + p.phase) % 1.0;
      final z = 2.6 - life * 2.2;
      final perspective = 1.4 / math.max(0.35, z);
      final px = cx + p.dirX * size.width * 0.42 * life * perspective;
      final py = cy + p.dirY * size.height * 0.38 * life * perspective;

      final fade = life < 0.2
          ? life / 0.2
          : (life > 0.8 ? (1.0 - life) / 0.2 : 1.0);
      final alpha = (fade * 0.85).clamp(0.0, 1.0);
      final s = p.size * perspective * 0.65;

      final glowPaint = Paint()
        ..color = p.color.withValues(alpha: alpha * 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8)
        ..style = PaintingStyle.fill;

      final edgePaint = Paint()
        ..color = p.color.withValues(alpha: alpha)
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;

      final fillPaint = Paint()
        ..color = p.color.withValues(alpha: alpha * 0.18)
        ..style = PaintingStyle.fill;

      final ax = t * math.pi * 2 * p.rotSpeedX + p.phase * 6.28;
      final ay = t * math.pi * 2 * p.rotSpeedY + p.phase * 3.14;

      if (p.isCube) {
        _drawCube3D(canvas, Offset(px, py), s, ax, ay, glowPaint, fillPaint, edgePaint);
      } else {
        _drawSquare3D(canvas, Offset(px, py), s, ax, ay, glowPaint, fillPaint, edgePaint);
      }
    }
  }

  void _drawSquare3D(
    Canvas canvas,
    Offset center,
    double half,
    double ax,
    double ay,
    Paint glow,
    Paint fill,
    Paint edge,
  ) {
    final pts = [
      _rot3D(-half, -half, 0, ax, ay),
      _rot3D(half, -half, 0, ax, ay),
      _rot3D(half, half, 0, ax, ay),
      _rot3D(-half, half, 0, ax, ay),
    ].map((v) => Offset(center.dx + v[0], center.dy + v[1])).toList();

    final path = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();
    canvas.drawPath(path, glow);
    canvas.drawPath(path, fill);
    canvas.drawPath(path, edge);
  }

  void _drawCube3D(
    Canvas canvas,
    Offset center,
    double half,
    double ax,
    double ay,
    Paint glow,
    Paint fill,
    Paint edge,
  ) {
    final raw = [
      [-half, -half, -half],
      [half, -half, -half],
      [half, half, -half],
      [-half, half, -half],
      [-half, -half, half],
      [half, -half, half],
      [half, half, half],
      [-half, half, half],
    ];
    final proj = raw.map((v) {
      final r = _rot3D(v[0], v[1], v[2], ax, ay);
      final scale = 1.0 / (1.0 - r[2] / (half * 6.0));
      return Offset(center.dx + r[0] * scale, center.dy + r[1] * scale);
    }).toList();

    const edges = [
      [0, 1], [1, 2], [2, 3], [3, 0],
      [4, 5], [5, 6], [6, 7], [7, 4],
      [0, 4], [1, 5], [2, 6], [3, 7],
    ];

    final front = Path()
      ..moveTo(proj[4].dx, proj[4].dy)
      ..lineTo(proj[5].dx, proj[5].dy)
      ..lineTo(proj[6].dx, proj[6].dy)
      ..lineTo(proj[7].dx, proj[7].dy)
      ..close();
    canvas.drawPath(front, glow);
    canvas.drawPath(front, fill);

    for (final e in edges) {
      canvas.drawLine(proj[e[0]], proj[e[1]], edge);
    }
  }

  List<double> _rot3D(double x, double y, double z, double ax, double ay) {
    final cy = math.cos(ay), sy = math.sin(ay);
    final x1 = x * cy + z * sy;
    final z1 = -x * sy + z * cy;
    final cx = math.cos(ax), sx = math.sin(ax);
    final y2 = y * cx - z1 * sx;
    final z2 = y * sx + z1 * cx;
    return [x1, y2, z2];
  }

  @override
  bool shouldRepaint(covariant _FloatingCubesPainter oldDelegate) =>
      oldDelegate.t != t;
}

class OnboardingScreen extends StatefulWidget {
  final Widget Function() homeBuilder;

  const OnboardingScreen({super.key, required this.homeBuilder});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final PageController _pageCtrl = PageController();
  int _page = 0;

  Future<void> _finishOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_completed', true);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 650),
        pageBuilder: (_, __, ___) => widget.homeBuilder(),
        transitionsBuilder: (_, anim, __, child) {
          final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.04),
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

  void _tapNext() {
    if (_page < 2) {
      _pageCtrl.nextPage(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    } else {
      _finishOnboarding();
    }
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF050914),
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _finishOnboarding,
                child: const Text('Skip', style: TextStyle(color: Color(0xFF7DD3FC))),
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_page < 2) _tapNext();
                },
                child: PageView(
                  controller: _pageCtrl,
                  onPageChanged: (i) => setState(() => _page = i),
                  children: [
                    _OnboardingSlide(
                      visual: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                              blurRadius: 24,
                            ),
                          ],
                        ),
                        child: QrImageView(
                          data: 'QPQR1:000020106006515201',
                          size: 165,
                        ),
                      ),
                      title: 'Fastest QR Payment',
                      description: 'Experience the fastest payment with QuickPay.',
                    ),
                    _OnboardingSlide(
                      visual: _iconOrb(Icons.verified_user_rounded, const Color(0xFF22D3EE)),
                      title: 'Secure Transaction',
                      description:
                          'Your money is safe, thanks to a peer-to-peer payment protocol built on the QKH-TLV-3S standard.',
                    ),
                    _OnboardingSlide(
                      visual: _iconOrb(Icons.account_balance_wallet_rounded, const Color(0xFF38BDF8)),
                      title: 'Easy Management',
                      description:
                          'Manage all your addresses in one place via a user-friendly interface.',
                    ),
                  ],
                ),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(3, (i) {
                final active = i == _page;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: active ? 24 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: active ? const Color(0xFF38BDF8) : const Color(0xFF334155),
                    borderRadius: BorderRadius.circular(4),
                  ),
                );
              }),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  if (_page > 0) ...[
                    Expanded(
                      child: SizedBox(
                        height: 50,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF7DD3FC),
                            side: const BorderSide(color: Color(0xFF334155)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: () {
                            _pageCtrl.previousPage(
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeOutCubic,
                            );
                          },
                          child: const Text(
                            'Previous',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF0284C7),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _tapNext,
                        child: Text(
                          _page == 2 ? 'Get Started' : 'Next',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _iconOrb(IconData icon, Color accent) {
    return Container(
      width: 150,
      height: 150,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: accent.withValues(alpha: 0.12),
        border: Border.all(color: accent.withValues(alpha: 0.5), width: 2),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.3),
            blurRadius: 28,
          ),
        ],
      ),
      child: Icon(icon, size: 74, color: accent),
    );
  }
}

class _OnboardingSlide extends StatelessWidget {
  final Widget visual;
  final String title;
  final String description;

  const _OnboardingSlide({
    required this.visual,
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          visual,
          const SizedBox(height: 36),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            description,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFF94A3B8),
              fontSize: 15,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
