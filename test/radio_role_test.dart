import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/meshtastic/mesh_proto.dart';
import 'package:tandemtak/core/proto/wire.dart';

/// FromRadio{config 5 = Config{device 1 = DeviceConfig{role 1}}}.
List<int> deviceConfig(void Function(ProtoWriter device) fill) {
  final device = ProtoWriter();
  fill(device);
  return (ProtoWriter()..message(5, ProtoWriter()..message(1, device))).toBytes();
}

void main() {
  test('reads the radio\'s device role from its settings', () {
    expect(FromRadio.decode(deviceConfig((d) => d.varint(1, 7))).deviceRole, DeviceRole.tak);
    expect(FromRadio.decode(deviceConfig((d) => d.varint(1, 10))).deviceRole, DeviceRole.takTracker);
    // Other settings present, role left at its default.
    expect(FromRadio.decode(deviceConfig((d) => d.varint(7, 900))).deviceRole, DeviceRole.client);
  });

  test('a message without device settings says nothing about the role', () {
    final lora = (ProtoWriter()..message(5, ProtoWriter()..message(6, ProtoWriter()..varint(7, 1)))).toBytes();
    expect(FromRadio.decode(lora).deviceRole, isNull);
  });

  test('only the TAK roles are flagged', () {
    expect(DeviceRole.rewritesTak(DeviceRole.tak), isTrue);
    expect(DeviceRole.rewritesTak(DeviceRole.takTracker), isTrue);
    expect(DeviceRole.rewritesTak(DeviceRole.client), isFalse);
    expect(DeviceRole.rewritesTak(2), isFalse);
    expect(DeviceRole.rewritesTak(null), isFalse);
  });
}
