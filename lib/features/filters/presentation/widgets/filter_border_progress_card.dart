import 'dart:math' as math;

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

  double get targetProgress {
    return switch (phase) {
      FilterActivityPhase.idle => 0.0,
      FilterActivityPhase.completed || FilterActivityPhase.failed => 1.0,
      FilterActivityPhase.running => totalTargets > 0
          ? (0.28 + (completedTargets / totalTargets) * 0.62).clamp(0.28, 0.90)
          : 0.75,
    };
  }
}

/// SMS/MMS가 수신되어 해당 필터가 동작을 수행할 때 카드 가장자리(외곽 테두리)를 따라
/// 빛나는 그라데이션 프로그레스가 시계 방향으로 진행되는 카드 래퍼 위젯.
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
  late final AnimationController _progressController;
  late final AnimationController _pulseController;
  late final AnimationController _fadeController;

  @override
  void initState() {
    super.initState();
    _progressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _fadeController = AnimationController(
      vsync: this,
      value: 0.0,
      duration: const Duration(milliseconds: 420),
    );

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
        _pulseController.stop();
        if (_fadeController.value > 0) {
          _fadeController.reverse().whenComplete(() {
            if (mounted && widget.activity.phase == FilterActivityPhase.idle) {
              _progressController.value = 0.0;
            }
          });
        } else {
          _progressController.value = 0.0;
        }
      case FilterActivityPhase.running:
        final isNewRun = previous == null ||
            previous.phase != FilterActivityPhase.running ||
            previous.eventToken != current.eventToken;
        if (isNewRun) {
          _progressController.value = 0.0;
        }
        _fadeController.value = 1.0;
        if (!_pulseController.isAnimating) {
          _pulseController.repeat();
        }
        final target = current.targetProgress;
        _progressController.animateTo(
          target,
          duration: Duration(milliseconds: isNewRun ? 1100 : 450),
          curve: Curves.easeOutCubic,
        );
      case FilterActivityPhase.completed:
      case FilterActivityPhase.failed:
        _fadeController.value = 1.0;
        _pulseController.stop();
        _progressController.animateTo(
          1.0,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutQuart,
        );
    }
  }

  @override
  void dispose() {
    _progressController.dispose();
    _pulseController.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(widget.borderRadius);

    final Color startColor;
    final Color endColor;
    switch (widget.activity.phase) {
      case FilterActivityPhase.completed:
        startColor = const Color(0xFF10B981);
        endColor = scheme.secondary;
      case FilterActivityPhase.failed:
        startColor = scheme.error;
        endColor = const Color(0xFFF97316);
      case FilterActivityPhase.running:
      case FilterActivityPhase.idle:
        startColor = scheme.primary;
        endColor = scheme.secondary;
    }

    return AnimatedBuilder(
      animation: Listenable.merge([
        _progressController,
        _pulseController,
        _fadeController,
      ]),
      builder: (context, child) {
        final effectOpacity = _fadeController.value;
        final isGlowing = effectOpacity > 0.01;

        return Container(
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: [
              BoxShadow(
                color: isGlowing
                    ? startColor.withValues(alpha: (isDark ? 0.24 : 0.16) * effectOpacity)
                    : Colors.black.withValues(alpha: isDark ? 0.26 : 0.05),
                blurRadius: isGlowing ? 18 : 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: CustomPaint(
            foregroundPainter: _BorderProgressPainter(
              borderRadius: widget.borderRadius,
              baseBorderColor: scheme.outlineVariant,
              progress: _progressController.value,
              pulsePhase: _pulseController.value,
              effectOpacity: effectOpacity,
              isRunning: widget.activity.phase == FilterActivityPhase.running,
              startColor: startColor,
              endColor: endColor,
            ),
            child: Material(
              color: scheme.surfaceContainerHigh,
              borderRadius: radius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onTap,
                borderRadius: radius,
                child: child,
              ),
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _BorderProgressPainter extends CustomPainter {
  const _BorderProgressPainter({
    required this.borderRadius,
    required this.baseBorderColor,
    required this.progress,
    required this.pulsePhase,
    required this.effectOpacity,
    required this.isRunning,
    required this.startColor,
    required this.endColor,
  });

  final double borderRadius;
  final Color baseBorderColor;
  final double progress;
  final double pulsePhase;
  final double effectOpacity;
  final bool isRunning;
  final Color startColor;
  final Color endColor;

  /// 상단 중앙(12시)에서 시작하여 시계 방향으로 한 바퀴 도는 둥근 사각형 Path 생성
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

    const strokeWidth = 2.8;
    final rect = Offset.zero & size;
    final insetRect = rect.deflate(strokeWidth / 2);
    final rrect = RRect.fromRectAndRadius(
      insetRect,
      Radius.circular(borderRadius),
    );

    // 1) 기본 테두리
    final basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = baseBorderColor.withValues(alpha: 1.0 - (effectOpacity * 0.45));
    canvas.drawRRect(rrect, basePaint);

    if (effectOpacity <= 0.01 || progress <= 0.001) {
      return;
    }

    final borderPath = _buildClockwiseTopCenterPath(insetRect, borderRadius);
    final metrics = borderPath.computeMetrics().toList();
    if (metrics.isEmpty) {
      return;
    }

    final metric = metrics.first;
    final totalLen = metric.length;
    final drawLen = (totalLen * progress.clamp(0.0, 1.0));
    final progressPath = metric.extractPath(0.0, drawLen);

    final sweepShader = SweepGradient(
      startAngle: -math.pi / 2,
      endAngle: 3 * math.pi / 2,
      colors: [
        startColor.withValues(alpha: effectOpacity),
        endColor.withValues(alpha: effectOpacity),
        startColor.withValues(alpha: effectOpacity),
      ],
      transform: GradientRotation(isRunning ? pulsePhase * 2 * math.pi : 0),
    ).createShader(rect);

    // 2) 외곽 소프트 글로우
    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth + 3.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..shader = sweepShader
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0);
    canvas.drawPath(progressPath, glowPaint);

    // 3) 선명한 코어 프로그레스 라인
    final corePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..shader = sweepShader;
    canvas.drawPath(progressPath, corePaint);

    // 4) 진행 중일 때 선두 끝점에 밝은 스파크 점 표시
    if (isRunning && drawLen > 0 && drawLen < totalLen) {
      final tangent = metric.getTangentForOffset(drawLen);
      if (tangent != null) {
        final dotGlow = Paint()
          ..color = endColor.withValues(alpha: 0.75 * effectOpacity)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0);
        canvas.drawCircle(tangent.position, 4.4, dotGlow);

        final dotCore = Paint()
          ..color = Colors.white.withValues(alpha: 0.95 * effectOpacity);
        canvas.drawCircle(tangent.position, 2.2, dotCore);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BorderProgressPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.pulsePhase != pulsePhase ||
        oldDelegate.effectOpacity != effectOpacity ||
        oldDelegate.isRunning != isRunning ||
        oldDelegate.startColor != startColor ||
        oldDelegate.endColor != endColor ||
        oldDelegate.baseBorderColor != baseBorderColor;
  }
}
