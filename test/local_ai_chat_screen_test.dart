import 'package:auto_cpr/screens/local_ai_chat_screen.dart';
import 'package:auto_cpr/services/local_ai_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

class _FakeEngine implements LocalAiEngine {
  final prompts = <String>[];

  @override
  bool get supported => true;

  @override
  Future<bool> hasModel() async => true;

  @override
  Future<bool> importModel() async => true;

  @override
  Stream<String> generate(String prompt) async* {
    prompts.add(prompt);
    yield 'RPM adalah ';
    yield 'kecepatan gearbox [P1].';
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> close() async {}
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets(
    'streams a reply with project sources and handles urgent prompts locally',
    (tester) async {
      final engine = _FakeEngine();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LocalAiChatScreen(engine: engine)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'Jelaskan RPM encoder OtoCPR.',
      );
      await tester.tap(find.byTooltip('Kirim'));
      await tester.pumpAndSettle();
      expect(find.text('RPM adalah kecepatan gearbox [P1].'), findsOneWidget);
      expect(engine.prompts.single, contains('[P1]'));
      await tester.tap(find.textContaining('Rujukan ('));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Firmware dan format telemetry'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Tutup rujukan'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField),
        'Tolong bayi saya tidak bernapas.',
      );
      await tester.tap(find.byTooltip('Kirim'));
      await tester.pumpAndSettle();
      expect(find.textContaining('telepon PSC 119'), findsOneWidget);
      expect(engine.prompts, hasLength(1));
    },
  );
}
