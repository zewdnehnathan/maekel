import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

class HomeNeonGlow extends StatefulWidget {
  const HomeNeonGlow({super.key, required this.child});

  final Widget child;

  @override
  State<HomeNeonGlow> createState() => _HomeNeonGlowState();
}

class _HomeNeonGlowState extends State<HomeNeonGlow>
    with SingleTickerProviderStateMixin {
  final _position = ValueNotifier<Offset?>(null);
  late final _intensity = AnimationController(vsync: this);
  late final _painter = _NeonPainter(_position, _intensity);
  Offset? _hoverPosition;
  int? _touchPointer;
  Timer? _scrollFade;
  double _target = 0;

  void _brighten(double brightness) {
    if (_target == brightness) return;
    _target = brightness;
    if (MediaQuery.disableAnimationsOf(context)) {
      _intensity.value = brightness;
      return;
    }
    _intensity.animateTo(
      brightness,
      duration: Duration(
        milliseconds: brightness > _intensity.value ? 110 : 360,
      ),
      curve: Curves.easeOutCubic,
    );
  }

  void _restoreGlow() {
    if (_touchPointer == null && _hoverPosition != null) {
      _position.value = _hoverPosition;
    }
    _brighten(_touchPointer != null || _hoverPosition != null ? 0.72 : 0);
  }

  void _hover(Offset point) {
    _hoverPosition = point;
    if (_touchPointer != null) return;
    _position.value = point;
    if (_scrollFade == null) _restoreGlow();
  }

  void _finishTouch(PointerEvent event) {
    if (_touchPointer != event.pointer) return;
    _touchPointer = null;
    if (_scrollFade == null) _restoreGlow();
  }

  bool _reactToScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      _brighten(1);
      _scrollFade?.cancel();
      _scrollFade = Timer(const Duration(milliseconds: 180), () {
        _scrollFade = null;
        _restoreGlow();
      });
    }
    return false;
  }

  @override
  void dispose() {
    _scrollFade?.cancel();
    _intensity.dispose();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (event) => _hover(event.localPosition),
      onHover: (event) => _hover(event.localPosition),
      onExit: (_) {
        _hoverPosition = null;
        if (_scrollFade == null) _restoreGlow();
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          if (event.kind == PointerDeviceKind.mouse || _touchPointer != null) {
            return;
          }
          _touchPointer = event.pointer;
          _position.value = event.localPosition;
          _brighten(1);
        },
        onPointerMove: (event) {
          if (_touchPointer == event.pointer) {
            _position.value = event.localPosition;
          }
        },
        onPointerUp: _finishTouch,
        onPointerCancel: _finishTouch,
        child: NotificationListener<ScrollNotification>(
          onNotification: _reactToScroll,
          child: Stack(
            fit: StackFit.expand,
            children: [
              widget.child,
              IgnorePointer(
                child: RepaintBoundary(child: CustomPaint(painter: _painter)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NeonPainter extends CustomPainter {
  _NeonPainter(this.position, this.intensity)
    : super(repaint: Listenable.merge([position, intensity]));

  final ValueNotifier<Offset?> position;
  final Animation<double> intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final strength = intensity.value;
    if (strength == 0 || size.isEmpty) return;

    final center = position.value ?? Offset(size.width / 2, size.height * 0.62);
    final radius = (size.shortestSide * 0.82).clamp(210.0, 560.0).toDouble();
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          MaekelColors.signal.withValues(alpha: 0.22 * strength),
          MaekelColors.games.withValues(alpha: 0.11 * strength),
          MaekelColors.signal.withValues(alpha: 0.04 * strength),
          Colors.transparent,
        ],
        stops: const [0, 0.38, 0.76, 1],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, glow);
  }

  @override
  bool shouldRepaint(covariant _NeonPainter oldDelegate) => false;
}
