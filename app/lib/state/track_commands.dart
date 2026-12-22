import 'channel_rack.dart' show CompoundCommand;
import 'history.dart';
import 'project_state.dart';

class ToggleMuteCommand implements EditCommand {
  ToggleMuteCommand(this.trackId);
  final int trackId;

  @override
  bool apply(ProjectState s) {
    s.toggleMute(trackId);
    return true;
  }

  @override
  void revert(ProjectState s) => s.toggleMute(trackId);

  @override
  String get label => 'Mute track';
}

class ToggleSoloCommand implements EditCommand {
  ToggleSoloCommand(this.trackId);
  final int trackId;

  @override
  bool apply(ProjectState s) {
    s.toggleSolo(trackId);
    return true;
  }

  @override
  void revert(ProjectState s) => s.toggleSolo(trackId);

  @override
  String get label => 'Solo track';
}

class RenameTrackCommand implements EditCommand {
  RenameTrackCommand(this.trackId, this.name);
  final int trackId;
  final String name;
  String? _old;

  @override
  bool apply(ProjectState s) {
    final t = s.trackById(trackId);
    if (t == null || t.name == name) return false;
    _old = t.name;
    s.renameTrack(trackId, name);
    return true;
  }

  @override
  void revert(ProjectState s) => s.renameTrack(trackId, _old!);

  @override
  String get label => 'Rename track';
}

typedef TrackProps = ({int colorIndex, bool locked, int group, bool collapsed});

TrackProps trackProps(TrackModel t) =>
    (colorIndex: t.colorIndex, locked: t.locked, group: t.group, collapsed: t.collapsed);

/// Sets any of colour / lock / group / collapse (one undo step); rejected
/// when nothing changes.
class SetTrackPropsCommand implements EditCommand {
  SetTrackPropsCommand(this.trackId, this.label, {this.colorIndex, this.locked, this.group, this.collapsed});
  final int trackId;
  final int? colorIndex, group;
  final bool? locked, collapsed;
  @override
  final String label;
  TrackProps? _old;

  @override
  bool apply(ProjectState s) {
    final t = s.trackById(trackId);
    if (t == null) return false;
    final o = trackProps(t);
    final n = (
      colorIndex: colorIndex ?? o.colorIndex,
      locked: locked ?? o.locked,
      group: group ?? o.group,
      collapsed: collapsed ?? o.collapsed,
    );
    if (n == o) return false;
    _old = o;
    return s.applyTrackProps(trackId, n);
  }

  @override
  void revert(ProjectState s) => s.applyTrackProps(trackId, _old!);
}

/// Puts [trackId] in the group of the track above it (the above track, or
/// its parent); null for the first track or when already grouped there.
SetTrackPropsCommand? groupWithAbove(ProjectModel m, int trackId) {
  final i = m.tracks.indexWhere((t) => t.id == trackId);
  if (i < 1 || m.tracks.any((t) => t.group == trackId)) return null; // no nested groups
  final above = m.tracks[i - 1];
  final parent = above.group != 0 ? above.group : above.id;
  if (m.tracks[i].group == parent) return null;
  return SetTrackPropsCommand(trackId, 'Group track', group: parent);
}

/// Groups tracks [ids] under the topmost one (or its parent), one undo step;
/// a selected parent brings its tracks (no nested groups). Null when nothing
/// would change.
EditCommand? groupTracks(ProjectModel m, Set<int> ids) {
  final picked = [for (final t in m.tracks) if (ids.contains(t.id)) t];
  if (picked.length < 2) return null;
  final parent = picked.first.group != 0 ? picked.first.group : picked.first.id;
  final parts = [
    for (final t in m.tracks)
      if (t.id != parent && t.group != parent && (ids.contains(t.id) || ids.contains(t.group)))
        SetTrackPropsCommand(t.id, 'Group track', group: parent),
  ];
  return parts.isEmpty ? null : CompoundCommand('Group tracks', parts);
}

/// Whether row [i] of [tracks] is hidden by a collapsed group parent.
bool trackHidden(List<TrackModel> tracks, int i) {
  final g = tracks[i].group;
  if (g == 0) return false;
  return tracks.any((t) => t.id == g && t.collapsed);
}

class RouteTrackCommand implements EditCommand {
  RouteTrackCommand(this.trackId, this.from, this.to);
  final int trackId, from, to;

  @override
  bool apply(ProjectState s) => s.applyTrackInsert(trackId, to);

  @override
  void revert(ProjectState s) => s.applyTrackInsert(trackId, from);

  @override
  String get label => 'Route track';
}
