import 'package:material_ui/material_ui.dart';

/// The MIL-STD-2525 frame for a CoT type such as `a-h-G-U-C-I`: its shape
/// says who it belongs to and its outline whether it is on the ground, in
/// the air or under water. Only the frame and two common unit marks are
/// drawn; the full set of function icons is not.
class MilSymbol extends StatelessWidget {
  const MilSymbol({super.key, required this.type, this.size = 30});

  final String type;
  final double size;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: size * 1.3, height: size, child: CustomPaint(painter: _MilPainter(type)));
}

enum _Side { friend, hostile, neutral, unknown }

class _MilPainter extends CustomPainter {
  _MilPainter(this.type);
  final String type;

  static _Side _side(String letter) => switch (letter) {
        'f' || 'a' || 'd' => _Side.friend,
        'h' || 's' || 'j' || 'k' => _Side.hostile,
        'n' => _Side.neutral,
        _ => _Side.unknown,
      };

  // The standard's fill colours.
  static Color _fill(_Side s) => switch (s) {
        _Side.friend => const Color(0xFF80E0FF),
        _Side.hostile => const Color(0xFFFF8080),
        _Side.neutral => const Color(0xFFAAFFAA),
        _Side.unknown => const Color(0xFFFFFF80),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final parts = type.split('-');
    final side = _side(parts.length > 1 ? parts[1] : 'u');
    final dimension = parts.length > 2 && parts[2].isNotEmpty ? parts[2][0] : 'G';
    final air = dimension == 'A' || dimension == 'P';
    final under = dimension == 'U';
    final w = size.width, h = size.height;
    final c = Offset(w / 2, h / 2);

    // Air and space frames are open at the bottom, subsurface at the top;
    // those are drawn as the air frame turned over.
    canvas.save();
    if (under) {
      canvas
        ..translate(0, h)
        ..scale(1, -1);
    }
    final open = air || under;
    final Path frame;
    switch (side) {
      case _Side.friend:
        frame = open
            ? (Path()
              ..moveTo(w * 0.14, h - 1)
              ..lineTo(w * 0.14, h * 0.5)
              ..arcToPoint(Offset(w * 0.86, h * 0.5), radius: Radius.elliptical(w * 0.36, h * 0.46))
              ..lineTo(w * 0.86, h - 1))
            : (Path()..addRect(Rect.fromLTWH(1, h * 0.14, w - 2, h * 0.72)));
      case _Side.hostile:
        final r = h / 2 - 1;
        frame = open
            ? (Path()
              ..moveTo(c.dx - r * 0.8, h - 1)
              ..lineTo(c.dx - r * 0.8, h * 0.45)
              ..lineTo(c.dx, 1)
              ..lineTo(c.dx + r * 0.8, h * 0.45)
              ..lineTo(c.dx + r * 0.8, h - 1))
            : (Path()
              ..moveTo(c.dx, c.dy - r)
              ..lineTo(c.dx + r, c.dy)
              ..lineTo(c.dx, c.dy + r)
              ..lineTo(c.dx - r, c.dy)
              ..close());
      case _Side.neutral:
        final s = h - 4;
        frame = open
            ? (Path()
              ..moveTo(c.dx - s / 2, h - 1)
              ..lineTo(c.dx - s / 2, 2)
              ..lineTo(c.dx + s / 2, 2)
              ..lineTo(c.dx + s / 2, h - 1))
            : (Path()..addRect(Rect.fromCenter(center: c, width: s, height: s)));
      case _Side.unknown:
        final r = h * 0.27;
        final d = h / 2 - r - 1;
        var clover = Path()..addRect(Rect.fromCenter(center: c, width: d * 2, height: d * 2));
        for (final o in [Offset(0, -d), Offset(d, 0), Offset(-d, 0), if (!open) Offset(0, d)]) {
          clover = Path.combine(PathOperation.union, clover, Path()..addOval(Rect.fromCircle(center: c + o, radius: r)));
        }
        if (open) {
          // No bottom lobe: the frame runs straight down to its foot.
          clover = Path.combine(
              PathOperation.union, clover, Path()..addRect(Rect.fromLTRB(c.dx - d, c.dy, c.dx + d, h - 1)));
        }
        frame = clover;
    }

    final fill = Paint()..color = _fill(side);
    final line = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    // A light halo keeps the black outline readable on dark imagery.
    canvas.drawPath(
        frame,
        Paint()
          ..color = Colors.white70
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeJoin = StrokeJoin.round);
    canvas.drawPath(frame, fill);
    canvas.drawPath(frame, line);
    canvas.restore();

    // Two unit marks common enough to be worth having.
    final function = parts.length > 3 ? parts.sublist(3).join('-') : '';
    final thin = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    if (dimension == 'G' && function.startsWith('U-C-I')) {
      // Infantry: crossed lines corner to corner.
      canvas.save();
      canvas.clipPath(frame);
      final b = frame.getBounds();
      canvas
        ..drawLine(b.topLeft, b.bottomRight, thin)
        ..drawLine(b.topRight, b.bottomLeft, thin);
      canvas.restore();
    } else if (dimension == 'G' && function.startsWith('U-C-A')) {
      // Armour: a track.
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: h * 0.55, height: h * 0.28), Radius.circular(h * 0.14)),
          thin);
    }
  }

  @override
  bool shouldRepaint(_MilPainter old) => old.type != type;
}
