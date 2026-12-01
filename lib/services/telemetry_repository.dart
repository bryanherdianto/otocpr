import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import '../database.dart';
import '../models/telemetry_models.dart';
import 'motor_controls.dart';
import 'otocpr_ble.dart';
import 'wokwi_tcp_client.dart';

enum Esp32ConnectionStatus {
  disconnected,
  connecting,
  connected,
  disconnecting,
}

/// Receives and records firmware telemetry for the app.
class TelemetryRepository {
  TelemetryRepository._() {
    _wokwiLineSub = _wokwiClient.lines.listen((line) {
      if (_activeDeviceId == wokwiDeviceId &&
          connectionStatus != Esp32ConnectionStatus.disconnecting) {
        ingestFirmwareCsvLine(line);
      }
    });
    _wokwiStateSub = _wokwiClient.connectionState.listen((connected) {
      if (!connected &&
          _activeDeviceId == wokwiDeviceId &&
          connectionStatus != Esp32ConnectionStatus.disconnecting &&
          !_wokwiClient.isConnected) {
        unawaited(disconnectEsp32(message: 'Wokwi disconnected.'));
      }
    });
  }
  static final TelemetryRepository instance = TelemetryRepository._();

  static const String wokwiDeviceId = '127.0.0.1:4000';

  Timer? _streamTimer;
  Timer? _scanTimer;
  Timer? _flushTimer;
  int _scanAttempt = 0;
  String? _activeDeviceId;
  final _ble = OtoCprBle();
  late final motorControls = MotorControls(
    _ble.writeMotor,
    (message) => unawaited(disconnectEsp32(message: message)),
  );
  final WokwiTcpClient _wokwiClient = WokwiTcpClient();
  Future<bool>? _wokwiConnection;
  StreamSubscription<String>? _wokwiLineSub;
  StreamSubscription<bool>? _wokwiStateSub;
  StreamSubscription<List<int>>? _bleLineSub;
  StreamSubscription<BleDeviceModel>? _scanSub;
  AppDatabase? _db;
  final List<_PendingSampleRecord> _pendingSamples = [];
  final List<_PendingLogRecord> _pendingLogs = [];
  Future<void> _writeChain = Future<void>.value();
  int? _activeSessionId;
  int _activeSessionSampleCount = 0;
  double _activeSessionMaxPeakForce = 0.0;
  int _activeSessionTotalCompressions = 0;

  double _lastAngleDeg = 142.5;
  double _prevHeadingLat = -6.2088;
  double _prevHeadingLon = 106.8456;
  DateTime? _lastEspLogAt;
  DateTime? _lastAiLogAt;
  bool? _lastLoggedGpsFix;
  int? _liveLogSeq;

  static const int _maxHistorySamples = 4500; // ~15 min at 5 Hz
  static const int _maxChartPoints = 24;
  static const int _maxLogEntries = 200;
  static const int _sampleFlushBatchSize = 5;
  static const Duration _flushDebounce = Duration(milliseconds: 500);
  List<_MetricSample>? _instantForceHistory;
  List<_MetricSample>? _peakForceHistory;
  List<_MetricSample>? _rateHistory;
  List<_MetricSample>? _angleHistory;
  List<_MetricSample>? _countHistory;
  List<_MetricSample>? _depthHistory;
  List<_MetricSample>? _tempHistory;
  List<_MetricSample>? _directionHistory; // 1.0 = CW, 0.0 = CCW

  List<_MetricSample> get _instantForceHist => _instantForceHistory ??= [];
  List<_MetricSample> get _peakForceHist => _peakForceHistory ??= [];
  List<_MetricSample> get _rateHist => _rateHistory ??= [];
  List<_MetricSample> get _angleHist => _angleHistory ??= [];
  List<_MetricSample> get _countHist => _countHistory ??= [];
  List<_MetricSample> get _depthHist => _depthHistory ??= [];
  List<_MetricSample> get _tempHist => _tempHistory ??= [];
  List<_MetricSample> get _directionHist => _directionHistory ??= [];

  // Reactive state notifiers
  final ValueNotifier<Esp32Telemetry> esp32Notifier = ValueNotifier(
    Esp32Telemetry.initial(),
  );
  final ValueNotifier<AiDiagnosticsData> aiDiagnosticsNotifier = ValueNotifier(
    AiDiagnosticsData.initial(),
  );
  final ValueNotifier<DeviceLocationData> locationNotifier = ValueNotifier(
    const DeviceLocationData(),
  );
  final ValueNotifier<List<TelemetryLogItem>> logsNotifier = ValueNotifier([]);
  final ValueNotifier<Esp32ConnectionStatus> connectionStatusNotifier =
      ValueNotifier(Esp32ConnectionStatus.disconnected);
  final ValueNotifier<String> telemetrySourceNotifier = ValueNotifier<String>(
    'Disconnected',
  );
  final ValueNotifier<int> persistedSampleCountNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> persistedLogCountNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> persistedSessionCountNotifier = ValueNotifier<int>(
    0,
  );

  final firmwareSampleNotifier = ValueNotifier<FirmwareTelemetrySample?>(null);
  final discoveredDevicesNotifier = ValueNotifier<List<BleDeviceModel>>([]);
  final isScanningDiscoveryNotifier = ValueNotifier(false);
  final connectionFeedbackNotifier = ValueNotifier('No device connected.');

  // Convenient Getters for snapshot values
  Esp32Telemetry get esp32 => esp32Notifier.value;
  AiDiagnosticsData get aiDiagnostics => aiDiagnosticsNotifier.value;
  DeviceLocationData get location => locationNotifier.value;
  List<TelemetryLogItem> get logs => logsNotifier.value;
  Esp32ConnectionStatus get connectionStatus => connectionStatusNotifier.value;
  bool get isConnected => connectionStatus == Esp32ConnectionStatus.connected;
  bool get isWokwiConnected => _wokwiClient.isConnected;
  bool get isExternalStreamActive =>
      _wokwiClient.isConnected || _bleLineSub != null;
  bool get hasDatabase => _db != null;
  int get persistedSampleCount => persistedSampleCountNotifier.value;
  int get persistedLogCount => persistedLogCountNotifier.value;
  int get persistedSessionCount => persistedSessionCountNotifier.value;
  String get telemetrySource => telemetrySourceNotifier.value;

  // Mutation / Integration hooks
  void updateEsp32(Esp32Telemetry data) {
    esp32Notifier.value = data;
  }

  void updateAiDiagnostics(AiDiagnosticsData data) {
    aiDiagnosticsNotifier.value = data;
  }

  void updateLocation(DeviceLocationData data) {
    locationNotifier.value = data;
  }

  /// Hook for ESP32 GPS Module (NMEA parsing / UART telemetry injection)
  void updateGpsData({
    required double latitude,
    required double longitude,
    double? altitude,
    double? speed,
    double? heading,
    double? hdop,
    int? satellites,
    bool? isGpsLocked,
    String? fixType,
    String? locationLabel,
  }) {
    locationNotifier.value = location.copyWith(
      latitude: latitude,
      longitude: longitude,
      altitude: altitude,
      speed: speed,
      heading: heading,
      hdop: hdop,
      satellites: satellites,
      isGpsLocked: isGpsLocked,
      fixType: fixType,
      locationLabel: locationLabel,
      lastFixTime: DateTime.now(),
    );
  }

  void addLog(TelemetryLogItem log) {
    final updated = [log, ...logsNotifier.value];
    logsNotifier.value = updated.length > _maxLogEntries
        ? updated.sublist(0, _maxLogEntries)
        : updated;
  }

  bool get canUseBluetooth => _ble.isSupported;

