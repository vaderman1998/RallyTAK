// Tests for the Dart port of the Unishox2 default-preset codec.
//
// Known-answer vectors come from two sources:
//  * _omniTakGoldenVectors: the golden vectors embedded in the OmniTAK repos
//    (OmniTAK-Android TakPacketPhase2Test.kt and OmniTAK-iOS
//    TAKPacketCodecTests.swift), originally produced by unishox2-py3.
//  * _pythonVectors: generated for this test with unishox2-py3 1.0.2
//    (`unishox2.compress(text)`), i.e. the reference C implementation.
//
// _pythonDecodeOnlyVectors are reference outputs for inputs where the Kotlin
// port (and therefore this faithful Dart port) picks a different, but still
// valid, encoding than the C reference. They are checked in the decompress
// direction only; see the comment on that list.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/meshtastic/unishox2.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _fromHex(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (int i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void _expectRoundTrip(String s) {
  final Uint8List c = Unishox2.compress(s);
  final String d = Unishox2.decompress(c);
  expect(d, s, reason: 'round trip of ${jsonEncode(s)} via ${_hex(c)}');
}

const String _msg200 =
    'Rally at checkpoint 4 at 0630. Bring water, radios, and spare batteries. '
    'Rally at checkpoint 4 confirmed by ALPHA-1 and Viper 2-6; hold until '
    'relieved. Report status every 15 min on channel 3 -- out.!';

/// Golden vectors found in the OmniTAK repos (text, compressed hex).
const List<(String, String)> _omniTakGoldenVectors = [
  ('ALPHA1', '804f1e3b4814ff'),
  ('ANDROID-1234abcd', '804e75babe80b4452091a55e69'),
  ('Moving to OBJ Bravo', '879afabcf65148283d07ea0f5b9faa'),
  ('', '97'),
  ('Overwatch-7', '857d3dfbcc73d8b45dbf'),
  ('RTO actual, sitrep?', '86c20294f31de7824b571b7e07d8'),
];

