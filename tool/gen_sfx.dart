/// Procedural SFX generator — synthesizes every game sound as a 22.05 kHz
/// mono 16-bit WAV under assets/audio/, so the project needs no downloaded
/// audio assets and the whole soundscape is reproducible from code.
///
///   flutter pub run tool/gen_sfx.dart
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const int sampleRate = 22050;
final math.Random _rng = math.Random(42); // deterministic output

// ---- WAV plumbing -----------------------------------------------------------

Uint8List wavBytes(List<double> samples) {
  final n = samples.length;
  final data = ByteData(44 + n * 2);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  data.setUint32(4, 36 + n * 2, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little); // PCM
  data.setUint16(22, 1, Endian.little); // mono
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  str(36, 'data');
  data.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final v = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    data.setInt16(44 + i * 2, v, Endian.little);
  }
  return data.buffer.asUint8List();
}

List<double> silence(double sec) => List.filled((sec * sampleRate).round(), 0);

/// Mix [src] into [dst] starting at [atSec].
void mixAt(
  List<double> dst,
  List<double> src,
  double atSec, [
  double gain = 1,
]) {
  final off = (atSec * sampleRate).round();
  for (var i = 0; i < src.length && off + i < dst.length; i++) {
    dst[off + i] += src[i] * gain;
  }
}

void normalize(List<double> s, [double peak = 0.92]) {
  var m = 0.0;
  for (final v in s) {
    if (v.abs() > m) m = v.abs();
  }
  if (m < 1e-6) return;
  final g = peak / m;
  for (var i = 0; i < s.length; i++) {
    s[i] *= g;
  }
}

// ---- Building blocks ----------------------------------------------------------

double _envExp(int i, int n, double sharpness) => math.exp(-sharpness * i / n);

/// White noise burst with exponential decay and a one-pole low-pass.
List<double> noiseBurst(
  double sec, {
  double decay = 6,
  double lp = 1.0,
  double gain = 1,
}) {
  final n = (sec * sampleRate).round();
  final out = List<double>.filled(n, 0);
  var y = 0.0;
  for (var i = 0; i < n; i++) {
    final x = _rng.nextDouble() * 2 - 1;
    y += lp * (x - y); // lp=1 -> raw noise, smaller -> darker
    out[i] = y * _envExp(i, n, decay) * gain;
  }
  return out;
}

/// Sine sweep from f0 to f1 with exponential amplitude decay.
List<double> sweep(
  double sec,
  double f0,
  double f1, {
  double decay = 5,
  double gain = 1,
}) {
  final n = (sec * sampleRate).round();
  final out = List<double>.filled(n, 0);
  var phase = 0.0;
  for (var i = 0; i < n; i++) {
    final t = i / n;
    final f = f0 + (f1 - f0) * t;
    phase += 2 * math.pi * f / sampleRate;
    out[i] = math.sin(phase) * _envExp(i, n, decay) * gain;
  }
  return out;
}

/// Plain tone with attack/decay envelope.
List<double> tone(
  double sec,
  double freq, {
  double attack = 0.005,
  double decay = 8,
  double gain = 1,
  int harmonics = 1,
}) {
  final n = (sec * sampleRate).round();
  final aN = (attack * sampleRate).round().clamp(1, n);
  final out = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    var v = 0.0;
    for (var h = 1; h <= harmonics; h++) {
      v += math.sin(2 * math.pi * freq * h * i / sampleRate) / h;
    }
    final env = (i < aN ? i / aN : _envExp(i - aN, n - aN, decay));
    out[i] = v * env * gain;
  }
  return out;
}

// ---- The actual sounds ------------------------------------------------------

