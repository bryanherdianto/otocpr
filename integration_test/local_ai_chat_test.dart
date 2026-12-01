import 'dart:io';

import 'package:auto_cpr/main.dart' as app;
import 'package:auto_cpr/services/local_ai_model_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const modelPath = String.fromEnvironment('OTOCPR_SMOKE_MODEL');

  testWidgets(
    'real LiteRT-LM model answers through the Local AI Chat tab',
    (tester) async {
      GoogleFonts.config.allowRuntimeFetching = false;
      HttpOverrides.global = _OfflineHttpOverrides();
      addTearDown(() => HttpOverrides.global = null);
      await tester.runAsync(() async {
        expect(await importLocalAiModelFile(modelPath), isTrue);
        await app.main();
      });

      final delayUntil = DateTime.now().add(const Duration(seconds: 20));
      while (find.text('Get started').evaluate().isEmpty &&
          DateTime.now().isBefore(delayUntil)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI Chat'));
      await tester.pumpAndSettle();
      expect(find.text('Local AI Chat'), findsOneWidget);

      final first = await _ask(
        tester,
        'Apa saja data telemetry OtoCPR? Sebutkan RPM, PWM, dan HX711.',
      );
      expect(
        first.toLowerCase(),
        allOf(contains('rpm'), contains('pwm'), contains('hx711')),
      );
      expect(first, contains('[P1]'));
      expect(find.textContaining('Rujukan ('), findsOneWidget);

      await tester.tap(find.byTooltip('Chat baru'));
      await tester.pumpAndSettle();
      expect(find.text('Tanya Gemma 4'), findsOneWidget);
      final second = await _ask(
        tester,
        'Apa perbedaan Pediatric BLS dan resusitasi neonatal saat lahir?',
        sendViaKeyboard: true,
      );
      expect(
        second.toLowerCase(),
        allOf(contains('neonatal'), contains('lahir')),
      );
      expect(second, contains('[R2]'));
      expect(find.textContaining('Rujukan ('), findsOneWidget);
    },
    skip: modelPath.isEmpty,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

Future<String> _ask(
  WidgetTester tester,
  String question, {
  bool sendViaKeyboard = false,
}) async {
  final field = find.byType(TextField);
  await tester.tap(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, question);
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(field).controller!.text, question);
  if (sendViaKeyboard) {
    await tester.testTextInput.receiveAction(TextInputAction.send);
  } else {
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
  }
  await tester.pump(const Duration(milliseconds: 200));

  // Real decoding needs wall-clock time. Flutter pumps each streamed frame.
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (find.byTooltip('Hentikan jawaban').evaluate().isNotEmpty &&
      DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  expect(find.byTooltip('Hentikan jawaban'), findsNothing);
  final bubbles = tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .toList();
  expect(bubbles, isNotEmpty);
  final answer = bubbles.last.data ?? '';
  debugPrint('OTOCPR_NATIVE_ANSWER: $answer');
  return answer;
}

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _OfflineHttpClient();
}

class _OfflineHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (url.host == 'tile.openstreetmap.org') {
      throw const SocketException('Map tiles unavailable during offline test.');
    }
    throw UnsupportedError('Network disabled for offline model verification.');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
