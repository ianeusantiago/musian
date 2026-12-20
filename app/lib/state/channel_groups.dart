import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Channel Rack group filter (FL §7.6): null = "Todos", else a group name.
/// A group is the [ChannelModel.group] name its channels share (Alt+G).
class RackGroupFilter extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? group) => state = group;
}

final rackGroupFilterProvider = NotifierProvider<RackGroupFilter, String?>(RackGroupFilter.new);

/// Label of the "every channel" filter entry.
const kAllGroupsLabel = 'Todos';

/// Distinct non-empty group names, in first-seen order.
List<String> groupNames(Iterable<String> groups) => [
      ...{for (final g in groups) if (g.isNotEmpty) g},
    ];

/// "Grupo N" with the smallest N not in [used].
String nextGroupName(Iterable<String> used) {
  final u = used.toSet();
  var n = 1;
  while (u.contains('Grupo $n')) {
    n++;
  }
  return 'Grupo $n';
}

/// Channels selected in the rack (the selection lights; rack menu commands
/// act on them). Ids as recorded; resolve them through `ChannelRack.resolve`.
class RackSelection extends Notifier<Set<int>> {
  @override
  Set<int> build() => const {};

  void set(Set<int> ids) => state = Set.unmodifiable(ids);
  void toggle(int id) => set(state.contains(id) ? ({...state}..remove(id)) : {...state, id});
  void drop(int id) {
    if (state.contains(id)) set({...state}..remove(id));
  }
}

final rackSelectionProvider = NotifierProvider<RackSelection, Set<int>>(RackSelection.new);
