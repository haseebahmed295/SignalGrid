import 'package:flutter/material.dart';
import '../services/location_service.dart';
import '../theme/app_theme.dart';

class PermissionBanner extends StatelessWidget {
  final LocationAccessState state;
  final VoidCallback onRequestPermission;
  final VoidCallback onOpenLocationSettings;
  final VoidCallback onOpenAppSettings;

  const PermissionBanner({
    super.key,
    required this.state,
    required this.onRequestPermission,
    required this.onOpenLocationSettings,
    required this.onOpenAppSettings,
  });

  @override
  Widget build(BuildContext context) {
    if (state == LocationAccessState.granted || state == LocationAccessState.checking) {
      return const SizedBox.shrink();
    }

    final isDisabled = state == LocationAccessState.serviceDisabled;
    final isForever = state == LocationAccessState.deniedForever;

    final title = isDisabled
        ? 'GPS is turned off'
        : isForever
            ? 'Location permission blocked'
            : 'Allow exact location';

    final body = isDisabled
        ? 'Turn on device GPS to show your live pin and map internet speed at your exact spot.'
        : isForever
            ? 'Open app settings and grant Location access so SignalGrid can map your exact position.'
            : 'SignalGrid needs your GPS coordinates to display your position and tag Wi-Fi/Cellular speed tests.';

    final buttonLabel = isDisabled
        ? 'Turn on GPS'
        : isForever
            ? 'Open Settings'
            : 'Allow Location';

    final onAction = isDisabled
        ? onOpenLocationSettings
        : isForever
            ? onOpenAppSettings
            : onRequestPermission;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
        boxShadow: AppShadows.floatingCard,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.accentSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.my_location, color: AppColors.accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.inkMuted,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 34,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: onAction,
                    child: Text(
                      buttonLabel,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