  Future<void> startDiscoveryScan() async {
    if (isScanningDiscoveryNotifier.value ||
        connectionStatus == Esp32ConnectionStatus.connecting ||
        connectionStatus == Esp32ConnectionStatus.disconnecting ||
        _activeDeviceId != null) {
      return;
    }
    isScanningDiscoveryNotifier.value = true;
    discoveredDevicesNotifier.value = [];
    final scan = ++_scanAttempt;
    void finish(String message) {
      if (scan != _scanAttempt) return;
      connectionFeedbackNotifier.value = message;
      stopDiscoveryScan();
    }

    try {
      connectionFeedbackNotifier.value = 'Allow Bluetooth permissions to scan.';
      await _ble.prepareScan();
      if (scan != _scanAttempt) return;
      connectionFeedbackNotifier.value = 'Scanning for OtoCPR devices…';
      final found = <String, BleDeviceModel>{};
      _scanSub = _ble.scan().listen(
        (device) {
          if (scan != _scanAttempt) return;
          found[device.id] = device;
          discoveredDevicesNotifier.value = found.values.toList()
            ..sort((a, b) => b.rssi.compareTo(a.rssi));
        },
        onError: (Object error) =>
            finish('Bluetooth scan failed. Turn Bluetooth on and try again.'),
      );
      _scanTimer = Timer(
        const Duration(seconds: 8),
        () => finish(
          found.isEmpty
              ? 'No OtoCPR device found. Turn on the ESP32 and scan again.'
              : 'Select your OtoCPR device.',
        ),
      );
    } on BleTelemetryException catch (error) {
      finish(error.message);
    } catch (_) {
      finish('Bluetooth is unavailable. Check permissions and try again.');
    }
  }

  void stopDiscoveryScan() {
    ++_scanAttempt;
    _scanTimer?.cancel();
    unawaited(_scanSub?.cancel());
    _scanSub = null;
    isScanningDiscoveryNotifier.value = false;
  }

  Future<void> pairAndConnect(BleDeviceModel device) async {
    if (_activeDeviceId != null ||
        connectionStatus == Esp32ConnectionStatus.disconnecting) {
      return;
    }
    stopDiscoveryScan();
    _beginStream(
      device.id,
      'Bluetooth LE · ${device.name}',
      'Pair with code ${OtoCprBle.pairingCode} if Android asks. Waiting for telemetry…',
    );
    attachBleCharacteristicStream(
      _ble.connect(device.id, onMotorAvailable: motorControls.connect),
    );
  }

  Future<bool> connectToWokwi({
    String host = '127.0.0.1',
    int port = 4000,
  }) async {
    if (_activeDeviceId != null ||
        connectionStatus == Esp32ConnectionStatus.disconnecting) {
      return false;
    }
    stopDiscoveryScan();
    _beginStream(
      wokwiDeviceId,
      'Wokwi RFC2217 ($host:$port)',
      'Connecting to Wokwi…',
    );
    final pending = _wokwiClient.connect(host: host, port: port);
    _wokwiConnection = pending;
    final connected = await pending;
    if (!identical(pending, _wokwiConnection)) return false;
    _wokwiConnection = null;
    if (!connected) {
      await disconnectEsp32(
        message: 'Could not reach Wokwi. Start the simulator and try again.',
      );
      return false;
    }
    telemetrySourceNotifier.value = 'Wokwi RFC2217 (${_wokwiClient.endpoint})';
    if (!isConnected) {
      connectionFeedbackNotifier.value =
          'Wokwi connected. Waiting for telemetry…';
    }
    return true;
  }

  void _beginStream(String deviceId, String source, String feedback) {
    _activeDeviceId = deviceId;
    motorControls.disconnect();
    _lastEspLogAt = null;
    _lastAiLogAt = null;
    _lastLoggedGpsFix = null;
    firmwareSampleNotifier.value = null;
    telemetrySourceNotifier.value = source;
    connectionFeedbackNotifier.value = feedback;
    connectionStatusNotifier.value = Esp32ConnectionStatus.connecting;
    _streamTimer = Timer(const Duration(seconds: 45), () {
      unawaited(
        disconnectEsp32(
          message:
              'No telemetry received. Check pairing and the ESP32, then try again.',
        ),
      );
    });
  }

  /// Reads newline-terminated CSV even when notifications split a record.
  void attachBleCharacteristicStream(Stream<List<int>> rawBleStream) {
    unawaited(_bleLineSub?.cancel());
    var buffer = '';
    var overflow = false;
    _bleLineSub = rawBleStream.listen(
      (bytes) {
        for (final byte in bytes) {
          if (byte == 10) {
            if (!overflow) ingestFirmwareCsvLine(buffer);
            buffer = '';
            overflow = false;
          } else if (!overflow) {
            if (buffer.length == 256) {
              overflow = true;
            } else {
              buffer += String.fromCharCode(byte);
            }
          }
        }
      },
      onError: (Object error) {
        final message = error is BleTelemetryException
            ? error.message
            : 'Bluetooth connection failed. Check pairing and scan again.';
        unawaited(disconnectEsp32(message: message));
      },
      onDone: () {
        unawaited(
          disconnectEsp32(
            message: 'Bluetooth telemetry ended. Scan to reconnect.',
          ),
        );
      },
    );
  }

  Future<void> disconnectEsp32({
    String message = 'No device connected.',
  }) async {
    if (connectionStatus == Esp32ConnectionStatus.disconnecting) return;
    connectionStatusNotifier.value = Esp32ConnectionStatus.disconnecting;
    motorControls.disconnect();
    stopDiscoveryScan();
    _streamTimer?.cancel();
    final bleLines = _bleLineSub;
    _bleLineSub = null;
    final pendingWokwi = _wokwiConnection;
    _wokwiConnection = null;
    await bleLines?.cancel();
    await pendingWokwi;
    await _wokwiClient.disconnect();
    await _finalizeActiveSession();
    _activeDeviceId = null;
    telemetrySourceNotifier.value = 'Disconnected';
    connectionFeedbackNotifier.value = message;
    connectionStatusNotifier.value = Esp32ConnectionStatus.disconnected;
    esp32Notifier.value = esp32.copyWith(
      isConnected: false,
      deviceStatus: 'Disconnected',
    );
  }

  void _publishFirmwareSample(FirmwareTelemetrySample sample) {
    firmwareSampleNotifier.value = sample;
    if (_activeDeviceId == null ||
        connectionStatus == Esp32ConnectionStatus.disconnecting) {
      return;
    }
    motorControls.observePwm(sample.pwm);
    if (!isConnected) {
      esp32Notifier.value = esp32.copyWith(
        isConnected: true,
        deviceStatus: 'Connected',
      );
      connectionFeedbackNotifier.value = 'Receiving live telemetry.';
      connectionStatusNotifier.value = Esp32ConnectionStatus.connected;
    }
    _streamTimer?.cancel();
    _streamTimer = Timer(const Duration(seconds: 8), () {
      unawaited(
        disconnectEsp32(
          message: 'Telemetry paused. Check the device and reconnect.',
        ),
      );
    });
  }

  void _ingestRawSample(FirmwareTelemetrySample sample) {
    final now = sample.receivedAt;
    if (_db != null) {
      _pendingSamples.add(
        _PendingSampleRecord(
          recordedAt: now,
          source: telemetrySource,
          firmwareTimeMs: sample.timeMs,
          actualRpm: sample.actualRpm,
          pwm: sample.pwm,
          rawCounts: sample.encoderCounts,
          freqHz: sample.frequencyHz,
          loadCellRaw: sample.loadCellRaw,
        ),
      );
    }

    if (_lastEspLogAt == null ||
        now.difference(_lastEspLogAt!) >= const Duration(seconds: 5)) {
      _lastEspLogAt = now;
      final seq = (_liveLogSeq ?? 0) + 1;
      _liveLogSeq = seq;
      final json = const JsonEncoder.withIndent('  ').convert({
        'timestamp': now.toUtc().toIso8601String(),
        'source': telemetrySource,
        ...sample.toJson(),
      });
      final timeLabel = now.toIso8601String().substring(11, 19);
      final item = TelemetryLogItem(
        name: 'L${seq.toString().padLeft(4, '0')}_esp32.json',
        time: timeLabel,
        size: '${(utf8.encode(json).length / 1024).toStringAsFixed(1)} KB',
        status: 'Recorded',
        isDerate: false,
        category: 'ESP32',
        preview: json,
        fullJson: json,
      );
      addLog(item);
      if (_db != null) {
        _pendingLogs.add(
          _PendingLogRecord(
            item: item,
            source: telemetrySource,
            createdAt: now,
          ),
        );
      }
    }

    if (_db != null) {
      _scheduleFlush(
        immediate: _pendingSamples.length >= _sampleFlushBatchSize,
      );
    }
  }

