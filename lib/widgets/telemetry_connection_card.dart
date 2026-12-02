import 'dart:async';

import 'package:flutter/material.dart';

import '../models/telemetry_models.dart';
import '../services/motor_controls.dart';
import '../services/otocpr_ble.dart';
import '../services/telemetry_repository.dart';
import '../theme/app_theme.dart';
import 'glass_container.dart';

class TelemetryConnectionCard extends StatelessWidget {
  const TelemetryConnectionCard({
    super.key,
    this.showMotorControls = false,
    this.onOpenTelemetry,
  });

  final bool showMotorControls;
  final VoidCallback? onOpenTelemetry;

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
        final title = showMotor
            ? 'OtoCPR Unit 1'
            : canConnect
            ? OtoCprBle.deviceName
            : repo.telemetrySource;
        final subtitle = showMotor && repo.isConnected
            ? motor.available
                  ? motorStatus
                  : 'Update the ESP32 firmware to enable motor control.'
            : repo.connectionFeedbackNotifier.value;
        final connectionIcon = Icon(
          repo.isWokwiConnected ? Icons.cable_rounded : Icons.bluetooth_rounded,
          size: showMotorControls ? 16 : 24,
          color: repo.isConnected ? AppColors.cyan : AppColors.gray,
        );

        return GlassContainer(
          padding: const EdgeInsets.all(16),
          borderColor: showMotorControls ? const Color(0xFF54206A) : null,
          tintColor: showMotorControls ? const Color(0xFF150D20) : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showMotorControls) ...[
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF51126E), Color(0xFF2B103B)],
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.precision_manufacturing_rounded,
                        color: Color(0xFFE181FF),
                        size: 23,
                      ),
                    ),
                  ] else
                    connectionIcon,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: AppTypography.sans(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          style: AppTypography.sans(
                            fontSize: 13,
                            color: AppColors.gray,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (showMotorControls) connectionIcon,
                ],
              ),
              if (!repo.canUseBluetooth && canConnect) ...[
                const SizedBox(height: 4),
                const Text('Use the Android app for Bluetooth telemetry.'),
              ],
              if (showMotorControls) ...[
                const SizedBox(height: 12),
                ValueListenableBuilder(
                  valueListenable: repo.firmwareSampleNotifier,
                  builder: (context, sample, _) => _TelemetrySummary(
                    sample: repo.isConnected ? sample : null,
                  ),
                ),
              ],
              if (canConnect ||
                  status == Esp32ConnectionStatus.connecting ||
                  (!showMotor && repo.isConnected)) ...[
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
                    if (status == Esp32ConnectionStatus.connecting ||
                        (!showMotor &&
                            status == Esp32ConnectionStatus.connected))
                      OutlinedButton(
                        onPressed: repo.disconnectEsp32,
                        child: Text(repo.isConnected ? 'Disconnect' : 'Cancel'),
                      ),
                  ],
                ),
              ],
              if (showMotor || onOpenTelemetry != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (showMotor) ...[
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFCE9DFA),
                          foregroundColor: const Color(0xFF260D3B),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: motor.canStart
                            ? () => motor.send(MotorCommand.start)
                            : null,
                        child: const Text('Start (60 s)'),
                      ),
                      OutlinedButton(
                        style: _actionStyle(
                          const Color(0xFFFF9AA7),
                          active: motor.canStop,
                          tint: true,
                        ),
                        onPressed: motor.canStop
                            ? () => motor.send(MotorCommand.stop)
                            : null,
                        child: const Text('Stop'),
                      ),
                    ],
                    if (onOpenTelemetry != null)
                      OutlinedButton(
                        style: _actionStyle(const Color(0xFF7DD2F1)),
                        onPressed: onOpenTelemetry,
                        child: const Text('Telemetry'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

ButtonStyle _actionStyle(
  Color color, {
  bool active = true,
  bool tint = false,
}) => OutlinedButton.styleFrom(
  foregroundColor: color,
  backgroundColor: tint && active ? color.withValues(alpha: 0.12) : null,
  side: active ? BorderSide(color: color.withValues(alpha: 0.55)) : null,
  padding: const EdgeInsets.symmetric(horizontal: 12),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
);

class _TelemetrySummary extends StatelessWidget {
  const _TelemetrySummary({required this.sample});

  final FirmwareTelemetrySample? sample;

  @override
  Widget build(BuildContext context) {
    final metrics = [
      (
        Icons.speed_rounded,
        AppColors.cyan,
        'Motor RPM',
        sample?.actualRpm.toStringAsFixed(1),
      ),
      (
        Icons.bolt_rounded,
        const Color(0xFFE181FF),
        'PWM',
        sample?.pwm.toString(),
      ),
      (
        Icons.numbers_rounded,
        AppColors.cyan,
        'Encoder',
        sample?.encoderCounts.toString(),
      ),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF0D0B15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF302139)),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, (icon, color, label, value)) in metrics.indexed)
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: index == 0
                        ? null
                        : const Border(
                            left: BorderSide(color: Color(0xFF302139)),
                          ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 9,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 16, color: color),
                        const SizedBox(height: 3),
                        Text(
                          label,
                          style: AppTypography.sans(
                            fontSize: 11,
                            color: AppColors.gray,
                          ),
                        ),
                        Text(
                          value ?? '—',
                          style: AppTypography.mono(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
