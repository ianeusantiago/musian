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