  /// Accepts the current six-column CSV and older Wokwi records with a set RPM and optional GPS.
  bool ingestFirmwareCsvLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty ||
        line.startsWith('Time(ms)') ||
        line.startsWith('[') ||
        line.startsWith(r'$')) {
      return false;
    }

    final parts = line.split(',').map((part) => part.trim()).toList();
    if (parts.length != 6 &&
        parts.length != 7 &&
        parts.length != 13 &&
        parts.length != 14) {
      return false;
    }

    final isRaw = parts.length == 6;
    final offset = isRaw ? 0 : 1;
    final timeMs = int.tryParse(parts[0]);
    final setRpm = isRaw ? null : double.tryParse(parts[1]);
    final actualRpm = double.tryParse(parts[1 + offset]);
    final pwm = int.tryParse(parts[2 + offset]);
    final rawCounts = int.tryParse(parts[3 + offset]);
    final freqHz = double.tryParse(parts[4 + offset]);
    final loadCellRaw = double.tryParse(parts[5 + offset]);
    if (timeMs == null ||
        timeMs < 0 ||
        (!isRaw && (setRpm == null || !setRpm.isFinite)) ||
        actualRpm == null ||
        !actualRpm.isFinite ||
        pwm == null ||
        pwm < 0 ||
        pwm > 255 ||
        rawCounts == null ||
        freqHz == null ||
        !freqHz.isFinite ||
        loadCellRaw == null ||
        !loadCellRaw.isFinite) {
      return false;
    }

    final now = DateTime.now();
    final sample = FirmwareTelemetrySample(
      timeMs: timeMs,
      actualRpm: actualRpm,
      pwm: pwm,
      encoderCounts: rawCounts,
      frequencyHz: freqHz,
      loadCellRaw: loadCellRaw,
      receivedAt: now,
      setRpm: setRpm,
    );
    _publishFirmwareSample(sample);
    if (setRpm == null) {
      _ingestRawSample(sample);
      return true;
    }

    // If the user spins the encoder in Wokwi (or on real hardware), use actualRpm;
    // otherwise when PWM is active in Wokwi without encoder clicks, reflect setRpm.
    final effectiveRpm = actualRpm.abs() > 0.1
        ? actualRpm.abs()
        : (pwm > 0 ? setRpm.abs() : 0.0);

    // Map HX711 reading into Newtons (baseline 68.5 N when scale is tared at 0.0 in Wokwi)
    double forceN;
    if (loadCellRaw.abs() < 0.01) {
      forceN = 68.5;
    } else if (loadCellRaw.abs() > 150.0) {
      forceN = (loadCellRaw.abs() / 42.0).clamp(5.0, 120.0);
    } else {
      forceN = loadCellRaw.abs().clamp(5.0, 120.0);
    }

    final deltaDeg = rawCounts != 0
        ? (rawCounts.abs() / (11.0 * 65.0)) * 360.0
        : (effectiveRpm / 60.0) * 0.2 * 360.0;
    final nextAngle = (_lastAngleDeg + deltaDeg) % 360.0;
    final completedTurn = (_lastAngleDeg + deltaDeg) >= 360.0;
    _lastAngleDeg = nextAngle;

    final nextPeak = math.max(esp32.peakForce, forceN);
    final nextCount = esp32.compressionCount + (completedTurn ? 1 : 0);

    final roundedForce = double.parse(forceN.toStringAsFixed(1));
    final roundedPeak = double.parse(nextPeak.toStringAsFixed(1));
    final roundedAngle = double.parse(nextAngle.toStringAsFixed(1));
    final roundedRpm = double.parse(effectiveRpm.toStringAsFixed(1));
    final direction = actualRpm < -0.1 ? 'CCW' : 'CW';
    final recoilOk = forceN <= 95.0;
    final anomalyFlag = forceN > 95.0;

    esp32Notifier.value = esp32.copyWith(
      instantForce: roundedForce,
      peakForce: roundedPeak,
      positionAngle: roundedAngle,
      motorSpeed: roundedRpm,
      compressionRate: roundedRpm,
      direction: direction,
      compressionCount: nextCount,
      recoilOk: recoilOk,
      anomalyFlag: anomalyFlag,
      isConnected: true,
      deviceStatus: 'Connected',
      timestamp: now,
    );

    bool parsedGpsFix = false;
    double? parsedLat;
    double? parsedLon;
    int? parsedSats;
    double? parsedSpeedKmh;
    double? parsedAltM;
    final parsedGpsUtc = parts.length >= 14 && parts[13].trim().isNotEmpty
        ? parts[13].trim()
        : null;

    // Parse optional NEO-6M GPS columns (columns 7..13)
    if (parts.length >= 13) {
      final hasFix = parts[7].trim() == '1';
      final lat = double.tryParse(parts[8].trim());
      final lon = double.tryParse(parts[9].trim());
      final sats = int.tryParse(parts[10].trim()) ?? 0;
      final speedKmh = double.tryParse(parts[11].trim()) ?? 0.0;
      final altM = double.tryParse(parts[12].trim()) ?? 0.0;

      parsedSats = sats;
      parsedSpeedKmh = speedKmh;
      parsedAltM = altM;

      if (hasFix &&
          lat != null &&
          lon != null &&
          (lat.abs() > 0.0001 || lon.abs() > 0.0001)) {
        parsedGpsFix = true;
        parsedLat = lat;
        parsedLon = lon;

        double heading = location.heading;
        final dLat = lat - _prevHeadingLat;
        final dLon = lon - _prevHeadingLon;
        if (dLat.abs() > 1e-6 || dLon.abs() > 1e-6) {
          heading = (math.atan2(dLon, dLat) * 180.0 / math.pi + 360.0) % 360.0;
          _prevHeadingLat = lat;
          _prevHeadingLon = lon;
        }
        final estHdop = sats > 0
            ? double.parse((0.7 + 6.0 / sats).toStringAsFixed(2))
            : 99.99;

        updateGpsData(
          latitude: lat,
          longitude: lon,
          altitude: altM,
          speed: speedKmh,
          heading: double.parse(heading.toStringAsFixed(1)),
          hdop: estHdop,
          satellites: sats,
          isGpsLocked: true,
          fixType: sats >= 4 ? '3D Fix (NEO-6M)' : '2D Fix (NEO-6M)',
        );
      } else {
        updateGpsData(
          latitude: location.latitude,
          longitude: location.longitude,
          satellites: sats,
          isGpsLocked: false,
          fixType: 'Acquiring ($sats sats)',
        );
      }
    }

    if (_db != null) {
      _pendingSamples.add(
        _PendingSampleRecord(
          recordedAt: now,
          source: telemetrySource,
          firmwareTimeMs: timeMs,
          setRpm: setRpm,
          actualRpm: roundedRpm,
          pwm: pwm,
          rawCounts: rawCounts,
          freqHz: freqHz,
          loadCellRaw: loadCellRaw,
          instantForce: roundedForce,
          peakForce: roundedPeak,
          positionAngle: roundedAngle,
          direction: direction,
          compressionCount: nextCount,
          compressionDepth: esp32.compressionDepth,
          motorTemp: esp32.motorTemp,
          recoilOk: recoilOk,
          anomalyFlag: anomalyFlag,
          gpsFix: parsedGpsFix,
          latitude: parsedLat,
          longitude: parsedLon,
          satellites: parsedSats,
          speedKmh: parsedSpeedKmh,
          altitudeM: parsedAltM,
          gpsUtc: parsedGpsUtc,
        ),
      );
    }

    _recordLiveSampleAndLogs(
      now: now,
      timeMs: timeMs,
      setRpm: setRpm,
      actualRpm: effectiveRpm,
      pwm: pwm,
      rawCounts: rawCounts,
      forceN: forceN,
      peakForceN: nextPeak,
      angleDeg: nextAngle,
      compressionCount: nextCount,
    );

    if (_db != null) {
      _scheduleFlush(
        immediate: _pendingSamples.length >= _sampleFlushBatchSize,
      );
    }

    return true;
  }

  void _pushHistorySample(
    List<_MetricSample> history,
    DateTime now,
    double value,
  ) {
    history.add(_MetricSample(now, value));
    if (history.length > _maxHistorySamples) {
      history.removeAt(0);
    }
  }

  _AiSummaryResult _computeAiSummary({
    required double forceN,
    required double actualRpm,
    required double setRpm,
    required bool isGpsLocked,
    String subtitlePrefix = 'Live',
  }) {
    final isOverForce = forceN > 95.0;
    final isRateOk = actualRpm >= 100.0 && actualRpm <= 120.0;
    final isIdle = actualRpm <= 0.1;

    final String classification;
    final String insight;
    if (isOverForce) {
      classification = 'Elevated Compression Force';
      insight =
          'Peak chest force reached ${forceN.toStringAsFixed(1)} N (above 95.0 N safety limit). Supervisory throttle engaged to protect infant ribcage.';
    } else if (isIdle) {
      classification = 'Actuator Standby / Idle';
      insight =
          'Motor PWM is inactive (0 RPM). Ready to resume pediatric compression protocol (100-120 CPM).';
    } else if (!isRateOk) {
      classification = actualRpm < 100.0
          ? 'Low Compression Rate'
          : 'High Compression Rate';
      insight =
          'Live actuator cadence is ${actualRpm.toStringAsFixed(1)} CPM (AHA pediatric target: 100-120 CPM). Instant force ${forceN.toStringAsFixed(1)} N.';
    } else {
      classification = 'Optimal Compression Dynamics';
      insight =
          'Live compression rate ${actualRpm.toStringAsFixed(1)} CPM matches AHA 2020 pediatric guidelines (100-120 CPM). Instant force ${forceN.toStringAsFixed(1)} N with complete recoil.';
    }

    final fatigueDrift = isIdle
        ? 0.0
        : double.parse(
            (((actualRpm - setRpm).abs() / (setRpm > 0 ? setRpm : 100.0)) * 100.0)
                .clamp(0.0, 25.0)
                .toStringAsFixed(1),
          );
    final recoilResidual =
        isOverForce ? double.parse((forceN - 95.0).toStringAsFixed(1)) : 0.2;
    final healthScore = isOverForce
        ? 82.0
        : (isIdle ? 95.0 : (isRateOk ? 99.2 : 91.5));
    final tidalVolume = isIdle
        ? 0.0
        : double.parse((98.0 * (actualRpm / 108.0).clamp(0.7, 1.2)).toStringAsFixed(0));

    return _AiSummaryResult(
      classification: classification,
      guidelineSubtitle:
          '$subtitlePrefix ${actualRpm.toStringAsFixed(0)} CPM · Force ${forceN.toStringAsFixed(1)} N · ${isGpsLocked ? 'GPS Locked' : 'GPS Acquiring'}',
      insight: insight,
      confidence: isOverForce ? 96.2 : 98.4,
      tidalVolume: tidalVolume,
      recoilResidual: recoilResidual,
      fatigueDrift: fatigueDrift,
      sessionHealthIndex: healthScore,
    );
  }

  void _recordLiveSampleAndLogs({
    required DateTime now,
    required int timeMs,
    required double setRpm,
    required double actualRpm,
    required int pwm,
    required int rawCounts,
    required double forceN,
    required double peakForceN,
    required double angleDeg,
    required int compressionCount,
  }) {
    _pushHistorySample(_instantForceHist, now, forceN);
    _pushHistorySample(_peakForceHist, now, peakForceN);
    _pushHistorySample(_rateHist, now, actualRpm);
    _pushHistorySample(_angleHist, now, angleDeg);
    _pushHistorySample(_countHist, now, compressionCount.toDouble());
    _pushHistorySample(_depthHist, now, esp32.compressionDepth);
    _pushHistorySample(_tempHist, now, esp32.motorTemp);
    _pushHistorySample(
      _directionHist,
      now,
      esp32.direction == 'CW' ? 1.0 : 0.0,
    );

    final loc = location;
    final isOverForce = forceN > 95.0;
    final summary = _computeAiSummary(
      forceN: forceN,
      actualRpm: actualRpm,
      setRpm: setRpm,
      isGpsLocked: loc.isGpsLocked,
    );

    final aiPayload = <String, dynamic>{
      'timestamp': now.toUtc().toIso8601String(),
      'source': telemetrySource,
      'model_version': 'OtoCPR-Edge-v2.1',
      'inference': {
        'classification': summary.classification,
        'confidence': isOverForce ? 0.962 : 0.984,
        'metrics': {
          'instant_force_N': double.parse(forceN.toStringAsFixed(1)),
          'peak_force_N': double.parse(peakForceN.toStringAsFixed(1)),
          'motor_rpm': double.parse(actualRpm.toStringAsFixed(1)),
          'shaft_angle_deg': double.parse(angleDeg.toStringAsFixed(1)),
          'pwm': pwm,
          'recoil_ok': !isOverForce,
        },
        'gps': {
          'locked': loc.isGpsLocked,
          'latitude': loc.latitude,
          'longitude': loc.longitude,
          'satellites': loc.satellites,
        },
        'anomaly_flag': isOverForce,
      },
    };
    const encoder = JsonEncoder.withIndent('  ');
    final aiJson = encoder.convert(aiPayload);

    aiDiagnosticsNotifier.value = AiDiagnosticsData(
      confidence: summary.confidence,
      classification: summary.classification,
      guidelineSubtitle: summary.guidelineSubtitle,
      diagnosticInsight: summary.insight,
      tidalVolume: summary.tidalVolume,
      strokeForce: double.parse(peakForceN.toStringAsFixed(1)),
      recoilResidual: summary.recoilResidual,
      fatigueDrift: summary.fatigueDrift,
      sessionHealthIndex: summary.sessionHealthIndex,
      rawJson: aiJson,
    );

    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final gpsFixChanged =
        _lastLoggedGpsFix != null && _lastLoggedGpsFix != loc.isGpsLocked;
    final shouldLogEsp = _lastEspLogAt == null ||
        gpsFixChanged ||
        (isOverForce && now.difference(_lastEspLogAt!) >= const Duration(seconds: 2)) ||
        now.difference(_lastEspLogAt!) >= const Duration(seconds: 5);

    if (shouldLogEsp) {
      _lastEspLogAt = now;
      _lastLoggedGpsFix = loc.isGpsLocked;
      final seq = (_liveLogSeq ?? 0) + 1;
      _liveLogSeq = seq;

      final espPayload = <String, dynamic>{
        'event': isOverForce
            ? 'OVERFORCE_WARNING'
            : (gpsFixChanged ? 'GPS_FIX_CHANGE' : 'LIVE_TELEMETRY'),
        'timestamp': now.toUtc().toIso8601String(),
        'source': telemetrySource,
        'firmware_ms': timeMs,
        'actuator': {
          'set_rpm': double.parse(setRpm.toStringAsFixed(1)),
          'actual_rpm': double.parse(actualRpm.toStringAsFixed(1)),
          'pwm': pwm,
          'raw_counts': rawCounts,
          'instant_force_n': double.parse(forceN.toStringAsFixed(1)),
          'peak_force_n': double.parse(peakForceN.toStringAsFixed(1)),
          'compression_count': compressionCount,
        },
        'gps': {
          'fix_type': loc.fixType,
          'is_locked': loc.isGpsLocked,
          'latitude': double.parse(loc.latitude.toStringAsFixed(6)),
          'longitude': double.parse(loc.longitude.toStringAsFixed(6)),
          'altitude_m': double.parse(loc.altitude.toStringAsFixed(1)),
          'speed_kmh': double.parse(loc.speed.toStringAsFixed(2)),
          'satellites': loc.satellites,
        },
        'status': isOverForce ? 'DERATE' : 'NORMAL',
      };
      final fullJson = encoder.convert(espPayload);
      final sizeKb = (fullJson.length / 1024.0).toStringAsFixed(1);
      final seqLabel = seq.toString().padLeft(4, '0');

      final espLogItem = TelemetryLogItem(
        name: 'L${seqLabel}_esp32.json',
        time: timeStr,
        size: '$sizeKb KB',
        status: isOverForce ? 'Derate' : 'Normal',
        isDerate: isOverForce,
        category: 'ESP32',
        preview:
            '{\n  "rpm": ${actualRpm.toStringAsFixed(1)},\n  "force_n": ${forceN.toStringAsFixed(1)},\n  "lat": ${loc.latitude.toStringAsFixed(5)},\n  "lon": ${loc.longitude.toStringAsFixed(5)}\n}',
        fullJson: fullJson,
      );
      addLog(espLogItem);
      if (_db != null) {
        _pendingLogs.add(
          _PendingLogRecord(
            item: espLogItem,
            source: telemetrySource,
            createdAt: now,
          ),
        );
      }
    }

    final shouldLogAi = _lastAiLogAt == null ||
        (isOverForce && now.difference(_lastAiLogAt!) >= const Duration(seconds: 4)) ||
        now.difference(_lastAiLogAt!) >= const Duration(seconds: 10);

    if (shouldLogAi) {
      _lastAiLogAt = now;
      final seq = (_liveLogSeq ?? 0) + 1;
      _liveLogSeq = seq;
      final sizeKb = (aiJson.length / 1024.0).toStringAsFixed(1);
      final seqLabel = seq.toString().padLeft(4, '0');

      final aiLogItem = TelemetryLogItem(
        name: 'L${seqLabel}_inference.json',
        time: timeStr,
        size: '$sizeKb KB',
        status: isOverForce ? 'Derate' : 'Normal',
        isDerate: isOverForce,
        category: 'AI',
        preview:
            '{\n  "classification": "${summary.classification}",\n  "rpm": ${actualRpm.toStringAsFixed(1)},\n  "force_n": ${forceN.toStringAsFixed(1)}\n}',
        fullJson: aiJson,
      );
      addLog(aiLogItem);
      if (_db != null) {
        _pendingLogs.add(
          _PendingLogRecord(
            item: aiLogItem,
            source: telemetrySource,
            createdAt: now,
          ),
        );
      }
    }
  }

  // =========================================================================
  // DRIFT LOCAL SQLITE PERSISTENCE (BATCHED WRITES & RESTORE ON STARTUP)
  // =========================================================================

  void _scheduleFlush({bool immediate = false}) {
    if (_db == null) return;
    if (immediate) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _writeChain = _writeChain.then((_) => _performFlush());
      return;
    }
    _flushTimer ??= Timer(_flushDebounce, () {
      _flushTimer = null;
      _scheduleFlush(immediate: true);
    });
  }

  /// Flushes any queued Wokwi/BLE telemetry samples and logs to Drift immediately.
  Future<void> flushPendingWrites() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _writeChain = _writeChain.then((_) => _performFlush());
    return _writeChain;
  }

  Future<void> _performFlush() async {
    final db = _db;
    if (db == null) return;
    if (_pendingSamples.isEmpty && _pendingLogs.isEmpty) return;

    final samplesToWrite = List<_PendingSampleRecord>.from(_pendingSamples);
    final logsToWrite = List<_PendingLogRecord>.from(_pendingLogs);
    _pendingSamples.clear();
    _pendingLogs.clear();

    try {
      if (_activeSessionId == null) {
        final firstSource = samplesToWrite.isNotEmpty
            ? samplesToWrite.first.source
            : logsToWrite.first.source;
        final startedAt = samplesToWrite.isNotEmpty
            ? samplesToWrite.first.recordedAt
            : logsToWrite.first.createdAt;
        _activeSessionId = await db.createSession(
          source: firstSource,
          deviceId: _activeDeviceId ?? wokwiDeviceId,
          startedAt: startedAt,
        );
        _activeSessionSampleCount = 0;
        _activeSessionMaxPeakForce = 0.0;
        _activeSessionTotalCompressions = 0;
      }

      final sessionId = _activeSessionId!;

      if (samplesToWrite.isNotEmpty) {
        final companions = samplesToWrite
            .map(
              (s) => TelemetrySamplesCompanion.insert(
                sessionId: Value(sessionId),
                recordedAt: Value(s.recordedAt),
                source: s.source,
                firmwareTimeMs: s.firmwareTimeMs,
                setRpm: Value(s.setRpm),
                actualRpm: s.actualRpm,
                pwm: s.pwm,
                rawCounts: s.rawCounts,
                freqHz: s.freqHz,
                loadCellRaw: s.loadCellRaw,
                instantForce: Value(s.instantForce),
                peakForce: Value(s.peakForce),
                positionAngle: Value(s.positionAngle),
                direction: Value(s.direction),
                compressionCount: Value(s.compressionCount),
                compressionDepth: Value(s.compressionDepth),
                motorTemp: Value(s.motorTemp),
                recoilOk: Value(s.recoilOk),
                anomalyFlag: Value(s.anomalyFlag),
                gpsFix: Value(s.gpsFix),
                latitude: Value(s.latitude),
                longitude: Value(s.longitude),
                satellites: Value(s.satellites),
                speedKmh: Value(s.speedKmh),
                altitudeM: Value(s.altitudeM),
                gpsUtc: Value(s.gpsUtc),
              ),
            )
            .toList();
        await db.insertSamplesBatch(companions);

        _activeSessionSampleCount += samplesToWrite.length;
        for (final s in samplesToWrite) {
          _activeSessionMaxPeakForce = math.max(
            s.peakForce ?? 0,
            _activeSessionMaxPeakForce,
          );
          _activeSessionTotalCompressions = math.max(
            s.compressionCount ?? 0,
            _activeSessionTotalCompressions,
          );
        }
      }

      if (logsToWrite.isNotEmpty) {
        final logCompanions = logsToWrite
            .map(
              (l) => TelemetryLogsCompanion.insert(
                sessionId: Value(sessionId),
                name: l.item.name,
                timeLabel: l.item.time,
                sizeLabel: l.item.size,
                status: l.item.status,
                isDerate: l.item.isDerate,
                category: l.item.category,
                source: l.source,
                preview: l.item.preview,
                fullJson: l.item.fullJson,
                createdAt: Value(l.createdAt),
              ),
            )
            .toList();
        await db.insertLogsBatch(logCompanions);
      }

      await db.updateSessionStats(
        sessionId,
        sampleCount: _activeSessionSampleCount,
        maxPeakForce: _activeSessionMaxPeakForce,
        totalCompressions: _activeSessionTotalCompressions,
      );

      await _refreshPersistedCounts();
    } catch (e, st) {
      debugPrint('Drift persistence flush error: $e\n$st');
    }
  }

  Future<void> _finalizeActiveSession() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _writeChain = _writeChain.then((_) => _finishSession());
    return _writeChain;
  }

  Future<void> _finishSession() async {
    await _performFlush();
    final db = _db;
    final sessionId = _activeSessionId;
    if (db != null && sessionId != null) {
      try {
        await db.updateSessionStats(
          sessionId,
          sampleCount: _activeSessionSampleCount,
          maxPeakForce: _activeSessionMaxPeakForce,
          totalCompressions: _activeSessionTotalCompressions,
          endedAt: DateTime.now(),
        );
        _activeSessionId = null;
        _activeSessionSampleCount = 0;
        _activeSessionMaxPeakForce = 0.0;
        _activeSessionTotalCompressions = 0;
        await _refreshPersistedCounts();
      } catch (e, st) {
        debugPrint('Drift finalize session error: $e\n$st');
      }
    }
  }

  Future<void> _refreshPersistedCounts() async {
    final db = _db;
    if (db == null) {
      persistedSampleCountNotifier.value = 0;
      persistedLogCountNotifier.value = 0;
      persistedSessionCountNotifier.value = 0;
      return;
    }
    persistedSampleCountNotifier.value = await db.countSamples();
    persistedLogCountNotifier.value = await db.countLogs();
    persistedSessionCountNotifier.value = await db.countSessions();
  }

  /// Attaches an [AppDatabase] instance and optionally restores saved data.
  Future<void> attachDatabase(
    AppDatabase db, {
    bool loadExisting = true,
  }) async {
    if (identical(_db, db)) return;
    if (_db != null) {
      await _finalizeActiveSession();
    }
    _db = db;
    if (loadExisting) {
      await loadPersistedData();
    } else {
      await _refreshPersistedCounts();
    }
  }

  /// Restores persisted telemetry history, last sensor snapshot, GPS fix, and logs from Drift.
  Future<void> loadPersistedData() async {
    final db = _db;
    if (db == null) return;

    final savedSamples = await db.getRecentSamples(limit: _maxHistorySamples);
    final samples = savedSamples
        .where((sample) => sample.setRpm != null)
        .toList();
    if (savedSamples.isNotEmpty && !isExternalStreamActive) {
      final latest = savedSamples.last;
      firmwareSampleNotifier.value = FirmwareTelemetrySample(
        timeMs: latest.firmwareTimeMs,
        actualRpm: latest.actualRpm,
        pwm: latest.pwm,
        encoderCounts: latest.rawCounts,
        frequencyHz: latest.freqHz,
        loadCellRaw: latest.loadCellRaw,
        setRpm: latest.setRpm,
        receivedAt: latest.recordedAt,
      );
    }
    final dbLogs = await db.getRecentLogs(limit: _maxLogEntries);
    await _refreshPersistedCounts();

    if (samples.isNotEmpty) {
      _instantForceHist.clear();
      _peakForceHist.clear();
      _rateHist.clear();
      _angleHist.clear();
      _countHist.clear();
      _depthHist.clear();
      _tempHist.clear();
      _directionHist.clear();

      for (final s in samples) {
        _instantForceHist.add(_MetricSample(s.recordedAt, s.instantForce!));
        _peakForceHist.add(_MetricSample(s.recordedAt, s.peakForce!));
        _rateHist.add(_MetricSample(s.recordedAt, s.actualRpm));
        _angleHist.add(_MetricSample(s.recordedAt, s.positionAngle!));
        _countHist.add(
          _MetricSample(s.recordedAt, s.compressionCount!.toDouble()),
        );
        _depthHist.add(_MetricSample(s.recordedAt, s.compressionDepth!));
        _tempHist.add(_MetricSample(s.recordedAt, s.motorTemp!));
        _directionHist.add(
          _MetricSample(s.recordedAt, s.direction == 'CW' ? 1.0 : 0.0),
        );
      }

      final latest = samples.last;
      _lastAngleDeg = latest.positionAngle!;
      esp32Notifier.value = esp32.copyWith(
        instantForce: latest.instantForce,
        peakForce: latest.peakForce,
        positionAngle: latest.positionAngle,
        motorSpeed: latest.actualRpm,
        compressionRate: latest.actualRpm,
        direction: latest.direction,
        compressionCount: latest.compressionCount,
        compressionDepth: latest.compressionDepth,
        motorTemp: latest.motorTemp,
        recoilOk: latest.recoilOk,
        anomalyFlag: latest.anomalyFlag,
        timestamp: latest.recordedAt,
      );

      TelemetrySample? gpsSample;
      for (int i = samples.length - 1; i >= 0; i--) {
        final s = samples[i];
        if (s.latitude != null && s.longitude != null) {
          gpsSample = s;
          break;
        }
      }
      if (gpsSample != null) {
        final sats = gpsSample.satellites ?? location.satellites;
        final estHdop = sats > 0
            ? double.parse((0.7 + 6.0 / sats).toStringAsFixed(2))
            : 99.99;
        _prevHeadingLat = gpsSample.latitude!;
        _prevHeadingLon = gpsSample.longitude!;
        locationNotifier.value = location.copyWith(
          latitude: gpsSample.latitude,
          longitude: gpsSample.longitude,
          altitude: gpsSample.altitudeM ?? location.altitude,
          speed: gpsSample.speedKmh ?? location.speed,
          hdop: estHdop,
          satellites: sats,
          isGpsLocked: gpsSample.gpsFix,
          fixType: gpsSample.gpsFix
              ? (sats >= 4 ? '3D Fix (NEO-6M)' : '2D Fix (NEO-6M)')
              : 'Acquiring ($sats sats)',
          lastFixTime: gpsSample.recordedAt,
        );
      }
    }

    if (dbLogs.isNotEmpty) {
      logsNotifier.value = dbLogs
          .map(
            (row) => TelemetryLogItem(
              name: row.name,
              time: row.timeLabel,
              size: row.sizeLabel,
              status: row.status,
              isDerate: row.isDerate,
              category: row.category,
              preview: row.preview,
              fullJson: row.fullJson,
            ),
          )
          .toList();

      int maxSeq = dbLogs.length;
      final seqRegex = RegExp(r'^L(\d+)_');
      for (final row in dbLogs) {
        final match = seqRegex.firstMatch(row.name);
        if (match != null) {
          final parsedSeq = int.tryParse(match.group(1)!);
          if (parsedSeq != null && parsedSeq > maxSeq) {
            maxSeq = parsedSeq;
          }
        }
      }
      _liveLogSeq = maxSeq;
    }

    _restoreAiDiagnostics(dbLogs, samples);
  }

  void _restoreAiDiagnostics(
    List<TelemetryLog> dbLogs,
    List<TelemetrySample> samples,
  ) {
    if (samples.isNotEmpty) {
      final s = samples.last;
      final isGpsLocked = s.gpsFix;
      final summary = _computeAiSummary(
        forceN: s.instantForce!,
        actualRpm: s.actualRpm,
        setRpm: s.setRpm!,
        isGpsLocked: isGpsLocked,
        subtitlePrefix: 'Saved',
      );
      final payload = <String, dynamic>{
        'timestamp': s.recordedAt.toUtc().toIso8601String(),
        'source': s.source,
        'model_version': 'OtoCPR-Edge-v2.1',
        'inference': {
          'classification': summary.classification,
          'confidence': s.anomalyFlag! ? 0.962 : 0.984,
          'metrics': {
            'instant_force_N': s.instantForce!,
            'peak_force_N': s.peakForce!,
            'motor_rpm': s.actualRpm,
            'shaft_angle_deg': s.positionAngle,
            'pwm': s.pwm,
            'recoil_ok': s.recoilOk,
          },
          'gps': {
            'locked': isGpsLocked,
            'latitude': s.latitude ?? location.latitude,
            'longitude': s.longitude ?? location.longitude,
            'satellites': s.satellites ?? location.satellites,
          },
          'anomaly_flag': s.anomalyFlag!,
        },
      };
      aiDiagnosticsNotifier.value = AiDiagnosticsData(
        confidence: summary.confidence,
        classification: summary.classification,
        guidelineSubtitle: summary.guidelineSubtitle,
        diagnosticInsight: summary.insight,
        tidalVolume: summary.tidalVolume,
        strokeForce: double.parse(s.peakForce!.toStringAsFixed(1)),
        recoilResidual: summary.recoilResidual,
        fatigueDrift: summary.fatigueDrift,
        sessionHealthIndex: summary.sessionHealthIndex,
        rawJson: const JsonEncoder.withIndent('  ').convert(payload),
      );
      return;
    }

    TelemetryLog? latestAiLog;
    for (final row in dbLogs) {
      if (row.category == 'AI') {
        latestAiLog = row;
        break;
      }
    }
    if (latestAiLog == null) return;

    double forceN = esp32.instantForce;
    double peakForceN = esp32.peakForce;
    double actualRpm = esp32.motorSpeed;
    bool isGpsLocked = location.isGpsLocked;
    String? decodedClassification;
    double? decodedConfidence;

    try {
      final decoded = jsonDecode(latestAiLog.fullJson);
      if (decoded is Map<String, dynamic>) {
        final inference = decoded['inference'];
        if (inference is Map<String, dynamic>) {
          final cls = inference['classification'];
          if (cls is String && cls.isNotEmpty) {
            decodedClassification = cls;
          }
          final conf = inference['confidence'];
          if (conf is num) {
            decodedConfidence = conf <= 1.0
                ? double.parse((conf * 100.0).toStringAsFixed(1))
                : conf.toDouble();
          }
          final metrics = inference['metrics'];
          if (metrics is Map<String, dynamic>) {
            forceN = (metrics['instant_force_N'] as num?)?.toDouble() ?? forceN;
            peakForceN =
                (metrics['peak_force_N'] as num?)?.toDouble() ?? peakForceN;
            actualRpm = (metrics['motor_rpm'] as num?)?.toDouble() ?? actualRpm;
          }
          final gps = inference['gps'];
          if (gps is Map<String, dynamic>) {
            isGpsLocked = (gps['locked'] as bool?) ?? isGpsLocked;
          }
        }
      }
    } catch (_) {
      // Fall back to default AI summary values if stored JSON cannot be parsed.
    }

    final summary = _computeAiSummary(
      forceN: forceN,
      actualRpm: actualRpm,
      setRpm: 100.0,
      isGpsLocked: isGpsLocked,
      subtitlePrefix: 'Saved',
    );

    aiDiagnosticsNotifier.value = AiDiagnosticsData(
      confidence: decodedConfidence ?? summary.confidence,
      classification: decodedClassification ?? summary.classification,
      guidelineSubtitle: summary.guidelineSubtitle,
      diagnosticInsight: summary.insight,
      tidalVolume: summary.tidalVolume,
      strokeForce: double.parse(peakForceN.toStringAsFixed(1)),
      recoilResidual: summary.recoilResidual,
      fatigueDrift: summary.fatigueDrift,
      sessionHealthIndex: summary.sessionHealthIndex,
      rawJson: latestAiLog.fullJson,
    );
  }

  /// Clears all persisted samples, logs, and sessions from Drift and resets history.
  Future<void> clearPersistedData() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingSamples.clear();
    _pendingLogs.clear();
    await _writeChain;
    _pendingSamples.clear();
    _pendingLogs.clear();
    _activeSessionId = null;
    _activeSessionSampleCount = 0;
    _activeSessionMaxPeakForce = 0.0;
    _activeSessionTotalCompressions = 0;

    final db = _db;
    if (db != null) {
      await db.clearAllTelemetryData();
    }

    _instantForceHistory?.clear();
    _peakForceHistory?.clear();
    _rateHistory?.clear();
    _angleHistory?.clear();
    _countHistory?.clear();
    _depthHistory?.clear();
    _tempHistory?.clear();
    _directionHistory?.clear();
    logsNotifier.value = [];
    firmwareSampleNotifier.value = null;
    _liveLogSeq = 0;
    _lastEspLogAt = null;
    _lastAiLogAt = null;
    _lastLoggedGpsFix = null;
    persistedSampleCountNotifier.value = 0;
    persistedLogCountNotifier.value = 0;
    persistedSessionCountNotifier.value = 0;
  }

  /// Detaches the attached [AppDatabase] (optionally flushing pending writes first).
  Future<void> detachDatabase({bool flush = true}) async {
    if (flush) {
      await _finalizeActiveSession();
    } else {
      _flushTimer?.cancel();
      _flushTimer = null;
      _pendingSamples.clear();
      _pendingLogs.clear();
      await _writeChain;
    }
    _activeSessionId = null;
    _activeSessionSampleCount = 0;
    _activeSessionMaxPeakForce = 0.0;
    _activeSessionTotalCompressions = 0;
    _db = null;
  }

  /// Resets in-memory repository state and detaches any test database.
  @visibleForTesting
  Future<void> resetForTesting() async {
    motorControls.disconnect();
    stopDiscoveryScan();
    _streamTimer?.cancel();
    _activeDeviceId = null;
    await _wokwiClient.disconnect();
    await _bleLineSub?.cancel();
    _bleLineSub = null;
    await detachDatabase(flush: false);

    _instantForceHistory?.clear();
    _peakForceHistory?.clear();
    _rateHistory?.clear();
    _angleHistory?.clear();
    _countHistory?.clear();
    _depthHistory?.clear();
    _tempHistory?.clear();
    _directionHistory?.clear();

    _lastAngleDeg = 142.5;
    _prevHeadingLat = -6.2088;
    _prevHeadingLon = 106.8456;
    _lastEspLogAt = null;
    _lastAiLogAt = null;
    _lastLoggedGpsFix = null;
    _liveLogSeq = null;

    esp32Notifier.value = Esp32Telemetry.initial();
    locationNotifier.value = const DeviceLocationData();
    aiDiagnosticsNotifier.value = AiDiagnosticsData.initial();
    logsNotifier.value = [];
    firmwareSampleNotifier.value = null;
    connectionStatusNotifier.value = Esp32ConnectionStatus.disconnected;
    connectionFeedbackNotifier.value = 'No device connected.';
    telemetrySourceNotifier.value = 'Disconnected';
    persistedSampleCountNotifier.value = 0;
    persistedLogCountNotifier.value = 0;
    persistedSessionCountNotifier.value = 0;
  }

  Future<void> disposeStreams() async {
    await disconnectEsp32();
    await _wokwiLineSub?.cancel();
    await _wokwiStateSub?.cancel();
  }

  List<double> _windowValues(
    List<_MetricSample> live,
    int timeframeIndex,
    List<double> fallback,
  ) {
    if (live.isEmpty) return fallback;
    final Duration? maxAge;
    switch (timeframeIndex) {
      case 0:
        maxAge = const Duration(minutes: 1);
        break;
      case 1:
        maxAge = const Duration(minutes: 5);
        break;
      case 2:
        maxAge = const Duration(minutes: 15);
        break;
      case 3:
      default:
        maxAge = null;
        break;
    }
    if (maxAge == null) {
      return live.map((s) => s.value).toList();
    }
    final anchor = isExternalStreamActive ? DateTime.now() : live.last.time;
    final cutoff = anchor.subtract(maxAge);
    final filtered = live
        .where((s) => !s.time.isBefore(cutoff))
        .map((s) => s.value)
        .toList();
    return filtered.isNotEmpty ? filtered : [live.last.value];
  }

  List<double> _downsampleChartPoints(List<double> values) {
    if (values.length <= _maxChartPoints) {
      return List<double>.from(values);
    }
    final sampled = <double>[];
    final step = (values.length - 1) / (_maxChartPoints - 1);
    for (int i = 0; i < _maxChartPoints; i++) {
      sampled.add(values[(i * step).round()]);
    }
    return sampled;
  }

  String _meanOf(List<double> values, {int decimals = 1}) {
    if (values.isEmpty) return '0';
    final avg = values.reduce((a, b) => a + b) / values.length;
    return avg.toStringAsFixed(decimals);
  }

  String _rangeEfficiency(
    List<double> values, {
    double? min,
    double? max,
  }) {
    if (values.isEmpty) return '0%';
    final inRange = values.where((v) {
      final okMin = min == null || v >= min;
      final okMax = max == null || v <= max;
      return okMin && okMax;
    }).length;
    final pct = ((inRange / values.length) * 100.0).round();
    return '$pct%';
  }

  /// Provides dynamic historical metric series and statistics for any requested metric
  MetricHistorySeries getMetricHistory(String title, {int timeframeIndex = 0}) {
    final cleanTitle = title.trim().toLowerCase();

    if (cleanTitle.contains('instant') || cleanTitle.contains('instantaneous')) {
      final val = esp32.instantForce;
      final window = _windowValues(
        _instantForceHist,
        timeframeIndex,
        [50, 56, 62, 68, 72, 65, 63, 67, 70, val, 66, val],
      );
      return MetricHistorySeries(
        title: 'Instantaneous Force',
        unit: 'N',
        currentValue: val.toStringAsFixed(1),
        targetRange: '50 - 80',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 50.0, max: 80.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Real-time normal force vector reported by the piezoelectric load cell on the robotic actuator plunger.',
      );
    } else if (cleanTitle.contains('peak')) {
      final val = esp32.peakForce;
      final window = _windowValues(
        _peakForceHist,
        timeframeIndex,
        [82, 88, 92, 94, 96, 93, 94.2, 95, val, 93, val],
      );
      return MetricHistorySeries(
        title: 'Peak Force',
        unit: 'N',
        currentValue: val.toStringAsFixed(1),
        targetRange: '85 - 100',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 85.0, max: 100.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Maximum compressive peak force reached at the bottom of the stroke trajectory before the release phase.',
      );
    } else if (cleanTitle.contains('depth')) {
      final val = esp32.compressionDepth;
      final window = _windowValues(
        _depthHist,
        timeframeIndex,
        [3.8, 4.1, 4.3, 4.6, 4.8, 4.7, 4.5, 4.6, 4.8, val, 4.7, val],
      );
      return MetricHistorySeries(
        title: 'Compression Depth',
        unit: 'CM',
        currentValue: val.toStringAsFixed(1),
        targetRange: '4.0 - 5.0',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 4.0, max: 5.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Physical displacement depth of the mechanical actuator stroke calibrated for pediatric resuscitation.',
      );
    } else if (cleanTitle.contains('rate') || cleanTitle.contains('cpm')) {
      final val = esp32.compressionRate;
      final window = _windowValues(
        _rateHist,
        timeframeIndex,
        [96, 102, 106, 108, 108, 107, 109, 108, val, 108, val],
      );
      return MetricHistorySeries(
        title: 'Compression Rate',
        unit: 'CPM',
        currentValue: val.toStringAsFixed(0),
        targetRange: '100 - 120',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 100.0, max: 120.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Stroke cadence delivered by the BLDC motor drive shaft, synced to AHA 2020 pediatric guidelines (100-120 CPM).',
      );
    } else if (cleanTitle.contains('speed') || cleanTitle.contains('rpm')) {
      final val = esp32.motorSpeed;
      final window = _windowValues(
        _rateHist,
        timeframeIndex,
        [96, 102, 106, 108, 108, 107, 109, 108, val, 108, val],
      );
      return MetricHistorySeries(
        title: 'Motor Speed',
        unit: 'RPM',
        currentValue: val.toStringAsFixed(0),
        targetRange: '100 - 120',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 100.0, max: 120.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Rotational velocity of the BLDC motor drive shaft, synced through the closed-loop PID servo controller.',
      );
    } else if (cleanTitle.contains('angle') || cleanTitle.contains('position')) {
      final val = esp32.positionAngle;
      final window = _windowValues(
        _angleHist,
        timeframeIndex,
        [30, 60, 90, 120, 142.5, 180, 240, 300, 340, val],
      );
      return MetricHistorySeries(
        title: 'Position Angle',
        unit: '°',
        currentValue: val.toStringAsFixed(1),
        targetRange: '0 - 360',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, min: 0.0, max: 360.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Absolute optical encoder angle tracking the cam mechanism position across each compression cycle.',
      );
    } else if (cleanTitle.contains('direction')) {
      final window = _windowValues(
        _directionHist,
        timeframeIndex,
        [1, 1, 1, 1, 1, 1],
      );
      final cwCount = window.where((v) => v >= 0.5).length;
      final dominantDir = cwCount >= (window.length / 2) ? 'CW' : 'CCW';
      return MetricHistorySeries(
        title: 'Motor Direction',
        unit: '',
        currentValue: esp32.direction,
        targetRange: 'CW',
        meanValue: dominantDir,
        efficiency: _rangeEfficiency(window, min: 0.5, max: 1.5),
        chartPoints: _downsampleChartPoints(window),
        description: 'Rotation direction of the BLDC actuator shaft (Clockwise / Counter-Clockwise).',
      );
    } else if (cleanTitle.contains('count')) {
      final window = _windowValues(
        _countHist,
        timeframeIndex,
        [100, 250, 400, 550, 700, esp32.compressionCount.toDouble()],
      );
      return MetricHistorySeries(
        title: 'Compression Count',
        unit: 'CYC',
        currentValue: '${esp32.compressionCount}',
        targetRange: '> 0',
        meanValue: _meanOf(window, decimals: 0),
        efficiency: _rangeEfficiency(window, min: 1.0),
        chartPoints: _downsampleChartPoints(window),
        description: 'Total cumulative CPR compression cycles completed by the robot in the active protocol.',
      );
    } else if (cleanTitle.contains('temp')) {
      final val = esp32.motorTemp;
      final window = _windowValues(
        _tempHist,
        timeframeIndex,
        [32, 35, 38, 40, 42, val],
      );
      return MetricHistorySeries(
        title: 'Motor Temperature',
        unit: '°C',
        currentValue: val.toStringAsFixed(1),
        targetRange: '< 55.0',
        meanValue: _meanOf(window),
        efficiency: _rangeEfficiency(window, max: 54.99),
        chartPoints: _downsampleChartPoints(window),
        description: 'Thermal probe reading at the BLDC motor stator core. Monitored for automated derate protection.',
      );
    } else {
      return MetricHistorySeries(
        title: title,
        unit: '',
        currentValue: '98',
        targetRange: '80 - 110',
        meanValue: '94.2',
        efficiency: '96%',
        chartPoints: [45, 60, 75, 90, 98, 88, 70, 95, 105, 98, 85, 92, 100, 96, 98],
        description: 'Detailed telemetry metric telemetry stream for $title.',
      );
    }
  }
}

