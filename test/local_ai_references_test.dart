import 'package:auto_cpr/services/local_ai_references.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('retrieves hardware and clinical sources for telemetry education', () {
    final sources = retrieveLocalAiReferences(
      'Apakah RPM encoder OtoCPR sama dengan laju kompresi bayi?',
    );
    expect(sources, containsAll([projectTelemetry, pediatricBls]));
    final prompt = buildLocalAiPrompt('Apa artinya?', sources);
    expect(prompt, contains('[P1]'));
    expect(prompt, contains('[R1]'));
    expect(prompt, isNot(contains('[R6]')));
  });

  test('uses the prior turn for a short follow-up', () {
    expect(
      retrieveLocalAiReferences(
        'Bisa dijelaskan lagi?',
        previousQuestion: 'Apa perbedaan newborn dan resusitasi neonatal?',
      ).first,
      neonatal,
    );
  });

  test(
    'detects active emergencies without catching ordinary study questions',
    () {
      expect(isEmergencyQuestion('Tolong, bayi saya tidak bernapas'), isTrue);
      expect(isEmergencyQuestion('My baby is choking right now'), isTrue);
      expect(isEmergencyQuestion('Jelaskan henti jantung pada anak'), isFalse);
      expect(isEmergencyQuestion('Apa itu CPR bayi?'), isFalse);
    },
  );
}
