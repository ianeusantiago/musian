import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

/// Flat controls of Configurações. All work with the keyboard: Tab goes
/// through them, Space or Enter presses, the arrows change a value.

/// The keyboard and mouse of one control: [onPress] and, with the arrows,
/// [onStep] (-1 / 1). Disabled without either.
class SettingFocus extends ConsumerStatefulWidget {
  const SettingFocus({super.key, this.onPress, this.onStep, this.hint, this.clickable = true, required this.builder});
  final VoidCallback? onPress;
  final ValueChanged<int>? onStep;
  final String? hint;

  /// The whole control is a button (not a slider, which has its own clicks).
  final bool clickable;
  final Widget Function(BuildContext context, bool hover, bool focused) builder;

  @override
  ConsumerState<SettingFocus> createState() => _SettingFocusState();
}

class _SettingFocusState extends ConsumerState<SettingFocus> {
  bool _hover = false, _focused = false;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final kb = HardwareKeyboard.instance;
    if (e is KeyUpEvent || kb.isControlPressed || kb.isAltPressed || kb.isShiftPressed || kb.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => -1,
      _ => 0,
    };
    if (step != 0 && widget.onStep != null) {
      widget.onStep!(step);
      return KeyEventResult.handled;
    }
    if (widget.onPress != null && (e.logicalKey == LogicalKeyboardKey.space || e.logicalKey == LogicalKeyboardKey.enter)) {
      if (e is KeyDownEvent) widget.onPress!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final on = widget.onPress != null || widget.onStep != null;
    final hints = ref.read(hintProvider.notifier);
    Widget child = Container(
      foregroundDecoration: _focused
          ? BoxDecoration(borderRadius: BorderRadius.circular(4), border: Border.all(color: p.accent, width: 1.5))
          : null,
      child: widget.builder(context, _hover && on, _focused),
    );
    if (widget.clickable) {
      child = GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onPress, child: child);
    }
    return MouseRegion(
      cursor: on && widget.clickable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) {
        setState(() => _hover = true);
        if (widget.hint case final h?) hints.tip(h);
      },
      onExit: (_) {
        setState(() => _hover = false);
        if (widget.hint != null) hints.clear();
      },
      child: Focus(
        canRequestFocus: on,
        skipTraversal: !on,
        onKeyEvent: _key,
        onFocusChange: (f) => setState(() => _focused = f),
        child: Opacity(opacity: on ? 1 : .5, child: child),
      ),
    );
  }
}

/// Caption of a group of rows.
class SettingGroup extends StatelessWidget {
  const SettingGroup(this.title, this.children, {super.key});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title.toUpperCase(), style: TextStyle(fontSize: 9, letterSpacing: 1, color: p.textMuted)),
        Container(height: 1, margin: const EdgeInsets.only(top: 3, bottom: 8), color: p.gridLine),
        ...children,
      ]),
    );
  }
}

/// Name on the left, control on the right, an optional note under it.
class SettingRow extends StatelessWidget {
  const SettingRow(this.label, this.child, {super.key, this.note});
  final String label;
  final Widget child;
  final Widget? note;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final name = Padding(
      padding: const EdgeInsets.only(top: 4, right: 8, bottom: 2),
      child: Text(label, style: TextStyle(fontSize: 12, color: p.text)),
    );
    final value = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      child,
      if (note != null) Padding(padding: const EdgeInsets.only(top: 4), child: note),
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: LayoutBuilder(
        builder: (_, c) => c.maxWidth < 360 // a small window: one above the other
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, value])
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 130, child: name),
                Expanded(child: value),
              ]),
      ),
    );
  }
}

/// Small text under a control; [alert] in the warning colour.
class SettingNote extends StatelessWidget {
  const SettingNote(this.text, {super.key, this.alert = false});
  final String text;
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Text(text, style: TextStyle(fontSize: 11, color: alert ? p.record : p.textMuted));
  }
}

class _Box extends StatelessWidget {
  const _Box({required this.child, required this.hover, this.on = false});
  final Widget child;
  final bool hover, on;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final bg = on ? p.accent : p.panel;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: hover ? Color.lerp(bg, on ? Colors.white : p.accent, .12) : bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: on ? p.accent : p.textMuted.withValues(alpha: .35)),
      ),
      child: DefaultTextStyle.merge(
          style: TextStyle(fontSize: 12, color: on ? Colors.white : p.text), child: child),
    );
  }
}

class SettingButton extends StatelessWidget {
  const SettingButton(this.label, {super.key, required this.onTap, this.hint, this.selected = false});
  final String label;
  final VoidCallback? onTap;
  final String? hint;

  /// One of several choices, this one in force.
  final bool selected;

