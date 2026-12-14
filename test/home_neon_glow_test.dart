import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maekel/core/widgets/module_card.dart';
import 'package:maekel/features/home/components/home_neon_glow.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('homepage glow follows input and preserves scrolling and taps', (
    tester,
  ) async {
    final page = GlobalKey();
    final scroll = ScrollController();
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: page,
          child: HomeNeonGlow(
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Column(
                children: [
                  const SizedBox(height: 100),
                  Expanded(
                    child: ListView(
                      controller: scroll,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 220,
                            height: 200,
                            child: ModuleCard(
                              title: 'Ride',
                              subtitle: 'Go across the city',
                              icon: Icons.directions_car,
                              accent: Colors.tealAccent,
                              onTap: () => taps++,
                            ),
                          ),
                        ),
                        const SizedBox(height: 800),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<int> greenAt(Offset point) async {
      final boundary =
          page.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return bytes.getUint8(
            (point.dy.toInt() * image.width + point.dx.toInt()) * 4 + 1,
          );
        } finally {
          image.dispose();
        }
      }))!;
    }

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const left = Offset(40, 40);
    const right = Offset(760, 40);
    await mouse.addPointer(location: left);
    await tester.pumpAndSettle();
    expect(await greenAt(left), greaterThan(await greenAt(right)));
    await mouse.moveTo(right);
    await tester.pump();
    expect(await greenAt(right), greaterThan(await greenAt(left)));

    await mouse.moveTo(tester.getCenter(find.byType(ModuleCard)));
    await tester.pumpAndSettle();
    final frame = tester.widget<AnimatedContainer>(
      find
          .descendant(
            of: find.byType(ModuleCard),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    final border =
        (frame.foregroundDecoration! as BoxDecoration).border! as Border;
    expect(border.top.color.a, greaterThan(0.9));
    await mouse.removePointer();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ride'));
    expect(taps, 1);
    const dragStart = Offset(700, 380);
    const dragEnd = Offset(700, 210);
    final finger = await tester.startGesture(dragStart);
    await finger.moveTo(dragEnd);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(scroll.offset, greaterThan(0));
    expect(await greenAt(dragEnd), greaterThan(await greenAt(dragStart)));
    await finger.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(await greenAt(dragEnd), 0);

    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
  });
}
