import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_log.dart';
import '../core/cot/cot_builders.dart' show takvVersion;

/// The app's record of its connections and server calls since it was
/// opened, newest last, with a button to copy it.
class DiagnosticsScreen extends StatelessWidget {
  const DiagnosticsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AppLog.revision,
      builder: (context, _, _) {
        final lines = AppLog.lines;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Diagnostic log'),
            actions: [
              IconButton(
                icon: const Icon(Icons.copy_all_outlined),
                tooltip: 'Copy',
                onPressed: lines.isEmpty
                    ? null
                    : () {
                        Clipboard.setData(ClipboardData(text: 'RallyTAK $takvVersion\n${lines.join('\n')}'));
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Log copied')));
                      },
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Clear',
                onPressed: lines.isEmpty ? null : AppLog.clear,
              ),
            ],
          ),
          body: lines.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Nothing yet. Connections, server calls and package transfers are listed here as they happen. '
                    'The log holds addresses and results, never passwords, messages or positions, and is cleared '
                    'when the app closes.',
                    style: TextStyle(color: Colors.white60),
                  ),
                )
              : ListView.builder(
                  padding: EdgeInsets.fromLTRB(12, 8, 12, 8 + MediaQuery.paddingOf(context).bottom),
                  itemCount: lines.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SelectableText(lines[i], style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
                  ),
                ),
        );
      },
    );
  }
}
