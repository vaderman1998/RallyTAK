import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The generator behind `java.util.Random`. The fountain code used by the
/// Meshtastic ATAK plugin derives each block's make-up from it, so both ends
/// must produce the very same numbers.
class JavaRandom {
  JavaRandom(int seed) : _seed = (seed ^ _multiplier) & _mask;

  static const int _multiplier = 0x5DEECE66D;
  static const int _mask = (1 << 48) - 1;
  int _seed;

  int next(int bits) {
    // The product overflows 64 bits; only its low 48 are kept, which wrap-around
    // arithmetic leaves intact.
    _seed = (_seed * _multiplier + 0xB) & _mask;
    return (_seed >>> (48 - bits)).toSigned(32);
  }

  /// A value in 0..bound-1.
  int nextInt(int bound) {
    var r = next(31);
    final m = bound - 1;
    if ((bound & m) == 0) return (bound * r) >> 31;
    var u = r;
    // Java detects the uneven tail of the range by 32-bit overflow.
    while (u - (r = u % bound) + m > 0x7FFFFFFF) {
      u = next(31);
    }
    return r;
  }

  double nextDouble() => ((next(26) << 27) + next(27)) / (1 << 53);
}

/// One coded block of a transfer, as carried in a single radio packet.
class FountainBlock {
  FountainBlock({
    required this.transferId,
    required this.seed,
    required this.blockCount,
    required this.totalLength,
    required this.payload,
  });

  final int transferId;
  final int seed;

  /// Number of source blocks the data was split into (K).
  final int blockCount;

  /// Length of the transferred data, including its leading type byte.
  final int totalLength;
  final Uint8List payload;

  /// Reads a data block. Returns null for anything else, including blocks
  /// whose sizes do not add up.
  static FountainBlock? parse(List<int> d) {
    if (!Fountain.isFountain(d) || d.length != Fountain.headerSize + Fountain.blockSize) return null;
    final k = d[8];
    final total = (d[9] << 8) | d[10];
    if (k == 0 || total == 0 || Fountain.blockCount(total) != k) return null;
    return FountainBlock(
      transferId: (d[3] << 16) | (d[4] << 8) | d[5],
      seed: (d[6] << 8) | d[7],
      blockCount: k,
      totalLength: total,
      payload: Uint8List.fromList(d.sublist(Fountain.headerSize)),
    );
  }

  Uint8List toBytes() {
    final b = BytesBuilder()
      ..add(Fountain.magic)
      ..add([transferId >> 16 & 0xFF, transferId >> 8 & 0xFF, transferId & 0xFF])
      ..add([seed >> 8 & 0xFF, seed & 0xFF, blockCount & 0xFF])
      ..add([totalLength >> 8 & 0xFF, totalLength & 0xFF])
      ..add(payload);
    return b.toBytes();
  }
}

/// A receiver's answer to a transfer.
class FountainAck {
  FountainAck({
    required this.transferId,
    required this.type,
    required this.received,
    required this.needed,
    required this.hash,
  });

  static const int complete = 0x02;
  static const int needMore = 0x03;

  final int transferId;
  final int type;
  final int received;
  final int needed;

  /// First 8 bytes of the SHA-256 of what was received.
  final Uint8List hash;

  bool get isComplete => type == complete;

  static FountainAck? parse(List<int> d) {
    if (!Fountain.isFountain(d) || d.length != Fountain.ackSize) return null;
    if (d[6] != complete && d[6] != needMore) return null;
    return FountainAck(
      transferId: (d[3] << 16) | (d[4] << 8) | d[5],
      type: d[6],
      received: (d[7] << 8) | d[8],
      needed: (d[9] << 8) | d[10],
      hash: Uint8List.fromList(d.sublist(11, 19)),
    );
  }

