import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

Uint8List decodePcm(dynamic audio) {
  if (audio is String) {
    try {
      final bytes = base64Decode(audio);
      if (bytes.isNotEmpty && bytes.length.isEven) return bytes;
    } on FormatException {
      // Do not include any of the audio in errors.
    }
  }
  throw const FormatException('Expected base64 mono PCM16 audio.');
}

/// Streaming 24 kHz -> 16 kHz PCM16LE. The two fractional delays share one
/// history, so arbitrary WebSocket chunk boundaries do not reset the filter.
class PcmDownsampler {
  static const _length = 41;
  static final _filters = [_filter(0), _filter(0.5)];
  final _history = Int16List(_length);
  int _cursor = 0;
  int _phase = 0;

  static List<double> _filter(double delay) {
    // Windowed sinc, cutoff 7.2 kHz (below the new Nyquist frequency).
    final taps = List.generate(_length, (i) {
      final t = i - (_length - 1) / 2 - delay;
      final sinc = t == 0 ? 0.6 : sin(0.6 * pi * t) / (pi * t);
      return sinc * (0.54 - 0.46 * cos(2 * pi * i / (_length - 1)));
    });
    final gain = taps.reduce((a, b) => a + b);
    return taps.map((v) => v / gain).toList();
  }

  Uint8List convert(Uint8List pcm) {
    final source = ByteData.sublistView(pcm);
    final result = ByteData(((pcm.length + _phase) ~/ 3) * 2);
    var offset = 0;
    for (var i = 0; i < pcm.length; i += 2) {
      _history[_cursor] = source.getInt16(i, Endian.little);
      _cursor = (_cursor + 1) % _length;
      _phase += 2;
      if (_phase < 3) continue;
      _phase -= 3;
      final taps = _filters[_phase];
      var value = 0.0;
      for (var k = 0; k < _length; k++) {
        value += taps[k] * _history[(_cursor + _length - 1 - k) % _length];
      }
      result.setInt16(
        offset,
        value.round().clamp(-32768, 32767),
        Endian.little,
      );
      offset += 2;
    }
    return result.buffer.asUint8List();
  }
}
