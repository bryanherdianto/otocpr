import 'package:auto_cpr/widgets/app_bottom_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

void main() {
  testWidgets('Keeps navigation labels and tap areas above Android controls', (
    tester,
  ) async {
    GoogleFonts.config.allowRuntimeFetching = false;
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 28);
    tester.view.viewPadding = const FakeViewPadding(bottom: 28);
    addTearDown(tester.view.reset);

    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          bottomNavigationBar: AppBottomNav(
            currentIndex: 0,
            onTap: (index) => selected = index,
          ),
        ),
      ),
    );

    const systemBarTop = 740 - 28.0;
    for (final label in ['Home', 'Telemetry', 'AI Chat', 'Logs']) {
      final text = find.text(label);
      expect(tester.getRect(text).bottom, lessThan(systemBarTop));
      final target = find.ancestor(of: text, matching: find.byType(InkWell));
      expect(tester.getRect(target).bottom, lessThan(systemBarTop));
    }
    await tester.tap(find.text('Logs'));
    expect(selected, 3);
    expect(tester.takeException(), isNull);
  });
}
