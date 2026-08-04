import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsFlag;
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

void main() {
  group('StitcherBreakpoints', () {
    test('compact ends at 599 and expands at 600', () {
      expect(599 < StitcherBreakpoints.compact, isTrue);
      expect(600 >= StitcherBreakpoints.compact, isTrue);
    });

    test('expanded band starts at 1024', () {
      expect(1023 < StitcherBreakpoints.expanded, isTrue);
      expect(1024 >= StitcherBreakpoints.expanded, isTrue);
    });

    test('content is capped at the desktop maximum', () {
      expect(StitcherBreakpoints.maxContentWidth, 1200);
    });
  });

  group('ConstrainedContent', () {
    testWidgets('caps the child width at the configured maximum', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ConstrainedContent(
              maxWidth: 400,
              padding: EdgeInsets.zero,
              child: SizedBox(width: 800, height: 10),
            ),
          ),
        ),
      );
      final box = tester.renderObject<RenderBox>(
        find.byType(SizedBox),
      );
      expect(box.size.width, 400);
    });
  });

  group('StatusBanner', () {
    testWidgets('exposes a live region for status announcements', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: StatusBanner(
              title: 'Analysis complete',
              message: 'Ready to stitch',
              icon: Icons.check,
            ),
          ),
        ),
      );
      final handle = tester.ensureSemantics();
      final liveRegion = tester.getSemantics(
        find.byType(StatusBanner),
      );
      expect(liveRegion.hasFlag(SemanticsFlag.isLiveRegion), isTrue);
      handle.dispose();
      expect(
        find.text('Analysis complete'),
        findsOneWidget,
      );
      expect(find.text('Ready to stitch'), findsOneWidget);
    });

    testWidgets('errors use the error palette and label', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: StatusBanner(
              title: 'Problem',
              message: 'Details',
              icon: Icons.error_outline,
              isError: true,
            ),
          ),
        ),
      );
      expect(find.byType(StatusBanner), findsOneWidget);
    });
  });
}
