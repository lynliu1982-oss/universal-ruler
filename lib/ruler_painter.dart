import 'package:flutter/material.dart';

enum RulerUnit { cm, inch }

/// 横向直尺：按 [pxPerMm]（逻辑像素/毫米）画真实尺寸刻度。
/// [vertical] 为 true 时画竖尺：沿左边缘竖着排，0 刻度在上、往下增大，
/// 刻度线从左边缘向右伸，数字横着写在刻度右边、正常可读。
class RulerPainter extends CustomPainter {
  RulerPainter({
    required this.pxPerMm,
    required this.unit,
    this.vertical = false,
  });

  final double pxPerMm;
  final RulerUnit unit;
  final bool vertical;

  @override
  void paint(Canvas canvas, Size size) {
    if (vertical) {
      _paintVertical(canvas, size);
      return;
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final tickPaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 1;
    final basePaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 2;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    void drawLabel(String text, double x) {
      textPainter.text = TextSpan(
        text: text,
        style: const TextStyle(
          color: Colors.black,
          fontSize: 15,
          fontWeight: FontWeight.bold,
        ),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(x - textPainter.width / 2, 6));
    }

    // 底线
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      basePaint,
    );

    if (unit == RulerUnit.cm) {
      final totalMm = (size.width / pxPerMm).floor();
      for (var mm = 0; mm <= totalMm; mm++) {
        final x = mm * pxPerMm;
        final isCm = mm % 10 == 0;
        final is5 = mm % 5 == 0;
        final len = isCm ? 34.0 : (is5 ? 24.0 : 14.0);
        canvas.drawLine(
          Offset(x, size.height - 1),
          Offset(x, size.height - 1 - len),
          tickPaint,
        );
        if (isCm) drawLabel('${mm ~/ 10}', x);
      }
    } else {
      final pxPerInch = pxPerMm * 25.4;
      final pxPerSixteenth = pxPerInch / 16;
      final total = (size.width / pxPerSixteenth).floor();
      for (var s = 0; s <= total; s++) {
        final x = s * pxPerSixteenth;
        final isInch = s % 16 == 0;
        final isHalf = s % 8 == 0;
        final isQuarter = s % 4 == 0;
        final len = isInch ? 34.0 : (isHalf ? 26.0 : (isQuarter ? 20.0 : 14.0));
        canvas.drawLine(
          Offset(x, size.height - 1),
          Offset(x, size.height - 1 - len),
          tickPaint,
        );
        if (isInch) drawLabel('${s ~/ 16}', x);
      }
    }
  }

  /// 竖尺：基线贴左边缘，0 在上往下增大；刻度线从左边缘向右伸；
  /// 数字横着写在刻度右边，上下居中在刻度线上。
  void _paintVertical(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final tickPaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 1;
    final basePaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 2;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    void drawLabel(String text, double y) {
      textPainter.text = TextSpan(
        text: text,
        style: const TextStyle(
          color: Colors.black,
          fontSize: 15,
          fontWeight: FontWeight.bold,
        ),
      );
      textPainter.layout();
      textPainter.paint(
        canvas,
        Offset(42, y - textPainter.height / 2),
      );
    }

    // 基线贴左边缘
    canvas.drawLine(
      const Offset(1, 0),
      Offset(1, size.height),
      basePaint,
    );

    if (unit == RulerUnit.cm) {
      final totalMm = (size.height / pxPerMm).floor();
      for (var mm = 0; mm <= totalMm; mm++) {
        final y = mm * pxPerMm;
        final isCm = mm % 10 == 0;
        final is5 = mm % 5 == 0;
        final len = isCm ? 34.0 : (is5 ? 24.0 : 14.0);
        canvas.drawLine(
          Offset(0, y),
          Offset(len, y),
          tickPaint,
        );
        if (isCm) drawLabel('${mm ~/ 10}', y);
      }
    } else {
      final pxPerInch = pxPerMm * 25.4;
      final pxPerSixteenth = pxPerInch / 16;
      final total = (size.height / pxPerSixteenth).floor();
      for (var s = 0; s <= total; s++) {
        final y = s * pxPerSixteenth;
        final isInch = s % 16 == 0;
        final isHalf = s % 8 == 0;
        final isQuarter = s % 4 == 0;
        final len = isInch ? 34.0 : (isHalf ? 26.0 : (isQuarter ? 20.0 : 14.0));
        canvas.drawLine(
          Offset(0, y),
          Offset(len, y),
          tickPaint,
        );
        if (isInch) drawLabel('${s ~/ 16}', y);
      }
    }
  }

  @override
  bool shouldRepaint(covariant RulerPainter oldDelegate) =>
      oldDelegate.pxPerMm != pxPerMm ||
      oldDelegate.unit != unit ||
      oldDelegate.vertical != vertical;
}
