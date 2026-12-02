import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../models/telemetry_models.dart';
import 'motor_controls.dart';

class OtoCprBle {
  static const deviceName = 'OtoCPR_Kelompok20_DesproMantap';
  static const serviceUuid = '4FAFC201-1FB5-459E-8FCC-C5C9C331914B';
  static const txUuid = 'BEB5483E-36E1-4688-B7F5-EA07361B26A8';
  static const motorUuid = 'BEB5483E-36E1-4688-B7F5-EA07361B26A9';
  static const pairingCode = '006767';
  static const _permissions = MethodChannel('otocpr/bluetooth');

  final _service = Uuid.parse(serviceUuid);
  final _tx = Uuid.parse(txUuid);
  final _motorUuid = Uuid.parse(motorUuid);
  Characteristic? _motor;
  late final _ble = FlutterReactiveBle();

  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> prepareScan() async {
    if (!isSupported) {
      throw const BleTelemetryException(
        'Bluetooth telemetry is available on Android.',
      );
    }
    if (await _permissions.invokeMethod<bool>('requestPermissions') != true) {
      throw const BleTelemetryException(
        'Allow Bluetooth scan and connection permissions in Android Settings.',
      );
    }
    final status = await _ble.statusStream
        .firstWhere((status) => status != BleStatus.unknown)
        .timeout(const Duration(seconds: 5));
    if (status == BleStatus.ready) return;
    throw BleTelemetryException(switch (status) {
      BleStatus.poweredOff => 'Turn on Bluetooth and scan again.',
      BleStatus.locationServicesDisabled =>
        'Turn on Location to scan on this Android version.',
      BleStatus.unauthorized =>
        'Allow Bluetooth permissions in Android Settings.',
      _ => 'Bluetooth LE is unavailable on this device.',
    });
  }

  Stream<BleDeviceModel> scan() => _ble
      .scanForDevices(withServices: [_service], scanMode: ScanMode.lowLatency)
      .where((device) => device.connectable != Connectable.unavailable)
      .map(
        (device) => BleDeviceModel(
          id: device.id,
          name: deviceName,
          rssi: device.rssi,
          serviceUuid: serviceUuid,
        ),
      );

  Future<void> writeMotor(MotorCommand command) async {
    final motor = _motor;
    if (motor == null) {
      throw const BleTelemetryException('Motor control is unavailable.');
    }
    await motor.write([command.value], withResponse: true);
  }

  Stream<List<int>> connect(
    String deviceId, {
    required VoidCallback onMotorAvailable,
  }) => Stream.multi((output) {
    StreamSubscription<ConnectionStateUpdate>? connection;
    StreamSubscription<List<int>>? notifications;
    var closed = false;
    var subscribing = false;

    void fail(Object error, [StackTrace? stack]) {
      if (closed) return;
      output.addError(error, stack);
      output.close();
    }

    output.onCancel = () async {
      closed = true;
      _motor = null;
      await notifications?.cancel();
      await connection?.cancel();
    };

    connection = _ble
        .connectToDevice(
          id: deviceId,
          servicesWithCharacteristicsToDiscover: {
            _service: [_tx],
          },
        )
        .listen((event) async {
          if (closed) return;
          if (event.connectionState == DeviceConnectionState.disconnected) {
            fail(
              const BleTelemetryException(
                'Bluetooth disconnected. Scan to reconnect.',
              ),
            );
            return;
          }
          if (event.connectionState != DeviceConnectionState.connected ||
              subscribing) {
            return;
          }
          subscribing = true;

          final endpoint = QualifiedCharacteristic(
            deviceId: deviceId,
            serviceId: _service,
            characteristicId: _tx,
          );
          try {
            // The protected read participates in Android's GATT bonding flow.
            await _ble.readCharacteristic(endpoint);
            final services = await _ble.getDiscoveredServices(deviceId);
            if (closed) return;
            for (final service in services.where(
              (service) => service.id == _service,
            )) {
              for (final characteristic in service.characteristics) {
                if (characteristic.id == _motorUuid &&
                    characteristic.isWritableWithResponse) {
                  _motor = characteristic;
                  onMotorAvailable();
                  break;
                }
              }
            }
            notifications = _ble
                .subscribeToCharacteristic(endpoint)
                .listen(
                  output.add,
                  onError: (Object error, StackTrace stack) =>
                      fail(error, stack),
                  onDone: () => fail(
                    const BleTelemetryException('Bluetooth telemetry ended.'),
                  ),
                );
          } catch (error, stack) {
            fail(error, stack);
          }
        }, onError: (Object error, StackTrace stack) => fail(error, stack));
  });
}

class BleTelemetryException implements Exception {
  final String message;
  const BleTelemetryException(this.message);
  @override
  String toString() => message;
}
