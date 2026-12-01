import 'package:flutter/material.dart';

import '../services/telemetry_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/device_location_map.dart';
import '../widgets/telemetry_connection_card.dart';

class TelemetryHomeScreen extends StatelessWidget {
  final VoidCallback? onNavigateToTelemetry;
  final VoidCallback? onNavigateToLogs;

  const TelemetryHomeScreen({
    super.key,
    this.onNavigateToTelemetry,
    this.onNavigateToLogs,
  });

  Future<void> _showStorage(
    BuildContext context,
    TelemetryRepository repo,
  ) async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Local telemetry storage'),
        content: Text(
          '${repo.persistedSampleCount} samples, ${repo.persistedLogCount} logs, '
          '${repo.persistedSessionCount} sessions. Clearing storage permanently removes these records.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (repo.persistedSampleCount > 0 ||
              repo.persistedLogCount > 0 ||
              repo.persistedSessionCount > 0)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Clear storage'),
            ),
        ],
      ),
    );
    if (clear == true) await repo.clearPersistedData();
  }

  @override
  Widget build(BuildContext context) {
    final repo = TelemetryRepository.instance;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Image.asset(
                  'assets/images/logo_otocpr.png',
                  width: 36,
                  height: 36,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'OtoCPR',
                    style: AppTypography.sans(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => _showStorage(context, repo),
                  tooltip: 'Local telemetry storage',
                  icon: const Icon(Icons.storage_rounded),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const TelemetryConnectionCard(),
            if (onNavigateToTelemetry != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: onNavigateToTelemetry,
                  icon: const Icon(Icons.show_chart_rounded),
                  label: const Text('View all readings'),
                ),
              ),
            ValueListenableBuilder(
              valueListenable: repo.firmwareSampleNotifier,
              builder: (context, sample, _) {
                return ValueListenableBuilder(
                  valueListenable: repo.locationNotifier,
                  builder: (context, location, _) =>
                      sample?.setRpm != null && location.isGpsLocked
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: DeviceLocationMap(height: 260),
                        )
                      : const SizedBox.shrink(),
                );
              },
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Machine logs',
                    style: AppTypography.sans(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (onNavigateToLogs != null)
                  TextButton(
                    onPressed: onNavigateToLogs,
                    child: const Text('View all'),
                  ),
              ],
            ),
            ValueListenableBuilder(
              valueListenable: repo.logsNotifier,
              builder: (context, logs, _) {
                if (logs.isEmpty) {
                  return const Text('No telemetry recorded yet.');
                }
                return Column(
                  children: [
                    for (final log in logs.take(4))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.description_outlined),
                        title: Text(log.name),
                        subtitle: Text('${log.time} · ${log.status}'),
                        trailing: Text(log.size),
                        onTap: onNavigateToLogs,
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
