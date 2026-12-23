import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

enum FilterActivityPhase {
  idle,
  running,
  completed,
  failed,
}

class FilterActivityState {
  const FilterActivityState({
    required this.phase,
    required this.completedTargets,
    required this.totalTargets,
    required this.eventToken,
  });

  const FilterActivityState.idle()
      : phase = FilterActivityPhase.idle,
        completedTargets = 0,
        totalTargets = 0,
        eventToken = 0;

  final FilterActivityPhase phase;
  final int completedTargets;
  final int totalTargets;
  final int eventToken;

  bool get isActive => phase != FilterActivityPhase.idle;
}

/// SMS/MMS가 수신되어 해당 필터가 동작을 수행할 때 카드 가장자리(외곽 테두리)를 따라
/// 이음매 없이 부드럽게 순환하다가 완료/실패 시 현재 위치에서 그대로 한 바퀴를 채워 마무리되는 카드 위젯.
class FilterBorderProgressCard extends StatefulWidget {
  const FilterBorderProgressCard({
    super.key,
    required this.activity,
    required this.child,
    this.borderRadius = 22,
    this.onTap,
  });

  final FilterActivityState activity;
  final Widget child;
  final double borderRadius;
  final VoidCallback? onTap;

  @override
  State<FilterBorderProgressCard> createState() =>
      _FilterBorderProgressCardState();
}

