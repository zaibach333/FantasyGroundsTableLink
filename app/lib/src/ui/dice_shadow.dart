import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../connection.dart';

/// A silent "your roll went off" cue: large, faint shadows of the dice roll
/// up from below the screen and out past the top, at a random angle. No numbers;
/// the real roll happens in FGU. Never takes taps.
class DiceShadowOverlay extends StatefulWidget {
  const DiceShadowOverlay({super.key, required this.link, required this.child});
  final TableLink link;
  final Widget child;

  static const duration = Duration(milliseconds: 1400);

  @override
  State<DiceShadowOverlay> createState() => _DiceShadowOverlayState();
}

class _ShadowDie {
  _ShadowDie(
    this.sides,
    this.x,
    this.tilt,
    this.sizeFrac,
    this.spin,
    this.delay,
    this.bounces,
  );
  final int sides;
  final double
  x; // where it crosses the middle of the screen, as a fraction of the width
  final double tilt; // travel direction, radians from straight up
  final double sizeFrac; // of the screen's shorter side
  final double spin; // turns while crossing
  final double delay; // 0..0.2 of the animation: staggered, not a block
  final int bounces;
}

class _Batch {
  _Batch(this.dice, this.started);
  final List<_ShadowDie> dice;
  final Duration started;
}

class _DiceShadowOverlayState extends State<DiceShadowOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final List<_Batch> _batches = [];
  final _rnd = math.Random();
  Duration _now = Duration.zero;
  StreamSubscription<List<int>>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.link.rolls.listen(_roll);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  void _roll(List<int> sizes) {
    if (!mounted || MediaQuery.maybeDisableAnimationsOf(context) == true) {
      return;
    }
    // One random direction for the throw (up to ~35 degrees either side of
    // straight up), each die a little different, spread across the width.
    final tilt = (_rnd.nextDouble() * 2 - 1) * 0.6;
    final dice = <_ShadowDie>[];
    for (var i = 0; i < sizes.length; i++) {
      final lane = (i + 0.5) / sizes.length;
      dice.add(
        _ShadowDie(
          sizes[i],
          0.2 + lane * 0.6 + (_rnd.nextDouble() - 0.5) * 0.12,
          tilt + (_rnd.nextDouble() - 0.5) * 0.25,
          0.19 + _rnd.nextDouble() * 0.08,
          (2.0 + _rnd.nextDouble() * 1.5) * (_rnd.nextBool() ? 1 : -1),
          _rnd.nextDouble() * 0.2,
          2 + _rnd.nextInt(2),
        ),
      );
    }
    if (!_ticker.isActive) {
      _now = Duration.zero;
      _batches.add(_Batch(dice, Duration.zero));
      _ticker.start();
    } else {
      _batches.add(_Batch(dice, _now));
    }
    setState(() {});
  }

  void _tick(Duration elapsed) {
    _now = elapsed;
    _batches.removeWhere(
      (b) => elapsed - b.started > DiceShadowOverlay.duration,
    );
    if (_batches.isEmpty) _ticker.stop();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      children: [
        widget.child,
        if (_batches.isNotEmpty)
          Positioned.fill(
            key: const ValueKey('dice-shadows'),
            child: IgnorePointer(
              child: CustomPaint(
                painter: _DicePainter([..._batches], _now, dark),
              ),
            ),
          ),
      ],
    );
  }
}

class _DicePainter extends CustomPainter {
  _DicePainter(this.batches, this.now, this.dark);
  final List<_Batch> batches;
  final Duration now;

