import 'dart:async';

import 'package:flutter/material.dart';

import '../models/telemetry_models.dart';
import '../services/motor_controls.dart';
import '../services/otocpr_ble.dart';
import '../services/telemetry_repository.dart';
import '../theme/app_theme.dart';
import 'glass_container.dart';

class TelemetryConnectionCard extends StatelessWidget {
  const TelemetryConnectionCard({super.key, this.showMotorControls = false});

  final bool showMotorControls;

  Future<void> _showDevices(
    BuildContext context,
    TelemetryRepository repo,
  ) async {
    unawaited(repo.startDiscoveryScan());
    final device = await showDialog<BleDeviceModel>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: Listenable.merge([
          repo.discoveredDevicesNotifier,
          repo.isScanningDiscoveryNotifier,
          repo.connectionFeedbackNotifier,
        ]),
        builder: (context, _) {
          final devices = repo.discoveredDevicesNotifier.value;
          final scanning = repo.isScanningDiscoveryNotifier.value;
          return AlertDialog(
            title: const Text('Connect OtoCPR'),
            content: SizedBox(
              width: 360,
              height: 230,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(repo.connectionFeedbackNotifier.value),
                  if (scanning) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                  if (devices.isNotEmpty)
                    Expanded(
                      child: ListView(
                        children: [
                          for (final device in devices)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.bluetooth_rounded),
                              title: Text(device.name),
                              subtitle: Text(device.id),
                              onTap: () => Navigator.pop(context, device),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
              if (!scanning)
                TextButton(
                  onPressed: repo.startDiscoveryScan,
                  child: const Text('Scan again'),
                ),
            ],
          );
        },
      ),
    );
    repo.stopDiscoveryScan();
    if (device != null) await repo.pairAndConnect(device);
  }

  @override
  Widget build(BuildContext context) {
    final repo = TelemetryRepository.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        repo.connectionStatusNotifier,
        repo.connectionFeedbackNotifier,
        repo.telemetrySourceNotifier,
        repo.motorControls,
      ]),
      builder: (context, _) {
        final status = repo.connectionStatus;
        final canConnect = status == Esp32ConnectionStatus.disconnected;
        final motor = repo.motorControls;
        final showMotor = showMotorControls && !repo.isWokwiConnected;
        final motorStatus = switch (motor.pending) {
          MotorCommand.start => 'Starting motor…',
          MotorCommand.stop => 'Stopping motor…',
          null => switch (motor.running) {
            true => 'Motor output on',
            false => 'Motor output off',
            null => 'Waiting for motor status…',
          },
        };
        return GlassContainer(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    repo.isWokwiConnected
                        ? Icons.cable_rounded
                        : Icons.bluetooth_rounded,
                    color: repo.isConnected ? AppColors.cyan : AppColors.gray,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      showMotor
                          ? 'OtoCPR Unit 1'
                          : canConnect
                          ? OtoCprBle.deviceName
                          : repo.telemetrySource,
                      style: AppTypography.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                showMotor && repo.isConnected
                    ? motor.available
                          ? motorStatus
                          : 'Update the ESP32 firmware to enable motor control.'
                    : repo.connectionFeedbackNotifier.value,
                style: AppTypography.sans(fontSize: 13, color: AppColors.gray),
              ),
              if (!repo.canUseBluetooth && canConnect) ...[
                const SizedBox(height: 4),
                const Text('Use the Android app for Bluetooth telemetry.'),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (canConnect && repo.canUseBluetooth)
                    FilledButton.icon(
                      onPressed: () => _showDevices(context, repo),
                      icon: const Icon(Icons.bluetooth_searching_rounded),
                      label: const Text('Scan for device'),
                    ),
                  if (canConnect)
                    OutlinedButton.icon(
                      onPressed: repo.connectToWokwi,
                      icon: const Icon(Icons.memory_rounded),
                      label: const Text('Connect Wokwi'),
                    ),
                  if (showMotor) ...[
                    FilledButton(
                      onPressed: motor.canStart
                          ? () => motor.send(MotorCommand.start)
                          : null,
                      child: const Text('Start (60 s)'),
                    ),
                    OutlinedButton(
                      onPressed: motor.canStop
                          ? () => motor.send(MotorCommand.stop)
                          : null,
                      child: const Text('Stop'),
                    ),
                  ],
                  if (status == Esp32ConnectionStatus.connecting ||
                      (!showMotor && status == Esp32ConnectionStatus.connected))
                    OutlinedButton(
                      onPressed: repo.disconnectEsp32,
                      child: Text(repo.isConnected ? 'Disconnect' : 'Cancel'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
