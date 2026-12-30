import 'package:flutter/material.dart';
import '../app/theme.dart';
import 'sheet.dart';

/// One row of an [showActionSheet].
class SheetAction {
  const SheetAction(this.icon, this.label, this.onTap, {this.danger = false, this.accent = false, this.literal = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Can't be undone (delete, discard): red, last, after a divider.
  final bool danger;

  /// The main thing to do here.
  final bool accent;

  /// The label is machine text, like a branch: mono.
  final bool literal;
}

/// The app's one action menu: a bottom sheet titled with what it acts on,
/// groups separated by dividers (pass `null` between them), scrolling
/// when long. The sheet closes before the chosen action runs.
///
/// Every menu reads in the same order: open or go somewhere, change it,
/// then (after a divider) close, remove or delete it.
Future<void> showActionSheet(BuildContext context, {required String title, required List<SheetAction?> actions}) =>
    showAppSheet<void>(
      context,
      title: title,
      inset: false,
      builder: (sheet) {
        final c = sheet.colors;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final a in actions)
              if (a == null)
                Divider(height: 8, color: c.border)
              else
                ListTile(
                  leading: Icon(a.icon, size: 20, color: a.danger ? c.danger : (a.accent ? c.accent : c.textMuted)),
                  title: Text(
                    a.label,
                    style: a.literal ? codeStyle(c.text, size: 14) : TextStyle(fontSize: 14, color: a.danger ? c.danger : c.text),
                  ),
                  onTap: () {
                    Navigator.pop(sheet);
                    a.onTap();
                  },
                ),
          ],
        );
      },
    );
