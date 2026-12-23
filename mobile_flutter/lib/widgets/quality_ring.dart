import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Circular quality score ring (inspired by rovr's 82% vehicle gauge).
class QualityRing extends StatelessWidget {
  final double? score; // 0..100, or null when no probe yet
  final double size;
  final double strokeWidth;

  const QualityRing({
    super.key,
    required this.score,
    this.size = 64,
    this.strokeWidth = 6,
  });

  @override
  Widget build(BuildContext context) {
    final s = score;
    final color = s == null ? AppColors.border : AppColors.qualityColor(s);
    final fraction = s == null ? 0.0 : (s.clamp(0, 100) / 100.0);

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size(size, size),
            painter: _RingPainter(
              fraction: fraction,
              color: color,
              trackColor: AppColors.surfaceMuted,
              strokeWidth: strokeWidth,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                s == null ? '--' : '${s.round()}%',
                style: TextStyle(
                  fontSize: size * 0.25,
                  fontWeight: FontWeight.w800,
                  color: AppColors.ink,
                  height: 1.0,
                ),
              ),
              Text(
                s == null ? 'IDLE' : AppColors.qualityLabel(s).toUpperCase(),
                style: TextStyle(
                  fontSize: size * 0.13,
                  fontWeight: FontWeight.w700,
                  color: s == null ? AppColors.inkSubtle : color,
                  letterSpacing: 0.4,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double fraction;
  final Color color;
  final Color trackColor;
  final double strokeWidth;

  _RingPainter({
    required this.fraction,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - strokeWidth) / 2;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    canvas.drawCircle(center, radius, trackPaint);

    if (fraction <= 0) return;

    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) =>
      old.fraction != fraction || old.color != color;
}

/// 6-bar recent probe chart (mirroring rovr's "LAST 6 TRIPS" bar strip).
class RecentProbesBarChart extends StatelessWidget {
  final List<double> valuesMbps;

  const RecentProbesBarChart({super.key, required this.valuesMbps});

  @override
  Widget build(BuildContext context) {
    if (valuesMbps.isEmpty) {
      return Container(
        height: 44,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: AppColors.surfaceMuted,
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Text(
          'No probes yet — tap "Probe Here" to measure speed',
          style: TextStyle(fontSize: 12, color: AppColors.inkMuted),
        ),
      );
    }

    final recent = valuesMbps.length > 6
        ? valuesMbps.sublist(valuesMbps.length - 6)
        : valuesMbps;
    final maxVal = recent.fold<double>(5.0, (a, b) => math.max(a, b));

    return SizedBox(
      height: 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(6, (idx) {
          final offset = 6 - recent.length;
          final hasVal = idx >= offset;
          final val = hasVal ? recent[idx - offset] : 0.0;
          final isLatest = hasVal && idx == 5;
          final ratio = hasVal ? (val / maxVal).clamp(0.14, 1.0) : 0.14;

          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: ratio,
                        child: Container(
                          decoration: BoxDecoration(
                            color: !hasVal
                                ? AppColors.surfaceMuted
                                : isLatest
                                    ? AppColors.accent
                                    : const Color(0xFFCBD5E1),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    hasVal ? '${val.toStringAsFixed(0)}M' : '-',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: isLatest ? FontWeight.w700 : FontWeight.w500,
                      color: isLatest ? AppColors.ink : AppColors.inkSubtle,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }
}
