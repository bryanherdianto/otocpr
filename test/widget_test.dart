import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:auto_cpr/database.dart';
import 'package:auto_cpr/main.dart';
import 'package:auto_cpr/screens/telemetry_screen.dart';
import 'package:auto_cpr/widgets/telemetry_connection_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:auto_cpr/models/telemetry_models.dart';
import 'package:auto_cpr/services/otocpr_ble.dart';
import 'package:auto_cpr/services/telemetry_repository.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('App renders StartingScreen and attaches Drift database', (
    WidgetTester tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());

    await tester.pumpWidget(MyApp(database: db));
    await tester.pumpAndSettle();

    expect(find.text('OtoCPR'), findsOneWidget);
    expect(find.text('Get started'), findsOneWidget);
    expect(TelemetryRepository.instance.hasDatabase, isTrue);

    await TelemetryRepository.instance.resetForTesting();
    await db.close();
  });

  testWidgets('Telemetry shows raw firmware readings as received', (
    tester,
  ) async {
    final repo = TelemetryRepository.instance;
    await tester.pumpWidget(const MaterialApp(home: TelemetryScreen()));
    expect(find.text('Firmware readings'), findsOneWidget);
    expect(find.text('0.00 RPM'), findsNothing);

    expect(repo.ingestFirmwareCsvLine('4200,0,200,-24,120,-65.2'), isTrue);
    await tester.pump();

    expect(find.text('Last recorded sample'), findsOneWidget);
    expect(find.text('0.00 RPM'), findsOneWidget);
    expect(find.text('200 / 255'), findsOneWidget);
    expect(find.text('-24 pulses'), findsOneWidget);
    expect(find.text('120.00 Hz'), findsOneWidget);
    expect(find.text('-65.20 raw'), findsOneWidget);
    expect(find.text('4200 ms'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    repo.firmwareSampleNotifier.value = null;
  });

  testWidgets('Robotic System shows live readings and linked controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = TelemetryRepository.instance;
    addTearDown(() {
      repo.motorControls.disconnect();
      repo.firmwareSampleNotifier.value = null;
      repo.connectionStatusNotifier.value = Esp32ConnectionStatus.disconnected;
    });
    var openedTelemetry = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: TelemetryConnectionCard(
              showMotorControls: true,
              onOpenTelemetry: () => openedTelemetry = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('—'), findsNWidgets(3));
    repo.connectionStatusNotifier.value = Esp32ConnectionStatus.connected;
    repo.motorControls.connect();
    repo.motorControls.observePwm(200);
    expect(repo.ingestFirmwareCsvLine('4200,108.4,200,-24,120,-65.2'), isTrue);
    await tester.pump();

    expect(find.text('108.4'), findsOneWidget);
    expect(find.text('200'), findsOneWidget);
    expect(find.text('-24'), findsOneWidget);
    final start = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Start (60 s)'),
    );
    final stop = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Stop'),
    );
    expect(start.onPressed, isNull);
    expect(stop.onPressed, isNotNull);
    await tester.tap(find.text('Telemetry'));
    await tester.pumpAndSettle();
    expect(openedTelemetry, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bluetooth picker lays out discovered hardware on a phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const permissions = MethodChannel('otocpr/bluetooth');
    messenger.setMockMethodCallHandler(permissions, (_) async => false);
    final repo = TelemetryRepository.instance;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      messenger.setMockMethodCallHandler(permissions, null);
      repo.stopDiscoveryScan();
      repo.discoveredDevicesNotifier.value = [];
    });

    await tester.pumpWidget(const MaterialApp(home: TelemetryScreen()));
    await tester.tap(find.text('Scan for device'));
    await tester.pumpAndSettle();
    repo.discoveredDevicesNotifier.value = const [
      BleDeviceModel(
        id: '00:11:22:33:44:55',
        name: OtoCprBle.deviceName,
        rssi: -40,
        serviceUuid: OtoCprBle.serviceUuid,
      ),
    ];
    await tester.pump();

    expect(find.text('00:11:22:33:44:55'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}