class _FilterBorderProgressCardState extends State<FilterBorderProgressCard>
    with TickerProviderStateMixin {
  static const Duration _orbitDuration = Duration(milliseconds: 1250);
  static const Duration _finishDuration = Duration(milliseconds: 520);
  static const Duration _fadeInDuration = Duration(milliseconds: 180);
  static const Duration _fadeOutDuration = Duration(milliseconds: 420);
  static const Duration _minOrbitBeforeFinish = Duration(milliseconds: 650);

  late final AnimationController _orbitController;
  late final AnimationController _finishController;
  late final AnimationController _fadeController;
  late final Listenable _repaintListenable;

  DateTime? _runStartedAt;
  Timer? _delayedFinishTimer;
  double _finishStartHead = 0.0;
  bool _isFinishing = false;
  FilterActivityPhase _visualFinalPhase = FilterActivityPhase.completed;

  @override
  void initState() {
    super.initState();
    _orbitController = AnimationController(
      vsync: this,
      duration: _orbitDuration,
    );
    _finishController = AnimationController(
      vsync: this,
      duration: _finishDuration,
    );
    _fadeController = AnimationController(
      vsync: this,
      value: 0.0,
      duration: _fadeOutDuration,
    );
    _repaintListenable = Listenable.merge([
      _orbitController,
      _finishController,
      _fadeController,
    ]);

    _syncWithActivity(previous: null, current: widget.activity);
  }

  @override
  void didUpdateWidget(covariant FilterBorderProgressCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity.phase != widget.activity.phase ||
        oldWidget.activity.completedTargets != widget.activity.completedTargets ||
        oldWidget.activity.totalTargets != widget.activity.totalTargets ||
        oldWidget.activity.eventToken != widget.activity.eventToken) {
      _syncWithActivity(previous: oldWidget.activity, current: widget.activity);
    }
  }

  void _syncWithActivity({
    required FilterActivityState? previous,
    required FilterActivityState current,
  }) {
    switch (current.phase) {
      case FilterActivityPhase.idle:
        _delayedFinishTimer?.cancel();
        _delayedFinishTimer = null;
        if (_fadeController.value > 0.0) {
          _fadeController
              .animateTo(
                0.0,
                duration: _fadeOutDuration,
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() {
            if (mounted && widget.activity.phase == FilterActivityPhase.idle) {
              _orbitController.stop();
              _finishController.value = 0.0;
              _isFinishing = false;
            }
          });
        } else {
          _orbitController.stop();
          _finishController.value = 0.0;
          _isFinishing = false;
        }

      case FilterActivityPhase.running:
        _delayedFinishTimer?.cancel();
        _delayedFinishTimer = null;
        final isNewRun = previous == null ||
            previous.phase != FilterActivityPhase.running ||
            previous.eventToken != current.eventToken;
        if (isNewRun) {
          _runStartedAt = DateTime.now();
          _isFinishing = false;
          _finishController.value = 0.0;
        }
        _fadeController.animateTo(
          1.0,
          duration: _fadeInDuration,
          curve: Curves.easeOut,
        );
        if (!_orbitController.isAnimating) {
          _orbitController.repeat();
        }

      case FilterActivityPhase.completed:
      case FilterActivityPhase.failed:
        _visualFinalPhase = current.phase;
        _fadeController.animateTo(
          1.0,
          duration: _fadeInDuration,
          curve: Curves.easeOut,
        );

        // 전송이 아주 빠르게(0.1~0.2초) 끝났을 때도 최소 순환 시간을 보장해 툭 끊기는 느낌을 없앱니다.
        final startedAt = _runStartedAt;
        final elapsed = startedAt == null
            ? _minOrbitBeforeFinish
            : DateTime.now().difference(startedAt);
        final remaining = _minOrbitBeforeFinish - elapsed;

        if (!_isFinishing && remaining > const Duration(milliseconds: 40)) {
          if (!_orbitController.isAnimating) {
            _orbitController.repeat();
          }
          _delayedFinishTimer?.cancel();
          _delayedFinishTimer = Timer(remaining, _beginFinishSweep);
        } else if (!_isFinishing) {
          _beginFinishSweep();
        }
    }
  }

  void _beginFinishSweep() {
    if (!mounted) {
      return;
    }
    _delayedFinishTimer?.cancel();
    _delayedFinishTimer = null;
    _finishStartHead = _orbitController.value;
    _orbitController.stop();
    _isFinishing = true;
    _finishController.forward(from: 0.0);
  }

  @override
  void dispose() {
    _delayedFinishTimer?.cancel();
    _orbitController.dispose();
    _finishController.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(widget.borderRadius);

    final Color finalStartColor;
    final Color finalEndColor;
    if (_visualFinalPhase == FilterActivityPhase.failed) {
      finalStartColor = scheme.error;
      finalEndColor = const Color(0xFFF97316);
    } else {
      finalStartColor = const Color(0xFF10B981);
      finalEndColor = scheme.secondary;
    }

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.05),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: CustomPaint(
          foregroundPainter: _BorderProgressPainter(
            repaint: _repaintListenable,
            orbitAnimation: _orbitController,
            finishAnimation: _finishController,
            fadeAnimation: _fadeController,
            isFinishingProvider: () => _isFinishing,
            finishStartHeadProvider: () => _finishStartHead,
            borderRadius: widget.borderRadius,
            baseBorderColor: scheme.outlineVariant,
            runningTailColor: scheme.primary,
            runningHeadColor: scheme.secondary,
            finalStartColor: finalStartColor,
            finalEndColor: finalEndColor,
          ),
          child: Material(
            color: scheme.surfaceContainerHigh,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: radius,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

class _BorderProgressPainter extends CustomPainter {
  _BorderProgressPainter({
    required Listenable repaint,
    required this.orbitAnimation,
    required this.finishAnimation,
    required this.fadeAnimation,
    required this.isFinishingProvider,
    required this.finishStartHeadProvider,
    required this.borderRadius,
    required this.baseBorderColor,
    required this.runningTailColor,
    required this.runningHeadColor,
    required this.finalStartColor,
    required this.finalEndColor,
  }) : super(repaint: repaint);

  final Animation<double> orbitAnimation;
  final Animation<double> finishAnimation;
  final Animation<double> fadeAnimation;
  final bool Function() isFinishingProvider;
  final double Function() finishStartHeadProvider;
  final double borderRadius;
  final Color baseBorderColor;
  final Color runningTailColor;
  final Color runningHeadColor;
  final Color finalStartColor;
  final Color finalEndColor;

  static const double _strokeWidth = 2.6;
  static const double _runningArcFraction = 0.34;
  static const int _trailSegments = 22;

  Size? _cachedSize;
  PathMetric? _cachedMetric;

  void _ensurePathCache(Size size) {
    if (_cachedSize == size && _cachedMetric != null) {
      return;
    }
    _cachedSize = size;
    final insetRect = (Offset.zero & size).deflate(_strokeWidth / 2);
    final path = _buildClockwiseTopCenterPath(insetRect, borderRadius);
    final iterator = path.computeMetrics().iterator;
    _cachedMetric = iterator.moveNext() ? iterator.current : null;
  }

  /// 상단 중앙(12시)에서 시작해 시계 방향으로 카드 외곽을 한 바퀴 도는 둥근 사각형 Path
  Path _buildClockwiseTopCenterPath(Rect rect, double r) {
    final radius = math.min(r, math.min(rect.width, rect.height) / 2);
    final left = rect.left;
    final top = rect.top;
    final right = rect.right;
    final bottom = rect.bottom;
    final midX = rect.center.dx;

    return Path()
      ..moveTo(midX, top)
      ..lineTo(right - radius, top)
      ..arcToPoint(
        Offset(right, top + radius),
        radius: Radius.circular(radius),
      )
      ..lineTo(right, bottom - radius)
      ..arcToPoint(
        Offset(right - radius, bottom),
        radius: Radius.circular(radius),
      )
      ..lineTo(left + radius, bottom)
      ..arcToPoint(
        Offset(left, bottom - radius),
        radius: Radius.circular(radius),
      )
      ..lineTo(left, top + radius)
      ..arcToPoint(
        Offset(left + radius, top),
        radius: Radius.circular(radius),
      )
      ..lineTo(midX, top);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }

    _ensurePathCache(size);
    final metric = _cachedMetric;
    if (metric == null || metric.length <= 0.0) {
      return;
    }

    final opacity = fadeAnimation.value.clamp(0.0, 1.0);
    final insetRect = (Offset.zero & size).deflate(_strokeWidth / 2);
    final rrect = RRect.fromRectAndRadius(
      insetRect,
      Radius.circular(borderRadius),
    );

    // 1) 기본 테두리 (애니메이션 활성 시 자연스럽게 약해짐)
    final basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = baseBorderColor.withValues(alpha: 1.0 - (opacity * 0.5));
    canvas.drawRRect(rrect, basePaint);

    if (opacity <= 0.005) {
      return;
    }

    final isFinishing = isFinishingProvider();
    final finishT = isFinishing
        ? Curves.easeOutCubic.transform(finishAnimation.value.clamp(0.0, 1.0))
        : 0.0;

    final tailColor = Color.lerp(runningTailColor, finalStartColor, finishT)!;
    final headColor = Color.lerp(runningHeadColor, finalEndColor, finishT)!;

    // 2) 완료/실패 100% 채워진 상태: GPU 블러 없이 다중 벡터 글로우로 깔끔하게 전체 테두리 드로잉
    if (isFinishing && finishT >= 0.995) {
      _drawFullRing(canvas, rrect, tailColor, opacity);
      return;
    }

    final totalLen = metric.length;

    // 진행 중에는 일정 길이(34%)의 빛나는 궤적이 시계 방향으로 끊김 없이 순환하고,
    // 마무리 시에는 현재 선두 위치에서 그대로 전진하며 길이가 34% → 100%로 부드럽게 확장됩니다.
    final arcFraction = isFinishing
        ? _runningArcFraction + (1.0 - _runningArcFraction) * finishT
        : _runningArcFraction;
    final headFraction = isFinishing
        ? (finishStartHeadProvider() + finishT * (1.0 - _runningArcFraction)) % 1.0
        : orbitAnimation.value % 1.0;

    final step = arcFraction / _trailSegments;
    // 세그먼트 간 미세한 틈을 없애기 위해 15% 오버랩
    final overlap = step * 0.18;

    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth + 3.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final corePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (var i = 0; i < _trailSegments; i++) {
      final ratio = (i + 1) / _trailSegments; // 0(꼬리) → 1(선두)
      final segEndDistFromHead = (1.0 - ratio) * arcFraction;
      final segStartDistFromHead = (segEndDistFromHead + step + overlap).clamp(0.0, arcFraction);

      final rawStart = (headFraction - segStartDistFromHead) % 1.0;
      final rawEnd = (headFraction - segEndDistFromHead) % 1.0;
      final startFrac = rawStart < 0 ? rawStart + 1.0 : rawStart;
      final endFrac = rawEnd < 0 ? rawEnd + 1.0 : rawEnd;

      // 마무리 단계로 갈수록 꼬리도 점점 불투명해져 자연스럽게 100% 링으로 합쳐집니다.
      final tailFade = math.pow(ratio, 1.35).toDouble();
      final segAlpha = (tailFade + (1.0 - tailFade) * finishT) * opacity;
      final segColor = Color.lerp(tailColor, headColor, ratio)!;

      glowPaint.color = segColor.withValues(alpha: segAlpha * 0.24);
      corePaint.color = segColor.withValues(alpha: segAlpha);

      _drawWrappedSegment(
        canvas: canvas,
        metric: metric,
        totalLen: totalLen,
        startFrac: startFrac,
        endFrac: endFrac,
        glowPaint: glowPaint,
        corePaint: corePaint,
      );
    }

    // 선두 광채 점 (마무리 완료에 가까워질수록 자연스럽게 사라짐)
    final headDotOpacity = opacity * (1.0 - finishT);
    if (headDotOpacity > 0.02) {
      final tangent = metric.getTangentForOffset(headFraction * totalLen);
      if (tangent != null) {
        canvas.drawCircle(
          tangent.position,
          5.0,
          Paint()..color = headColor.withValues(alpha: 0.26 * headDotOpacity),
        );
        canvas.drawCircle(
          tangent.position,
          2.3,
          Paint()..color = Colors.white.withValues(alpha: 0.95 * headDotOpacity),
        );
      }
    }
  }

  void _drawWrappedSegment({
    required Canvas canvas,
    required PathMetric metric,
    required double totalLen,
    required double startFrac,
    required double endFrac,
    required Paint glowPaint,
    required Paint corePaint,
  }) {
    if (startFrac <= endFrac) {
      final segment = metric.extractPath(startFrac * totalLen, endFrac * totalLen);
      canvas.drawPath(segment, glowPaint);
      canvas.drawPath(segment, corePaint);
    } else {
      // 12시 경계(1.0 → 0.0)를 넘어갈 때 두 구간을 연속해서 그려 이음매 끊김을 방지합니다.
      final part1 = metric.extractPath(startFrac * totalLen, totalLen);
      final part2 = metric.extractPath(0.0, endFrac * totalLen);
      canvas.drawPath(part1, glowPaint);
      canvas.drawPath(part2, glowPaint);
      canvas.drawPath(part1, corePaint);
      canvas.drawPath(part2, corePaint);
    }
  }

  void _drawFullRing(
    Canvas canvas,
    RRect rrect,
    Color color,
    double opacity,
  ) {
    final outerGlow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth + 3.6
      ..color = color.withValues(alpha: 0.24 * opacity);
    final core = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..color = color.withValues(alpha: opacity);

    canvas.drawRRect(rrect, outerGlow);
    canvas.drawRRect(rrect, core);
  }

  @override
  bool shouldRepaint(covariant _BorderProgressPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.baseBorderColor != baseBorderColor ||
        oldDelegate.runningTailColor != runningTailColor ||
        oldDelegate.runningHeadColor != runningHeadColor ||
        oldDelegate.finalStartColor != finalStartColor ||
        oldDelegate.finalEndColor != finalEndColor;
  }
}
