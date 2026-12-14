import 'package:flutter/foundation.dart';

/// A short running record of what the app did on the network, kept in
/// memory for the user to read or copy when something does not work. It
/// holds addresses, ports and results; never passwords, message text or
/// positions.
class AppLog {
  static const int _max = 400;
  static final List<String> _lines = [];

  /// Changes whenever a line is added or the log is cleared.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static List<String> get lines => List.unmodifiable(_lines);

  static void add(String area, String text) {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final line = '${two(t.hour)}:${two(t.minute)}:${two(t.second)} [$area] $text';
    _lines.add(line);
    if (_lines.length > _max) _lines.removeRange(0, _lines.length - _max);
    revision.value++;
    if (kDebugMode) debugPrint('RT| $line');
  }

  static void clear() {
    _lines.clear();
    revision.value++;
  }
}