/// Assault-rifle report built in perceptual layers: a very short muzzle crack,
/// a mid/low pressure wave, receiver resonance, an action clack, and a small
/// reflected tail. [colour] changes the resonances and timing just enough that
/// automatic fire does not sound like one identical sample being retriggered.
///
/// The first variant deliberately makes the same three random-noise requests
/// as the old `shot()` implementation. This keeps the generator's seeded RNG
/// aligned, so regenerating the new gunshots does not alter unrelated SFX.
List<double> rifleShot(int colour, {bool distant = false}) {
  final pitch = [0.96, 1.0, 1.045][colour % 3];
  final crack = noiseBurst(
    0.09,
    decay: distant ? 7 : 15,
    lp: distant ? 0.22 : 0.96,
  );
  final pressure = noiseBurst(
    0.14,
    decay: distant ? 4.5 : 7,
    lp: distant ? 0.055 : 0.18,
  );
  final action = noiseBurst(0.02, decay: 8, lp: distant ? 0.18 : 0.72);
  final s = silence(distant ? 0.38 : 0.24);

  if (distant) {
    // Air absorbs the bright transient first. The delayed low reflections
    // carry much of the identity of far-away battlefield gunfire.
    mixAt(s, crack, 0.004, 0.36);
    mixAt(s, pressure, 0.008, 1.0);
    mixAt(s, sweep(0.22, 145 * pitch, 38, decay: 5.2), 0.006, 0.9);
    mixAt(s, tone(0.18, 205 * pitch, decay: 7, gain: 0.35), 0.012);
    mixAt(s, pressure, 0.095 + colour * 0.009, 0.31);
    mixAt(s, crack, 0.14 + colour * 0.006, 0.08);
    mixAt(s, action, 0.18, 0.08);
    normalize(s, 0.82);
    return s;
  }

  // The close report stays short enough to remain articulate at 600 RPM.
  mixAt(s, crack, 0, 0.92);
  mixAt(s, pressure, 0.002, 0.82);
  mixAt(s, sweep(0.14, 235 * pitch, 48, decay: 7), 0.001, 1.0);
  mixAt(
    s,
    tone(
      0.075,
      710 * pitch,
      attack: 0.001,
      decay: 11,
      gain: 0.32,
      harmonics: 3,
    ),
    0.003,
  );
  mixAt(
    s,
    tone(0.1, 315 * pitch, attack: 0.001, decay: 8, gain: 0.28, harmonics: 2),
    0.006,
  );
  mixAt(s, action, 0.064 + colour * 0.003, 0.34);
  mixAt(s, pressure, 0.092 + colour * 0.004, 0.13); // nearby reflection
  normalize(s, 0.9);
  return s;
}

/// Crisp high tick — your shot connected.
List<double> hitmarker() {
  final s = silence(0.07);
  mixAt(s, tone(0.05, 2600, decay: 14, gain: 0.8), 0);
  mixAt(s, tone(0.035, 3900, decay: 16, gain: 0.4), 0.004);
  normalize(s, 0.7);
  return s;
}

/// Meaty low thud — you took a hit.
List<double> hurt() {
  final s = silence(0.22);
  mixAt(s, sweep(0.2, 150, 55, decay: 5), 0, 1.0);
  mixAt(s, noiseBurst(0.12, decay: 7, lp: 0.25), 0, 0.5);
  normalize(s, 0.85);
  return s;
}

/// Dry click — trigger pulled on an empty magazine.
List<double> dryFire() {
  final s = silence(0.06);
  mixAt(s, noiseBurst(0.015, decay: 4, lp: 0.9), 0, 0.6);
  mixAt(s, tone(0.03, 1400, decay: 18, gain: 0.35), 0.008);
  normalize(s, 0.5);
  return s;
}

/// Magazine out + in: two mechanical clacks with a gap.
List<double> reload() {
  final s = silence(0.5);
  mixAt(s, noiseBurst(0.03, decay: 6, lp: 0.5), 0.0, 0.7);
  mixAt(s, tone(0.04, 700, decay: 14, gain: 0.4), 0.005);
  mixAt(s, noiseBurst(0.04, decay: 6, lp: 0.6), 0.3, 0.9);
  mixAt(s, tone(0.05, 950, decay: 12, gain: 0.5), 0.31);
  normalize(s, 0.65);
  return s;
}

/// Soft short scuff for footsteps.
List<double> step() {
  final s = silence(0.09);
  mixAt(s, noiseBurst(0.07, decay: 8, lp: 0.18), 0, 1.0);
  normalize(s, 0.4);
  return s;
}

