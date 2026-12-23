import 'dart:typed_data';
import 'dart:math';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(
    const MaterialApp(
    title: 'Chicago Dash', debugShowCheckedModeBanner: false, home: Game()));

// Builds a short WAV beep that slides from one pitch to another.
Uint8List tone(double from, double to, double secs) {
  const rate = 22050;
  final n = (rate * secs).toInt();
  final b = ByteData(44 + n * 2);
  void tag(int at, String t) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, t.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  var phase = 0.0;
  for (var i = 0; i < n; i++) {
    phase += 2 * pi * (from + (to - from) * i / n) / rate;
    b.setInt16(44 + i * 2, (sin(phase) * 9000 * (1 - i / n)).toInt(), Endian.little);
  }
  return b.buffer.asUint8List();
}

// kind: 0 barrier (jump), 1 bar (slide), 2 train (change lane), 3 coin
class Item {
  Item(this.lane, this.d, this.kind);
  final int lane, kind;
  double d;
  bool done = false;
}

class Game extends StatefulWidget {
  const Game({super.key});
  @override
  State<Game> createState() => _GameState();
}

class _GameState extends State<Game> with SingleTickerProviderStateMixin {
  late final Ticker ticker;
  final rnd = Random();
  final items = <Item>[];
  Duration last = Duration.zero;
  bool playing = false, over = false, swiped = false;
  int lane = 1, coins = 0, best = 0, pace = 1;
  bool paused = false, showScores = false;
  List<String> history = [];
  double x = 1, run = 0, gap = 0, jump = 0, slide = 0;
  double magnet = 0, safe = 0;
  bool shield = false, mute = false;
  double count = 0;
  String name = '';
  final nameBox = TextEditingController();
  final gameFocus = FocusNode();
  final sounds = {
    'coin': tone(988, 1568, .12),
    'jump': tone(300, 620, .16),
    'power': tone(440, 1320, .35),
    'crash': tone(220, 50, .5),
  };
  final players = <String, AudioPlayer>{};

  void sfx(String name) {
    if (mute) return;
    final player = players.putIfAbsent(name, AudioPlayer.new);
    player
        .play(BytesSource(sounds[name]!, mimeType: 'audio/wav'))
        .catchError((Object e) => debugPrint('Sound error: $e'));
  }
  Offset drag = Offset.zero;

  int get score => run.toInt() + coins * 10;

