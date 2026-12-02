import 'package:flutter/material.dart';

import '../services/telemetry_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_container.dart';
import '../widgets/telemetry_connection_card.dart';

class TelemetryScreen extends StatelessWidget {
  const TelemetryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final repo = TelemetryRepository.instance;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Telemetry',
              style: AppTypography.sans(
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 14),
            const TelemetryConnectionCard(),
            const SizedBox(height: 24),
            ListenableBuilder(
              listenable: Listenable.merge([
                repo.firmwareSampleNotifier,
                repo.connectionStatusNotifier,
              ]),
              builder: (context, _) {
                final sample = repo.firmwareSampleNotifier.value;
                final readings = [
                  (
                    'Actual speed',
                    sample?.actualRpm.toStringAsFixed(2),
                    'RPM',
                    Icons.speed_rounded,
                  ),
                  (
                    'Applied PWM',
                    sample?.pwm.toString(),
                    '/ 255',
                    Icons.tune_rounded,
                  ),
                  (
                    'Encoder counts',
                    sample?.encoderCounts.toString(),
                    'pulses',
                    Icons.pin_rounded,
                  ),
                  (
                    'Encoder frequency',
                    sample?.frequencyHz.toStringAsFixed(2),
                    'Hz',
                    Icons.show_chart_rounded,
                  ),
                  (
                    'Load cell',
                    sample?.loadCellRaw.toStringAsFixed(2),
                    'raw',
                    Icons.scale_rounded,
                  ),
                  (
                    'Firmware uptime',
                    sample?.timeMs.toString(),
                    'ms',
                    Icons.timer_outlined,
                  ),
                ];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      repo.isConnected
                          ? 'Live readings'
                          : sample == null
                          ? 'Firmware readings'
                          : 'Last recorded sample',
                      style: AppTypography.sans(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (sample == null)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          'Connect to an ESP32 or Wokwi to receive telemetry.',
                        ),
                      ),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth < 330
                            ? 1
                            : constraints.maxWidth < 700
                            ? 2
                            : 3;
                        final width =
                            (constraints.maxWidth - (columns - 1) * 10) /
                            columns;
                        return Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final (label, value, unit, icon) in readings)
                              SizedBox(
                                width: width,
                                child: GlassContainer(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        icon,
                                        color: AppColors.cyan,
                                        size: 20,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        label,
                                        style: AppTypography.sans(
                                          fontSize: 13,
                                          color: AppColors.gray,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        value == null ? '—' : '$value $unit',
                                        style: AppTypography.mono(
                                          fontSize: 17,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Load cell is the raw HX711 reading. This firmware sends no GPS, force calibration, compression depth, or temperature data.',
                      style: AppTypography.sans(
                        fontSize: 12,
                        color: AppColors.gray,
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
