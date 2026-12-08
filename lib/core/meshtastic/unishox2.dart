/*
 * unishox2.dart — Pure-Dart port of the Unishox2 compression algorithm.
 *
 * This file is a Dart port, made for RallyTAK, of Unishox2.kt — the
 * pure-Kotlin port of Unishox2 used in OmniTAK Android — which was itself
 * ported from the reference C implementation:
 *   https://github.com/siara-cc/Unishox2/blob/master/unishox2.c
 *   (commit: master branch, retrieved 2026-05-28)
 *
 * Original author: Arundale Ramanathan / Siara Logics (cc)
 * License: Apache License 2.0
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * NOTICE: This file is a derivative work of Unishox2 (C implementation)
 * by Arundale Ramanathan / Siara Logics (cc), ported to Kotlin for use
 * in OmniTAK Android, and then ported from that Kotlin port to Dart for
 * use in RallyTAK. The algorithm, tables, and logic are faithful to
 * the original USX_PSET_DFLT (default preset) codec.
 *
 * Only compress() and decompress() are exposed. Both use the default
 * preset (USX_PSET_DFLT) — which is what unishox2-py3 uses — so
 * output is byte-identical to the Python library.
 */

import 'dart:convert';
import 'dart:typed_data';

/// Unishox2 compressor / decompressor using the DEFAULT preset
/// (USX_PSET_DFLT). Produces output byte-identical to unishox2-py3.
class Unishox2 {
  Unishox2._();

  // region Constants ---------------------------------------------------------

  // UNISHOX_MAGIC_BITS = 0xFF, UNISHOX_MAGIC_BIT_LEN = 1 -> first bit = 1
  static const int _magicBits = 0xFF;
  static const int _magicBitLen = 1;

  // Horizontal states
  static const int _usxAlpha = 0;
  static const int _usxSym = 1;
  static const int _usxNum = 2;
  static const int _usxDict = 3;
  static const int _usxDelta = 4;

  // Switch / terminator codes
  static const int _swCode = 0;
  static const int _swCodeLen = 2;

  static const int _uniStateSplCode = 0xF8;
  static const int _uniStateSplCodeLen = 5;
  static const int _uniStateSwCode = 0x80;
  static const int _uniStateSwCodeLen = 2;

  static const int _niceLen = 5;

  // Codes stored as (set << 5) + vpos
  static const int _rptCode = (2 << 5) + 26;
  static const int _termCode = (2 << 5) + 27;
  static const int _lfCode = (1 << 5) + 7;
  static const int _crlfCode = (1 << 5) + 8;
  static const int _crCode = (1 << 5) + 22;
  static const int _tabCode = (1 << 5) + 14;
  static const int _numSpcCode = (2 << 5) + 17;

  // Character codes used by the codec
  static const int _chSpace = 0x20; // ' '
  static const int _chComma = 0x2C; // ','
  static const int _chDash = 0x2D; // '-'
  static const int _chDot = 0x2E; // '.'
  static const int _ch0 = 0x30; // '0'
  static const int _ch1 = 0x31; // '1'
  static const int _ch3 = 0x33; // '3'
  static const int _ch7 = 0x37; // '7'
  static const int _ch9 = 0x39; // '9'
  static const int _chUpA = 0x41; // 'A'
  static const int _chUpF = 0x46; // 'F'
  static const int _chUpZ = 0x5A; // 'Z'
  static const int _chLoA = 0x61; // 'a'
  static const int _chLoF = 0x66; // 'f'
  static const int _chLoO = 0x6F; // 'o'
  static const int _chLoR = 0x72; // 'r'
  static const int _chLoT = 0x74; // 't'
  static const int _chLoZ = 0x7A; // 'z'

  // Default preset tables
  static const List<int> _usxHcodes = [0x00, 0x40, 0x80, 0xC0, 0xE0];
  static const List<int> _usxHcodeLens = [2, 2, 2, 3, 3];

  static const List<String> _usxFreqSeq = [
    '": "',
    '": ',
    '</',
    '="',
    '":"',
    '://',
  ];

  static const List<String?> _usxTemplates = [
    'tfff-of-tfTtf:rf:rf.fffZ',
    'tfff-of-tf',
    '(fff) fff-ffff',
    'tf:rf:rf',
    null,
  ];

  /// Character sets: [USX_ALPHA][USX_SYM][USX_NUM] x 28 positions.
  /// Position 0 in each row is a "special" placeholder (0x00 in C).
  static final List<List<int>> _usxSets = [
    [0, ...' etaoinsrlcdhupmbgwfyvkqjxz'.codeUnits],
    [
      ...'"{}_<>:\n'.codeUnits,
      0,
      ...'[]\\;\'\t@*&?!^|\r~`'.codeUnits,
      0,
      0,
      0,
    ],
    [0, ...',.01925-/34678() =+\$%#'.codeUnits, 0, 0, 0, 0, 0],
  ];

  /// Vertical codes (MSB-aligned in the byte).
  static const List<int> _usxVcodes = [
    0x00, 0x40, 0x60, 0x80, 0x90, 0xA0, 0xB0, //
    0xC0, 0xD0, 0xD8, 0xE0, 0xE4, 0xE8, 0xEC, //
    0xEE, 0xF0, 0xF2, 0xF4, 0xF6, 0xF7, 0xF8, //
    0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF, //
  ];

  /// Length of each vertical code (in bits).
  static const List<int> _usxVcodeLens = [
    2, 3, 3, 4, 4, 4, 4, //
    4, 5, 5, 6, 6, 6, 7, //
    7, 7, 7, 7, 8, 8, 8, //
    8, 8, 8, 8, 8, 8, 8, //
  ];

  /// Freq-sequence codes: upper 3 bits = set (USX_SYM/USX_NUM), lower 5 = vcode pos.
  static const List<int> _usxFreqCodes = [
    (1 << 5) + 25, (1 << 5) + 26, (1 << 5) + 27, //
    (2 << 5) + 23, (2 << 5) + 24, (2 << 5) + 25, //
  ];

  static const int _usxOffset94 = 33;

  /// usx_code_94[c - 33]: upper 3 bits = set, lower 5 = vpos.
  static final List<int> _usxCode94 = List<int>.filled(94, 0);

  // Count encoding tables
  static const List<int> _countBitLens = [2, 4, 7, 11, 16];
  static const List<int> _countAdder = [4, 20, 148, 2196, 67732];
  // count_codes[] in C: {0x01,0x82,0xC3,0xE4,0xF4} — upper 5 bits code, lower 3 bits length
  static const List<int> _countCodes = [0x01, 0x82, 0xC3, 0xE4, 0xF4];

  // Unicode delta encoding tables
  static const List<int> _uniBitLen = [6, 12, 14, 16, 21];
  static const List<int> _uniAdder = [0, 64, 4160, 20544, 86080];