/// Vectors generated with unishox2-py3 1.0.2 (text, compressed hex).
const List<(String, String)> _pythonVectors = [
  (
    'a',
    'c9',
  ),
  (
    'A',
    '8497',
  ),
  (
    ' ',
    'a2',
  ),
  (
    '0',
    '947f',
  ),
  (
    'hello',
    'f67c7145',
  ),
  (
    'Hello World',
    '8767c71483deb7c745',
  ),
  (
    'All Chat Rooms',
    '84f1c20e7b4c20dd579d17',
  ),
  (
    'ALPHA-1',
    '804f1e3b48168a7f',
  ),
  (
    'Viper 2-6',
    '87d5f87b457aeb',
  ),
  (
    'the quick brown fox jumps over the lazy dog',
    'c766bf3bdf3f6bd6ebdf17c57f2fdefe7c6957d3da8ecd713fff2baaf6',
  ),
  (
    'THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG',
    '8407606803f3bdf3f60803d6ebdf0107c0507f200fdefe7c6810507d030da080ec0d070121fe1f283a0a0f62',
  ),
  (
    'The Quick Brown Fox Jumps Over The Lazy Dog',
    '8476683f3bdf3f683d6ebdf107c57f20fdefe7c69057d3da08ecd0713fff283aaf62',
  ),
  (
    '0123456789',
    '944df1ce75dbbd7f',
  ),
  (
    'Grid 18S UJ 22850 07080, alt 1250ft!',
    '87b6efa453dc03483b87ea2bbef91ea3b47785e82788445089287c0fb9',
  ),
  (
    '3F2B8C1E-7A4D-4E9B-A1C6-5D0F9E8B7A62',
    '91e3f2b8c1e7a4d4e9ba1c65d0f9e8b7a622',
  ),
  (
    'deadbeefcafebabe0123456789abcdef',
    '91619bd5b7ddf95fd757c02468acf13579bde5',
  ),
  (
    'DEADBEEF00FF',
    '91d46f56df77807f97',
  ),
  (
    '2026-12-02T10:15:30.123Z',
    '900809a41205580919',
  ),
  (
    '2026-12-02',
    '908404d208',
  ),
  (
    '10:15:30',
    '90e0815605',
  ),
  (
    '(555) 123-4567',
    '90c155448d159c',
  ),
  (
    'aaaaaaaaaa',
    '914d5555555554',
  ),
  (
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    '917098aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  ),
  (
    'enemy contact north, enemy contact south, enemy contact east',
    'bc7e7e5735913cc2cadc76248d2dbaaee6a6d73a82',
  ),
  (
    'line1\nline2\ttabbed\r\nline3\rend',
    'f178ca47038bc6563dc208a1abbed1d7178cb81fa079d1',
  ),
  (
    'café über niño',
    'f33f0781528e27e9ed659d2e8b',
  ),
  (
    'Привет, мир. Как дела',
    '8287be42908c061bfdf2322047fbe66160af91804192ff',
  ),
  (
    '你好世界',
    '82cfc824eedb27c5bdbf',
  ),
  (
    'ok 😀🚀 done',
    'd7da05e0297020207df8eab197',
  ),
  (
    'é',
    '9e0549',
  ),
  (
    '{"name": "ALPHA", "ok":"yes", "url": "https://x.io/a"}',
    '8a1327cb1fd009e3c7690109212becbf3e5e842484efbe07f7b4478d17eff13ba2dc882c',
  ),
  (
    '<a href="x">y</a>',
    '8ccaedb7f05f7fc20d7c8ffc8d17',
  ),
  (
    '!@#\$%^&*()_+-=[]{};\':"\\|,.<>/?`~',
    '8fb8f82fa2f82f91f81f43e4bc179182f72d17b0ec78142c7a1ec3620f23f24898c8d16c7d87f07ecb',
  ),
  (
    'Rally at checkpoint 4 at 0630. Bring water, radios, and spare batteries. Rally at checkpoint 4 confirmed by ALPHA-1 and Viper 2-6; hold until relieved. Report status every 15 min on channel 3 -- out.!!',
    '86e78e3e54c2e7b3e7efc55e422e7d04c228eb887e803d6ef3d97bcc3d925b9eaeb4494e74b5e276d7a9887bb7a268d6e63cd67c5efcbe97af94013c78ed205a29f4139d20fabf0f68af5d0f5e83b571d2ef917c2dbe2dfd3e89a0dbf15b85a898efa4fe9efe514e7a0f378ab173da731f08b8f5ad7a0aef04c7dc7dcb',
  ),
  (
    'a1b1 a ab 1AAbb baéAaa ééAé ',
    '91414362a54fa45201213ebd2f527815213328100007e024e008',
  ),
  (
    'a abb 1éé bb1 a1A baaaéb1 a ',
    'ca9f5e914802815201f7e3d7a29f4125201288a0baaa3807a29f4128',
  ),
  (
    'bAbbaa bAAAééAé 1AaaéAAa1aéb',
    'fa092282eea97a0909090502a403f012700452013327000909929093807a',
  ),
  (
    'BRAVOnorth , , GridBRAVOGrid',
    '807adcfd50656e3b2248920f6ddf401eb73f55ec1bbe8b',
  ),
  (
    'rdd0😀 QñSt t7GS.T Jp7ЖIcC7 4H',
    'efae8a0fe029703d007e1fd0526786a1417600f60d130841fbe0bb1e172805f21c976f5c8076',
  ),
  (
    'érZD2uo9O7:BR9ЖЖL.LKiqyNPJ6(t',
    '9e054ec3fc3a2b0ef4540145d86c03d06ca80142ed00fc0704c380fbbfcf90c0f01fa5d78082',
  ),
];

/// unishox2-py3 1.0.2 outputs for inputs where the Kotlin port encodes
/// differently from the C reference (both encodings decode to the same text):
///  * a UUID that does not start at offset 0 (the C encoder only recognises
///    the dashes of a UUID at absolute offsets 8/13/18/23; the Kotlin port
///    uses offsets relative to the current position), and
///  * dictionary matches that end exactly on a multi-byte UTF-8 character
///    (the C encoder inspects in[k], the Kotlin port in[k - 1]).
/// Checked for decompress only.
const List<(String, String)> _pythonDecodeOnlyVectors = [
  (
    ': мир12345мирGrid\nBRAVO',
    '8da050ff11023f537c738631807b6efa1c00f5b9faa2',
  ),
  (
    'deadbeef01мирalphaGridмир',
    '914dbd5b7dde020a1fe22047e278f1da43db77d18ce5',
  ),
  (
    'éééé A1é1abaé 1éAéaAéééA 1AAéé  béaé',
    '828152000001f7e024a4e004500d5d1c03d49c00024e01212638104a2900909040001f7df8f470093801',
  ),
  (
    'GridBRAVO\nмирмирcontactGrid12345Grid',
    '87b6efa00f5b9faa01c050ff11023f62bf1cd644f301edbb228b448d143db77d17',
  ),
  (
    'мир: , 12345north 12345мирcontactBRAVO',
    '8287f88811f9bfbfbefd4df1ce0656e3b18c66381735913cc007adcfd517',
  ),
  (
    '1bba ééé1 1A baA1éééé11 aa1 éééaAa aaééé1b',
    '914037748140a90000fd4fa90095ea424a4c673804cfa0992932c18242654c99603e8b',
  ),
];

void main() {
  group('Unishox2 round trip', () {
    test('empty string', () {
      _expectRoundTrip('');
      expect(Unishox2.decompress(const <int>[]), '');
    });

    test('single characters', () {
      for (int c = 32; c < 127; c++) {
        _expectRoundTrip(String.fromCharCode(c));
      }
      for (final s in ['\n', '\t', '\r', 'é', 'ü', 'ñ', 'Ж', '中', '😀']) {
        _expectRoundTrip(s);
      }
    });

    test('TAK strings and callsigns', () {
      for (final s in [
        'All Chat Rooms',
        'ALPHA-1',
        'Viper 2-6',
        'ALPHA1',
        'Overwatch-7',
        'RTO actual, sitrep?',
        'Moving to OBJ Bravo',
        'ANDROID-1234abcd',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('lowercase / uppercase / mixed sentences', () {
      for (final s in [
        'the quick brown fox jumps over the lazy dog',
        'THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG',
        'The Quick Brown Fox Jumps Over The Lazy Dog',
        'tHe qUICK bROWN fOX',
        'AB',
        'ABCDE',
        'ABCDEf',
        'aBCDEFg hIJ',
        'Hello World',
        'hello',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('digits and punctuation', () {
      for (final s in [
        '0',
        '0123456789',
        '12 34 56',
        '3.14159, -2.71828',
        'Grid 18S UJ 22850 07080, alt 1250ft!',
        '!@#\$%^&*()_+-=[]{};\':"\\|,.<>/?`~',
        '{"name": "ALPHA", "ok":"yes", "url": "https://x.io/a"}',
        '<a href="x">y</a>',
        '(555) 123-4567',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('UUIDs and hex runs', () {
      for (final s in [
        'ANDROID-3f2b8c1e-7a4d-4e9b-a1c6-5d0f9e8b7a62',
        '3f2b8c1e-7a4d-4e9b-a1c6-5d0f9e8b7a62',
        '3F2B8C1E-7A4D-4E9B-A1C6-5D0F9E8B7A62',
        '12345678-1234-1234-1234-123456789012',
        'uid=3f2b8c1e-7a4d-4e9b-a1c6-5d0f9e8b7a62;',
        'deadbeefcafebabe0123456789abcdef',
        'DEADBEEF00FF',
        'DEADBEEFCAFEBABE0123456789ABCDEF0123456789',
        '00112233445566778899',
        'cafe',
        'id deadbeef01 end',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('ISO timestamps and templates', () {
      for (final s in [
        '2026-12-02T10:15:30.123Z',
        '2026-12-02T10:15:30Z',
        '2026-12-02',
        '10:15:30',
        'time=2026-12-02T10:15:30.123Z stale=2026-12-02T10:20:30.123Z',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('repeated characters', () {
      for (final s in [
        'aaaaaaaaaa',
        'aaaaa',
        'aaaaaa',
        'xx----------yy',
        '0000000000000000000000',
        'a' * 300,
        'ab${' ' * 40}cd',
        'é' * 30,
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('repeated phrases (dictionary matches)', () {
      for (final s in [
        'enemy contact north, enemy contact south, enemy contact east',
        'checkpoint alpha checkpoint alpha checkpoint alpha',
        'Привет мир, Привет мир, Привет мир',
        'abcdefghij' * 30,
        'мир12345мирGrid мир',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('newlines, tabs, CRLF', () {
      for (final s in [
        'line1\nline2',
        'col1\tcol2\tcol3',
        'line1\r\nline2\r\n',
        'a\rb',
        'line1\nline2\ttabbed\r\nline3\rend',
        'é\nü\r\nñ\tz',
        '\n\n\n',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('non-ASCII text', () {
      for (final s in [
        'é',
        'café über niño',
        'Привет, мир. Как дела',
        'Привет мир',
        '你好世界',
        '你好, 世界. OK',
        'ok 😀🚀 done',
        '😀',
        'A é B ü C ñ',
        'ÉCOLE Über',
        'mixed 中 text Ж here',
      ]) {
        _expectRoundTrip(s);
      }
    });

    test('200-char message', () {
      expect(_msg200.length, 200);
      _expectRoundTrip(_msg200);
    });

    test('300 pseudo-random strings over a mixed alphabet', () {
      final rnd = Random(20261202);
      final alphabet = [
        ...'abcdefghijklmnopqrstuvwxyz'.split(''),
        ...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split(''),
        ...'0123456789'.split(''),
        ...' .,-:/!?"\'()[]{}<>=+_@#\$%&*;~`|\\^'.split(''),
        ' ', ' ', ' ', ' ', '\n', '\t', '\r\n', //
        'é', 'ü', 'ñ', 'Ж', 'д', '中', '文', '😀', '🚀',
      ];
      for (int i = 0; i < 300; i++) {
        final n = 1 + rnd.nextInt(120);
        final sb = StringBuffer();
        for (int j = 0; j < n; j++) {
          sb.write(alphabet[rnd.nextInt(alphabet.length)]);
        }
        _expectRoundTrip(sb.toString());
      }
    });

    test('300 low-entropy pseudo-random strings (repeats, dictionary)', () {
      final rnd = Random(42);
      const words = [
        'alpha', 'BRAVO', 'contact', 'Grid', '12345', 'north ', 'мир', //
        '2026-12-02T10:15:30.123Z', 'deadbeef01', '\n', ', ', ': ', 'a', 'a',
        'é', 'A', ' ', '1', 'b',
      ];
      for (int i = 0; i < 300; i++) {
        final n = 2 + rnd.nextInt(40);
        final sb = StringBuffer();
        for (int j = 0; j < n; j++) {
          sb.write(words[rnd.nextInt(words.length)]);
        }
        _expectRoundTrip(sb.toString());
      }
    });
  });

  group('Unishox2 known-answer vectors', () {
    test('OmniTAK golden vectors: compress is byte-identical', () {
      for (final (text, hex) in _omniTakGoldenVectors) {
        expect(_hex(Unishox2.compress(text)), hex,
            reason: 'compress(${jsonEncode(text)})');
      }
    });

    test('OmniTAK golden vectors: decompress', () {
      for (final (text, hex) in _omniTakGoldenVectors) {
        expect(Unishox2.decompress(_fromHex(hex)), text,
            reason: 'decompress($hex)');
      }
    });

    test('unishox2-py3 vectors: compress is byte-identical', () {
      expect(_pythonVectors.length, greaterThanOrEqualTo(20));
      for (final (text, hex) in _pythonVectors) {
        expect(_hex(Unishox2.compress(text)), hex,
            reason: 'compress(${jsonEncode(text)})');
      }
    });

    test('unishox2-py3 vectors: decompress', () {
      for (final (text, hex) in _pythonVectors) {
        expect(Unishox2.decompress(_fromHex(hex)), text,
            reason: 'decompress($hex)');
      }
    });

    test('unishox2-py3 decode-only vectors: decompress', () {
      expect(_pythonDecodeOnlyVectors, isNotEmpty);
      for (final (text, hex) in _pythonDecodeOnlyVectors) {
        expect(Unishox2.decompress(_fromHex(hex)), text,
            reason: 'decompress($hex)');
        // The port's own encoding of the same text must also round-trip.
        _expectRoundTrip(text);
      }
    });
  });

  group('Unishox2 robustness', () {
    test('decompress of random garbage does not throw', () {
      final rnd = Random(7);
      for (int i = 0; i < 3000; i++) {
        final n = rnd.nextInt(80);
        final bytes = Uint8List(n);
        for (int j = 0; j < n; j++) {
          bytes[j] = rnd.nextInt(256);
        }
        expect(() => Unishox2.decompress(bytes), returnsNormally,
            reason: 'garbage ${_hex(bytes)}');
      }
    });

    test('decompress of truncated / corrupted valid data does not throw', () {
      final rnd = Random(11);
      final samples = [
        _msg200,
        'ANDROID-3f2b8c1e-7a4d-4e9b-a1c6-5d0f9e8b7a62',
        '2026-12-02T10:15:30.123Z',
        'Привет, мир. Как дела 😀',
        'a' * 300,
        'enemy contact north, enemy contact south, enemy contact east',
      ];
      for (final s in samples) {
        final Uint8List c = Unishox2.compress(s);
        for (int cut = 0; cut <= c.length; cut++) {
          expect(() => Unishox2.decompress(c.sublist(0, cut)), returnsNormally);
        }
        for (int i = 0; i < 300; i++) {
          final m = Uint8List.fromList(c);
          m[rnd.nextInt(m.length)] ^= 1 << rnd.nextInt(8);
          expect(() => Unishox2.decompress(m), returnsNormally,
              reason: 'corrupted ${_hex(m)}');
        }
      }
    });

    test('decompress accepts a plain List<int> and all-0x00 / all-0xFF', () {
      expect(Unishox2.decompress(<int>[0x80, 0x4f, 0x1e, 0x3b, 0x48, 0x14, 0xff]),
          'ALPHA1');
      for (int n = 1; n < 40; n++) {
        expect(() => Unishox2.decompress(List<int>.filled(n, 0x00)),
            returnsNormally);
        expect(() => Unishox2.decompress(List<int>.filled(n, 0xFF)),
            returnsNormally);
      }
    });
  });
}
