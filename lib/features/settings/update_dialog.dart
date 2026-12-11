import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../data/services/update_service.dart';
import '../../state/providers.dart';

Future<void> showUpdateDialog(BuildContext context, AppUpdate update) async {
  final storage =
      ProviderScope.containerOf(context, listen: false).read(localStorageProvider);
  final notes = update.notes.trim();

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Update available'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${AppConstants.appName} v${update.version} is available. '
            'You have v${AppConstants.appVersion}.',
          ),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: SingleChildScrollView(
                child: Text(
                  notes,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: ctx.senritsu.inkSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(ctx);
            storage.setSkippedUpdateVersion(update.version);
          },
          child: const Text('Skip this version'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: () async {
            Navigator.pop(ctx);
            try {
              await InAppBrowser.openWithSystemBrowser(url: WebUri(update.url));
            } catch (_) {
              await Clipboard.setData(ClipboardData(text: update.url));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Update link copied: ${update.url}')),
                );
              }
            }
          },
          child: const Text('Update'),
        ),
      ],
    ),
  );
}
