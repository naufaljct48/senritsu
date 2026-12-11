import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/app_log.dart';
import '../../core/theme/app_theme.dart';

/// Copies the full diagnostic log export to the clipboard and shows feedback.
Future<void> copyDiagnosticLog(BuildContext context) async {
  await Clipboard.setData(ClipboardData(text: appLog.exportText()));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Diagnostic log copied.')),
    );
  }
}

class DiagnosticLogScreen extends StatelessWidget {
  const DiagnosticLogScreen({super.key});

  Future<void> _confirmClear(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Diagnostic Log?'),
        content: const Text(
          'All saved diagnostic events will be removed from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(appLog.clear());
            },
            child: const Text('Clear'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.senritsu;
    final baseStyle = AppTheme.monoFont(fontSize: 11, color: c.inkPrimary);
    final timeStyle = TextStyle(color: c.inkMuted);
    final tagStyle = TextStyle(
      color: c.accentPrimary,
      fontWeight: FontWeight.w600,
    );

    return Scaffold(
      backgroundColor: c.baseBg,
      appBar: AppBar(
        backgroundColor: c.baseBg,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        title: Text(
          'Diagnostic Log',
          style: AppTheme.displayFont(fontSize: 20, color: c.inkPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => copyDiagnosticLog(context),
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => _confirmClear(context),
            child: const Text('Clear'),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ValueListenableBuilder<int>(
          valueListenable: appLog.listenable,
          builder: (context, _, _) {
            final count = appLog.length;
            if (count == 0) {
              return Center(
                child: Text(
                  'No events yet.',
                  style: AppTheme.monoFont(fontSize: 12, color: c.inkMuted),
                ),
              );
            }
            return ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
              itemCount: count,
              itemBuilder: (context, index) {
                final entry = appLog.entryAt(count - 1 - index);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: SelectableText.rich(
                    TextSpan(
                      style: baseStyle,
                      children: [
                        TextSpan(text: '${entry.timeText} ', style: timeStyle),
                        TextSpan(text: '[${entry.tag}] ', style: tagStyle),
                        TextSpan(text: entry.message),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