class _MetricSample {
  final DateTime time;
  final double value;
  const _MetricSample(this.time, this.value);
}

class _PendingSampleRecord {
  final DateTime recordedAt;
  final String source;
  final int firmwareTimeMs;
  final double? setRpm;
  final double actualRpm;
  final int pwm;
  final int rawCounts;
  final double freqHz;
  final double loadCellRaw;
  final double? instantForce;
  final double? peakForce;
  final double? positionAngle;
  final String? direction;
  final int? compressionCount;
  final double? compressionDepth;
  final double? motorTemp;
  final bool? recoilOk;
  final bool? anomalyFlag;
  final bool gpsFix;
  final double? latitude;
  final double? longitude;
  final int? satellites;
  final double? speedKmh;
  final double? altitudeM;
  final String? gpsUtc;

  const _PendingSampleRecord({
    required this.recordedAt,
    required this.source,
    required this.firmwareTimeMs,
    this.setRpm,
    required this.actualRpm,
    required this.pwm,
    required this.rawCounts,
    required this.freqHz,
    required this.loadCellRaw,
    this.instantForce,
    this.peakForce,
    this.positionAngle,
    this.direction,
    this.compressionCount,
    this.compressionDepth,
    this.motorTemp,
    this.recoilOk,
    this.anomalyFlag,
    this.gpsFix = false,
    this.latitude,
    this.longitude,
    this.satellites,
    this.speedKmh,
    this.altitudeM,
    this.gpsUtc,
  });
}

class _PendingLogRecord {
  final TelemetryLogItem item;
  final String source;
  final DateTime createdAt;

  const _PendingLogRecord({
    required this.item,
    required this.source,
    required this.createdAt,
  });
}

class _AiSummaryResult {
  final String classification;
  final String guidelineSubtitle;
  final String insight;
  final double confidence;
  final double tidalVolume;
  final double recoilResidual;
  final double fatigueDrift;
  final double sessionHealthIndex;

  const _AiSummaryResult({
    required this.classification,
    required this.guidelineSubtitle,
    required this.insight,
    required this.confidence,
    required this.tidalVolume,
    required this.recoilResidual,
    required this.fatigueDrift,
    required this.sessionHealthIndex,
  });
}