  @override
  Widget build(BuildContext context) => SettingFocus(
        onPress: onTap,
        hint: hint,
        builder: (_, hover, _) => _Box(hover: hover, on: selected, child: Text(label)),
      );
}

class SettingSwitch extends StatelessWidget {
  const SettingSwitch({super.key, required this.value, required this.label, required this.onChanged, this.hint});
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return SettingFocus(
      onPress: () => onChanged(!value),
      hint: hint,
      builder: (_, hover, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          MenuMark.check(value),
          const SizedBox(width: 6),
          Flexible(child: Text(label, style: TextStyle(fontSize: 12, color: hover ? p.accent : p.text))),
        ]),
      ),
    );
  }
}

/// A slider over [min]..[max]; the arrows move by [step].
class SettingSlider extends StatelessWidget {
  const SettingSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.text,
    required this.onChanged,
    this.hint,
  });
  final double value, min, max, step;
  final String text;
  final ValueChanged<double> onChanged;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    void set(double v) => onChanged((min + ((v - min) / step).round() * step).clamp(min, max));
    return SettingFocus(
      clickable: false,
      hint: hint,
      onStep: (d) => set(value + d * step),
      builder: (_, _, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ThinSlider(value: (value - min) / (max - min), onChanged: (f) => set(min + f * (max - min))),
          const SizedBox(width: 10),
          Text(text, style: musianMono.copyWith(fontSize: 11, color: p.textMuted)),
        ]),
      ),
    );
  }
}

/// A list to choose from. [text] shows what is chosen, listed or not.
class SettingSelect<T> extends StatefulWidget {
  const SettingSelect({super.key, required this.text, required this.items, required this.value, required this.onChanged, this.hint});
  final String text;
  final List<(T, String)> items;
  final T value;
  final ValueChanged<T> onChanged;
  final String? hint;

  @override
  State<SettingSelect<T>> createState() => _SettingSelectState<T>();
}

class _SettingSelectState<T> extends State<SettingSelect<T>> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) => MenuAnchor(
        controller: _menu,
        style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(480, 320))),
        menuChildren: [
          for (final (v, label) in widget.items)
            MenuItemButton(
              leadingIcon: MenuMark.radio(v == widget.value),
              onPressed: () => widget.onChanged(v),
              child: Text(label),
            ),
        ],
        child: SettingFocus(
          onPress: () => _menu.isOpen ? _menu.close() : _menu.open(),
          hint: widget.hint,
          builder: (_, hover, _) => ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 90, maxWidth: 320),
            child: _Box(
              hover: hover,
              child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Flexible(child: Text(widget.text, maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 8),
                const Text('▾', style: TextStyle(fontSize: 10)),
              ]),
            ),
          ),
        ),
      );
}

/// A line (or [lines]) of text that follows [text] when it changes elsewhere
/// (undo, another project). [onChanged] at every key; [onDone] on Enter and
/// when the field is left.
class SettingText extends StatefulWidget {
  const SettingText({super.key, required this.text, this.onChanged, this.onDone, this.lines = 1, this.width, this.maxLength = 200, this.fieldKey});
  final String text;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onDone;
  final int lines, maxLength;
  final double? width;
  final Key? fieldKey;

  @override
  State<SettingText> createState() => _SettingTextState();
}

class _SettingTextState extends State<SettingText> {
  late final _ctl = TextEditingController(text: widget.text);
  late final _focus = FocusNode()..addListener(_left);

  void _left() {
    if (!_focus.hasFocus) _done();
  }

  void _done() {
    widget.onDone?.call(_ctl.text);
    // What was not accepted goes back to what is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _ctl.text != widget.text) _ctl.text = widget.text;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(SettingText old) {
    super.didUpdateWidget(old);
    if (widget.text != old.text && widget.text != _ctl.text) _ctl.text = widget.text;
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_left)
      ..dispose();
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderSide: BorderSide(color: c), borderRadius: BorderRadius.circular(4));
    return SizedBox(
      width: widget.width,
      // The text keys (Delete, Home…) stay here instead of reaching the shell.
      child: DefaultTextEditingShortcuts(
        child: TextField(
          key: widget.fieldKey,
          controller: _ctl,
          focusNode: _focus,
          minLines: widget.lines,
          maxLines: widget.lines,
          maxLength: widget.maxLength,
          style: TextStyle(fontSize: 12, color: p.text),
          cursorColor: p.accent,
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            filled: true,
            fillColor: p.content,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            border: border(p.gridLine),
            enabledBorder: border(p.textMuted.withValues(alpha: .35)),
            focusedBorder: border(p.accent),
          ),
          // Else a click elsewhere would leave the shell without the keyboard.
          onTapOutside: (_) =>
              FocusManager.instance.primaryFocus?.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild),
          onChanged: widget.onChanged,
          onEditingComplete: _done,
        ),
      ),
    );
  }
}