  /// Dark theme: the edges catch a little light so the shapes still read.
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final total = DiceShadowOverlay.duration.inMicroseconds;
    final shortest = math.min(size.width, size.height);
    for (final b in batches) {
      final t0 = (now - b.started).inMicroseconds / total;
      for (final d in b.dice) {
        final t = ((t0 - d.delay) / (1 - d.delay)).clamp(0.0, 1.0);
        if (t <= 0 || t >= 1) continue;
        final dieSize = d.sizeFrac * shortest;
        final r = dieSize * 0.6;
        // From below the bottom edge to past the top, along its tilt.
        final move = Curves.easeInOutSine.transform(t);
        final dir = Offset(math.sin(d.tilt), -math.cos(d.tilt));
        // Far enough along the path to start and end fully off screen.
        final reach = (size.height / 2 + r) / math.cos(d.tilt).abs();
        final mid = Offset(d.x * size.width, size.height / 2);
        final pos = mid + dir * (reach * (move * 2 - 1));
        // Hopping toward you as it rolls: a slight swell, a bit less each time.
        final hop = (math.sin(t * math.pi * d.bounces)).abs() * (1 - t * 0.5);
        final drawSize = dieSize * (1 + 0.14 * hop);
        final angle = d.spin * 2 * math.pi * move;
        _drawDie(canvas, pos, drawSize, angle, d.sides, 1.0);
      }
    }
  }

  void _drawDie(
    Canvas canvas,
    Offset c,
    double size,
    double angle,
    int sides,
    double fade,
  ) {
    final outline = _shape(sides, size / 2);
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle);
    final fill = Paint()
      ..color = Colors.black.withValues(alpha: (dark ? 0.30 : 0.13) * fade)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, size * 0.04);
    canvas.drawPath(outline, fill);
    // A faint facet line so the die type reads, without any numbers.
    final facet = Paint()
      ..color = (dark
          ? Colors.white.withValues(alpha: 0.09 * fade)
          : Colors.black.withValues(alpha: 0.12 * fade))
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.5, size * 0.02);
    canvas.drawPath(_facets(sides, size / 2), facet);
    if (dark) {
      canvas.drawPath(outline, facet); // a faint rim against dark backgrounds
    }
    canvas.restore();
  }

  static Path _polygon(
    int n,
    double r, {
    double rotate = -math.pi / 2,
    double squashY = 1,
  }) {
    final p = Path();
    for (var i = 0; i < n; i++) {
      final a = rotate + i * 2 * math.pi / n;
      final pt = Offset(math.cos(a) * r, math.sin(a) * r * squashY);
      i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
    }
    return p..close();
  }

  /// The die's silhouette: d4 triangle, d6 square, d8 diamond, d10 kite,
  /// d12 pentagon, d20 hexagon; anything else round.
  static Path _shape(int sides, double r) {
    switch (sides) {
      case 4:
        return _polygon(3, r * 1.1);
      case 6:
        return Path()..addRRect(
          RRect.fromRectAndRadius(
            Rect.fromCircle(center: Offset.zero, radius: r * 0.8),
            Radius.circular(r * 0.15),
          ),
        );
      case 8:
        return _polygon(4, r * 1.05, squashY: 1.15);
      case 10:
        return Path()
          ..moveTo(0, -r * 1.05)
          ..lineTo(r * 0.85, -r * 0.1)
          ..lineTo(0, r * 0.95)
          ..lineTo(-r * 0.85, -r * 0.1)
          ..close();
      case 12:
        return _polygon(5, r);
      case 20:
        return _polygon(6, r, rotate: 0);
      default:
        return Path()
          ..addOval(Rect.fromCircle(center: Offset.zero, radius: r * 0.85));
    }
  }

  static Path _facets(int sides, double r) {
    switch (sides) {
      case 6:
        return Path()
          ..addRect(Rect.fromCircle(center: Offset.zero, radius: r * 0.45));
      case 8:
        return Path()
          ..moveTo(-r * 1.05, 0)
          ..lineTo(r * 1.05, 0);
      case 10:
        return Path()
          ..moveTo(-r * 0.85, -r * 0.1)
          ..lineTo(0, r * 0.25)
          ..lineTo(r * 0.85, -r * 0.1)
          ..moveTo(0, r * 0.25)
          ..lineTo(0, r * 0.95);
      case 12:
        return _polygon(5, r * 0.5, rotate: math.pi / 2);
      case 20:
        return _polygon(3, r * 0.6); // the triangle face in the middle
      case 4:
        return Path()
          ..moveTo(0, -r * 1.1)
          ..lineTo(0, r * 0.4);
      default:
        return Path();
    }
  }

  @override
  bool shouldRepaint(_DicePainter old) => true;
}

/// This device's own roll result, shown briefly when it lands in FGU's chat:
/// the dice it rolled (same faint shapes as the shadows) with their faces,
/// and the total. Also "Healed" / "Damaged" when the shown character's hit
/// points change. Just notices: about 1.6 seconds each, one after another
/// (never on top of each other), never taking taps.
class RollResultOverlay extends StatefulWidget {
  const RollResultOverlay({super.key, required this.link, required this.child, this.actor});
  final TableLink link;
  final Widget child;

  /// The character on screen: only its HP changes are shown.
  final String? actor;

  static const duration = Duration(milliseconds: 1600);

  @override
  State<RollResultOverlay> createState() => _RollResultOverlayState();
}

