import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tandemtak/core/settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('restrictions only apply while a passcode is set', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await Settings.load();
    s.blockChat = true;
    expect(s.adminLocked, isFalse);
    expect(s.blockChat, isFalse);

    s.setAdminPasscode('1234');
    expect(s.adminLocked, isTrue);
    expect(s.blockChat, isTrue);
    expect(s.blockMarkerSharing, isFalse);
    expect(s.checkAdminPasscode('1234'), isTrue);
    expect(s.checkAdminPasscode('12345'), isFalse);

    s.lockReporting = true;
    s.clearAdminLock();
    expect(s.adminLocked, isFalse);
    expect(s.lockReporting, isFalse);
    s.setAdminPasscode('abcd');
    expect(s.lockReporting, isFalse);
    expect(s.blockChat, isFalse);
  });
}
