/// The settings carried by a preference QR code, in the form ATAK uses:
/// `tak://com.atakmap.app/preference?key1=…&type1=…&value1=…&key2=…`.
/// Groups are numbered from 1 and read until the first missing key.
class PreferenceLink {
  /// Returns the key/value pairs, or null when [text] is not such a link.
  static Map<String, String>? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'tak') return null;
    if (!uri.path.toLowerCase().startsWith('/preference')) return null;
    final q = {for (final e in uri.queryParameters.entries) e.key.toLowerCase(): e.value};
    final out = <String, String>{};
    for (var i = 1; q.containsKey('key$i'); i++) {
      final key = q['key$i']!.trim();
      if (key.isNotEmpty) out[key] = (q['value$i'] ?? '').trim();
    }
    return out;
  }

  /// `true`, `1`, `yes` and `on` are on; `false`, `0`, `no` and `off` are
  /// off; anything else is not a yes/no value.
  static bool? asBool(String? v) => switch (v?.toLowerCase()) {
        'true' || '1' || 'yes' || 'on' => true,
        'false' || '0' || 'no' || 'off' => false,
        _ => null,
      };
}
