import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

/// Uses the platform text edit menu for [ShadInput] on iOS and Android while
/// preserving shadcn's default context menu on desktop.
Widget appInputContextMenuBuilder(
  BuildContext context,
  EditableTextState editableTextState,
) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.iOS:
      if (SystemContextMenu.isSupportedByField(editableTextState)) {
        return SystemContextMenu.editableText(
          editableTextState: editableTextState,
        );
      }
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: editableTextState,
      );
    case TargetPlatform.android:
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: editableTextState,
      );
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return ShadInputState.defaultContextMenuBuilder(
        context,
        editableTextState,
      );
  }
}