class _RollResultOverlayState extends State<RollResultOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: RollResultOverlay.duration,
  );
  Object? _shown;   // a ChatMessage or an HpChange
  final List<Object> _queue = [];
  StreamSubscription<ChatMessage>? _sub;
  StreamSubscription<HpChange>? _hpSub;

  @override
  void initState() {
    super.initState();
    _sub = widget.link.myResults.listen(_add);
    _hpSub = widget.link.hpChanges.listen((h) {
      if (h.actor == widget.actor) _add(h);
    });
    _anim.addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) _next();
    });
  }

  void _add(Object notice) {
    if (!mounted || MediaQuery.maybeDisableAnimationsOf(context) == true) {
      return;
    }
    // Several HP changes in a row (damage then temp HP...) read as one.
    final last = _queue.isNotEmpty ? _queue.last : null;
    if (notice is HpChange && last is HpChange && last.actor == notice.actor) {
      _queue[_queue.length - 1] = last.merge(notice);
    } else {
      _queue.add(notice);
      if (_queue.length > 4) _queue.removeAt(0);   // don't lag far behind the table
    }
    if (_shown == null) _next();
  }

  void _next() {
    while (_queue.isNotEmpty) {
      final n = _queue.removeAt(0);
      if (n is HpChange && n.delta == 0) continue;   // merged back to nothing
      setState(() => _shown = n);
      _anim.forward(from: 0);
      return;
    }
    setState(() => _shown = null);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _hpSub?.cancel();
    _anim.dispose();
    super.dispose();
  }

  /// "[SKILL] Stealth [via Tablet 1]" -> "Stealth".
  static String label(String text) {
    var s = text.replaceAll(RegExp(r'\s*\[via [^\]]*\]\s*$'), '');
    s = s
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return s.length > 48 ? '${s.substring(0, 47)}…' : s;
  }

  @override
  Widget build(BuildContext context) {
    final m = _shown;
    return Stack(
      children: [
        widget.child,
        if (m != null)
          Positioned.fill(
            key: const ValueKey('roll-result'),
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _anim,
                builder: (context, _) {
                  final t = _anim.value;
                  // Quick fade in, hold, fade out.
                  final opacity = t < 0.1
                      ? t / 0.1
                      : (t > 0.75 ? (1 - t) / 0.25 : 1.0);
                  return Opacity(
                    opacity: opacity.clamp(0.0, 1.0),
                    child: Transform.scale(
                      scale:
                          0.96 +
                          0.04 *
                              Curves.easeOut.transform((t * 5).clamp(0.0, 1.0)),
                      child: m is HpChange ? _hpCard(context, m) : _card(context, m as ChatMessage),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _hpCard(BuildContext context, HpChange h) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ink = dark ? Colors.white : Colors.black;
    final healed = h.delta > 0;
    final color = healed
        ? (dark ? Colors.greenAccent.shade400 : Colors.green.shade700)
        : (dark ? Colors.redAccent.shade200 : Colors.red.shade700);
    String n(num v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    final amount = n(h.delta.abs());
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${widget.link.nameOf(h.actor)} ${healed ? 'healed' : 'damaged'}',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              color: ink.withValues(alpha: 0.75),
              shadows: const [Shadow(blurRadius: 6, color: Colors.black38)],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            healed ? '+$amount' : '−$amount',
            style: TextStyle(
              fontSize: 72,
              height: 1.0,
              fontWeight: FontWeight.w800,
              color: color.withValues(alpha: 0.9),
              shadows: const [Shadow(blurRadius: 12, color: Colors.black45)],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            h.summary ?? 'HP ${n(h.current)} / ${n(h.total)}${h.temp > 0 ? '  (+${n(h.temp)} temp)' : ''}',
            style: theme.textTheme.titleMedium?.copyWith(
              color: ink.withValues(alpha: 0.75),
              shadows: const [Shadow(blurRadius: 6, color: Colors.black38)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, ChatMessage m) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ink = dark ? Colors.white : Colors.black;
    final dice = m.dice.take(8).toList();
    final name = label(m.text);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (name.isNotEmpty)
            Text(
              name,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: ink.withValues(alpha: 0.75),
                shadows: const [Shadow(blurRadius: 6, color: Colors.black38)],
              ),
            ),
          const SizedBox(height: 8),
          if (dice.isNotEmpty)
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                for (final d in dice)
                  _Face(
                    sides:
                        int.tryParse(
                          d.type.replaceAll(RegExp(r'[^0-9]'), ''),
                        ) ??
                        0,
                    value: d.result,
                    dropped: d.dropped,
                    dark: dark,
                  ),
              ],
            ),
          const SizedBox(height: 6),
          Text(
            '${m.total}',
            style: TextStyle(
              fontSize: 72,
              height: 1.0,
              fontWeight: FontWeight.w800,
              color: ink.withValues(alpha: 0.85),
              shadows: const [Shadow(blurRadius: 12, color: Colors.black45)],
            ),
          ),
        ],
      ),
    );
  }
}

/// One rolled die: its shape (as the shadows draw it) with the face value.
class _Face extends StatelessWidget {
  const _Face({
    required this.sides,
    required this.value,
    required this.dropped,
    required this.dark,
  });
  final int sides;
  final num value;
  final bool dropped;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? Colors.white : Colors.black;
    return Opacity(
      opacity: dropped ? 0.4 : 1,
      child: SizedBox(
        width: 64,
        height: 64,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: const Size(64, 64),
              painter: _FacePainter(sides, dark),
            ),
            Text(
              '$value',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: ink.withValues(alpha: 0.9),
                decoration: dropped ? TextDecoration.lineThrough : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FacePainter extends CustomPainter {
  _FacePainter(this.sides, this.dark);
  final int sides;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width / 2, size.height / 2);
    final path = _DicePainter._shape(sides, size.shortestSide / 2 * 0.95);
    canvas.drawPath(
      path,
      Paint()..color = Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.25),
    );
  }

  @override
  bool shouldRepaint(_FacePainter old) =>
      old.sides != sides || old.dark != dark;
}
