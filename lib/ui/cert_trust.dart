import 'package:material_ui/material_ui.dart';

import '../core/tak/cert_info.dart';

/// Shows a server certificate this device could not verify and asks whether
/// to trust it. True when the user chose to.
Future<bool> askToTrustCertificate(
  BuildContext context, {
  required String host,
  required CertInfo cert,
  required String action,
  bool sendsPassword = false,
}) async {
  final until = cert.validUntil.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      icon: const Icon(Icons.gpp_maybe_outlined, color: Color(0xFFFFCA28), size: 36),
      title: const Text('This server cannot be verified'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              cert.selfSigned
                  ? '$host uses a certificate it signed itself. That is common for a TAK server, '
                      'but it means this device cannot check it is the real one.'
                  : '$host uses a certificate from an authority this device does not know. That is '
                      'common for a TAK server, but it means this device cannot check it is the real one.',
            ),
            const SizedBox(height: 12),
            Text('Issued to: ${cert.name}'),
            Text('Issued by: ${cert.issuerName}'),
            Text(
              'Valid until: ${until.year}-${two(until.month)}-${two(until.day)}${cert.expired ? ' (expired)' : ''}',
              style: cert.expired ? const TextStyle(color: Color(0xFFEF5350)) : null,
            ),
            const SizedBox(height: 8),
            const Text('Fingerprint (SHA-256)', style: TextStyle(color: Colors.white60, fontSize: 12)),
            SelectableText(cert.fingerprintText, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
            const SizedBox(height: 12),
            Text(
              'Continue only if you expected this, for example on your own server or one your '
              'administrator set up. ${sendsPassword ? 'Your password is sent to this server. ' : ''}'
              'Only this exact certificate is trusted: if the server ever shows a different one, '
              'you are asked again.',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(action)),
      ],
    ),
  );
  return ok ?? false;
}
