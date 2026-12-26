import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/ui/kurako_scroll_behavior.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'KurakoScrollBehavior uses MatrixStretchingOverscrollIndicator on Android',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android, useMaterial3: true),
          scrollBehavior: const KurakoScrollBehavior(),
          home: Scaffold(
            body: ListView.builder(
              itemCount: 30,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Item $i')),
            ),
          ),
        ),
      );

      expect(find.byType(MatrixStretchingOverscrollIndicator), findsOneWidget);
      expect(find.byType(StretchingOverscrollIndicator), findsNothing);
    },
  );

  testWidgets(
    'overscroll stretch uses pure matrix Transform without filterQuality or ImageFiltered',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android, useMaterial3: true),
          scrollBehavior: const KurakoScrollBehavior(),
          home: Scaffold(
            body: ListView.builder(
              physics: const ClampingScrollPhysics(),
              itemCount: 20,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Row $i')),
            ),
          ),
        ),
      );

      // Drag downward from top to trigger leading overscroll stretch.
      final gesture = await tester.startGesture(const Offset(200, 200));
      await gesture.moveBy(const Offset(0, 180));
      await tester.pump();

      final transforms = tester.widgetList<Transform>(
        find.descendant(
          of: find.byType(MatrixStretchingOverscrollIndicator),
          matching: find.byType(Transform),
        ),
      );
      expect(transforms, isNotEmpty);
      for (final t in transforms) {
        expect(
          t.filterQuality,
          isNull,
          reason:
              'Setting filterQuality on Transform inserts an offscreen ImageFilterLayer',
        );
      }
      expect(find.byType(ImageFiltered), findsNothing);

      // Release and let the spring settle back to zero stretch.
      await gesture.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'OverscrollIndicatorNotification.disallowIndicator prevents stretch',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android, useMaterial3: true),
          scrollBehavior: const KurakoScrollBehavior(),
          home: Scaffold(
            body: NotificationListener<OverscrollIndicatorNotification>(
              onNotification: (notification) {
                notification.disallowIndicator();
                return false;
              },
              child: MatrixStretchingOverscrollIndicator(
                axisDirection: AxisDirection.down,
                child: ListView.builder(
                  physics: const ClampingScrollPhysics(),
                  itemCount: 20,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 60, child: Text('Blocked $i')),
                ),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 200));
      await gesture.moveBy(const Offset(0, 180));
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(MatrixStretchingOverscrollIndicator),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
      await gesture.up();
      await tester.pumpAndSettle();
    },
  );
}
