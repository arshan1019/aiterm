import 'package:flutter/material.dart';
import '../app/icons.dart';
import '../app/theme.dart';

/// The ⋮ that opens a row's (or a bar's) menu: the same size, color and
/// touch target everywhere. Its menu is always an action sheet, and rows
/// open the same one on a long press.
class MoreButton extends StatelessWidget {
  const MoreButton({super.key, this.tooltip = 'Actions', required this.onPressed});

  /// Whose actions, when the screen has more than one ⋮ ("Project actions").
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        icon: Icon(AppIcons.moreVert, size: 20, color: context.colors.textMuted),
        onPressed: onPressed,
      );
}
