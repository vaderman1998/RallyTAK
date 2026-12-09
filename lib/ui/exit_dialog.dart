import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';

/// Asks before closing the app, then closes it.
Future<void> confirmExit(BuildContext context) async {
  final app = context.read<AppState>();
  final yes = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Exit RallyTAK?'),
      content: const Text(
          'Your position stops being shared and servers and radios are disconnected until you open the app again.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Exit')),
      ],
    ),
  );
  if (yes == true) await app.exitApp();
}
