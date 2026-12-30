import 'package:flutter/material.dart';
import '../app/icons.dart';
import '../app/theme.dart';

/// In an editor's place when the file can't be shown as text. An empty
/// editor would look like an empty file, and saving it would destroy it.
class UnreadableFile extends StatelessWidget {
  const UnreadableFile(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.description, size: 40, color: c.textMuted),
            const SizedBox(height: 12),
            Text('Can\'t open $name', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'It isn\'t a text file, or it can\'t be read.',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.textMuted, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
