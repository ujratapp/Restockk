import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'config.dart';

/// Opening screen, same as DayClose: dark background, Wrapstick logo rises in,
/// the name sharpens out of a blur, a teal line grows, then the tag line.
class SplashScreen extends StatefulWidget {
  final VoidCallback onDone;
  const SplashScreen({super.key, required this.onDone});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2300))..forward();

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        Future.delayed(const Duration(milliseconds: 250), () {
          if (mounted) widget.onDone();
        });
      }
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  // part of the 2.3 s timeline, eased like DayClose's cubic-bezier(.2,.7,.2,1)
  double _p(double startMs, double lenMs) {
    final t = ((_c.value * 2300 - startMs) / lenMs).clamp(0.0, 1.0);
    return const Cubic(.2, .7, .2, 1).transform(t);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
              colors: [Color(0xFF16241E), Color(0xFF0E1512), Color(0xFF070B09)], stops: [0, .6, 1], radius: 1.0),
        ),
        child: SafeArea(
          child: Center(
            child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final brand = reduce ? 1.0 : _p(50, 1000);
            final title = reduce ? 1.0 : _p(450, 1600);
            final line = reduce ? 1.0 : _p(1100, 1100);
            final tag = reduce ? 1.0 : _p(1400, 800);
            final w = MediaQuery.sizeOf(context).width;
            return Column(mainAxisSize: MainAxisSize.min, children: [
              Opacity(
                opacity: brand,
                child: Transform.translate(
                  offset: Offset(0, 14 * (1 - brand)),
                  child: Transform.scale(
                    scale: .94 + .06 * brand,
                    child: Image.asset('assets/images/wrapstick_logo_dc.png',
                        width: (w * .7).clamp(0, 300).toDouble(), fit: BoxFit.contain),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Opacity(
                opacity: (title / .6).clamp(0.0, 1.0),
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 18 * (1 - title), sigmaY: 18 * (1 - title)),
                  child: Transform.scale(
                    scale: 1.08 - .08 * title,
                    child: Text(appName,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: (w * .12).clamp(40, 72).toDouble(),
                          height: 1.25,
                          letterSpacing: 2 + 30 * (1 - title),
                          shadows: const [Shadow(color: Color(0x8C0F766E), blurRadius: 28)],
                        )),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: (w * .6).clamp(0, 260).toDouble() * line,
                height: 2,
                decoration: const BoxDecoration(
                    gradient: LinearGradient(colors: [Colors.transparent, Color(0xFF2DD4BF), Colors.transparent])),
              ),
              const SizedBox(height: 14),
              Opacity(
                opacity: tag,
                child: const _Tag(),
              ),
            ]);
          },
            ),
          ),
        ),
      ),
    );
  }
}


/// The opening screen's logo block at its finished state (used by the login screen,
/// which starts exactly where the opening screen ends and then moves it up).
class BrandBlock extends StatelessWidget {
  const BrandBlock({super.key});

  static double height(double w) {
    final logoW = (w * .7).clamp(0, 300).toDouble();
    final title = (w * .12).clamp(40, 72).toDouble();
    return logoW * 157 / 560 + 14 + title * 1.25 + 14 + 2 + 14 + 50;
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Image.asset('assets/images/wrapstick_logo_dc.png', width: (w * .7).clamp(0, 300).toDouble(), fit: BoxFit.contain),
      const SizedBox(height: 14),
      Text(appName,
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: (w * .12).clamp(40, 72).toDouble(),
            height: 1.25,
            letterSpacing: 2,
            shadows: const [Shadow(color: Color(0x8C0F766E), blurRadius: 28)],
          )),
      const SizedBox(height: 14),
      Container(
        width: (w * .6).clamp(0, 260).toDouble(),
        height: 2,
        decoration: const BoxDecoration(
            gradient: LinearGradient(colors: [Colors.transparent, Color(0xFF2DD4BF), Colors.transparent])),
      ),
      const SizedBox(height: 14),
      const _Tag(),
    ]);
  }
}

/// The dark background of the opening and login screens.
const darkGlow = BoxDecoration(
  gradient: RadialGradient(colors: [Color(0xFF16241E), Color(0xFF0E1512), Color(0xFF070B09)], stops: [0, .6, 1], radius: 1.0),
);


/// "Ordering made easy" / "सामान ऑर्डर करना, अब एकदम आसान"
class _Tag extends StatelessWidget {
  const _Tag();

  @override
  Widget build(BuildContext context) => const SizedBox(
        height: 50,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Ordering made easy', style: TextStyle(color: Color(0xFF9FB3A9), fontSize: 15, letterSpacing: .8, height: 1.4)),
          Text('सामान ऑर्डर करना, अब एकदम आसान', style: TextStyle(color: Color(0xFF9FB3A9), fontSize: 15, height: 1.4)),
        ]),
      );
}
