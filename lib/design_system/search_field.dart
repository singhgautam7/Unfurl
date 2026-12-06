import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/motion/kit.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/palette.dart';
import '../core/theme/typography.dart';
import 'app_icon.dart';
import 'buttons.dart';

/// The pill search field (board 2): 48dp, `surfaceContainer`, 1px outline,
/// 1.5px `primary` while focused, a clear button once there is text, and an
/// optional trailing count ("3 of 14"). All of the pill takes the tap and
/// focuses the field. With [onBack] it leads with a back
/// button instead of the glyph (the header search).
class SearchField extends StatefulWidget {
  const SearchField({
    required this.hint,
    required this.onChanged,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.trailing,
    this.onSubmitted,
    this.height = 48,
    this.onBack,
    this.onClose,
    this.focusRing = true,
    super.key,
  });

  final String hint;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final Widget? trailing;
  final double height;
  final VoidCallback? onBack;

  /// A field that lives in its own bar (reader search): the trailing x is always there, clears first and,
  /// with nothing left to clear, calls this.
  final VoidCallback? onClose;

  /// False keeps the outline neutral while focused.
  final bool focusRing;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  late final TextEditingController _controller = widget.controller ?? TextEditingController();
  late final FocusNode _focus = widget.focusNode ?? FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_rebuild);
    _controller.addListener(_rebuild);
  }

  void _rebuild() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_rebuild);
    _controller.removeListener(_rebuild);
    if (widget.controller == null) _controller.dispose();
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final UnfurlColors c = context.colors;
    final bool focused = _focus.hasFocus && widget.focusRing;
    final TextStyle text = UnfurlType.body.copyWith(height: 1.3, color: c.onSurface);
    final double line = MediaQuery.textScalerOf(context).scale(text.fontSize ?? 15) * (text.height ?? 1.3);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _focus.requestFocus,
      child: AnimatedContainer(
        duration: Motion.isOff(context) ? Duration.zero : Motion.fxFast,
        curve: Motion.curveEffects,
        constraints: BoxConstraints(minHeight: widget.height),
        padding: EdgeInsets.only(
          left: widget.onBack == null ? 18 : 0,
          right: _controller.text.isEmpty && widget.trailing == null && widget.onClose == null ? 18 : 2,
        ),
        decoration: BoxDecoration(color: c.surfaceContainer, borderRadius: BorderRadius.circular(widget.height)),
        // Painted over, so the ring takes no room and the pill stays 48dp.
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.height),
          border: Border.all(color: focused ? c.primary : c.outline, width: focused ? 1.5 : 1),
        ),
        child: Row(
          spacing: widget.onBack == null ? 12 : 0,
          children: <Widget>[
            if (widget.onBack == null)
              AppIcon(AppIcons.search, color: c.icon)
            else
              AppIconButton(
                icon: AppIcons.back,
                filled: false,
                semanticLabel: 'Close search',
                onPressed: widget.onBack,
              ),
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: widget.autofocus,
                onChanged: widget.onChanged,
                onSubmitted: widget.onSubmitted,
                textInputAction: TextInputAction.search,
                textAlignVertical: TextAlignVertical.center,
                style: text,
                cursorColor: c.primary,
                decoration: InputDecoration(
                  isCollapsed: true,
                  // Fills the pill, so all of it takes the tap, not just the line.
                  contentPadding: EdgeInsets.symmetric(
                    vertical: math.max(0, (widget.height - line.ceilToDouble()) / 2),
                  ),
                  border: InputBorder.none,
                  hintText: widget.hint,
                  hintStyle: UnfurlType.body.copyWith(height: 1.3, color: c.onSurfaceVariant),
                ),
              ),
            ),
            ?widget.trailing,
            if (_controller.text.isNotEmpty || widget.onClose != null)
              AppIconButton(
                icon: AppIcons.close,
                filled: false,
                semanticLabel: _controller.text.isEmpty ? 'Close search' : 'Clear search',
                onPressed: () {
                  if (_controller.text.isEmpty) return widget.onClose?.call();
                  _controller.clear();
                  widget.onChanged('');
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Takes the keyboard down and forgets which field held focus. A route keeps
/// its focused field and gives it focus back when it is on top again, so a
/// field left focused under a sheet or a pushed page would reopen the keyboard
/// when that route pops.
void dismissKeyboard() {
  FocusManager.instance.primaryFocus?.unfocus();
  // Also hides an IME the platform kept up (a field that lost its focus node before the pop).
  unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
}

/// Back while search is open. With the keyboard up (a window inset) it only puts the keyboard away, as Android's
/// own Back does when the IME takes the key; some devices hand the key to the app as well, and one press must
/// not do both. With the keyboard away it runs [close]. Every viewer's search `PopScope` calls this.
void searchBack(BuildContext context, VoidCallback close) {
  if (View.of(context).viewInsets.bottom > 0) return dismissKeyboard();
  close();
}

/// Keeps the text field's focus (and so its keyboard) through [action]: whatever the action does, a field that had
/// focus when it started has it when it ends. For the controls beside a search field (previous, next).
void keepingFocus(VoidCallback action) {
  final FocusNode? field = FocusManager.instance.primaryFocus;
  final bool text = field?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
  action();
  if (!text) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (field != null && field.context?.mounted == true && !field.hasFocus) field.requestFocus();
  });
}

/// A [TextEditingController] that lives as long as the widget: for text fields
/// in sheets and dialogs, whose content outlives the call that showed them
/// (it is still on screen while the sheet animates away).
class TextControllerScope extends StatefulWidget {
  const TextControllerScope({required this.builder, this.initial, super.key});

  final String? initial;
  final Widget Function(BuildContext context, TextEditingController controller) builder;

  @override
  State<TextControllerScope> createState() => _TextControllerScopeState();
}

class _TextControllerScopeState extends State<TextControllerScope> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// Closing the sheet (any pop) puts the keyboard away with it.
  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (bool didPop, Object? result) {
      if (didPop) dismissKeyboard();
    },
    child: widget.builder(context, _c),
  );
}
