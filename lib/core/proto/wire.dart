import 'dart:convert';
import 'dart:typed_data';

/// Minimal protobuf wire-format writer. The handful of TAK and Meshtastic
/// messages this app needs are encoded by hand against their field numbers,
/// which keeps the build free of protoc and generated code.
class ProtoWriter {
  final BytesBuilder _b = BytesBuilder(copy: false);

  Uint8List toBytes() => _b.toBytes();
  int get length => _b.length;

  void _varint(int v) {
    // Treat as unsigned 64-bit.
    var value = v;
    while (true) {
      final low = value & 0x7F;
      value = value >>> 7;
      if (value == 0) {
        _b.addByte(low);
        return;
      }
      _b.addByte(low | 0x80);
    }
  }

  void _tag(int field, int wireType) => _varint((field << 3) | wireType);

  /// Writes a varint field. Zero is skipped unless [force] is set (proto3
  /// default-value elision).
  void varint(int field, int value, {bool force = false}) {
    if (value == 0 && !force) return;
    _tag(field, 0);
    _varint(value);
  }

  void boolean(int field, bool value) {
    if (value) varint(field, 1);
  }

  void sint32(int field, int value) {
    if (value == 0) return;
    varint(field, ((value << 1) ^ (value >> 31)) & 0xFFFFFFFF);
  }

  void fixed32(int field, int value, {bool force = false}) {
    if (value == 0 && !force) return;
    _tag(field, 5);
    final d = ByteData(4)..setUint32(0, value & 0xFFFFFFFF, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void sfixed32(int field, int value, {bool force = false}) => fixed32(field, value, force: force);

  void float(int field, double value) {
    if (value == 0) return;
    _tag(field, 5);
    final d = ByteData(4)..setFloat32(0, value, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void double_(int field, double value, {bool force = false}) {
    if (value == 0 && !force) return;
    _tag(field, 1);
    final d = ByteData(8)..setFloat64(0, value, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void bytes(int field, List<int> value, {bool force = false}) {
    if (value.isEmpty && !force) return;
    _tag(field, 2);
    _varint(value.length);
    _b.add(value);
  }

  void string(int field, String? value) {
    if (value == null || value.isEmpty) return;
    bytes(field, utf8.encode(value));
  }

  /// Writes an embedded message. Empty messages are still written so that
  /// oneof presence survives.
  void message(int field, ProtoWriter? value) {
    if (value == null) return;
    bytes(field, value.toBytes(), force: true);
  }

  /// Writes a field exactly as it was read, so messages can be edited
  /// without knowing every field in them.
  void field(ProtoField f) {
    switch (f.wireType) {
      case 0:
        varint(f.number, f.intValue, force: true);
      case 2:
        bytes(f.number, f.bytesValue, force: true);
      case 1 || 5:
        _tag(f.number, f.wireType);
        _b.add(f.bytesValue);
    }
  }

  /// Encodes a bare varint (used for stream framing headers).
  static Uint8List encodeVarint(int v) {
    final w = ProtoWriter().._varint(v);
    return w.toBytes();
  }
}

/// One decoded field.
class ProtoField {
  ProtoField(this.number, this.wireType, this.intValue, this.bytesValue);

  final int number;
  final int wireType;

  /// Value for varint / fixed32 / fixed64 fields.
  final int intValue;

  /// Payload for length-delimited fields, raw bytes for fixed fields.
  final Uint8List bytesValue;

  String get string => utf8.decode(bytesValue, allowMalformed: true);
  ProtoReader get message => ProtoReader(bytesValue);
  bool get boolean => intValue != 0;

  int get sfixed32 => intValue.toSigned(32);
  int get int32 => intValue.toSigned(32);
  int get sint32 => (intValue >>> 1) ^ -(intValue & 1);
  double get float => ByteData.sublistView(bytesValue).getFloat32(0, Endian.little);
  double get double_ => ByteData.sublistView(bytesValue).getFloat64(0, Endian.little);
}

/// Minimal protobuf wire-format reader. Iterating stops quietly at the first
/// malformed field, so callers get whatever decoded cleanly.
class ProtoReader {
  ProtoReader(List<int> data) : _d = data is Uint8List ? data : Uint8List.fromList(data);

  final Uint8List _d;

  Iterable<ProtoField> get fields sync* {
    var p = 0;
    int? readVarint() {
      var result = 0;
      var shift = 0;
      while (p < _d.length && shift < 64) {
        final b = _d[p++];
        result |= (b & 0x7F) << shift;
        if (b & 0x80 == 0) return result;
        shift += 7;
      }
      return null;
    }

    while (p < _d.length) {
      final tag = readVarint();
      if (tag == null || tag == 0) return;
      final number = tag >>> 3;
      final wt = tag & 7;
      switch (wt) {
        case 0:
          final v = readVarint();
          if (v == null) return;
          yield ProtoField(number, wt, v, Uint8List(0));
        case 1:
          if (p + 8 > _d.length) return;
          final raw = Uint8List.sublistView(_d, p, p + 8);
          p += 8;
          yield ProtoField(number, wt, ByteData.sublistView(raw).getUint64(0, Endian.little), raw);
        case 2:
          final len = readVarint();
          if (len == null || len < 0 || p + len > _d.length) return;
          final raw = Uint8List.sublistView(_d, p, p + len);
          p += len;
          yield ProtoField(number, wt, 0, raw);
        case 5:
          if (p + 4 > _d.length) return;
          final raw = Uint8List.sublistView(_d, p, p + 4);
          p += 4;
          yield ProtoField(number, wt, ByteData.sublistView(raw).getUint32(0, Endian.little), raw);
        default:
          return; // groups are not used by any message we handle
      }
    }
  }
}

/// Reads a bare varint from [data] starting at [offset]. Returns
/// (value, bytesConsumed), or null if the varint is incomplete.
(int, int)? readBareVarint(List<int> data, int offset) {
  var result = 0;
  var shift = 0;
  var p = offset;
  while (p < data.length && shift < 64) {
    final b = data[p++];
    result |= (b & 0x7F) << shift;
    if (b & 0x80 == 0) return (result, p - offset);
    shift += 7;
  }
  return null;
}
