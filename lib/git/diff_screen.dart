import 'package:flutter/material.dart';
import '../app/theme.dart';
import 'git_actions.dart';
import 'git_parsers.dart';
import 'git_repo.dart';

/// One file's changes, unified, with old/new line numbers. Stage or
/// unstage it from here.
class DiffScreen extends StatefulWidget {
  const DiffScreen({super.key, required this.repo, required this.change, required this.staged});

  final GitRepo repo;
  final GitChange change;
  final bool staged;

  @override
  State<DiffScreen> createState() => _DiffScreenState();
}

class _DiffScreenState extends State<DiffScreen> {
  late final Future<FileDiff> _diff = widget.repo.diff(widget.change.path, staged: widget.staged);

  final _selection = GlobalKey<SelectionAreaState>();
  var _selected = false;

  Future<void> _toggle() async {
    final repo = widget.repo, path = widget.change.path;
    final ok = await runGit(context, () => widget.staged ? repo.unstage([path]) : repo.stage([path]), repo: repo);
    if (ok && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final path = widget.change.path;
    final slash = path.lastIndexOf('/');
    // Back closes a selection first, then the page.
    return PopScope(
      canPop: !_selected,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _selection.currentState?.selectableRegion
          ?..hideToolbar()
          ..clearSelection();
        setState(() => _selected = false);
      },
      child: Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(path.substring(slash + 1), overflow: TextOverflow.ellipsis),
            if (slash > 0)
              Text(path.substring(0, slash),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textMuted, fontSize: 11, fontWeight: FontWeight.w400)),
          ],
        ),
        actions: [
          TextButton(onPressed: _toggle, child: Text(widget.staged ? 'Unstage' : 'Stage')),
          const SizedBox(width: 4),
        ],
      ),
      body: FutureBuilder<FileDiff>(
        future: _diff,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(child: Text('${snap.error}', style: TextStyle(color: c.danger)));
          }
          final d = snap.data;
          if (d == null) return const SizedBox.expand();
          if (d.binary) return _note(context, 'Binary file changed');
          if (d.hunks.isEmpty) return _note(context, 'No text changes (mode or rename only)');
          // Wide enough for the longest line number, at the text size.
          final longest = [for (final h in d.hunks) for (final l in h.lines) ...[l.oldLine ?? 0, l.newLine ?? 0]]
              .fold(0, (a, b) => a > b ? a : b);
          final gutter = (TextPainter(
            text: TextSpan(text: '$longest', style: codeStyle(c.textMuted, size: 11)),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
          )..layout()).width.ceilToDouble() + 4;
          final rows = <Object>[for (final h in d.hunks) ...[h, ...h.lines]];
          return Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '+${d.added}', style: TextStyle(color: c.success, fontWeight: FontWeight.w600)),
                  const TextSpan(text: '  '),
                  TextSpan(text: '−${d.removed}', style: TextStyle(color: c.danger, fontWeight: FontWeight.w600)),
                ]), style: const TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: SelectionArea(
                  key: _selection,
                  onSelectionChanged: (s) {
                    final selected = s?.plainText.isNotEmpty ?? false;
                    if (selected != _selected) setState(() => _selected = selected);
                  },
                  child: ListView.builder(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: rows.length,
                    itemBuilder: (context, i) => switch (rows[i]) {
                      DiffHunk h => _HunkHeader(header: h.header),
                      DiffLine l => _Line(line: l, gutter: gutter < 30 ? 30 : gutter),
                      _ => const SizedBox.shrink(),
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
      ),
    );
  }

  Widget _note(BuildContext context, String text) =>
      Center(child: Text(text, style: TextStyle(color: context.colors.textMuted, fontSize: 13)));
}

class _HunkHeader extends StatelessWidget {
  const _HunkHeader({required this.header});
  final String header;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      color: c.surfaceAlt,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      margin: const EdgeInsets.only(top: 8),
      child: Text(header, maxLines: 1, overflow: TextOverflow.ellipsis, style: codeStyle(c.textMuted, size: 12)),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.line, required this.gutter});
  final DiffLine line;

  /// The width of each line-number column.
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (Color? bg, String sign, Color signColor) = switch (line.kind) {
      DiffLineKind.added => (c.diffAdded, '+', c.success),
      DiffLineKind.removed => (c.diffRemoved, '−', c.danger),
      DiffLineKind.context => (null, ' ', c.textMuted),
    };
    final numbers = codeStyle(c.textMuted, size: 11);
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: gutter, child: Text('${line.oldLine ?? ''}', textAlign: TextAlign.right, style: numbers)),
          SizedBox(width: gutter, child: Text('${line.newLine ?? ''}', textAlign: TextAlign.right, style: numbers)),
          SizedBox(
            width: 16,
            child: Text(sign, textAlign: TextAlign.center, style: codeStyle(signColor, size: 12)),
          ),
          Expanded(
            child: Text(line.text, style: codeStyle(c.text, size: 12)),
          ),
        ],
      ),
    );
  }
}
