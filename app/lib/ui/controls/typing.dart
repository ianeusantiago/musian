import 'package:flutter/widgets.dart';

/// A text field has the keyboard: window and project shortcuts must wait.
bool get isTypingText {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
}
