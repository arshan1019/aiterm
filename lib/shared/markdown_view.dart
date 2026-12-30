import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../app/theme.dart';
import '../platform/android_env.dart';

/// A block of Markdown, as agents write it.
sealed class MdBlock {
  const MdBlock();
}

class MdParagraph extends MdBlock {
  const MdParagraph(this.text);
  final String text;
}

class MdHeading extends MdBlock {
  const MdHeading(this.level, this.text);
  final int level;
  final String text;
}

/// A list item; [marker] is "•" or "1.".
class MdItem extends MdBlock {
  const MdItem(this.marker, this.text, this.indent);
  final String marker;
  final String text;
  final int indent;
}

class MdCode extends MdBlock {
  const MdCode(this.code, this.language);
  final String code;
  final String? language;
}

class MdQuote extends MdBlock {
  const MdQuote(this.text);
  final String text;
}

/// A table: its header cells, then its rows (as many cells each).
class MdTable extends MdBlock {
  const MdTable(this.header, this.rows);
  final List<String> header;
  final List<List<String>> rows;
}

/// A line across ("---").
class MdRule extends MdBlock {
  const MdRule();
}

final _rule = RegExp(r'^\s*([-*_])(\s*\1){2,}\s*$');
final _tableRule = RegExp(r'^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$');

/// A table row's cells ("\|" is a bar inside one).
List<String> _cells(String line) {
  var row = line.trim();
  if (row.startsWith('|')) row = row.substring(1);
  if (row.endsWith('|') && !row.endsWith(r'\|')) row = row.substring(0, row.length - 1);
  return [for (final cell in row.split(RegExp(r'(?<!\\)\|'))) cell.trim().replaceAll(r'\|', '|')];
}

final _item = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$');
final _heading = RegExp(r'^(#{1,6})\s+(.*)$');
final _fence = RegExp(r'^\s*(```|~~~)\s*([\w+-]*)');

final _parsed = <String, List<MdBlock>>{};

/// [parseMarkdown], remembered for the last few sources: a streaming chat
/// rebuilds every frame, but only the reply being written changes.
List<MdBlock> parsedMarkdown(String source) {
  final hit = _parsed.remove(source);
  if (hit != null) return _parsed[source] = hit;
  if (_parsed.length >= 64) _parsed.remove(_parsed.keys.first);
  return _parsed[source] = parseMarkdown(source);
}

/// Splits Markdown into blocks: fenced code, headings, list items, quotes
/// and paragraphs. An unclosed fence (still streaming) runs to the end.
List<MdBlock> parseMarkdown(String source) {
  final blocks = <MdBlock>[];
  final para = <String>[];
  void flush() {
    if (para.isNotEmpty) blocks.add(MdParagraph(para.join(' ')));
    para.clear();
  }

  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fence = _fence.firstMatch(line);
    if (fence != null) {
      flush();
      final code = <String>[];
      final close = fence.group(1)!;
      i++;
      while (i < lines.length && !lines[i].trimLeft().startsWith(close)) {
        code.add(lines[i]);
        i++;
      }
      final language = fence.group(2)!;
      blocks.add(MdCode(code.join('\n'), language.isEmpty ? null : language));
      continue;
    }
    if (line.contains('|') && i + 1 < lines.length && lines[i + 1].contains('-') && _tableRule.hasMatch(lines[i + 1])) {
      final header = _cells(line);
      if (_cells(lines[i + 1]).length == header.length) {
        flush();
        final rows = <List<String>>[];
        i += 2;
        while (i < lines.length && lines[i].trim().isNotEmpty && lines[i].contains('|')) {
          final cells = _cells(lines[i]);
          rows.add([for (var x = 0; x < header.length; x++) x < cells.length ? cells[x] : '']);
          i++;
        }
        i--;
        blocks.add(MdTable(header, rows));
        continue;
      }
    }
    if (line.trim().isEmpty) {
      flush();
    } else if (_rule.hasMatch(line)) {
      flush();
      blocks.add(const MdRule());
    } else if (_heading.firstMatch(line) case final h?) {
      flush();
      blocks.add(MdHeading(h.group(1)!.length, h.group(2)!.trim()));
    } else if (_item.firstMatch(line) case final m?) {
      flush();
      final marker = m.group(2)!;
      blocks.add(MdItem(RegExp(r'\d').hasMatch(marker) ? marker : '•', m.group(3)!, m.group(1)!.length ~/ 2));
    } else if (line.trimLeft().startsWith('>')) {
      flush();
      blocks.add(MdQuote(line.trimLeft().substring(1).trim()));
    } else if (blocks.isNotEmpty && blocks.last is MdItem && para.isEmpty && line.startsWith('  ')) {
      final last = blocks.removeLast() as MdItem;
      blocks.add(MdItem(last.marker, '${last.text} ${line.trim()}', last.indent));
    } else {
      para.add(line.trim());
    }
  }
  flush();
  return blocks;
}

final _inline = RegExp(r'`([^`]+)`|\[([^\]\n]+)\]\(([^()\s]*(?:\([^()\s]*\)[^()\s]*)*)(?:\s+"[^"]*")?\)|\*\*(.+?)\*\*|__(.+?)__|(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])');

