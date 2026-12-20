import 'notes.dart' show kRootPitch;

/// Per-step properties (engine `MusianStepEx`): the Graph Editor lanes.
/// Defaults reproduce a plain step bit-identically.
class StepProps {
  const StepProps({
    this.pitch = kStepDefaultPitch,
    this.velocity = kStepDefaultVelocity,
    this.release = kStepDefaultRelease,
    this.fine = 0,
    this.modX = 0,
    this.modY = 0,
    this.pan = 0,
    this.shift = 0,
    this.rep = 0,
  });

  /// 0..127 (72 = C5, the root).
  final int pitch;

  /// 0..1 each.
  final double velocity, release;

  /// -1..1 (±100 cents / ±full).
  final double fine, modX, modY, pan;

  /// 0..1 of a step (delays the onset).
  final double shift;

  /// FL "Rep": 0/1 = one hit, N (2..8) evenly spaced hits inside the step.
  final int rep;

  bool get isDefault => this == kStepDefaults;

  StepProps copyWith({
    int? pitch,
    double? velocity,
    double? release,
    double? fine,
    double? modX,
    double? modY,
    double? pan,
    double? shift,
    int? rep,
  }) =>
      StepProps(
        pitch: pitch ?? this.pitch,
        velocity: velocity ?? this.velocity,
        release: release ?? this.release,
        fine: fine ?? this.fine,
        modX: modX ?? this.modX,
        modY: modY ?? this.modY,
        pan: pan ?? this.pan,
        shift: shift ?? this.shift,
        rep: rep ?? this.rep,
      );

  @override
  bool operator ==(Object other) =>
      other is StepProps &&
      other.pitch == pitch &&
      other.velocity == velocity &&
      other.release == release &&
      other.fine == fine &&
      other.modX == modX &&
      other.modY == modY &&
      other.pan == pan &&
      other.shift == shift &&
      other.rep == rep;

  @override
  int get hashCode => Object.hash(pitch, velocity, release, fine, modX, modY, pan, shift, rep);

  /// Only the non-default fields (the `.musian` step record).
  Map<String, Object?> toJson() => {
        if (pitch != kStepDefaultPitch) 'pitch': pitch,
        if (velocity != kStepDefaultVelocity) 'vel': velocity,
        if (release != kStepDefaultRelease) 'rel': release,
        if (fine != 0) 'fine': fine,
        if (modX != 0) 'modX': modX,
        if (modY != 0) 'modY': modY,
        if (pan != 0) 'pan': pan,
        if (shift != 0) 'shift': shift,
        if (rep != 0) 'rep': rep,
      };

  /// Missing / non-numeric fields → defaults; values clamped to range.
  static StepProps fromJson(Map m) {
    double d(String k, double def, double lo, double hi) {
      final v = m[k];
      return v is num && v.isFinite ? v.toDouble().clamp(lo, hi) : def;
    }

    int i(String k, int def, int lo, int hi) {
      final v = m[k];
      return v is num && v.isFinite ? v.round().clamp(lo, hi) : def;
    }

    return StepProps(
      pitch: i('pitch', kStepDefaultPitch, 0, 127),
      velocity: d('vel', kStepDefaultVelocity, 0, 1),
      release: d('rel', kStepDefaultRelease, 0, 1),
      fine: d('fine', 0, -1, 1),
      modX: d('modX', 0, -1, 1),
      modY: d('modY', 0, -1, 1),
      pan: d('pan', 0, -1, 1),
      shift: d('shift', 0, 0, 1),
      rep: i('rep', 0, 0, kStepMaxRep),
    );
  }
}

const kStepDefaultPitch = kRootPitch;
const kStepDefaultVelocity = 0.78;
const kStepDefaultRelease = 0.5;
const kStepMaxRep = 8;
const kStepDefaults = StepProps();

/// Graph Editor lanes (FL §7.1), in tab order.
enum StepLane { note, velocity, release, fine, modX, modY, shift, pan, rep }

/// Tab label (Portuguese).
String stepLaneLabel(StepLane l) => switch (l) {
      StepLane.note => 'Nota',
      StepLane.velocity => 'Vel',
      StepLane.release => 'Rel',
      StepLane.fine => 'Fino',
      StepLane.modX => 'Mod X',
      StepLane.modY => 'Mod Y',
      StepLane.shift => 'Shift',
      StepLane.pan => 'Pan',
      StepLane.rep => 'Rep',
    };

/// [l]'s value of [s] as 0..1 (bar height).
double stepLaneNorm(StepLane l, StepProps s) => switch (l) {
      StepLane.note => s.pitch / 127,
      StepLane.velocity => s.velocity,
      StepLane.release => s.release,
      StepLane.fine => (s.fine + 1) / 2,
      StepLane.modX => (s.modX + 1) / 2,
      StepLane.modY => (s.modY + 1) / 2,
      StepLane.shift => s.shift,
      StepLane.pan => (s.pan + 1) / 2,
      StepLane.rep => s.rep / kStepMaxRep,
    };

/// [s] with lane [l] set from 0..1 [v]. The Note lane is free (no
/// snap-to-scale: plan 21 decision); whole lanes round.
StepProps stepLaneSet(StepLane l, StepProps s, double v) {
  final x = v.isFinite ? v.clamp(0.0, 1.0) : 0.0;
  double bi() => x * 2 - 1;
  return switch (l) {
    StepLane.note => s.copyWith(pitch: (x * 127).round()),
    StepLane.velocity => s.copyWith(velocity: x),
    StepLane.release => s.copyWith(release: x),
    StepLane.fine => s.copyWith(fine: bi()),
    StepLane.modX => s.copyWith(modX: bi()),
    StepLane.modY => s.copyWith(modY: bi()),
    StepLane.shift => s.copyWith(shift: x),
    StepLane.pan => s.copyWith(pan: bi()),
    StepLane.rep => s.copyWith(rep: (x * kStepMaxRep).round()),
  };
}

/// [s] with lane [l] back to its default (Alt+click).
StepProps stepLaneReset(StepLane l, StepProps s) => switch (l) {
      StepLane.note => s.copyWith(pitch: kStepDefaultPitch),
      StepLane.velocity => s.copyWith(velocity: kStepDefaultVelocity),
      StepLane.release => s.copyWith(release: kStepDefaultRelease),
      StepLane.fine => s.copyWith(fine: 0),
      StepLane.modX => s.copyWith(modX: 0),
      StepLane.modY => s.copyWith(modY: 0),
      StepLane.shift => s.copyWith(shift: 0),
      StepLane.pan => s.copyWith(pan: 0),
      StepLane.rep => s.copyWith(rep: 0),
    };