  @override
  void initState() {
    super.initState();
    ticker = createTicker(tick)..start();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        best = p.getInt('runBest') ?? 0;
        pace = p.getInt('pace') ?? 1;
        mute = p.getBool('mute') ?? false;
        name = p.getString('name') ?? '';
        nameBox.text = name;
        history = p.getStringList('history') ?? [];
      });
    });
  }

  @override
  void dispose() {
    ticker.dispose();
    nameBox.dispose();
    gameFocus.dispose();
    for (final p in players.values) {
      p.dispose();
    }
    super.dispose();
  }

  void start() => setState(() {
        items.clear();
        lane = 1;
        x = 1;
        run = gap = jump = slide = 0;
        coins = 0;
        count = 3;
        gameFocus.requestFocus();
        magnet = safe = 0;
        shield = false;
        playing = true;
        over = false;
        paused = showScores = false;
      });

  void move(String a) {
    if (!playing || paused) return;
    if (a == 'left') lane = max(0, lane - 1);
    if (a == 'right') lane = min(2, lane + 1);
    if (a == 'up' && jump <= 0) {
      jump = 0.7;
      sfx('jump');
      slide = 0;
    }
    if (a == 'down') {
      slide = 0.65;
      jump = 0;
    }
  }

  void tick(Duration now) {
    final dt = min((now - last).inMicroseconds / 1e6, 0.05);
    last = now;
    if (!playing || paused) return;
    if (count > 0) {
      setState(() => count -= dt);
      return;
    }
    setState(() {
      final speed = min(18 + run / 60, 36.0) * const [0.7, 1.0, 1.35][pace];
      run += speed * dt;
      gap -= speed * dt;
      jump -= dt;
      slide -= dt;
      magnet -= dt;
      safe -= dt;
      x += (lane - x) * min(1.0, dt * 14);
      if (gap <= 0) {
        gap = 16;
        final l = rnd.nextInt(3);
        items.add(Item(l, 60, rnd.nextInt(3)));
        final c = (l + 1 + rnd.nextInt(2)) % 3;
        for (var i = 0; i < 4; i++) {
          items.add(Item(c, 60 + i * 2.5, 3));
        }
        if (rnd.nextDouble() < 0.18) {
          items.add(Item(c, 71, 4 + rnd.nextInt(2)));
        }
      }
      for (final o in items) {
        o.d -= speed * dt;
        final len = o.kind == 2 ? 8.0 : 0.0;
        if (o.done || o.d > 0.4 || o.d + len < -0.4 ||
            (o.lane != x.round() && !(o.kind == 3 && magnet > 0))) {
          continue;
        }
        if (o.kind == 3) {
          o.done = true;
          coins++;
          sfx('coin');
        } else if (o.kind == 4) {
          o.done = true;
          shield = true;
          sfx('power');
        } else if (o.kind == 5) {
          o.done = true;
          magnet = 8;
          sfx('power');
        } else if (o.kind == 2 ||
            (o.kind == 0 && jump <= 0) ||
            (o.kind == 1 && slide <= 0)) {
          if (shield) {
            shield = false;
            safe = 1.2;
            sfx('power');
            HapticFeedback.mediumImpact();
          } else if (safe <= 0) {
            crash();
          }
        }
      }
      items.removeWhere((o) => o.d < -10 || (o.done && o.kind >= 3));
    });
  }

  void crash() {
    if (over) return;
    over = true;
    sfx('crash');
    playing = false;
    HapticFeedback.heavyImpact();
    best = max(best, score);
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    history = [
      '${name.isEmpty ? 'Player' : name}: $score points, $coins coins, ${const ['Slow', 'Normal', 'Fast'][pace]}, '
          '${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}',
      ...history
    ].take(10).toList();
    SharedPreferences.getInstance().then((p) {
      p.setInt('runBest', best);
      p.setStringList('history', history);
    });
  }

  KeyEventResult onKey(FocusNode n, KeyEvent e) {
    if (!playing) return KeyEventResult.ignored;
    final a = {
      LogicalKeyboardKey.arrowLeft: 'left',
      LogicalKeyboardKey.arrowRight: 'right',
      LogicalKeyboardKey.arrowUp: 'up',
      LogicalKeyboardKey.arrowDown: 'down',
    }[e.logicalKey];
    if (a == null) return KeyEventResult.ignored;
    if (e is KeyDownEvent) move(a);
    return KeyEventResult.handled;
  }

  Widget text(String t, double s, [Color c = Colors.white]) => Text(t,
      textAlign: TextAlign.center,
      style: TextStyle(color: c, fontSize: s, fontWeight: FontWeight.w800));

  Widget menu() => Container(
        width: 300,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
            color: const Color(0xEE1B1F4B),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: const Color(0xFFFFD166), width: 3)),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            text(
                showScores
                    ? 'My scores'
                    : paused
                        ? 'Paused'
                        : over
                            ? 'Crashed!'
                            : 'Chicago Dash',
                36,
                const Color(0xFFFFD166)),
            const Divider(color: Color(0xFF7EC8F0), thickness: 5, height: 14),
            text('\u2736  \u2736  \u2736  \u2736', 22, const Color(0xFFE4002B)),
            const Divider(color: Color(0xFF7EC8F0), thickness: 5, height: 14),
            if (showScores) ...[
              if (history.isEmpty) text('Play a run to see it here', 14),
              for (final h in history)
                Padding(
                    padding: const EdgeInsets.all(4), child: text(h, 13)),
              TextButton(
                  onPressed: () => setState(() => showScores = false),
                  child: const Text('Back')),
            ] else ...[
              if (over)
                text('${name.isEmpty ? 'Player' : name}, you scored $score', 20),
              if (!paused)
                TextField(
                  controller: nameBox,
                  maxLength: 12,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                  decoration: const InputDecoration(
                      hintText: 'Enter your name',
                      hintStyle: TextStyle(color: Colors.white54),
                      counterText: ''),
                  onChanged: (v) {
                    setState(() => name = v.trim());
                    SharedPreferences.getInstance()
                        .then((p) => p.setString('name', name));
                  },
                ),
              text('Best $best', 18),
              const SizedBox(height: 16),
              text('Speed', 14),
              const SizedBox(height: 6),
              SegmentedButton<int>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                    foregroundColor: Colors.white,
                    selectedForegroundColor: Colors.black,
                    selectedBackgroundColor: const Color(0xFFFFD166)),
                segments: const [
                  ButtonSegment(value: 0, label: Text('Slow')),
                  ButtonSegment(value: 1, label: Text('Normal')),
                  ButtonSegment(value: 2, label: Text('Fast')),
                ],
                selected: {pace},
                onSelectionChanged: (v) {
                  setState(() => pace = v.first);
                  SharedPreferences.getInstance()
                      .then((p) => p.setInt('pace', pace));
                },
              ),
              const SizedBox(height: 16),
              FilledButton(
                  onPressed: paused
                      ? () => setState(() {
                          paused = false;
                          count = 3;
                        })
                      : start,
                  child: Text(paused
                      ? 'Resume'
                      : over
                          ? 'Play again'
                          : 'Play')),
              TextButton(
                  onPressed: () => setState(() => showScores = true),
                  child: const Text('My scores')),
              text('Swipe or use arrow keys', 12),
            ],
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        resizeToAvoidBottomInset: false,
        body: Focus(
          focusNode: gameFocus,
          autofocus: true,
          onKeyEvent: onKey,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) {
              drag = Offset.zero;
              swiped = false;
            },
            onPanUpdate: (d) {
              drag += d.delta;
              if (swiped || drag.distance < 24) return;
              swiped = true;
              move(drag.dx.abs() > drag.dy.abs()
                  ? (drag.dx > 0 ? 'right' : 'left')
                  : (drag.dy > 0 ? 'down' : 'up'));
            },
            child: Stack(fit: StackFit.expand, children: [
              CustomPaint(painter: Track(this)),
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(
                        child: Wrap(spacing: 6, runSpacing: 4, children: [
                          if (name.isNotEmpty) Chip(label: Text(name)),
                          Chip(label: Text('Score $score')),
                          Chip(label: Text('Coins $coins')),
                          if (shield) const Chip(label: Text('Shield')),
                          if (magnet > 0)
                            Chip(label: Text('Magnet ${magnet.ceil()}s')),
                        ]),
                      ),
                      IconButton.filled(
                          icon: Icon(mute ? Icons.volume_off : Icons.volume_up),
                          onPressed: () {
                            setState(() => mute = !mute);
                            SharedPreferences.getInstance()
                                .then((p) => p.setBool('mute', mute));
                          }),
                      if (playing && !paused)
                        IconButton.filled(
                            icon: const Icon(Icons.pause),
                            onPressed: () => setState(() => paused = true)),
                    ]),
                  ),
                ),
              ),
              if (!playing || paused) Padding(
                    padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom),
                    child: Center(child: menu())),
              if (playing && !paused && count > 0)
                Center(child: text('${count.ceil()}', 90)),
            ]),
          ),
        ),
      );
}

