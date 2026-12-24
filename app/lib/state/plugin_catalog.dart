import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'channel_rack.dart';
import 'effects.dart';
import 'hint.dart';
import 'instruments.dart';
import 'mixer.dart';

/// One instrument or effect of the Browser and the Plugin Picker. [id] is
/// stored (favourites): never change it.
@immutable
class PluginEntry {
  /// [add] puts a new channel in the rack as one undo step.
  const PluginEntry.instrument(this.id, this.name, {required this.category, required this.add, this.replace})
      : fxType = 0;

  const PluginEntry.effect(this.id, this.name, {required this.category, required this.fxType})
      : add = null,
        replace = null;

  final String id, name, category;

  /// Effects: the engine's effect type ([FxTypeSpec.id]); else 0.
  final int fxType;
  final FutureOr<void> Function(ChannelRack rack)? add;

  /// Puts it in a channel's place, keeping the notes, as one undo step; false
  /// when that channel has it already. Null: it cannot take a place.
  final bool Function(ChannelRack rack, int channel)? replace;

  bool get isEffect => fxType != 0;
}

const kInstrumentCategory = 'Instrumentos';

final _instruments = <PluginEntry>[
  PluginEntry.instrument('inst.sampler', 'Sampler',
      category: kInstrumentCategory, add: (r) async => await r.addFromPicker()),
  PluginEntry.instrument('inst.synth', kSynthChannelName,
      category: kInstrumentCategory,
      add: (r) => r.addSynthUndoable(),
      replace: (r, id) => r.replaceInstrument(id, null)),
  PluginEntry.instrument('inst.layer', 'Layer', category: kInstrumentCategory, add: (r) => r.addLayer()),
  for (final s in kInstruments)
    PluginEntry.instrument(s.id, s.name,
        category: kInstrumentCategory, add: s.add, replace: (r, id) => r.replaceInstrument(id, s)),
];

/// More entries, shown after the built-in ones of their category.
final extraPluginsProvider = Provider<List<PluginEntry>>((ref) => const []);

/// Every plugin: instruments, then effects by category ([kFxCategories]; a
/// type in none of them goes to 'Outros').
final pluginCatalogProvider = Provider<List<PluginEntry>>((ref) {
  final filed = {for (final c in kFxCategories) ...c.ids};
  PluginEntry fx(FxTypeSpec t, String category) =>
      PluginEntry.effect('fx.${t.id}', t.name, category: category, fxType: t.id);
  final all = [
    ..._instruments,
    for (final c in kFxCategories)
      for (final t in kFxTypes)
        if (c.ids.contains(t.id)) fx(t, c.name),
    for (final t in kFxTypes)
      if (!filed.contains(t.id)) fx(t, 'Outros'),
    ...ref.watch(extraPluginsProvider),
  ];
  // By category, in order of appearance.
  return [
    for (final c in {for (final e in all) e.category})
      for (final e in all)
        if (e.category == c) e,
  ];
});

/// What adding or dropping a plugin does.
class PluginActions {
  PluginActions(this._ref);
  final Ref _ref;

  /// An instrument goes to the rack; an effect to the first free slot of the
  /// selected insert. One undo step. Throws MusianLoadException (Sampler).
  Future<void> add(PluginEntry e) async {
    if (e.add case final add?) {
      await add(_ref.read(channelRackProvider.notifier));
      return;
    }
    final insert = _ref.read(selectedInsertProvider);
    final m = _ref.read(mixerProvider)[insert];
    final slot = m.slots.indexWhere((s) => s.isEmpty);
    final hint = _ref.read(hintProvider.notifier);
    if (slot < 0) return hint.show('Sem slot livre em ${m.name}');
    if (insertEffect(e, insert: insert, slot: slot)) hint.show('${e.name}: ${m.name}, slot ${slot + 1}');
  }

  /// Loads the effect into that slot, replacing what it holds.
  bool insertEffect(PluginEntry e, {required int insert, required int slot}) =>
      e.isEffect && _ref.read(mixerProvider.notifier).setFx(insert, slot, e.fxType);
}

final pluginActionsProvider = Provider<PluginActions>(PluginActions.new);
