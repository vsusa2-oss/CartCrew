import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const _wall = Color(0xFFF2C377), _ink = Color(0xFF06402A);

/// The first thing people see at every start. Without [onStart] it only greets, and the app opens by itself.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key, this.onStart});
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context), wide = size.width > size.height;
    final text = Theme.of(context).textTheme;
    final words = Column(mainAxisSize: MainAxisSize.min, spacing: 10, children: [
      FittedBox(
        child: Row(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
          const CartMark(size: 62),
          Text('CartCrew', style: text.headlineMedium?.copyWith(fontSize: 46, color: _ink)),
        ]),
      ),
      Text('One list for everyone at home.', textAlign: TextAlign.center, style: text.titleMedium?.copyWith(fontSize: 18, color: _ink)),
    ]);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: _wall,
        body: Stack(fit: StackFit.expand, children: [
          // The camera settles on the bag while the name comes in.
          _Enter(
            length: const Duration(milliseconds: 1800),
            builder: (t, child) => Transform.scale(scale: 1.08 - .08 * t, child: child),
            child: Image.asset('assets/welcome/${wide ? 'wide' : 'tall'}.jpg', fit: BoxFit.cover, alignment: wide ? Alignment.bottomCenter : Alignment.topCenter, excludeFromSemantics: true),
          ),
          SafeArea(
            child: Align(
              alignment: wide ? Alignment.centerLeft : Alignment.center,
              child: SizedBox(
                width: wide ? size.width / 2 : null,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisAlignment: wide ? MainAxisAlignment.center : MainAxisAlignment.start, children: [
                    if (!wide) SizedBox(height: size.height * .07),
                    Flexible(
                      fit: wide ? FlexFit.loose : FlexFit.tight,
                      child: SingleChildScrollView(
                        child: _Enter(
                          length: const Duration(milliseconds: 700),
                          builder: (t, child) => Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 16 * (1 - t)), child: child)),
                          child: words,
                        ),
                      ),
                    ),
                    if (wide) const SizedBox(height: 32),
                    if (onStart == null)
                      const SizedBox(height: 64)
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: onStart,
                            style: FilledButton.styleFrom(
                              backgroundColor: _ink, foregroundColor: const Color(0xFFFFD873),
                              minimumSize: const Size(48, 64), textStyle: text.titleLarge?.copyWith(fontSize: 20),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                            ),
                            child: const Text('Get started'),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Plays once. People who switched animations off in their phone see the end at once.
class _Enter extends StatelessWidget {
  const _Enter({required this.length, required this.builder, required this.child});
  final Duration length;
  final Widget Function(double t, Widget child) builder;
  final Widget child;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1), curve: Curves.easeOutCubic,
    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : length,
    builder: (_, t, child) => builder(t, child!),
    child: child,
  );
}

/// The app's icon. Same lines as ic_launcher_foreground.xml.
class CartMark extends StatelessWidget {
  const CartMark({super.key, required this.size});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size, padding: EdgeInsets.all(size * .17),
    decoration: BoxDecoration(color: const Color(0xFF0B6B47), borderRadius: BorderRadius.circular(size * .25)),
    child: const CustomPaint(painter: _Cart()),
  );
}

class _Cart extends CustomPainter {
  const _Cart();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 66);
    canvas.translate(-17, -17);
    final line = Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 6.5..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    canvas
      ..drawPath(Path()..moveTo(22, 27)..relativeLineTo(9, 0)..relativeLineTo(9, 36)..relativeLineTo(30, 0)..relativeLineTo(8, -26)..lineTo(35, 37), line)
      ..drawCircle(const Offset(45, 74), 5, Paint()..color = Colors.white)
      ..drawCircle(const Offset(66, 74), 5, Paint()..color = Colors.white)
      ..drawPath(Path()..moveTo(47, 48)..relativeLineTo(7, 7)..relativeLineTo(13, -14), Paint.from(line)..color = const Color(0xFFFFCB3D));
  }

  @override
  bool shouldRepaint(_Cart old) => false;
}
