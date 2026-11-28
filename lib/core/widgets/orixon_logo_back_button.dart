import 'package:flutter/material.dart';

class OrixonLogoBackButton extends StatelessWidget {
  const OrixonLogoBackButton({
    super.key,
    required this.onPressed,
    this.size = 36,
  });

  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Back',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: size + 8,
            height: size + 8,
            child: Center(
              child: CustomPaint(
                size: Size.square(size),
                painter: _OrixonBackLogoPainter(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OrixonBackLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.43;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.075
      ..color = const Color(0xFF20C6B7);
    canvas.drawCircle(center, radius, ring);

    final mark = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.095
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0xFFD6AE58);
    final path = Path()
      ..moveTo(center.dx + radius * 0.42, center.dy - radius * 0.48)
      ..lineTo(center.dx - radius * 0.38, center.dy)
      ..lineTo(center.dx + radius * 0.42, center.dy + radius * 0.48);
    canvas.drawPath(path, mark);
  }

  @override
  bool shouldRepaint(covariant _OrixonBackLogoPainter oldDelegate) => false;
}