  Uint8List toBytes() {
    final b = BytesBuilder()
      ..add(Fountain.magic)
      ..add([transferId >> 16 & 0xFF, transferId >> 8 & 0xFF, transferId & 0xFF, type])
      ..add([received >> 8 & 0xFF, received & 0xFF, needed >> 8 & 0xFF, needed & 0xFF])
      ..add(hash.sublist(0, 8));
    return b.toBytes();
  }
}

/// The fountain (LT) code the Meshtastic ATAK plugin uses to carry anything
/// too big for one LoRa packet. The data is split into K source blocks; each
/// packet carries the XOR of a pseudo-random handful of them, chosen from a
/// seed in its header, so a receiver can rebuild the data from any
/// sufficiently large set of packets, whichever ones get through.
class Fountain {
  static const List<int> magic = [0x46, 0x54, 0x4E]; // "FTN"
  static const int blockSize = 214;
  static const int headerSize = 11;
  static const int ackSize = 19;

  /// First byte of the transferred data: what the rest is.
  static const int typeCot = 0x00;
  static const int typeFile = 0x01;

  static bool isFountain(List<int> d) => d.length >= 3 && d[0] == magic[0] && d[1] == magic[1] && d[2] == magic[2];

  /// Number of source blocks for [length] bytes.
  static int blockCount(int length) => (length + blockSize - 1) ~/ blockSize;

  /// How many coded blocks a sender transmits up front for [k] source blocks.
  static int sendCount(int k) {
    final overhead = k <= 10 ? 0.50 : (k <= 50 ? 0.25 : 0.15);
    return (k * (1 + overhead)).ceil();
  }

  static int seedFor(int transferId, int index) => (transferId * 31337 + index * 7919) & 0xFFFF;

  static Uint8List hash(List<int> data) => Uint8List.fromList(sha256.convert(data).bytes.sublist(0, 8));

  static final Map<int, Float64List> _cdfs = {};

  /// Cumulative robust soliton distribution over degrees 1..k (index 0 unused).
  /// The order of operations mirrors the plugin so the doubles come out equal.
  static Float64List _cdf(int k) => _cdfs.putIfAbsent(k, () {
        const c = 0.1, delta = 0.5;
        final rho = Float64List(k + 1), tau = Float64List(k + 1);
        rho[1] = 1.0 / k;
        for (var d = 2; d <= k; d++) {
          rho[d] = 1.0 / (d * (d - 1));
        }
        final s = c * math.log(k / delta) * math.sqrt(k);
        final threshold = (k / s).floor();
        for (var d = 1; d <= k; d++) {
          if (d < threshold) {
            tau[d] = s / (k * d);
          } else if (d == threshold) {
            tau[d] = s * math.log(s / delta) / k;
          }
        }
        var z = 0.0;
        final mu = Float64List(k + 1);
        for (var d = 1; d <= k; d++) {
          mu[d] = rho[d] + tau[d];
          z += mu[d];
        }
        final cdf = Float64List(k + 1);
        var cumulative = 0.0;
        for (var d = 1; d <= k; d++) {
          cumulative += mu[d] / z;
          cdf[d] = cumulative;
        }
        return cdf;
      });

  /// Which source blocks the block with [seed] combines, in ascending order.
  static List<int> indices(int seed, int k, int transferId) {
    final rng = JavaRandom(seed);
    final cdf = _cdf(k);
    final u = rng.nextDouble();
    var degree = k;
    for (var d = 1; d <= k; d++) {
      if (u <= cdf[d]) {
        degree = d;
        break;
      }
    }
    // A transfer's first block always carries exactly one source block, so
    // decoding has somewhere to start.
    if (seed == seedFor(transferId, 0)) degree = 1;
    final picked = <int>{};
    while (picked.length < degree) {
      picked.add(rng.nextInt(k));
    }
    return picked.toList()..sort();
  }