  // Decoder vertical lookup helpers
  static const List<int> _usxVsections = [0x7F, 0xBF, 0xDF, 0xEF, 0xFF];
  static const List<int> _usxVsectionPos = [0, 4, 8, 12, 20];
  static const List<int> _usxVsectionMask = [0x7F, 0x3F, 0x1F, 0x0F, 0x0F];
  static const List<int> _usxVsectionShift = [5, 4, 3, 1, 0];

  static const List<int> _usxVcodeLookup = [
    (1 << 5) + 0, (1 << 5) + 0, (2 << 5) + 1, (2 << 5) + 2, //
    (3 << 5) + 3, (3 << 5) + 4, (3 << 5) + 5, (3 << 5) + 6, //
    (3 << 5) + 7, (3 << 5) + 7, (4 << 5) + 8, (4 << 5) + 9, //
    (5 << 5) + 10, (5 << 5) + 10, (5 << 5) + 11, (5 << 5) + 11, //
    (5 << 5) + 12, (5 << 5) + 12, (6 << 5) + 13, (6 << 5) + 14, //
    (6 << 5) + 15, (6 << 5) + 15, (6 << 5) + 16, (6 << 5) + 16, //
    (6 << 5) + 17, (6 << 5) + 17, (7 << 5) + 18, (7 << 5) + 19, //
    (7 << 5) + 20, (7 << 5) + 21, (7 << 5) + 22, (7 << 5) + 23, //
    (7 << 5) + 24, (7 << 5) + 25, (7 << 5) + 26, (7 << 5) + 27, //
  ];

  static const List<int> _usxMask = [
    0x80, 0xC0, 0xE0, 0xF0, 0xF8, 0xFC, 0xFE, 0xFF, //
  ];

  // Nibble types
  static const int _usxNibNum = 0;
  static const int _usxNibHexLower = 1;
  static const int _usxNibHexUpper = 2;
  static const int _usxNibNot = 3;

  // Init flag
  static bool _isInited = false;

  // endregion

  // region Initialisation ----------------------------------------------------

  static void _initCoder() {
    if (_isInited) return;
    _usxCode94.fillRange(0, _usxCode94.length, 0);
    for (int i = 0; i < 3; i++) {
      for (int j = 0; j < 28; j++) {
        final int c = _usxSets[i][j];
        if (c > 32) {
          _usxCode94[c - _usxOffset94] = (i << 5) + j;
          if (c >= _chLoA && c <= _chLoZ) {
            _usxCode94[c - _usxOffset94 - (_chLoA - _chUpA)] = (i << 5) + j;
          }
        }
      }
    }
    _isInited = true;
  }

  // endregion

  // region Public API --------------------------------------------------------

  /// Compress [text] using the Unishox2 default preset.
  /// Output is byte-identical to Python `unishox2.compress(text)`.
  static Uint8List compress(String text) {
    _initCoder();
    final List<int> encoded = utf8.encode(text);
    final Uint8List inBytes =
        encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
    final int len = inBytes.length;
    // Allocate generous output buffer (same as Python: 4x input size minimum)
    final int maxOut = (len * 4 + 16) > 32 ? (len * 4 + 16) : 32;
    final Uint8List out = Uint8List(maxOut);
    final int ol = _compressInternal(inBytes, len, out, maxOut);
    // Kotlin: out.copyOf(ol) (zero-pads if ol > size)
    final Uint8List result = Uint8List(ol);
    result.setRange(0, ol < maxOut ? ol : maxOut, out);
    return result;
  }

  /// Decompress [data] using the Unishox2 default preset.
  /// Output is byte-identical to Python `unishox2.decompress(data, len)`.
  ///
  /// Never throws: malformed input yields whatever was decoded before the
  /// error (possibly the empty string).
  static String decompress(List<int> data) {
    try {
      _initCoder();
      final Uint8List inBytes = Uint8List.fromList(data);
      final int len = inBytes.length;
      int maxOut = (len * 10) > 64 ? (len * 10) : 64;
      // Port note: the Kotlin original allocates max(len * 10, 64) bytes once
      // and throws when the decoder reports overflow (olen + 1), which happens
      // for highly repetitive text (repeat / dictionary codes expand far more
      // than 10x). Here the buffer is grown and decoding retried instead; the
      // decoding logic itself is unchanged.
      const int hardCap = 4 * 1024 * 1024;
      while (true) {
        final Uint8List out = Uint8List(maxOut);
        final int ol = _decompressInternal(inBytes, len, out, maxOut);
        if (ol > maxOut && maxOut < hardCap) {
          maxOut *= 4;
          continue;
        }
        final int end = ol < 0 ? 0 : (ol > maxOut ? maxOut : ol);
        return utf8.decode(
          Uint8List.sublistView(out, 0, end),
          allowMalformed: true,
        );
      }
    } catch (_) {
      return '';
    }
  }

  // endregion

  // region Compress ----------------------------------------------------------

  static int _appendBits(Uint8List out, int olen, int ol, int code, int clen) {
    int curOl = ol;
    int curCode = code;
    int curClen = clen;
    while (curClen > 0) {
      final int curBit = curOl % 8;
      int blen = curClen;
      int aByte = curCode & _usxMask[blen - 1];
      aByte = aByte >>> curBit;
      if (blen + curBit > 8) blen = 8 - curBit;
      final int oidx = curOl ~/ 8;
      if (oidx < 0 || olen <= oidx) return -1;
      if (curBit == 0) {
        out[oidx] = aByte & 0xFF;
      } else {
        out[oidx] = (out[oidx] | aByte) & 0xFF;
      }
      curCode = (curCode << blen) & 0xFFFFFFFF;
      curOl += blen;
      curClen -= blen;
    }
    return curOl;
  }

  static int _appendSwitchCode(Uint8List out, int olen, int ol, int state) {
    if (state == _usxDelta) {
      final int ol2 =
          _appendBits(out, olen, ol, _uniStateSplCode, _uniStateSplCodeLen);
      if (ol2 < 0) return ol2;
      return _appendBits(out, olen, ol2, _uniStateSwCode, _uniStateSwCodeLen);
    } else {
      return _appendBits(out, olen, ol, _swCode, _swCodeLen);
    }
  }

