import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:auto_cpr/database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  TelemetrySamplesCompanion sampleCompanion({
    required int sessionId,
    required DateTime recordedAt,
    required int firmwareTimeMs,
    required double instantForce,
    required double peakForce,
    int compressionCount = 10,
  }) {
    return TelemetrySamplesCompanion.insert(
      sessionId: Value(sessionId),
      recordedAt: Value(recordedAt),
      source: 'Wokwi RFC2217 (127.0.0.1:4000)',
      firmwareTimeMs: firmwareTimeMs,
      setRpm: Value(110.0),
      actualRpm: 108.5,
      pwm: 142,
      rawCounts: 24,
      freqHz: 120.0,
      loadCellRaw: instantForce,
      instantForce: Value(instantForce),
      peakForce: Value(peakForce),
      positionAngle: Value(142.5),
      direction: Value('CW'),
      compressionCount: Value(compressionCount),
      compressionDepth: Value(4.7),
      motorTemp: Value(42.5),
      recoilOk: Value(instantForce <= 95.0),
      anomalyFlag: Value(instantForce > 95.0),
      gpsFix: const Value(true),
      latitude: const Value(-6.208765),
      longitude: const Value(106.845612),
      satellites: const Value(9),
      speedKmh: const Value(18.4),
      altitudeM: const Value(12.5),
      gpsUtc: const Value('2026-11-07 01:15:04'),
    );
  }

  test(
    'Upgrading a v1 database preserves samples and accepts raw telemetry',
    () async {
      await db.close();
      db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('''
        CREATE TABLE telemetry_sessions (id INTEGER PRIMARY KEY);
        INSERT INTO telemetry_sessions (id) VALUES (1);
        CREATE TABLE telemetry_samples (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          session_id INTEGER REFERENCES telemetry_sessions (id) ON DELETE CASCADE,
          recorded_at INTEGER NOT NULL,
          source TEXT NOT NULL,
          firmware_time_ms INTEGER NOT NULL,
          set_rpm REAL NOT NULL,
          actual_rpm REAL NOT NULL,
          pwm INTEGER NOT NULL,
          raw_counts INTEGER NOT NULL,
          freq_hz REAL NOT NULL,
          load_cell_raw REAL NOT NULL,
          instant_force REAL NOT NULL,
          peak_force REAL NOT NULL,
          position_angle REAL NOT NULL,
          direction TEXT NOT NULL,
          compression_count INTEGER NOT NULL,
          compression_depth REAL NOT NULL,
          motor_temp REAL NOT NULL,
          recoil_ok INTEGER NOT NULL,
          anomaly_flag INTEGER NOT NULL,
          gps_fix INTEGER NOT NULL DEFAULT 0,
          latitude REAL, longitude REAL, satellites INTEGER,
          speed_kmh REAL, altitude_m REAL, gps_utc TEXT
        );
        CREATE INDEX idx_samples_recorded_at ON telemetry_samples (recorded_at);
        INSERT INTO telemetry_samples VALUES (
          9, 1, 1600000000, 'Wokwi', 4200, 110.0, 108.5,
          142, 24, 120, 65.2, 65.2, 70.5, 142.5, 'CW', 10,
          4.7, 42.5, 1, 0, 0, NULL, NULL, NULL, NULL, NULL, NULL
        );
        PRAGMA user_version = 1;
      ''');
          },
        ),
      );

      final oldRow = (await db.getRecentSamples()).single;
      expect(oldRow.id, 9);
      expect(oldRow.sessionId, 1);
      expect(oldRow.setRpm, 110.0);
      expect(oldRow.actualRpm, 108.5);
      expect(oldRow.instantForce, 65.2);
      await db.insertSamplesBatch([
        TelemetrySamplesCompanion.insert(
          source: 'Bluetooth LE',
          firmwareTimeMs: 4400,
          actualRpm: 0,
          pwm: 0,
          rawCounts: 0,
          freqHz: 0,
          loadCellRaw: -8,
        ),
      ]);

      final newRow = (await db.getRecentSamples()).last;
      expect(newRow.id, greaterThan(oldRow.id));
      expect(newRow.setRpm, isNull);
      expect(newRow.loadCellRaw, -8);
    },
  );

  test(
    'Sessions, samples, logs, and clearAllTelemetryData work with Drift',
    () async {
      expect(await db.countSessions(), 0);
      expect(await db.countSamples(), 0);
      expect(await db.countLogs(), 0);

      final t0 = DateTime(2026, 11, 7, 1, 15, 0);
      final sessionId = await db.createSession(
        source: 'Wokwi RFC2217 (127.0.0.1:4000)',
        deviceId: '127.0.0.1:4000',
        startedAt: t0,
      );
      expect(sessionId, greaterThan(0));
      expect(await db.countSessions(), 1);

      await db.insertSample(
        sampleCompanion(
          sessionId: sessionId,
          recordedAt: t0,
          firmwareTimeMs: 4000,
          instantForce: 65.2,
          peakForce: 94.2,
          compressionCount: 842,
        ),
      );

      await db.insertSamplesBatch([
        sampleCompanion(
          sessionId: sessionId,
          recordedAt: t0.add(const Duration(seconds: 1)),
          firmwareTimeMs: 4200,
          instantForce: 72.0,
          peakForce: 94.2,
          compressionCount: 843,
        ),
        sampleCompanion(
          sessionId: sessionId,
          recordedAt: t0.add(const Duration(seconds: 2)),
          firmwareTimeMs: 4400,
          instantForce: 98.4,
          peakForce: 98.4,
          compressionCount: 844,
        ),
      ]);

      expect(await db.countSamples(), 3);

      // getRecentSamples returns chronological ASC order.
      final recentSamples = await db.getRecentSamples();
      expect(recentSamples.length, 3);
      expect(recentSamples.map((s) => s.firmwareTimeMs), [4000, 4200, 4400]);

      // getLatestSample returns newest sample.
      final latest = await db.getLatestSample();
      expect(latest, isNotNull);
      expect(latest!.firmwareTimeMs, 4400);
      expect(latest.instantForce, closeTo(98.4, 0.01));
      expect(latest.anomalyFlag, isTrue);

      // Insert logs and verify DESC ordering.
      await db.insertLogsBatch([
        TelemetryLogsCompanion.insert(
          sessionId: Value(sessionId),
          name: 'L0001_esp32.json',
          timeLabel: '01:15:00',
          sizeLabel: '0.5 KB',
          status: 'Normal',
          isDerate: false,
          category: 'ESP32',
          source: 'Wokwi RFC2217 (127.0.0.1:4000)',
          preview: '{"rpm": 108.5}',
          fullJson: '{"event":"LIVE_TELEMETRY"}',
          createdAt: Value(t0),
        ),
        TelemetryLogsCompanion.insert(
          sessionId: Value(sessionId),
          name: 'L0002_inference.json',
          timeLabel: '01:15:02',
          sizeLabel: '0.6 KB',
          status: 'Derate',
          isDerate: true,
          category: 'AI',
          source: 'Wokwi RFC2217 (127.0.0.1:4000)',
          preview: '{"classification":"Elevated Compression Force"}',
          fullJson: '{"event":"OVERFORCE_WARNING"}',
          createdAt: Value(t0.add(const Duration(seconds: 2))),
        ),
      ]);
      expect(await db.countLogs(), 2);

      final recentLogs = await db.getRecentLogs();
      expect(recentLogs.map((l) => l.name), [
        'L0002_inference.json',
        'L0001_esp32.json',
      ]);

      await db.updateSessionStats(
        sessionId,
        sampleCount: 3,
        maxPeakForce: 98.4,
        totalCompressions: 844,
        endedAt: t0.add(const Duration(seconds: 2)),
      );
      final sessions = await db.getRecentSessions();
      expect(sessions.length, 1);
      expect(sessions.first.sampleCount, 3);
      expect(sessions.first.maxPeakForce, closeTo(98.4, 0.01));
      expect(sessions.first.totalCompressions, 844);
      expect(sessions.first.endedAt, isNotNull);

      await db.clearAllTelemetryData();
      expect(await db.countSamples(), 0);
      expect(await db.countLogs(), 0);
      expect(await db.countSessions(), 0);
    },
  );
}