  /// Coded blocks number [from] to [from] + [count] - 1 of a transfer of
  /// [data] (which already starts with its type byte).
  static List<FountainBlock> encode(Uint8List data, int transferId, {int from = 0, required int count}) {
    final k = blockCount(data.length);
    final source = [
      for (var i = 0; i < k; i++)
        Uint8List(blockSize)..setAll(0, data.sublist(i * blockSize, math.min(data.length, (i + 1) * blockSize)))
    ];
    return [
      for (var i = from; i < from + count; i++)
        () {
          final seed = seedFor(transferId, i);
          final payload = Uint8List(blockSize);
          for (final idx in indices(seed, k, transferId)) {
            _xor(payload, source[idx]);
          }
          return FountainBlock(
              transferId: transferId, seed: seed, blockCount: k, totalLength: data.length, payload: payload);
        }()
    ];
  }

  /// Rebuilds the data from [blocks] of one transfer, or returns null when
  /// they are not yet enough.
  static Uint8List? decode(List<FountainBlock> blocks) {
    if (blocks.isEmpty) return null;
    final k = blocks.first.blockCount, total = blocks.first.totalLength, id = blocks.first.transferId;
    final decoded = List<Uint8List?>.filled(k, null);
    var count = 0;
    final work = <({Set<int> indices, Uint8List payload})?>[
      for (final b in blocks) (indices: indices(b.seed, k, id).toSet(), payload: Uint8List.fromList(b.payload))
    ];
    var progress = true;
    while (progress && count < k) {
      progress = false;
      for (var i = 0; i < work.length; i++) {
        final w = work[i];
        if (w == null) continue;
        // Take out the source blocks already known.
        for (final idx in w.indices.toList()) {
          final known = decoded[idx];
          if (known != null) {
            _xor(w.payload, known);
            w.indices.remove(idx);
          }
        }
        if (w.indices.length == 1) {
          decoded[w.indices.single] = w.payload;
          count++;
          work[i] = null;
          progress = true;
        } else if (w.indices.isEmpty) {
          work[i] = null;
        }
      }
    }
    if (count < k) return null;
    final out = BytesBuilder(copy: false);
    for (final b in decoded) {
      out.add(b!);
    }
    return Uint8List.sublistView(out.takeBytes(), 0, total);
  }

  static void _xor(Uint8List into, Uint8List other) {
    for (var i = 0; i < into.length; i++) {
      into[i] ^= other[i];
    }
  }
}

/// Collects incoming fountain blocks until each transfer can be rebuilt.
class FountainReceiver {
  static const Duration _idle = Duration(minutes: 5);
  static const Duration _keepDone = Duration(minutes: 1);

  final Map<int, _Incoming> _transfers = {};

  /// Adds a block heard from radio [from]. Returns the transfer's data (type
  /// byte first) and how many blocks it took, the one time it completes.
  ({Uint8List data, int blocks})? add(FountainBlock b, int from) {
    final now = DateTime.now();
    _transfers.removeWhere((_, t) => now.difference(t.lastHeard) > (t.done ? _keepDone : _idle));
    var t = _transfers[b.transferId];
    if (t != null && (t.k != b.blockCount || t.total != b.totalLength || t.from != from)) t = null;
    t ??= _transfers[b.transferId] = _Incoming(b.blockCount, b.totalLength, from, now);
    // A finished transfer is remembered for a while so the sender's repeats
    // are not taken for a new one.
    if (t.done || t.blocks.containsKey(b.seed)) return null;
    t.lastHeard = now;
    t.blocks[b.seed] = b;
    if (t.blocks.length < t.k) return null;
    final data = Fountain.decode(t.blocks.values.toList());
    if (data == null) return null;
    t.done = true;
    final n = t.blocks.length;
    t.blocks.clear();
    return (data: data, blocks: n);
  }
}

class _Incoming {
  _Incoming(this.k, this.total, this.from, this.lastHeard);
  final int k;
  final int total;
  final int from;
  DateTime lastHeard;
  bool done = false;
  final Map<int, FountainBlock> blocks = {};
}