class Track extends CustomPainter {
  Track(this.g);
  final _GameState g;

  @override
  void paint(Canvas c, Size s) {
    final p = Paint();
    final top = s.height * 0.3, ground = s.height * 0.84;
    final w = min(s.width, s.height * 0.65);
    double sc(double d) => 1 / (1 + max(d, -4.0) * 0.12);
    // lane 0..2, depth d, height h (fraction of width)
    Offset at(double lane, double d, [double h = 0]) => Offset(
        s.width / 2 + (lane - 1) * w * 0.3 * sc(d),
        top + (ground - top) * sc(d) - h * w * sc(d));
    void poly(List<Offset> pts, Color color) => c.drawPath(
        Path()..addPolygon(pts, true), p..color = color);
    Color shade(Color a, double t) => Color.lerp(a, Colors.black, t)!;

    // 3D block with front, side and top faces
    void cube(double lane, double d, double len, double half, double low,
        double high, Color color) {
      final far = d + len, l = lane - half, r = lane + half;
      if (lane != 1) {
        final e = lane < 1 ? r : l;
        poly([at(e, d, low), at(e, far, low), at(e, far, high), at(e, d, high)],
            shade(color, 0.35));
      }
      poly([at(l, d, high), at(r, d, high), at(r, far, high), at(l, far, high)],
          Color.lerp(color, Colors.white, 0.25)!);
      poly([at(l, d, low), at(r, d, low), at(r, d, high), at(l, d, high)],
          color);
    }

    final zone = (g.run ~/ 500) % 3; // sunset, night, snow
    final sky = Rect.fromLTRB(0, 0, s.width, top + 40);
    c.drawRect(
        sky,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                [const Color(0xFF2B2D72), const Color(0xFF050B24), const Color(0xFF7FA8D9)][zone],
                [const Color(0xFFFF9E6D), const Color(0xFF28356B), const Color(0xFFE8F1FA)][zone],
              ]).createShader(sky));
    c.drawCircle(Offset(s.width * .75, top - 60), 34,
        p..color = zone == 1 ? Colors.white : const Color(0xFFFFE29A));
    final floor = top + 40;
    final lit = Paint()
      ..color = zone == 1 ? const Color(0xFFFFE08A) : Colors.white38;
    void tower(double cx, double wide, double tall, Color color) {
      c.drawRect(Rect.fromLTWH(cx - wide / 2, floor - tall, wide, tall),
          p..color = color);
      for (var y = floor - tall + 6; y < floor - 6; y += 9) {
        for (var x = cx - wide / 2 + 4; x < cx + wide / 2 - 4; x += 8) {
          if ((x + y).toInt() % 3 != 0) {
            c.drawRect(Rect.fromLTWH(x, y, 3, 4), lit);
          }
        }
      }
    }

    final line = Paint()
      ..color = const Color(0xFF9AA4C0)
      ..strokeWidth = 2;
    for (var i = 0; i < 11; i++) {
      tower(i * s.width / 10, s.width / 11, top * (.18 + (i * 37 % 23) / 100),
          const Color(0xFF45406F));
    }
    // Willis Tower: stepped black blocks with two antennas
    final wx = s.width * .3, u = s.width * .045;
    tower(wx, u * 3, top * .5, const Color(0xFF151827));
    tower(wx - u * .5, u * 2, top * .65, const Color(0xFF151827));
    tower(wx - u * .5, u, top * .78, const Color(0xFF151827));
    for (final dx in [-.8, -.2]) {
      c.drawLine(Offset(wx + dx * u, floor - top * .78),
          Offset(wx + dx * u, floor - top * .92), line);
    }
    // Hancock: tapered with X braces
    final hx = s.width * .7, hw = s.width * .08, ht = top * .68;
    poly([Offset(hx - hw, floor), Offset(hx - hw * .55, floor - ht),
      Offset(hx + hw * .55, floor - ht), Offset(hx + hw, floor)],
        const Color(0xFF232A40));
    for (var i = 0; i < 4; i++) {
      final y1 = floor - ht * i / 4, y2 = floor - ht * (i + 1) / 4;
      final w1 = hw * (1 - .45 * i / 4), w2 = hw * (1 - .45 * (i + 1) / 4);
      c.drawLine(Offset(hx - w1, y1), Offset(hx + w2, y2), line);
      c.drawLine(Offset(hx + w1, y1), Offset(hx - w2, y2), line);
    }
    // Marina City: two round "corn cob" towers
    for (final m in [.09, .18]) {
      for (var y = floor; y > floor - top * .4; y -= 7) {
        c.drawOval(
            Rect.fromCenter(
                center: Offset(s.width * m, y), width: s.width * .075, height: 9),
            p..color = y % 14 < 7 ? const Color(0xFFD9D2C3) : const Color(0xFF8E8794));
      }
    }
    c.drawRect(Rect.fromLTRB(0, top + 40, s.width, s.height),
        p..color = const [Color(0xFF3F7D5C), Color(0xFF17352F), Color(0xFFDDE8EE)][zone]);
    // Lake Michigan on the right
    poly([Offset(s.width * .62, floor), Offset(s.width, floor),
      Offset(s.width, s.height)],
        zone == 1 ? const Color(0xFF10294F) : const Color(0xFF2E86C1));
    poly([at(-.7, 90), at(2.7, 90), at(2.7, -3), at(-.7, -3)],
        const Color(0xFF55505E));
    for (var d = 60 - g.run % 3; d > -3; d -= 3) {
      for (var l = 0; l < 3; l++) {
        cube(l.toDouble(), d, .7, .38, 0, .006, const Color(0xFF7B5B45));
      }
    }
    for (var l = 0; l < 3; l++) {
      for (final o in [-.25, .25]) {
        poly([at(l + o - .025, 80), at(l + o + .025, 80),
          at(l + o + .025, -3), at(l + o - .025, -3)], const Color(0xFFD5D8E0));
      }
    }

    // steel pillars of the elevated "L"
    for (var d = 48 - g.run % 8; d > -2; d -= 8) {
      for (final l in [-.9, 2.9]) {
        cube(l, d, .6, .07, 0, .55, const Color(0xFF4B3A35));
        cube(l, d, 8, .09, .55, .6, const Color(0xFF6B4A40));
      }
    }

    void player() {
      final air = g.jump > 0 ? sin(g.jump / 0.7 * pi) * w * 0.25 : 0.0;
      final feet = at(g.x, 0);
      final u = w * 0.01;
      c.drawOval(Rect.fromCenter(center: feet, width: u * 18, height: u * 5),
          p..color = Colors.black38);
      final base = feet - Offset(0, air);
      void part(double dx, double up, double wide, double tall, Color color) =>
          c.drawRRect(
              RRect.fromRectAndRadius(
                  Rect.fromLTWH(base.dx + (dx - wide / 2) * u,
                      base.dy - (up + tall) * u, wide * u, tall * u),
                  Radius.circular(u * 2)),
              p..color = color);
      final low = g.slide > 0;
      final step = low ? 0.0 : sin(g.run * 1.6) * 3;
      if (!low) {
        part(-3, max(0, step), 5, 11, const Color(0xFF26315E));
        part(3, max(0, -step), 5, 11, const Color(0xFF26315E));
        part(-8, 13 - step, 4, 10, const Color(0xFFFFCC99));
        part(8, 13 + step, 4, 10, const Color(0xFFFFCC99));
      }
      final y = low ? 0.0 : 10.0;
      part(0, y, 14, low ? 9 : 15, const Color(0xFFFF7A45));
      if (!low) part(0, y + 2, 9, 10, const Color(0xFF2EC4B6));
      final head = base - Offset(0, (low ? 13 : 31) * u);
      c.drawCircle(head, u * 5.5, p..color = const Color(0xFF5A3825));
      part(0, low ? 15 : 33, 12, 5, const Color(0xFFD6285A));
    }

    var drawn = false;
    final sorted = [...g.items]..sort((a, b) => b.d.compareTo(a.d));
    for (final o in sorted) {
      if (!drawn && o.d < 0) {
        player();
        drawn = true;
      }
      final lane = o.lane.toDouble();
      if (o.kind == 2) {
        final front = max(o.d, -3.0), len = o.d + 8 - front;
        if (len <= 0) continue;
        cube(lane, front, len, .4, 0, .36, const Color(0xFFBFC7D1));
        cube(lane, front, 0, .4, .12, .15, const Color(0xFFE4002B));
        cube(lane, front, 0, .4, .31, .36, const Color(0xFF00A1DE));
        for (final x in [-.18, .18]) {
          cube(lane + x, front, 0, .13, .18, .3, const Color(0xFFCFE8FF));
          cube(lane + x, front, 0, .06, .05, .09, const Color(0xFFFFE066));
        }
      } else if (o.d < -3) {
        continue;
      } else if (o.kind == 3) {
        final r = w * .045 * sc(o.d);
        final flip = .3 + .7 * cos(g.run * .5 + o.d).abs();
        final at0 = at(lane, o.d, .09);
        c.drawOval(Rect.fromCenter(center: at0, width: r * 2 * flip, height: r * 2),
            p..color = const Color(0xFFFFD700));
      } else if (o.kind == 4) {
        c.drawCircle(at(lane, o.d, .11), w * .07 * sc(o.d),
            p..color = const Color(0xFF4DE1FF));
      } else if (o.kind == 5) {
        final r = w * .06 * sc(o.d);
        c.drawArc(Rect.fromCircle(center: at(lane, o.d, .11), radius: r), 0, pi,
            false, Paint()..style = PaintingStyle.stroke..strokeWidth = r * .7..color = const Color(0xFFFF3B6B));
      } else if (o.kind == 0) {
        cube(lane, o.d, .5, .38, 0, .1, const Color(0xFFE53935));
        cube(lane, o.d, 0, .38, .045, .07, Colors.white);
      } else {
        cube(lane - .4, o.d, .4, .03, 0, .34, const Color(0xFF444444));
        cube(lane + .4, o.d, .4, .03, 0, .34, const Color(0xFF444444));
        cube(lane, o.d, .4, .43, .17, .34, const Color(0xFFFFB300));
      }
    }
    if (!drawn) player();
    if (g.shield || g.safe > 0) {
      c.drawCircle(at(g.x, 0, .18), w * .18, p..color = const Color(0x554DE1FF));
    }
    if (zone == 2) {
      for (var i = 0; i < 50; i++) {
        c.drawCircle(Offset((i * 83.0) % s.width, (i * 131.0 + g.run * 9) % s.height),
            2, p..color = Colors.white);
      }
    }
  }

  @override
  bool shouldRepaint(Track old) => true;
}