  static int _appendCode(
    Uint8List out,
    int olen,
    int ol,
    int code,
    List<int> stateRef, // [0] = mutable state
  ) {
    final int hcode = code >>> 5;
    final int vcode = code & 0x1F;
    if (_usxHcodeLens[hcode] == 0 && hcode != _usxAlpha) return ol;
    int curOl = ol;
    if (hcode == _usxAlpha) {
      if (stateRef[0] != _usxAlpha) {
        curOl = _appendSwitchCode(out, olen, curOl, stateRef[0]);
        if (curOl < 0) return curOl;
        curOl = _appendBits(
            out, olen, curOl, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
        if (curOl < 0) return curOl;
        stateRef[0] = _usxAlpha;
      }
    } else if (hcode == _usxSym) {
      curOl = _appendSwitchCode(out, olen, curOl, stateRef[0]);
      if (curOl < 0) return curOl;
      curOl = _appendBits(
          out, olen, curOl, _usxHcodes[_usxSym], _usxHcodeLens[_usxSym]);
      if (curOl < 0) return curOl;
    } else if (hcode == _usxNum) {
      if (stateRef[0] != _usxNum) {
        curOl = _appendSwitchCode(out, olen, curOl, stateRef[0]);
        if (curOl < 0) return curOl;
        curOl = _appendBits(
            out, olen, curOl, _usxHcodes[_usxNum], _usxHcodeLens[_usxNum]);
        if (curOl < 0) return curOl;
        final int c = _usxSets[hcode][vcode];
        if (c >= _ch0 && c <= _ch9) stateRef[0] = _usxNum;
      }
    }
    return _appendBits(
        out, olen, curOl, _usxVcodes[vcode], _usxVcodeLens[vcode]);
  }

  static int _encodeCount(Uint8List out, int olen, int ol, int count) {
    int curOl = ol;
    for (int i = 0; i < 5; i++) {
      if (count < _countAdder[i]) {
        curOl = _appendBits(
            out, olen, curOl, _countCodes[i] & 0xF8, _countCodes[i] & 0x07);
        if (curOl < 0) return curOl;
        final int adj = count - (i > 0 ? _countAdder[i - 1] : 0);
        final int count16 = (adj << (16 - _countBitLens[i])) & 0xFFFF;
        if (_countBitLens[i] > 8) {
          curOl = _appendBits(out, olen, curOl, count16 >>> 8, 8);
          if (curOl < 0) return curOl;
          curOl = _appendBits(
              out, olen, curOl, count16 & 0xFF, _countBitLens[i] - 8);
        } else {
          curOl =
              _appendBits(out, olen, curOl, count16 >>> 8, _countBitLens[i]);
        }
        return curOl;
      }
    }
    return curOl;
  }

  static const List<int> _uniCodes = [0x01, 0x82, 0xC3, 0xE4, 0xF5, 0xFD];

  static int _encodeUnicode(
      Uint8List out, int olen, int ol, int code, int prevCode) {
    const List<int> codes = _uniCodes;
    int diff = code - prevCode;
    if (diff < 0) diff = -diff;
    int till = 0;
    for (int i = 0; i < 5; i++) {
      till += (1 << _uniBitLen[i]);
      if (diff < till) {
        int curOl =
            _appendBits(out, olen, ol, codes[i] & 0xF8, codes[i] & 0x07);
        if (curOl < 0) return curOl;
        curOl = _appendBits(out, olen, curOl, prevCode > code ? 0x80 : 0, 1);
        if (curOl < 0) return curOl;
        final int value = diff - _uniAdder[i];
        if (_uniBitLen[i] > 16) {
          final int v = (value << (24 - _uniBitLen[i])) & 0xFFFFFF;
          curOl = _appendBits(out, olen, curOl, v >>> 16, 8);
          if (curOl < 0) return curOl;
          curOl = _appendBits(out, olen, curOl, (v >>> 8) & 0xFF, 8);
          if (curOl < 0) return curOl;
          curOl = _appendBits(out, olen, curOl, v & 0xFF, _uniBitLen[i] - 16);
        } else if (_uniBitLen[i] > 8) {
          final int v = (value << (16 - _uniBitLen[i])) & 0xFFFF;
          curOl = _appendBits(out, olen, curOl, v >>> 8, 8);
          if (curOl < 0) return curOl;
          curOl = _appendBits(out, olen, curOl, v & 0xFF, _uniBitLen[i] - 8);
        } else {
          final int v = (value << (8 - _uniBitLen[i])) & 0xFF;
          curOl = _appendBits(out, olen, curOl, v, _uniBitLen[i]);
        }
        return curOl;
      }
    }
    return ol;
  }

  /// Returns (codepoint, utf8len) or (0, 0) if not valid multi-byte UTF-8.
  static (int, int) _readUTF8(Uint8List inBytes, int len, int l) {
    if (l < len - 1 &&
        (inBytes[l] & 0xE0) == 0xC0 &&
        (inBytes[l + 1] & 0xC0) == 0x80) {
      final int ret = ((inBytes[l] & 0x1F) << 6) + (inBytes[l + 1] & 0x3F);
      if (ret >= 0x80) return (ret, 2);
    }
    if (l < len - 2 &&
        (inBytes[l] & 0xF0) == 0xE0 &&
        (inBytes[l + 1] & 0xC0) == 0x80 &&
        (inBytes[l + 2] & 0xC0) == 0x80) {
      final int ret = ((inBytes[l] & 0x0F) << 12) +
          ((inBytes[l + 1] & 0x3F) << 6) +
          (inBytes[l + 2] & 0x3F);
      if (ret >= 0x0800) return (ret, 3);
    }
    if (l < len - 3 &&
        (inBytes[l] & 0xF8) == 0xF0 &&
        (inBytes[l + 1] & 0xC0) == 0x80 &&
        (inBytes[l + 2] & 0xC0) == 0x80 &&
        (inBytes[l + 3] & 0xC0) == 0x80) {
      final int ret = ((inBytes[l] & 0x07) << 18) +
          ((inBytes[l + 1] & 0x3F) << 12) +
          ((inBytes[l + 2] & 0x3F) << 6) +
          (inBytes[l + 3] & 0x3F);
      if (ret >= 0x10000) return (ret, 4);
    }
    return (0, 0);
  }

  static int _matchOccurrence(
    Uint8List inBytes,
    int len,
    int l,
    Uint8List out,
    int olen,
    List<int> olRef,
    List<int> stateRef,
  ) {
    int longestDist = 0;
    int longestLen = 0;
    int j = l - _niceLen;
    while (j >= 0) {
      int k = l;
      while (k < len && j + k - l < l) {
        if (inBytes[k] != inBytes[j + k - l]) break;
        k++;
      }
      // Skip partial UTF-8 trailing continuation bytes
      while (k > l && (inBytes[k - 1] & 0xC0) == 0x80) {
        k--;
      }
      if ((k - l) > (_niceLen - 1)) {
        final int matchLen = k - l - _niceLen;
        final int matchDist = l - j - _niceLen + 1;
        if (matchLen > longestLen) {
          longestLen = matchLen;
          longestDist = matchDist;
        }
      }
      j--;
    }
    if (longestLen > 0) {
      int curOl = _appendSwitchCode(out, olen, olRef[0], stateRef[0]);
      if (curOl < 0) return curOl;
      curOl = _appendBits(
          out, olen, curOl, _usxHcodes[_usxDict], _usxHcodeLens[_usxDict]);
      if (curOl < 0) return curOl;
      curOl = _encodeCount(out, olen, curOl, longestLen);
      if (curOl < 0) return curOl;
      curOl = _encodeCount(out, olen, curOl, longestDist);
      if (curOl < 0) return curOl;
      olRef[0] = curOl;
      return l + longestLen + _niceLen - 1;
    }
    return -(l);
  }

  static int _getNibbleType(int c) {
    if (c >= _ch0 && c <= _ch9) return _usxNibNum;
    if (c >= _chLoA && c <= _chLoF) return _usxNibHexLower;
    if (c >= _chUpA && c <= _chUpF) return _usxNibHexUpper;
    return _usxNibNot;
  }

  static int _getBaseCode(int c) {
    if (c >= _ch0 && c <= _ch9) return (c - _ch0) << 4;
    if (c >= _chUpA && c <= _chUpF) return (c - _chUpA + 10) << 4;
    if (c >= _chLoA && c <= _chLoF) return (c - _chLoA + 10) << 4;
    return 0;
  }

  static int _appendNibbleEscape(Uint8List out, int olen, int ol, int state) {
    int curOl = _appendSwitchCode(out, olen, ol, state);
    if (curOl < 0) return curOl;
    curOl = _appendBits(
        out, olen, curOl, _usxHcodes[_usxNum], _usxHcodeLens[_usxNum]);
    if (curOl < 0) return curOl;
    return _appendBits(out, olen, curOl, 0, 2);
  }

  static int _appendFinalBits(
    Uint8List out,
    int olen,
    int ol,
    int state,
    bool isAllUpper,
  ) {
    int curOl = ol;
    if (_usxHcodeLens[_usxAlpha] != 0) {
      if (state != _usxNum) {
        curOl = _appendSwitchCode(out, olen, curOl, state);
        if (curOl < 0) return curOl;
        curOl = _appendBits(
            out, olen, curOl, _usxHcodes[_usxNum], _usxHcodeLens[_usxNum]);
        if (curOl < 0) return curOl;
      }
      curOl = _appendBits(out, olen, curOl, _usxVcodes[_termCode & 0x1F],
          _usxVcodeLens[_termCode & 0x1F]);
      if (curOl < 0) return curOl;
    }
    // Fill last byte with the last bit pattern
    final int lastBit;
    if (curOl == 0) {
      lastBit = 0;
    } else if (((out[(curOl - 1) ~/ 8] << ((curOl - 1) & 7)) & 0x80) != 0) {
      lastBit = 0xFF;
    } else {
      lastBit = 0;
    }
    return _appendBits(out, olen, curOl, lastBit, (8 - curOl % 8) & 7);
  }

  static int _compressInternal(
      Uint8List inBytes, int len, Uint8List out, int olen) {
    int ol = 0;
    int l = 0;
    int prevUni = 0;
    final List<int> stateRef = [_usxAlpha];
    bool isAllUpper = false;

    // Magic bit
    ol = _appendBits(out, olen, ol, _magicBits, _magicBitLen);
    if (ol < 0) return 0;

    while (l < len) {
      // Dict match
      if (_usxHcodeLens[_usxDict] != 0 && l < len - _niceLen + 1) {
        final List<int> olRef = [ol];
        final int ret =
            _matchOccurrence(inBytes, len, l, out, olen, olRef, stateRef);
        if (ret > 0) {
          ol = olRef[0];
          l = ret + 1;
          continue;
        } else if (ret < 0 && olRef[0] < 0) {
          return olen + 1;
        }
        // ret == -l means no match, continue normally
      }

      int cIn = inBytes[l];

      // Repeat run detection
      if (l > 0 && len > 4 && l < len - 4 && _usxHcodeLens[_usxNum] != 0) {
        if (cIn == inBytes[l - 1] &&
            cIn == inBytes[l + 1] &&
            cIn == inBytes[l + 2] &&
            cIn == inBytes[l + 3]) {
          int rptCount = l + 4;
          while (rptCount < len && inBytes[rptCount] == cIn) {
            rptCount++;
          }
          rptCount -= l;
          ol = _appendCode(out, olen, ol, _rptCode, stateRef);
          if (ol < 0) return 0;
          ol = _encodeCount(out, olen, ol, rptCount - 4);
          if (ol < 0) return 0;
          l += rptCount;
          continue;
        }
      }

      // UUID detection
      if (l <= len - 36 && _usxHcodeLens[_usxNum] != 0) {
        final Uint8List b = inBytes;
        if (b[l + 8] == _chDash &&
            b[l + 13] == _chDash &&
            b[l + 18] == _chDash &&
            b[l + 23] == _chDash) {
          int hexType = _usxNibNum;
          int uidPos = l;
          while (uidPos < l + 36) {
            final int cu = b[uidPos];
            if (cu == _chDash &&
                (uidPos - l == 8 ||
                    uidPos - l == 13 ||
                    uidPos - l == 18 ||
                    uidPos - l == 23)) {
              uidPos++;
              continue;
            }
            final int nibType = _getNibbleType(cu);
            if (nibType == _usxNibNot) break;
            if (nibType != _usxNibNum) {
              if (hexType != _usxNibNum && hexType != nibType) break;
              hexType = nibType;
            }
            uidPos++;
          }
          if (uidPos == l + 36) {
            ol = _appendNibbleEscape(out, olen, ol, stateRef[0]);
            if (ol < 0) return 0;
            ol = _appendBits(
                out,
                olen,
                ol,
                hexType == _usxNibHexLower ? 0xC0 : 0xF0,
                hexType == _usxNibHexLower ? 3 : 5);
            if (ol < 0) return 0;
            for (int up = l; up < l + 36; up++) {
              final int cu = b[up];
              if (cu != _chDash) {
                ol = _appendBits(out, olen, ol, _getBaseCode(cu), 4);
                if (ol < 0) return 0;
              }
            }
            l += 36;
            continue;
          }
        }
      }

      // Hex run detection
      if (l < len - 5 && _usxHcodeLens[_usxNum] != 0) {
        int hexType = _usxNibNum;
        int hexLen = 0;
        while (l + hexLen < len) {
          final int nibType = _getNibbleType(inBytes[l + hexLen]);
          if (nibType == _usxNibNot) break;
          if (nibType != _usxNibNum) {
            if (hexType != _usxNibNum && hexType != nibType) break;
            hexType = nibType;
          }
          hexLen++;
        }
        if (hexLen > 10 && hexType == _usxNibNum) hexType = _usxNibHexLower;
        if ((hexType == _usxNibHexLower || hexType == _usxNibHexUpper) &&
            hexLen > 3) {
          ol = _appendNibbleEscape(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(
              out,
              olen,
              ol,
              hexType == _usxNibHexLower ? 0x80 : 0xE0,
              hexType == _usxNibHexLower ? 2 : 4);
          if (ol < 0) return 0;
          ol = _encodeCount(out, olen, ol, hexLen);
          if (ol < 0) return 0;
          int hl = hexLen;
          int li = l;
          do {
            ol = _appendBits(out, olen, ol, _getBaseCode(inBytes[li]), 4);
            if (ol < 0) return 0;
            li++;
          } while (--hl > 0);
          l = li;
          continue;
        }
      }

      // Template detection
      bool matchedTemplate = false;
      for (int ti = 0; ti < _usxTemplates.length; ti++) {
        final String? tmpl = _usxTemplates[ti];
        if (tmpl == null) continue;
        final int rem = tmpl.length;
        int j = 0;
        while (j < rem && l + j < len) {
          final int ct = tmpl.codeUnitAt(j);
          final int ci = inBytes[l + j];
          if (ct == _chLoF || ct == _chUpF) {
            final int nibType = _getNibbleType(ci);
            if (nibType !=
                    (ct == _chLoF ? _usxNibHexLower : _usxNibHexUpper) &&
                nibType != _usxNibNum) {
              break;
            }
          } else if (ct == _chLoR || ct == _chLoT || ct == _chLoO) {
            final int maxDigit =
                ct == _chLoR ? _ch7 : (ct == _chLoT ? _ch3 : _ch1);
            if (ci < _ch0 || ci > maxDigit) break;
          } else if (ct != ci) {
            break;
          }
          j++;
        }
        // Kotlin: j.toFloat() / rem > 0.66f. No j/rem for the template
        // lengths (24, 10, 14, 8) lies close enough to 0.66 for float32 vs
        // float64 to differ.
        if (j / rem > 0.66) {
          final int curRem = rem - j;
          ol = _appendNibbleEscape(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(out, olen, ol, 0, 1);
          if (ol < 0) return 0;
          ol = _appendBits(
              out, olen, ol, _countCodes[ti] & 0xF8, _countCodes[ti] & 0x07);
          if (ol < 0) return 0;
          ol = _encodeCount(out, olen, ol, curRem);
          if (ol < 0) return 0;
          for (int k = 0; k < j; k++) {
            final int ct = tmpl.codeUnitAt(k);
            if (ct == _chLoF || ct == _chUpF) {
              ol = _appendBits(out, olen, ol, _getBaseCode(inBytes[l + k]), 4);
              if (ol < 0) return 0;
            } else if (ct == _chLoR || ct == _chLoT || ct == _chLoO) {
              final int nbits = ct == _chLoR ? 3 : (ct == _chLoT ? 2 : 1);
              ol = _appendBits(
                  out,
                  olen,
                  ol,
                  ((inBytes[l + k] - _ch0) << (8 - nbits)) & 0xFFFFFFFF,
                  nbits);
              if (ol < 0) return 0;
            }
          }
          l += j;
          matchedTemplate = true;
          break;
        }
      }
      if (matchedTemplate) continue;

      // Frequent sequence detection
      bool matchedFreq = false;
      for (int fi = 0; fi < 6; fi++) {
        final String seq = _usxFreqSeq[fi];
        final int seqLen = seq.length;
        if (len - seqLen >= 0 && l <= len - seqLen) {
          final int setIdx = _usxFreqCodes[fi] >>> 5;
          if (_usxHcodeLens[setIdx] != 0) {
            bool match = true;
            for (int si = 0; si < seqLen; si++) {
              if (inBytes[l + si] != seq.codeUnitAt(si)) {
                match = false;
                break;
              }
            }
            if (match) {
              ol = _appendCode(out, olen, ol, _usxFreqCodes[fi], stateRef);
              if (ol < 0) return 0;
              l += seqLen;
              matchedFreq = true;
              break;
            }
          }
        }
      }
      if (matchedFreq) continue;

      cIn = inBytes[l];
      final bool isUpper = cIn >= _chUpA && cIn <= _chUpZ;

      if (!isUpper) {
        if (isAllUpper) {
          isAllUpper = false;
          ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(
              out, olen, ol, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
          if (ol < 0) return 0;
          stateRef[0] = _usxAlpha;
        }
      }

      if (isUpper && !isAllUpper) {
        if (stateRef[0] == _usxNum) {
          ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(
              out, olen, ol, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
          if (ol < 0) return 0;
          stateRef[0] = _usxAlpha;
        }
        ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
        if (ol < 0) return 0;
        ol = _appendBits(
            out, olen, ol, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
        if (ol < 0) return 0;
        if (stateRef[0] == _usxDelta) {
          stateRef[0] = _usxAlpha;
          ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(
              out, olen, ol, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
          if (ol < 0) return 0;
        }
      }

      final int cNext = (l + 1 < len) ? inBytes[l + 1] : 0;

      if (cIn >= 32 && cIn <= 126) {
        if (isUpper && !isAllUpper) {
          int ll = l + 4;
          while (ll >= l && ll < len) {
            if (inBytes[ll] < _chUpA || inBytes[ll] > _chUpZ) break;
            ll--;
          }
          if (ll == l - 1) {
            ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
            if (ol < 0) return 0;
            ol = _appendBits(
                out, olen, ol, _usxHcodes[_usxAlpha], _usxHcodeLens[_usxAlpha]);
            if (ol < 0) return 0;
            stateRef[0] = _usxAlpha;
            isAllUpper = true;
          }
        }
        if (stateRef[0] == _usxDelta &&
            (cIn == _chSpace || cIn == _chDot || cIn == _chComma)) {
          final int splCode = cIn == _chComma
              ? 0xC0
              : (cIn == _chDot ? 0xE0 : (cIn == _chSpace ? 0 : -1));
          final int splCodeLen = cIn == _chComma
              ? 3
              : (cIn == _chDot ? 4 : (cIn == _chSpace ? 1 : 4));
          if (splCode >= 0) {
            ol = _appendBits(
                out, olen, ol, _uniStateSplCode, _uniStateSplCodeLen);
            if (ol < 0) return 0;
            ol = _appendBits(out, olen, ol, splCode, splCodeLen);
            if (ol < 0) return 0;
            l++;
            continue;
          }
        }
        int cInAdj = cIn - 32;
        if (isAllUpper && isUpper) cInAdj += 32;
        if (cInAdj == 0) {
          if (stateRef[0] == _usxNum) {
            ol = _appendBits(out, olen, ol, _usxVcodes[_numSpcCode & 0x1F],
                _usxVcodeLens[_numSpcCode & 0x1F]);
          } else {
            ol = _appendBits(out, olen, ol, _usxVcodes[1], _usxVcodeLens[1]);
          }
          if (ol < 0) return 0;
        } else {
          final int code94 = _usxCode94[cInAdj - 1];
          ol = _appendCode(out, olen, ol, code94, stateRef);
          if (ol < 0) return 0;
        }
      } else if (cIn == 13 && cNext == 10) {
        ol = _appendCode(out, olen, ol, _crlfCode, stateRef);
        if (ol < 0) return 0;
        l++;
      } else if (cIn == 10) {
        if (stateRef[0] == _usxDelta) {
          ol = _appendBits(
              out, olen, ol, _uniStateSplCode, _uniStateSplCodeLen);
          if (ol < 0) return 0;
          ol = _appendBits(out, olen, ol, 0xF0, 4);
          if (ol < 0) return 0;
        } else {
          ol = _appendCode(out, olen, ol, _lfCode, stateRef);
          if (ol < 0) return 0;
        }
      } else if (cIn == 13) {
        ol = _appendCode(out, olen, ol, _crCode, stateRef);
        if (ol < 0) return 0;
      } else if (cIn == 9) {
        ol = _appendCode(out, olen, ol, _tabCode, stateRef);
        if (ol < 0) return 0;
      } else {
        final (int uni, int utf8len) = _readUTF8(inBytes, len, l);
        if (uni != 0) {
          final int curL = l + utf8len;
          if (stateRef[0] != _usxDelta) {
            final (int uni2, _) = _readUTF8(inBytes, len, curL);
            if (uni2 != 0) {
              if (stateRef[0] != _usxAlpha) {
                ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
                if (ol < 0) return 0;
                ol = _appendBits(out, olen, ol, _usxHcodes[_usxAlpha],
                    _usxHcodeLens[_usxAlpha]);
                if (ol < 0) return 0;
              }
              ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
              if (ol < 0) return 0;
              ol = _appendBits(out, olen, ol, _usxHcodes[_usxAlpha],
                  _usxHcodeLens[_usxAlpha]);
              if (ol < 0) return 0;
              ol = _appendBits(out, olen, ol, _usxVcodes[1], _usxVcodeLens[1]);
              if (ol < 0) return 0;
              stateRef[0] = _usxDelta;
            } else {
              ol = _appendSwitchCode(out, olen, ol, stateRef[0]);
              if (ol < 0) return 0;
              ol = _appendBits(out, olen, ol, _usxHcodes[_usxDelta],
                  _usxHcodeLens[_usxDelta]);
              if (ol < 0) return 0;
            }
          }
          ol = _encodeUnicode(out, olen, ol, uni, prevUni);
          if (ol < 0) return 0;
          prevUni = uni;
          l = curL;
          continue;
        } else {
          // Binary escape
          int binCount = 1;
          int bi = l + 1;
          while (bi < len) {
            final (int u, _) = _readUTF8(inBytes, len, bi);
            if (u != 0) break;
            final int cBi = inBytes[bi];
            if (bi < len - 4 &&
                cBi == inBytes[bi - 1] &&
                cBi == inBytes[bi + 1] &&
                cBi == inBytes[bi + 2] &&
                cBi == inBytes[bi + 3]) {
              break;
            }
            binCount++;
            bi++;
          }
          ol = _appendNibbleEscape(out, olen, ol, stateRef[0]);
          if (ol < 0) return 0;
          ol = _appendBits(out, olen, ol, 0xF8, 5);
          if (ol < 0) return 0;
          ol = _encodeCount(out, olen, ol, binCount);
          if (ol < 0) return 0;
          int bc = binCount;
          int li = l;
          do {
            ol = _appendBits(out, olen, ol, inBytes[li], 8);
            if (ol < 0) return 0;
            li++;
          } while (--bc > 0);
          l = li;
          continue;
        }
      }
      l++;
    }

    // Terminator + fill last byte
    final int finalOl = (ol + 7) ~/ 8;
    _appendFinalBits(out, finalOl, ol, stateRef[0], isAllUpper);
    return finalOl;
  }

  // endregion

  // region Decompress --------------------------------------------------------

  static int _readBit(Uint8List inBytes, int bitNo) =>
      inBytes[bitNo >> 3] & (0x80 >>> (bitNo % 8));

  static int _read8bitCode(Uint8List inBytes, int lenBits, int bitNo) {
    final int bitPos = bitNo & 0x07;
    final int charPos = bitNo >> 3;
    final int lenBytes = lenBits >> 3;
    int code = inBytes[charPos] << bitPos;
    final int nextPos = charPos + 1;
    if (nextPos < lenBytes) {
      code = code | (inBytes[nextPos] >>> (8 - bitPos));
    } else {
      code = code | (0xFF >>> (8 - bitPos));
    }
    return code & 0xFF;
  }

  static int _readVCodeIdx(
      Uint8List inBytes, int lenBits, List<int> bitNoRef) {
    if (bitNoRef[0] >= lenBits) return 99;
    final int code = _read8bitCode(inBytes, lenBits, bitNoRef[0]);
    for (int i = 0; i < 5; i++) {
      if (code <= _usxVsections[i]) {
        final int vcode = _usxVcodeLookup[_usxVsectionPos[i] +
            ((code & _usxVsectionMask[i]) >>> _usxVsectionShift[i])];
        bitNoRef[0] += (vcode >>> 5) + 1;
        if (bitNoRef[0] > lenBits) return 99;
        return vcode & 0x1F;
      }
    }
    return 99;
  }

  static const List<int> _lenMasks = [
    0x80, 0xC0, 0xE0, 0xF0, 0xF8, 0xFC, 0xFE, 0xFF, //
  ];

  static int _readHCodeIdx(
      Uint8List inBytes, int lenBits, List<int> bitNoRef) {
    if (_usxHcodeLens[_usxAlpha] == 0) return _usxAlpha;
    if (bitNoRef[0] >= lenBits) return 99;
    final int code = _read8bitCode(inBytes, lenBits, bitNoRef[0]);
    for (int codePos = 0; codePos < 5; codePos++) {
      final int clen = _usxHcodeLens[codePos];
      if (clen != 0 && (code & _lenMasks[clen - 1]) == _usxHcodes[codePos]) {
        bitNoRef[0] += clen;
        return codePos;
      }
    }
    return 99;
  }

  static int _getStepCodeIdx(
      Uint8List inBytes, int lenBits, List<int> bitNoRef, int limit) {
    int idx = 0;
    while (bitNoRef[0] < lenBits && _readBit(inBytes, bitNoRef[0]) != 0) {
      idx++;
      bitNoRef[0]++;
      if (idx == limit) return idx;
    }
    if (bitNoRef[0] >= lenBits) return 99;
    bitNoRef[0]++;
    return idx;
  }

  static int _getNumFromBits(
      Uint8List inBytes, int lenBits, int bitNo, int count) {
    int ret = 0;
    int bn = bitNo;
    int c = count;
    while (c-- > 0 && bn < lenBits) {
      ret += _readBit(inBytes, bn) != 0 ? 1 << c : 0;
      bn++;
    }
    return c < 0 ? ret : -1;
  }

  static int _readCount(Uint8List inBytes, List<int> bitNoRef, int lenBits) {
    final int idx = _getStepCodeIdx(inBytes, lenBits, bitNoRef, 4);
    if (idx == 99) return -1;
    if (bitNoRef[0] + _countBitLens[idx] - 1 >= lenBits) return -1;
    final int count =
        _getNumFromBits(inBytes, lenBits, bitNoRef[0], _countBitLens[idx]) +
            (idx > 0 ? _countAdder[idx - 1] : 0);
    bitNoRef[0] += _countBitLens[idx];
    return count;
  }

  static int _readUnicode(Uint8List inBytes, List<int> bitNoRef, int lenBits) {
    int idx = _getStepCodeIdx(inBytes, lenBits, bitNoRef, 5);
    if (idx == 99) return 0x7FFFFF00 + 99;
    if (idx == 5) {
      idx = _getStepCodeIdx(inBytes, lenBits, bitNoRef, 4);
      return 0x7FFFFF00 + idx;
    }
    if (idx >= 0) {
      final int sign =
          bitNoRef[0] < lenBits ? _readBit(inBytes, bitNoRef[0]) : 0;
      bitNoRef[0]++;
      if (bitNoRef[0] + _uniBitLen[idx] - 1 >= lenBits) return 0x7FFFFF00 + 99;
      final int count =
          _getNumFromBits(inBytes, lenBits, bitNoRef[0], _uniBitLen[idx]) +
              _uniAdder[idx];
      bitNoRef[0] += _uniBitLen[idx];
      return sign != 0 ? -count : count;
    }
    return 0;
  }

  static int _writeUTF8(Uint8List out, int olen, int ol, int uni) {
    int curOl = ol;
    // Kotlin `ushr` operates on the 32-bit two's-complement pattern.
    final int u32 = uni & 0xFFFFFFFF;
    if (uni < (1 << 11)) {
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0xC0 + (u32 >>> 6)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + (u32 & 0x3F)) & 0xFF;
    } else if (uni < (1 << 16)) {
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0xE0 + (u32 >>> 12)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + ((u32 >>> 6) & 0x3F)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + (u32 & 0x3F)) & 0xFF;
    } else {
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0xF0 + (u32 >>> 18)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + ((u32 >>> 12) & 0x3F)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + ((u32 >>> 6) & 0x3F)) & 0xFF;
      if (curOl >= olen) return olen + 1;
      out[curOl++] = (0x80 + (u32 & 0x3F)) & 0xFF;
    }
    return curOl;
  }

  static int _decodeRepeat(
    Uint8List inBytes,
    int lenBits,
    Uint8List out,
    int olen,
    int ol,
    List<int> bitNoRef,
  ) {
    final int dictLen = (_readCount(inBytes, bitNoRef, lenBits) + _niceLen);
    if (dictLen < _niceLen) return -1;
    final int dist = _readCount(inBytes, bitNoRef, lenBits) + _niceLen - 1;
    if (dist < _niceLen - 1) return -1;
    final int left = olen - ol;
    if (left <= 0) return olen + 1;
    if (ol - dist < 0) return -1;
    final int copyLen = left < dictLen ? left : dictLen;
    // System.arraycopy semantics (overlap-safe), same as Uint8List.setRange.
    out.setRange(ol, ol + copyLen, out, ol - dist);
    if (left < dictLen) return olen + 1;
    return ol + dictLen;
  }

  static int _getHexChar(int nibble, int hexType) {
    if (nibble >= 0 && nibble <= 9) return _ch0 + nibble;
    if (hexType < _usxNibHexUpper) return _chLoA + nibble - 10;
    return _chUpA + nibble - 10;
  }

  static int _decompressInternal(
      Uint8List inBytes, int len, Uint8List out, int olen) {
    int ol = 0;
    final List<int> bitNoRef = [_magicBitLen]; // skip magic bit
    int dstate = _usxAlpha;
    int h = _usxAlpha;
    bool isAllUpper = false;
    int prevUni = 0;
    final int lenBits = len << 3;

    // Port note: any index error on malformed input ends decoding and returns
    // what was decoded so far (the JVM original would throw).
    try {
      outer:
      while (bitNoRef[0] < lenBits) {
        final int origBitNo = bitNoRef[0];
        if (dstate == _usxDelta || h == _usxDelta) {
          if (dstate != _usxDelta) h = dstate;
          final int delta = _readUnicode(inBytes, bitNoRef, lenBits);
          if (((delta & 0xFFFFFFFF) >>> 8) == 0x7FFFFF) {
            final int splCodeIdx = delta & 0xFF;
            if (splCodeIdx == 99) break outer;
            switch (splCodeIdx) {
              case 0:
                if (ol >= olen) return olen + 1;
                out[ol++] = _chSpace;
                continue outer;
              case 1:
                h = _readHCodeIdx(inBytes, lenBits, bitNoRef);
                if (h == 99) {
                  bitNoRef[0] = lenBits;
                  continue outer;
                }
                if (h == _usxDelta || h == _usxAlpha) {
                  dstate = h;
                  continue outer;
                }
                if (h == _usxDict) {
                  final int rptRet =
                      _decodeRepeat(inBytes, lenBits, out, olen, ol, bitNoRef);
                  if (rptRet < 0) return ol;
                  if (rptRet > olen) return olen + 1;
                  ol = rptRet;
                  h = dstate;
                  continue outer;
                }
              case 2:
                if (ol >= olen) return olen + 1;
                out[ol++] = _chComma;
                continue outer;
              case 3:
                if (ol >= olen) return olen + 1;
                out[ol++] = _chDot;
                continue outer;
              case 4:
                if (ol >= olen) return olen + 1;
                out[ol++] = 10;
                continue outer;
            }
          } else {
            // Kotlin Int arithmetic wraps at 32 bits.
            prevUni = (prevUni + delta).toSigned(32);
            final int newOl = _writeUTF8(out, olen, ol, prevUni);
            if (newOl > olen) return olen + 1;
            ol = newOl;
          }
          if (dstate == _usxDelta && h == _usxDelta) continue outer;
        } else {
          h = dstate;
        }

        bool isUpper = isAllUpper;
        int v = _readVCodeIdx(inBytes, lenBits, bitNoRef);
        if (v == 99 || h == 99) {
          bitNoRef[0] = origBitNo;
          break outer;
        }

        if (v == 0 && h != _usxSym) {
          if (bitNoRef[0] >= lenBits) break outer;
          if (h != _usxNum || dstate != _usxDelta) {
            h = _readHCodeIdx(inBytes, lenBits, bitNoRef);
            if (h == 99 || bitNoRef[0] >= lenBits) {
              bitNoRef[0] = origBitNo;
              break outer;
            }
          }
          switch (h) {
            case _usxAlpha:
              if (dstate == _usxAlpha) {
                if (_usxHcodeLens[_usxAlpha] == 0 &&
                    0 ==
                        (_read8bitCode(inBytes, lenBits,
                                bitNoRef[0] - _swCodeLen) &
                            (0xFF << (8 - (isAllUpper ? 4 : 6))))) {
                  break outer; // Terminator for preset 1
                }
                if (isAllUpper) {
                  isUpper = false;
                  isAllUpper = false;
                  continue outer;
                }
                v = _readVCodeIdx(inBytes, lenBits, bitNoRef);
                if (v == 99) {
                  bitNoRef[0] = origBitNo;
                  break outer;
                }
                if (v == 0) {
                  h = _readHCodeIdx(inBytes, lenBits, bitNoRef);
                  if (h == 99) {
                    bitNoRef[0] = origBitNo;
                    break outer;
                  }
                  if (h == _usxAlpha) {
                    isAllUpper = true;
                    continue outer;
                  }
                }
                isUpper = true;
              } else {
                dstate = _usxAlpha;
                continue outer;
              }
            case _usxDict:
              final int rptRet =
                  _decodeRepeat(inBytes, lenBits, out, olen, ol, bitNoRef);
              if (rptRet < 0) break outer;
              if (rptRet > olen) return olen + 1;
              ol = rptRet;
              continue outer;
            case _usxDelta:
              continue outer;
            default:
              if (h != _usxNum || dstate != _usxDelta) {
                v = _readVCodeIdx(inBytes, lenBits, bitNoRef);
              }
              if (v == 99) {
                bitNoRef[0] = origBitNo;
                break outer;
              }
              if (h == _usxNum && v == 0) {
                // Nibble/template/binary escape
                final int idx = _getStepCodeIdx(inBytes, lenBits, bitNoRef, 5);
                if (idx == 99) break outer;
                if (idx == 0) {
                  // Template
                  final int ti =
                      _getStepCodeIdx(inBytes, lenBits, bitNoRef, 4);
                  if (ti >= 5) break outer;
                  final int rem0 = _readCount(inBytes, bitNoRef, lenBits);
                  if (rem0 < 0) break outer;
                  final String? tmpl = _usxTemplates[ti];
                  if (tmpl == null) break outer;
                  final int tlen = tmpl.length;
                  if (rem0 > tlen) break outer;
                  final int rem = tlen - rem0;
                  bool eof = false;
                  for (int j2 = 0; j2 < rem; j2++) {
                    final int ct = tmpl.codeUnitAt(j2);
                    if (ct == _chLoF ||
                        ct == _chLoR ||
                        ct == _chLoT ||
                        ct == _chLoO ||
                        ct == _chUpF) {
                      final int nbits = (ct == _chLoF || ct == _chUpF)
                          ? 4
                          : (ct == _chLoR ? 3 : (ct == _chLoT ? 2 : 1));
                      final int rawChar = _getNumFromBits(
                          inBytes, lenBits, bitNoRef[0], nbits);
                      if (rawChar < 0) {
                        eof = true;
                        break; // leaves the for loop only
                      }
                      if (ol >= olen) return olen + 1;
                      out[ol++] = _getHexChar(rawChar,
                          ct == _chLoF ? _usxNibHexLower : _usxNibHexUpper);
                      bitNoRef[0] += nbits;
                    } else {
                      if (ol >= olen) return olen + 1;
                      out[ol++] = ct & 0xFF;
                    }
                  }
                  if (eof) break outer;
                } else if (idx == 5) {
                  // Binary escape
                  int binCount = _readCount(inBytes, bitNoRef, lenBits);
                  if (binCount < 0) break outer;
                  if (binCount == 0) break outer;
                  do {
                    final int rawChar =
                        _getNumFromBits(inBytes, lenBits, bitNoRef[0], 8);
                    if (rawChar < 0) break; // leaves the do-while only
                    if (ol >= olen) return olen + 1;
                    out[ol++] = rawChar & 0xFF;
                    bitNoRef[0] += 8;
                  } while (--binCount > 0);
                  if (binCount > 0) break outer;
                } else {
                  // Hex run
                  int nibbleCount = 0;
                  if (idx == 2 || idx == 4) {
                    nibbleCount = 32;
                  } else {
                    nibbleCount = _readCount(inBytes, bitNoRef, lenBits);
                    if (nibbleCount < 0) break outer;
                    if (nibbleCount == 0) break outer;
                  }
                  final int hexType =
                      idx < 3 ? _usxNibHexLower : _usxNibHexUpper;
                  do {
                    final int nibble =
                        _getNumFromBits(inBytes, lenBits, bitNoRef[0], 4);
                    if (nibble < 0) break; // leaves the do-while only
                    if (ol >= olen) return olen + 1;
                    out[ol++] = _getHexChar(nibble, hexType);
                    if ((idx == 2 || idx == 4) &&
                        (nibbleCount == 25 ||
                            nibbleCount == 21 ||
                            nibbleCount == 17 ||
                            nibbleCount == 13)) {
                      if (ol >= olen) return olen + 1;
                      out[ol++] = _chDash;
                    }
                    bitNoRef[0] += 4;
                  } while (--nibbleCount > 0);
                  if (nibbleCount > 0) break outer;
                }
                if (dstate == _usxDelta) h = _usxDelta;
                continue outer;
              }
          }
        }

        if (isUpper && v == 1) {
          h = _usxDelta;
          dstate = _usxDelta;
          continue outer;
        }

        int c = 0;
        if (h < 3 && v < 28) c = _usxSets[h][v];
        if (c >= _chLoA && c <= _chLoZ) {
          dstate = _usxAlpha;
          if (isUpper) c -= 32;
        } else {
          if (c >= _ch0 && c <= _ch9) {
            dstate = _usxNum;
          } else if (c == 0) {
            if (v == 8) {
              if (ol >= olen) return olen + 1;
              out[ol++] = 13;
              if (ol >= olen) return olen + 1;
              out[ol++] = 10;
            } else if (h == _usxNum && v == 26) {
              int count = _readCount(inBytes, bitNoRef, lenBits);
              if (count < 0) break outer;
              count += 4;
              if (ol <= 0) return 0;
              final int rptC = out[ol - 1];
              while (count-- > 0) {
                if (ol >= olen) return olen + 1;
                out[ol++] = rptC;
              }
            } else if (h == _usxSym && v > 24) {
              final int vi = v - 25;
              final String freqSeq = _usxFreqSeq[vi];
              final int left = olen - ol;
              if (left <= 0) return olen + 1;
              final int copyLen =
                  left < freqSeq.length ? left : freqSeq.length;
              for (int fi = 0; fi < copyLen; fi++) {
                out[ol++] = freqSeq.codeUnitAt(fi);
              }
              if (left < freqSeq.length) return olen + 1;
            } else if (h == _usxNum && v > 22 && v < 26) {
              final int vi = v - (23 - 3);
              final String freqSeq = _usxFreqSeq[vi];
              final int left = olen - ol;
              if (left <= 0) return olen + 1;
              final int copyLen =
                  left < freqSeq.length ? left : freqSeq.length;
              for (int fi = 0; fi < copyLen; fi++) {
                out[ol++] = freqSeq.codeUnitAt(fi);
              }
              if (left < freqSeq.length) return olen + 1;
            } else {
              break outer; // terminator
            }
            if (dstate == _usxDelta) h = _usxDelta;
            continue outer;
          }
        }
        if (dstate == _usxDelta) h = _usxDelta;
        if (ol >= olen) return olen + 1;
        out[ol++] = c & 0xFF;
      }
    } on RangeError {
      return ol;
    }

    return ol;
  }

  // endregion
}