/// Inline Markdown as spans: `code` in mono, **bold**, *italic*, and
/// [links](url): web ones in the accent, made tappable by [onLink]; ones to
/// a file show just their text.
List<InlineSpan> markdownSpans(String text, AppColors c, {TextStyle? base, GestureRecognizer Function(String url)? onLink}) {
  List<InlineSpan> inside(String text) => markdownSpans(text, c, base: base, onLink: onLink);
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in _inline.allMatches(text)) {
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    if (m.group(1) != null) {
      spans.add(TextSpan(text: m.group(1), style: codeStyle(c.text, size: (base?.fontSize ?? 15) - 1).copyWith(backgroundColor: c.surfaceAlt)));
    } else if (m.group(2) case final label?) {
      final url = m.group(3)!;
      if (url.startsWith('http://') || url.startsWith('https://')) {
        // A recognizer covers only its own span's text: the label, plain.
        spans.add(TextSpan(
          text: label.replaceAll(RegExp(r'[`*]'), ''),
          style: TextStyle(color: c.accent, decoration: TextDecoration.underline, decorationColor: c.accent),
          recognizer: onLink?.call(url),
        ));
      } else {
        spans.addAll(inside(label));
      }
    } else if (m.group(4) ?? m.group(5) case final bold?) {
      spans.add(TextSpan(children: inside(bold), style: const TextStyle(fontWeight: FontWeight.w600)));
    } else {
      spans.add(TextSpan(children: inside(m.group(6)!), style: const TextStyle(fontStyle: FontStyle.italic)));
    }
    at = m.end;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return spans;
}

/// Markdown from an agent: prose in the sans, code in mono (the rule:
/// mono means machine text).
class MarkdownView extends StatefulWidget {
  const MarkdownView(this.source, {super.key, this.color});

  final String source;

  /// Text color (muted for thinking); the theme's text when null.
  final Color? color;

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  /// Each block as built: while a reply streams only its last block
  /// changes, so the rest skip rebuilding and layout.
  var _built = <String, Widget>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = {}; // the theme changed
  }

  @override
  void didUpdateWidget(MarkdownView old) {
    super.didUpdateWidget(old);
    if (old.color != widget.color) _built = {};
  }

  /// Links' recognizers, by url (one each, however often a block rebuilds).
  final _links = <String, TapGestureRecognizer>{};

  TapGestureRecognizer _link(String url) =>
      _links[url] ??= TapGestureRecognizer()..onTap = () => AndroidEnv.openUrl(url).ignore();

  @override
  void dispose() {
    for (final link in _links.values) {
      link.dispose();
    }
    super.dispose();
  }

  Widget _block(MdBlock b, double top) {
    final c = context.colors;
    final theme = Theme.of(context).textTheme;
    final color = widget.color;
    final body = theme.bodyLarge!.copyWith(color: color ?? c.text);
    Widget rich(String text, TextStyle style) => Text.rich(TextSpan(style: style, children: markdownSpans(text, c, base: style, onLink: _link)));
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: switch (b) {
        MdParagraph(:final text) => rich(text, body),
        MdHeading(:final level, :final text) =>
          rich(text, (level <= 2 ? theme.titleMedium : theme.titleSmall)!.copyWith(color: color ?? c.text)),
        MdItem(:final marker, :final text, :final indent) => Padding(
            padding: EdgeInsets.only(left: 16.0 * indent),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: marker == '•' ? 18 : 26, child: Text(marker, style: body.copyWith(color: c.textMuted))),
                Expanded(child: rich(text, body)),
              ],
            ),
          ),
        MdQuote(:final text) => Container(
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: c.border, width: 3))),
            child: rich(text, body.copyWith(color: c.textMuted)),
          ),
        MdCode(:final code) => CodeBox(code),
        MdRule() => Divider(height: 1, thickness: 1, color: c.border),
        // As wide as it needs, scrolling sideways like code; long cells wrap.
        MdTable(:final header, :final rows) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder(
                horizontalInside: BorderSide(color: c.border),
                bottom: BorderSide(color: c.border),
              ),
              children: [
                for (final (i, row) in [header, ...rows].indexed)
                  TableRow(
                    children: [
                      for (final cell in row)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 8, 16, 8),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 220),
                            child: rich(
                              cell,
                              theme.bodyMedium!.copyWith(
                                color: color ?? c.text,
                                fontWeight: i == 0 ? FontWeight.w600 : null,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
      },
    );
  }

  static String _signature(MdBlock b) => switch (b) {
        MdParagraph(:final text) => 'p$text',
        MdHeading(:final level, :final text) => 'h$level$text',
        MdItem(:final marker, :final text, :final indent) => 'i$indent$marker $text',
        MdQuote(:final text) => 'q$text',
        MdCode(:final code) => 'c$code',
        MdRule() => 'r',
        MdTable(:final header, :final rows) => 't${[header, ...rows].map((r) => r.join('|')).join('\n')}',
      };

  @override
  Widget build(BuildContext context) {
    final blocks = parsedMarkdown(widget.source);
    final built = <String, Widget>{};
    final children = <Widget>[];
    for (final (i, b) in blocks.indexed) {
      final top = i == 0 ? 0.0 : (b is MdItem && blocks[i - 1] is MdItem ? 4.0 : 10.0);
      final signature = '$top${_signature(b)}';
      children.add(built[signature] ??= _built[signature] ?? _block(b, top));
    }
    _built = built;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

/// Code or command output: mono on a tone step, scrolling sideways rather
/// than wrapping.
class CodeBox extends StatelessWidget {
  const CodeBox(this.code, {super.key, this.maxLines});

  final String code;

  /// Lines shown before the rest is cut (null: all).
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    var text = code;
    if (maxLines != null) {
      final lines = code.split('\n');
      if (lines.length > maxLines!) text = lines.take(maxLines!).join('\n');
    }
    return Container(
      decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(Radii.medium)),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Text(text, style: codeStyle(c.text, size: 12.5)),
      ),
    );
  }
}
