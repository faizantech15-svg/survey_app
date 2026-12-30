import "package:flutter/material.dart";

class AiRobotChatAvatar extends StatelessWidget {
  final double size;

  const AiRobotChatAvatar({super.key, this.size = 36});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _AiRobotChatPainter()),
      );
}

class _AiRobotChatPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width * 0.5, s.height * 0.48);
    final r = s.width * 0.44;

    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF40C4FF), Color(0xFF0277BD)],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );

    canvas.drawPath(
      Path()
        ..moveTo(s.width * 0.62, s.height * 0.82)
        ..lineTo(s.width * 0.88, s.height * 0.94)
        ..lineTo(s.width * 0.80, s.height * 0.68)
        ..close(),
      Paint()..color = const Color(0xFF0288D1),
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(s.width * 0.5, s.height * 0.47),
          width: s.width * 0.56,
          height: s.height * 0.44,
        ),
        Radius.circular(s.width * 0.22),
      ),
      Paint()..color = Colors.white,
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(s.width * 0.5, s.height * 0.48),
          width: s.width * 0.44,
          height: s.height * 0.26,
        ),
        Radius.circular(s.width * 0.11),
      ),
      Paint()..color = const Color(0xFF0D1B2A),
    );

    for (final x in [s.width * 0.39, s.width * 0.61]) {
      canvas.drawCircle(
        Offset(x, s.height * 0.49),
        s.width * 0.065,
        Paint()..color = const Color(0xFF00E5FF),
      );
      canvas.drawCircle(
        Offset(x, s.height * 0.49),
        s.width * 0.03,
        Paint()..color = Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