/// Descending three-note death sting.
List<double> death() {
  final s = silence(0.7);
  mixAt(s, tone(0.22, 220, decay: 6, harmonics: 3, gain: 0.7), 0);
  mixAt(s, tone(0.22, 174, decay: 6, harmonics: 3, gain: 0.7), 0.18);
  mixAt(s, tone(0.34, 116, decay: 5, harmonics: 3, gain: 0.8), 0.36);
  normalize(s, 0.8);
  return s;
}

/// Rising two-note chirp — back in the fight.
List<double> respawn() {
  final s = silence(0.4);
  mixAt(s, tone(0.12, 520, decay: 8, gain: 0.6), 0);
  mixAt(s, tone(0.22, 780, decay: 7, gain: 0.7), 0.12);
  normalize(s, 0.7);
  return s;
}

/// Bright two-note fanfare — elimination confirmed.
List<double> kill() {
  final s = silence(0.45);
  mixAt(s, tone(0.12, 660, decay: 7, harmonics: 2, gain: 0.7), 0);
  mixAt(s, tone(0.28, 990, decay: 6, harmonics: 2, gain: 0.8), 0.11);
  normalize(s, 0.8);
  return s;
}

/// Soft UI blip.
List<double> uiClick() {
  final s = silence(0.09);
  mixAt(s, tone(0.07, 880, decay: 10, gain: 0.5), 0);
  normalize(s, 0.5);
  return s;
}

/// 12-second dark ambient loop: two detuned low drones + slow airy noise,
/// amplitude-LFO'd, crossfade-safe (starts and ends at the same phase).
List<double> ambientLoop() {
  const sec = 12.0;
  final n = (sec * sampleRate).round();
  final out = List<double>.filled(n, 0);
  var lpNoise = 0.0;
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    // Loop-periodic LFOs (whole cycles across the loop) so it seams cleanly.
    final lfo1 = 0.5 + 0.5 * math.sin(2 * math.pi * t / sec * 2);
    final lfo2 = 0.5 + 0.5 * math.sin(2 * math.pi * t / sec * 3 + 1.3);
    final drone =
        math.sin(2 * math.pi * 55 * t) * 0.5 +
        math.sin(2 * math.pi * 55.7 * t) * 0.35 +
        math.sin(2 * math.pi * 110.3 * t) * 0.22 * lfo2;
    final x = _rng.nextDouble() * 2 - 1;
    lpNoise += 0.015 * (x - lpNoise);
    out[i] = drone * (0.5 + 0.5 * lfo1) * 0.5 + lpNoise * 2.2 * lfo2;
  }
  normalize(out, 0.4); // quiet by design — it sits under the SFX
  return out;
}

Future<void> main() async {
  final dir = Directory('assets/audio');
  await dir.create(recursive: true);

  final sounds = <String, List<double>>{
    'shot_1': rifleShot(0),
    'hitmarker': hitmarker(),
    'hurt': hurt(),
    'dry': dryFire(),
    'reload': reload(),
    'step': step(),
    'death': death(),
    'respawn': respawn(),
    'kill': kill(),
    'ui': uiClick(),
    'ambient': ambientLoop(),
  };

  // Generate extra variants after the original sound set. Their random draws
  // therefore cannot ripple into hitmarkers, reloads, ambience, and so on.
  sounds.addAll({
    'shot_2': rifleShot(1),
    'shot_3': rifleShot(2),
    'shot_distant_1': rifleShot(0, distant: true),
    'shot_distant_2': rifleShot(2, distant: true),
  });

  var total = 0;
  for (final e in sounds.entries) {
    final bytes = wavBytes(e.value);
    final f = File('${dir.path}/${e.key}.wav');
    await f.writeAsBytes(bytes);
    total += bytes.length;
    stdout.writeln(
      '  ✓ ${f.path}  (${(bytes.length / 1024).toStringAsFixed(1)} KB)',
    );
  }
  stdout.writeln(
    'done — ${sounds.length} sounds, '
    '${(total / 1024).toStringAsFixed(0)} KB total',
  );
}
