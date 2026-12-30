import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_thinking_orbs/flutter_thinking_orbs.dart';

import '../../app/icons.dart';
import '../../app/navigation.dart';
import '../../app/services.dart';
import '../../app/theme.dart';
import '../../platform/haptics.dart';
import '../../shared/action_sheet.dart';
import '../../shared/line_diff.dart';
import '../../shared/markdown_view.dart';
import '../../shared/more_button.dart';
import '../../shared/scrolling_tabs.dart';
import '../../shared/sheet.dart';
import '../acp/agent_chat.dart';
import '../acp/attachments.dart';
import 'chat_sliver.dart';
import 'history_screen.dart';

import 'dart:io';

/// An agent as blocks: each message, tool call and plan is its own block,
/// with the agent's permission requests pinned above the message box.
class BlocksView extends StatelessWidget {
  const BlocksView({
    super.key,
    required this.chats,
    required this.chat,
    required this.onSelect,
    required this.onNew,
    required this.onTerminal,
    required this.onClose,
  });

  /// The project's chats (a chip each when there are several).
  final List<AgentChat> chats;
  final AgentChat chat;
  final ValueChanged<AgentChat> onSelect;

  /// Another agent or a terminal in this project.
  final VoidCallback onNew;

  /// The agent's own UI in a terminal (and where sign-in happens).
  final ValueChanged<AgentChat> onTerminal;
  final ValueChanged<AgentChat> onClose;

  @override
  Widget build(BuildContext context) {
    return _ChatHaptics(
      chat: chat,
      child: ListenableBuilder(
        listenable: chat,
        builder: (context, _) => LayoutBuilder(
          // The room this view really has (the keyboard already taken off).
          builder: (context, box) {
            final ask = chat.asks.firstOrNull;
            final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
            // Typing an answer, or just short of room (landscape): the card
            // gets it all. The message box can't send while the agent waits,
            // and keeps its draft.
            final answering = ask != null && (keyboard || box.maxHeight < _askNeedsRoom);
            final tabs = !answering && box.maxHeight >= _tabsNeedRoom;
            // Room for the tabs and a little of the chat (the / list scrolls).
            final composerRoom = tabs ? box.maxHeight * 0.7 : box.maxHeight;
            return Column(
              children: [
                if (tabs)
                  _ChatTabs(
                    chat: chat,
                    chats: chats,
                    onSelect: onSelect,
                    onNew: onNew,
                    onTerminal: onTerminal,
                    onClose: onClose,
                  ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, room) => Column(
                      children: [
                        Expanded(child: _body(context)),
                        if (ask != null)
                          ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: answering ? room.maxHeight : room.maxHeight * 0.6),
                            child: switch (ask) {
                              PermissionRequest() => _PermissionCard(key: ObjectKey(ask), chat: chat, request: ask),
                              QuestionRequest() => _QuestionCard(key: ObjectKey(ask), chat: chat, request: ask),
                            },
                          ),
                      ],
                    ),
                  ),
                ),
                // Its conversation stays above; one that never started says
                // so in its place.
                if (chat.state == ChatState.failed && chat.entries.isNotEmpty)
                  _StoppedCard(chat: chat, onTerminal: () => onTerminal(chat)),
                Offstage(
                  offstage: answering,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: composerRoom),
                    child: _Composer(key: ValueKey(chat), chat: chat, room: composerRoom),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Below this (landscape, keyboard up) the message box needs the tabs' room.
  static const _tabsNeedRoom = 240.0;

  /// Below this a card and the message box don't both fit.
  static const _askNeedsRoom = 360.0;

  Widget _body(BuildContext context) {
    final c = context.colors;
    switch (chat.state) {
      // Only an install is worth a wait screen; starting happens behind a
      // usable chat (a message typed meanwhile goes out when it's up).
      case ChatState.preparing when chat.detail != null && chat.entries.isEmpty:
        return _Centered(
          children: [
            const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(height: 16),
            Text('Setting up ${chat.name}', style: Theme.of(context).textTheme.titleSmall),
            if (chat.detail case final d?) ...[
              const SizedBox(height: 8),
              Text(
                d,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: codeStyle(c.textMuted, size: 12),
              ),
            ],
          ],
        );
      case ChatState.signedOut:
        return _Centered(
          children: [
            Icon(AppIcons.login, size: 32, color: c.textMuted),
            const SizedBox(height: 12),
            Text('Sign in to ${chat.name}', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 20),
            FilledButton(onPressed: () => onTerminal(chat), child: const Text('Sign in')),
            TextButton(onPressed: chat.start, child: const Text('Retry')),
          ],
        );
      case ChatState.failed when chat.entries.isEmpty:
        return _Centered(
          children: [
            Icon(AppIcons.error, fill: 1, size: 32, color: c.danger),
            const SizedBox(height: 12),
            Text('${chat.name} didn\'t start', style: Theme.of(context).textTheme.titleMedium),
            if (chat.detail case final d?) ...[
              const SizedBox(height: 8),
              Text(
                d,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: codeStyle(c.danger, size: 12),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(onPressed: chat.start, child: const Text('Retry')),
            TextButton(onPressed: () => onTerminal(chat), child: const Text('Open in terminal')),
          ],
        );
      default:
        return _Entries(key: ObjectKey(chat), chat: chat);
    }
  }
}

/// The agent stopped mid-chat: why, and a way back to the conversation.
class _StoppedCard extends StatelessWidget {
  const _StoppedCard({required this.chat, required this.onTerminal});
  final AgentChat chat;
  final VoidCallback onTerminal;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.large),
          side: BorderSide(color: c.danger, width: 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(AppIcons.error, fill: 1, size: 18, color: c.danger),
                  const SizedBox(width: 10),
                  Expanded(child: Text('${chat.name} stopped', style: Theme.of(context).textTheme.titleSmall)),
                ],
              ),
              if (chat.detail case final d?)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 6),
                  child: Text(
                    d,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: codeStyle(c.textMuted, size: 12),
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: c.textMuted),
                    onPressed: onTerminal,
                    child: const Text('Open in terminal'),
                  ),
                  TextButton(onPressed: chat.start, child: const Text('Retry')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

/// The project's chats as tabs, like the terminal's (Material secondary
/// tabs; Cursor's chat tabs): a dot when one works (accent) or waits for
/// you (amber), × on the active one; tap it (or long-press any) for its
/// menu. New and History at the end.
class _ChatTabs extends StatelessWidget {
  const _ChatTabs({
    required this.chat,
    required this.chats,
    required this.onSelect,
    required this.onNew,
    required this.onTerminal,
    required this.onClose,
  });

  final AgentChat chat;
  final List<AgentChat> chats;
  final ValueChanged<AgentChat> onSelect;
  final VoidCallback onNew;
  final ValueChanged<AgentChat> onTerminal;
  final ValueChanged<AgentChat> onClose;

  void _menu(BuildContext context, AgentChat of) {
    showActionSheet(
      context,
      title: of.name,
      actions: [
        SheetAction(AppIcons.terminal, 'Open in terminal', () => onTerminal(of)),
        SheetAction(AppIcons.refresh, 'Clear chat', of.restart),
        null,
        SheetAction(AppIcons.close, 'Close', () => onClose(of)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      height: 44,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ScrollingTabs(
              active: chat,
              tabs: [
                for (final other in chats)
                  (
                    other,
                    _ChatTab(
                      chat: other,
                      active: other == chat,
                      onTap: () => other == chat ? _menu(context, other) : onSelect(other),
                      onLongPress: () {
                        Haptics.longPress();
                        _menu(context, other);
                      },
                      onClose: () => onClose(other),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: 42,
            child: IconButton(
              tooltip: 'History',
              iconSize: 20,
              icon: Icon(AppIcons.history, color: c.textMuted),
              onPressed: () => openChatHistory(context, cwd: chat.cwd, agent: chat.agent.id),
            ),
          ),
          SizedBox(
            width: 42,
            child: IconButton(
              tooltip: 'New tab',
              iconSize: 20,
              icon: Icon(AppIcons.add, color: c.textMuted),
              onPressed: onNew,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatTab extends StatelessWidget {
  const _ChatTab({
    required this.chat,
    required this.active,
    required this.onTap,
    required this.onLongPress,
    required this.onClose,
  });
  final AgentChat chat;
  final bool active;
  final VoidCallback onTap, onLongPress, onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: chat,
      builder: (context, _) {
        final waiting = chat.asks.isNotEmpty;
        final working = chat.busy || chat.state == ChatState.starting || chat.state == ChatState.preparing;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Semantics(
            button: true,
            selected: active,
            label: chat.name,
            child: GestureDetector(
              onTap: onTap,
              onLongPress: onLongPress,
              child: AnimatedContainer(
                duration: Motion.standard,
                curve: Motion.enter,
                padding: const EdgeInsets.only(left: 10, right: 4),
                decoration: BoxDecoration(
                  color: active ? c.surface : c.bg,
                  borderRadius: BorderRadius.circular(Radii.medium),
                  border: Border.all(color: active ? c.border : c.bg, width: 0.5),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (waiting || working) ...[
                      Semantics(
                        label: waiting ? 'Needs input' : 'Working',
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: waiting ? c.warning : c.accent),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      chat.name,
                      style: TextStyle(
                        color: active ? c.text : c.textMuted,
                        fontSize: 12,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                    if (active)
                      Semantics(
                        button: true,
                        label: 'Close ${chat.name}',
                        excludeSemantics: true,
                        onTap: onClose,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onClose,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(10, 9, 8, 9),
                            child: Icon(AppIcons.close, size: 16, color: c.textMuted),
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 6, height: 26),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A setting in the message box (mode, model): its value and a caret, the
/// label truncating before the row overflows.
class _OptionChip extends StatelessWidget {
  const _OptionChip({required this.label, required this.tooltip, required this.onPressed});
  final String label, tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: tooltip,
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: c.textMuted,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(48, 40),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
            ),
            const SizedBox(width: 2),
            const Icon(AppIcons.expandMore, size: 18),
          ],
        ),
      ),
    );
  }
}

/// The model, and any other setting the agent offers (effort…), in one
/// sheet, each a group of choices.
void _chooseSettings(BuildContext context, AgentChat chat) {
  showAppSheet<void>(
    context,
    title: 'Model',
    inset: false,
    builder: (sheet) => ListenableBuilder(
      listenable: chat,
      builder: (sheet, _) {
        final settings = [
          for (final o in chat.options)
            if (o.id != 'mode') o,
        ];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final o in settings) ...[
              if (settings.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                  child: Text(
                    o.name,
                    style: Theme.of(sheet).textTheme.titleSmall?.copyWith(color: sheet.colors.textMuted),
                  ),
                ),
              for (final (value, name) in o.choices)
                ListTile(
                  title: Text(name),
                  trailing: value == o.value ? Icon(AppIcons.check, color: sheet.colors.accent) : null,
                  onTap: () {
                    Haptics.tick();
                    chat.choose(o, value);
                    if (settings.length == 1) Navigator.pop(sheet);
                  },
                ),
            ],
          ],
        );
      },
    ),
  );
}

/// Picks a mode or model from the agent's choices.
void _choose(BuildContext context, AgentChat chat, ChatOption option) {
  showAppSheet<void>(
    context,
    title: option.name,
    inset: false,
    builder: (sheet) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (value, name) in option.choices)
          ListTile(
            title: Text(name),
            trailing: value == option.value ? Icon(AppIcons.check, color: sheet.colors.accent) : null,
            onTap: () {
              Navigator.pop(sheet);
              Haptics.tick();
              chat.choose(option, value);
            },
          ),
      ],
    ),
  );
}

/// The conversation, newest at the bottom (and kept in view).
///
/// Smooth while the agent streams: replies parse once per change, each
/// block paints on its own layer, and when the user has scrolled up to
/// read, growth below is offset so what they're reading stays put. The
/// arrow glides back to the latest.
class _Entries extends StatefulWidget {
  const _Entries({super.key, required this.chat});
  final AgentChat chat;

  @override
  State<_Entries> createState() => _EntriesState();
}

class _EntriesState extends State<_Entries> {
  final _scroll = ScrollController();
  var _away = false;
  var _dragging = false;

  /// Each reply as built, with its length: while one streams, the others
  /// aren't parsed or rebuilt again.
  final _replies = <Object, (int, Widget)>{};

  @override
  void initState() {
    super.initState();
    _nav.closers.add(_closeSelection);
    _scroll.addListener(() {
      final away = _scroll.hasClients && _scroll.position.pixels > 320;
      if (away != _away) setState(() => _away = away);
    });
  }

  @override
  void dispose() {
    _nav.closers.remove(_closeSelection);
    _scroll.dispose();
    super.dispose();
  }

  late final _nav = context.services.navigation;
  final _selection = GlobalKey<SelectionAreaState>();
  var _selected = false;

  /// Back closes the selection and its toolbar before it leaves the chat.
  bool _closeSelection() {
    final s = context.services;
    final showing = _nav.shownProject?.path == widget.chat.cwd &&
        _nav.workspaceTab == WorkspaceTab.agent &&
        s.shownSession == null;
    if (!_selected || !showing) return false;
    _selected = false;
    _selection.currentState?.selectableRegion
      ?..hideToolbar()
      ..clearSelection();
    return true;
  }

  void _latest() {
    Haptics.tick();
    _scroll.animateTo(0, duration: Motion.standard * 2, curve: Motion.enter);
  }

  Widget _reply(MessageEntry e) {
    final length = e.text.length;
    if (_replies[e.id] case (final built, final view) when built == length) return view;
    final view = MarkdownView(e.text.toString());
    _replies[e.id] = (length, view);
    return view;
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) _dragging = true;
    if (n is ScrollEndNotification) _dragging = false;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final thinking = context.services.settings.showThinking;
    final shown = [
      for (final e in chat.entries)
        if (e is! ThoughtEntry || thinking) e,
    ];
    final working = chat.busy && chat.asks.isEmpty;
    if (shown.isEmpty && !working) {
      _away = false; // the list starts over at the latest
      return Center(child: Icon(AppIcons.agent, size: 40, color: context.colors.border));
    }
    // The working row stays in the list and folds away, so the end of a
    // turn doesn't drop everything by its height at once.
    final items = [null, ...shown.reversed];
    final ids = [for (final e in items) e?.id ?? 'working'];
    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: SelectionArea(
            key: _selection,
            onSelectionChanged: (s) => _selected = s?.plainText.isNotEmpty ?? false,
            child: CustomScrollView(
              controller: _scroll,
              reverse: true,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  sliver: ChatSliver(
                    dragging: () => _dragging,
                    glide: !Motion.reduced,
                    delegate: SliverChildBuilderDelegate(
                      childCount: items.length,
                      // Rows keep their identity as new blocks arrive below them.
                      findChildIndexCallback: (key) {
                        final i = ids.indexOf((key as ValueKey).value as Object);
                        return i < 0 ? null : i;
                      },
                      (context, i) {
                        final e = items[i];
                        final id = ids[i];
                        if (e == null) {
                          return AnimatedSize(
                            key: ValueKey(id),
                            duration: Motion.standard,
                            curve: Motion.move,
                            alignment: Alignment.bottomCenter,
                            child: working
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 6),
                                    child: _Working(chat: chat),
                                  )
                                : const SizedBox(width: double.infinity),
                          );
                        }
                        return Padding(
                          key: ValueKey(id),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: switch (e) {
                            UserEntry() => _UserBlock(entry: e),
                            MessageEntry() => _reply(e),
                            ThoughtEntry() => _ThoughtBlock(entry: e),
                            ToolEntry() => _ToolBlock(entry: e),
                            PlanEntry() => _PlanBlock(entry: e),
                            NoticeEntry() => _NoticeBlock(entry: e),
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 12,
          child: AnimatedScale(
            scale: _away ? 1 : 0,
            duration: Motion.quick,
            curve: Motion.enter,
            child: IconButton.filledTonal(
              tooltip: 'Latest',
              style: IconButton.styleFrom(
                backgroundColor: context.colors.surfaceAlt,
                foregroundColor: context.colors.text,
                side: BorderSide(color: context.colors.border),
              ),
              onPressed: _away ? _latest : null,
              icon: const Icon(AppIcons.arrowDownward),
            ),
          ),
        ),
      ],
    );
  }
}

/// The agent at work: a thinking orb whose motion (and the word beside
/// it) follows what it's doing now.
class _Working extends StatelessWidget {
  const _Working({required this.chat});
  final AgentChat chat;

  (OrbState, String) _activity() => switch (chat.entries.lastOrNull) {
    ToolEntry(kind: ToolKind.search) => (OrbState.searching, 'Searching'),
    ToolEntry(kind: ToolKind.read || ToolKind.fetch) => (OrbState.searching, 'Reading'),
    ToolEntry(kind: ToolKind.edit || ToolKind.delete || ToolKind.move) => (OrbState.composing, 'Editing'),
    ToolEntry(kind: ToolKind.execute) => (OrbState.working, 'Running'),
    ToolEntry() => (OrbState.working, 'Working'),
    MessageEntry() => (OrbState.composing, 'Writing'),
    PlanEntry() => (OrbState.shaping, 'Planning'),
    _ => (OrbState.solving, 'Thinking'),
  };

  @override
  Widget build(BuildContext context) {
    final (state, label) = _activity();
    return Row(
      children: [
        ThinkingOrb(state: state, size: 24, semanticLabel: label),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: context.colors.textMuted)),
      ],
    );
  }
}

class _UserBlock extends StatelessWidget {
  const _UserBlock({required this.entry});
  final UserEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: c.surfaceAlt, borderRadius: BorderRadius.circular(Radii.large)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (entry.attachments.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: entry.text.isEmpty ? 0 : 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [for (final a in entry.attachments) _AttachmentChip(attachment: a)],
              ),
            ),
          if (entry.text.isNotEmpty) Text(entry.text, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ),
    );
  }
}

/// A block: a tappable header that expands to its body.
class _Block extends StatefulWidget {
  const _Block({required this.entry, required this.header, this.body, this.expanded = false, this.onMenu});

  /// Holds whether it's open (see [ChatEntry.open]).
  final ChatEntry entry;
  final Widget header;
  final Widget? body;

  /// Open until the user says otherwise.
  final bool expanded;

  /// Its menu: ⋮ while open (or when there's nothing to open), or a long
  /// press any time.
  final VoidCallback? onMenu;

  @override
  State<_Block> createState() => _BlockState();
}

class _BlockState extends State<_Block> {
  bool get _open => widget.entry.open ?? widget.expanded;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final body = widget.body;
    return Material(
      color: c.surface,
      shape: cardShape(c),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: body == null
                ? null
                : () {
                    Haptics.tick();
                    setState(() => widget.entry.open = !_open);
                  },
            onLongPress: widget.onMenu == null
                ? null
                : () {
                    Haptics.longPress();
                    widget.onMenu!();
                  },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.only(left: 12, right: 8),
                child: Row(
                  children: [
                    Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: widget.header)),
                    if (widget.onMenu case final menu? when _open || body == null) MoreButton(onPressed: menu),
                    if (body != null) Icon(_open ? AppIcons.expandLess : AppIcons.expandMore, color: c.textMuted),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.standard,
            curve: Motion.move,
            alignment: Alignment.topCenter,
            child: _open && body != null
                ? Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: body)
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

/// Running, waiting, done or failed, with color never the only signal.
class _StatusGlyph extends StatelessWidget {
  const _StatusGlyph(this.status);
  final ToolStatus status;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      width: 18,
      height: 18,
      child: switch (status) {
        ToolStatus.running => Padding(
          padding: const EdgeInsets.all(2),
          child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
        ),
        ToolStatus.pending => Icon(AppIcons.circle, size: 18, color: c.textMuted),
        ToolStatus.done => Icon(AppIcons.checkCircle, fill: 1, size: 18, color: c.success),
        ToolStatus.failed => Icon(AppIcons.error, fill: 1, size: 18, color: c.danger),
      },
    );
  }
}

IconData _kindIcon(ToolKind kind) => switch (kind) {
  ToolKind.read => AppIcons.article,
  ToolKind.edit => AppIcons.edit,
  ToolKind.delete => AppIcons.delete,
  ToolKind.move => AppIcons.fileMove,
  ToolKind.search => AppIcons.search,
  ToolKind.execute => AppIcons.terminal,
  ToolKind.think => AppIcons.thinking,
  ToolKind.fetch => AppIcons.language,
  ToolKind.other => AppIcons.build,
};

class _ToolBlock extends StatelessWidget {
  const _ToolBlock({required this.entry});
  final ToolEntry entry;

  void _actions(BuildContext context) {
    final output = [
      for (final c in entry.content)
        if (c is ToolText) c.text,
    ].join('\n');
    showActionSheet(
      context,
      title: entry.title,
      actions: [
        if (entry.command case final cmd?)
          SheetAction(AppIcons.copy, 'Copy command', () => Clipboard.setData(ClipboardData(text: cmd))),
        if (output.isNotEmpty)
          SheetAction(AppIcons.copy, 'Copy output', () => Clipboard.setData(ClipboardData(text: output))),
        if (entry.paths.isNotEmpty)
          SheetAction(AppIcons.copy, 'Copy path', () => Clipboard.setData(ClipboardData(text: entry.paths.join('\n')))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final diffs = [for (final d in entry.content.whereType<ToolDiff>()) (d, d.lines)];
    var added = 0, removed = 0;
    for (final (_, lines) in diffs) {
      final (a, r) = diffCounts(lines);
      added += a;
      removed += r;
    }
    final texts = entry.content.whereType<ToolText>().toList();
    // Commands and paths are machine text: mono.
    final literal = entry.command != null || entry.kind == ToolKind.execute || entry.title.startsWith('/');
    return _Block(
      entry: entry,
      expanded: entry.status == ToolStatus.failed,
      // Nothing to copy, no menu.
      onMenu: entry.command == null && texts.isEmpty && entry.paths.isEmpty ? null : () => _actions(context),
      header: Row(
        children: [
          _StatusGlyph(entry.status),
          const SizedBox(width: 10),
          Icon(_kindIcon(entry.kind), size: 18, color: c.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              entry.title.isEmpty ? 'Tool' : entry.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: literal ? codeStyle(c.text) : Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          if (diffs.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text('+$added', style: codeStyle(c.success, size: 12)),
            const SizedBox(width: 4),
            Text('−$removed', style: codeStyle(c.danger, size: 12)),
          ],
        ],
      ),
      body: diffs.isEmpty && texts.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (d, lines) in diffs) ...[_DiffBox(path: d.path, lines: lines), const SizedBox(height: 8)],
                for (final t in texts) ...[MarkdownView(t.text), const SizedBox(height: 4)],
              ],
            ),
    );
  }
}

/// A file change: the changed lines with a little context, + and − marks
/// beside the color.
class _DiffBox extends StatelessWidget {
  const _DiffBox({required this.path, required this.lines});
  final String path;
  final List<DiffLine> lines;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hunks = diffHunks(lines);
    final shown = hunks.length > 200 ? hunks.sublist(0, 200) : hunks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(path, style: codeStyle(c.textMuted, size: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(Radii.small),
          // Rows as wide as the box (or the longest line), so the colors
          // make one block rather than following each line's end.
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: box.maxWidth),
              child: IntrinsicWidth(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final l in shown)
                  l == null
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          child: Text('⋯', style: codeStyle(c.textMuted, size: 12)),
                        )
                      : Container(
                          color: switch (l.op) {
                            '+' => c.diffAdded,
                            '-' => c.diffRemoved,
                            _ => c.surfaceAlt,
                          },
                          padding: const EdgeInsets.only(right: 12),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: ' ${l.op} ',
                                  style: codeStyle(switch (l.op) {
                                    '+' => c.success,
                                    '-' => c.danger,
                                    _ => c.textMuted,
                                  }, size: 12),
                                ),
                                TextSpan(text: l.text, style: codeStyle(c.text, size: 12)),
                              ],
                            ),
                          ),
                        ),
                if (hunks.length > shown.length)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('+${hunks.length - shown.length} lines', style: codeStyle(c.textMuted, size: 12)),
                  ),
              ],
            ),
              ),
            ),
          ),
          ),
        ),
      ],
    );
  }
}

class _ThoughtBlock extends StatelessWidget {
  const _ThoughtBlock({required this.entry});
  final ThoughtEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return _Block(
      entry: entry,
      header: Row(
        children: [
          Icon(AppIcons.thinking, size: 18, color: c.textMuted),
          const SizedBox(width: 10),
          Text('Thinking', style: TextStyle(color: c.textMuted)),
        ],
      ),
      body: MarkdownView(entry.text.toString(), color: c.textMuted),
    );
  }
}

class _PlanBlock extends StatelessWidget {
  const _PlanBlock({required this.entry});
  final PlanEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final done = entry.steps.where((s) => s.$2 == PlanStatus.done).length;
    return _Block(
      entry: entry,
      expanded: true,
      header: Row(
        children: [
          Icon(AppIcons.checklist, size: 18, color: c.textMuted),
          const SizedBox(width: 10),
          Expanded(child: Text('Plan', style: Theme.of(context).textTheme.titleSmall)),
          Text('$done/${entry.steps.length}', style: codeStyle(c.textMuted, size: 12)),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (text, status) in entry.steps)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: switch (status) {
                      PlanStatus.done => const _StatusGlyph(ToolStatus.done),
                      PlanStatus.pending => const _StatusGlyph(ToolStatus.pending),
                      // The current step: a still dot (agents may leave a
                      // step open when the turn ends).
                      PlanStatus.running => SizedBox(
                        width: 18,
                        height: 18,
                        child: Center(child: Icon(AppIcons.circle, fill: 1, size: 10, color: c.accent)),
                      ),
                    },
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        color: status == PlanStatus.done ? c.textMuted : c.text,
                        fontSize: 14,
                        height: 20 / 14,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _NoticeBlock extends StatelessWidget {
  const _NoticeBlock({required this.entry});
  final NoticeEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = entry.error ? c.danger : c.textMuted;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(entry.error ? AppIcons.error : AppIcons.stop, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(entry.text, style: TextStyle(color: color, fontSize: 13)),
        ),
      ],
    );
  }
}

/// The frame every ask shares: a block pinned above the message box with a
/// warning edge (it needs you), a header, scrollable content (capped, so
/// the choices stay in reach), then the choices, always last, full width,
/// one per row.
class _AskFrame extends StatelessWidget {
  const _AskFrame({required this.icon, required this.title, this.literal = false, required this.content, this.actions});
  final IconData icon;
  final String title;

  /// The title is a command or path (mono).
  final bool literal;
  final Widget content;

  /// Stays whole below the content, however little room there is.
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // Sized by the view; everything but the actions scrolls inside when
    // it's tight.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.large),
          side: BorderSide(color: c.warning, width: 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(icon, size: 18, color: c.warning),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: literal ? 3 : null,
                              overflow: literal ? TextOverflow.ellipsis : null,
                              style: literal ? codeStyle(c.text) : Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      content,
                    ],
                  ),
                ),
              ),
              if (actions != null) Padding(padding: const EdgeInsets.only(top: 8), child: actions),
            ],
          ),
        ),
      ),
    );
  }
}

/// The agent's choices as one compact list (Claude Code's own numbered
/// prompt, as rows): its preferred choice first and emphasized, declines in
/// the danger color, each row 48dp and wholly tappable.
class _ChoiceList extends StatelessWidget {
  const _ChoiceList({required this.choices});

  /// (label, on tap, preferred, decline).
  final List<(String, VoidCallback, bool, bool)> choices;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.surfaceAlt,
      borderRadius: BorderRadius.circular(Radii.medium),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (label, onTap, preferred, decline)) in choices.indexed) ...[
            if (i > 0) Divider(height: 0.5, thickness: 0.5, color: c.border),
            InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            fontWeight: preferred ? FontWeight.w600 : FontWeight.w400,
                            color: decline ? c.danger : (preferred ? c.accent : c.text),
                          ),
                        ),
                      ),
                      if (preferred) Icon(AppIcons.chevronRight, size: 18, color: c.accent),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The agent asks before a tool runs: what it wants to do (the command,
/// the edit, the plan), then its choices in its own order.
class _PermissionCard extends StatelessWidget {
  const _PermissionCard({super.key, required this.chat, required this.request});
  final AgentChat chat;
  final PermissionRequest request;

  @override
  Widget build(BuildContext context) {
    final tool = request.tool;
    void pick(PermissionChoice choice) {
      choice.allows ? Haptics.confirm() : Haptics.reject();
      chat.answer(request, choice);
    }

    final title = tool?.title.isNotEmpty == true ? tool!.title : 'Permission';
    // What it would do (the diff, the plan, the command) is in the tool's
    // block just above, opened while it waits; the card stays compact.
    return _AskFrame(
      icon: tool == null ? AppIcons.lock : _kindIcon(tool.kind),
      title: title,
      literal: tool?.command != null && tool!.command == title,
      content: _ChoiceList(
        choices: [for (final (i, o) in request.choices.indexed) (o.name, () => pick(o), i == 0, !o.allows)],
      ),
    );
  }
}

/// The agent asks a question (Claude's AskUserQuestion): pick an answer,
/// or type your own. A single pick-one question answers on tap.
class _QuestionCard extends StatefulWidget {
  const _QuestionCard({super.key, required this.chat, required this.request});
  final AgentChat chat;
  final QuestionRequest request;

  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> {
  final _picked = <String, Set<String>>{};
  final _typed = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final t in _typed.values) {
      t.dispose();
    }
    super.dispose();
  }

  List<AskField> get _choices => [
    for (final f in widget.request.fields)
      if (f.kind != AskFieldKind.text) f,
  ];

  /// One pick-one question: a tap is the answer.
  bool get _instant => _choices.length == 1 && _choices.single.kind == AskFieldKind.single;

  Map<String, Object?> _content() => {
    for (final f in widget.request.fields)
      if (f.kind == AskFieldKind.text)
        if (_typed[f.key]?.text.trim() case final t? when t.isNotEmpty) f.key: t else ...{}
      else if (_picked[f.key] case final p? when p.isNotEmpty)
        f.key: f.kind == AskFieldKind.multi ? p.toList() : p.first,
  };

  void _submit() {
    Haptics.confirm();
    widget.chat.answerQuestion(widget.request, _content());
  }

  void _tap(AskField f, String value) {
    Haptics.tick();
    setState(() {
      final set = _picked.putIfAbsent(f.key, () => <String>{});
      if (f.kind == AskFieldKind.multi) {
        set.contains(value) ? set.remove(value) : set.add(value);
      } else {
        set
          ..clear()
          ..add(value);
      }
    });
    if (_instant) _submit();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final request = widget.request;
    final single = request.fields.length <= 2 && _choices.length == 1;
    final answered = _content().isNotEmpty;
    return _AskFrame(
      icon: AppIcons.help,
      title: request.message.isEmpty ? 'Question' : request.message,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final f in request.fields) ...[
            if (!single && (f.title ?? f.description) != null)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(f.description ?? f.title!, style: Theme.of(context).textTheme.titleSmall),
              ),
            if (f.kind == AskFieldKind.text)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: TextField(
                  controller: _typed.putIfAbsent(
                    f.key,
                    () => TextEditingController()..addListener(() => setState(() {})),
                  ),
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(hintText: f.title ?? 'Your answer'),
                ),
              )
            else
              for (final (value, label, description) in f.options)
                _Option(
                  label: label,
                  description: description,
                  multi: f.kind == AskFieldKind.multi,
                  selected: _picked[f.key]?.contains(value) ?? false,
                  onTap: () => _tap(f, value),
                ),
          ],
        ],
      ),
      actions: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: c.textMuted),
            onPressed: () {
              Haptics.tick();
              widget.chat.skipQuestion(request);
            },
            child: const Text('Skip'),
          ),
          if (!_instant || answered) ...[
            const SizedBox(width: 8),
            FilledButton(onPressed: answered ? _submit : null, child: const Text('Answer')),
          ],
        ],
      ),
    );
  }
}

/// One answer to pick: a radio (pick one) or a check (pick several), the
/// label and its explanation, the whole row tappable.
class _Option extends StatelessWidget {
  const _Option({
    required this.label,
    this.description,
    required this.multi,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final String? description;
  final bool multi, selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: selected ? c.accentContainer : c.surfaceAlt,
        borderRadius: BorderRadius.circular(Radii.medium),
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.medium),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    multi
                        ? (selected ? AppIcons.checkBox : AppIcons.checkBoxBlank)
                        : (selected ? AppIcons.radioOn : AppIcons.radioOff),
                    fill: selected ? 1 : 0,
                    size: 20,
                    color: selected ? c.onAccentContainer : c.textMuted,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: TextStyle(color: selected ? c.onAccentContainer : c.text, fontSize: 15)),
                        if (description case final d?)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              d,
                              style: TextStyle(color: selected ? c.onAccentContainer : c.textMuted, fontSize: 13),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The message box: send, or stop while the agent works. "/" lists the
/// agent's commands.
class _Composer extends StatefulWidget {
  const _Composer({super.key, required this.chat, required this.room});
  final AgentChat chat;

  /// The height it may take at most.
  final double room;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  /// Everything in the message box but the lines of text.
  static const _controlsHeight = 92.0;

  /// Two rows of attachments; more scroll.
  static const _filesHeight = 134.0;

  // The draft lives in the chat: this box goes when another chat shows.
  late final _text = TextEditingController(text: widget.chat.draft);
  final _focus = FocusNode();
  bool get _focused => _focus.hasFocus;
  late final _files = [...widget.chat.draftFiles];
  var _picking = false;

  Future<void> _attach() async {
    setState(() => _picking = true);
    try {
      final picked = await pickAttachments(context.services);
      if (mounted && picked.isNotEmpty) {
        Haptics.tick();
        setState(() => _files.addAll(picked));
        widget.chat.draftFiles = [..._files];
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t attach: $e')));
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      widget.chat.draft = _text.text;
      setState(() {});
    });
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _send() {
    final text = _text.text.trim();
    if (text.isEmpty && _files.isEmpty) return;
    Haptics.tick();
    final files = [..._files];
    _text.clear();
    setState(_files.clear);
    widget.chat.draftFiles = const [];
    widget.chat.send(text, attachments: files);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chat = widget.chat;
    // Nothing can be sent while the agent waits for an answer; the keyboard
    // closes and the draft stays.
    final ready = chat.accepting && chat.asks.isEmpty;
    final typed = _text.text;
    final canSend = ready && (typed.trim().isNotEmpty || _files.isNotEmpty);
    final textStyle = Theme.of(context).textTheme.bodyLarge!;
    final line = MediaQuery.textScalerOf(context).scale(textStyle.fontSize! * (textStyle.height ?? 1.2));
    // As many lines as fit beside the controls and padding.
    final free = widget.room - _controlsHeight;
    final filesRoom = _files.isEmpty ? 0.0 : (free - line - 10).clamp(0.0, _filesHeight);
    final maxLines = ((free - filesRoom) / line).floor().clamp(1, 6);
    final matches = typed.startsWith('/') && !typed.contains(' ')
        ? [
            for (final cmd in chat.commands)
              if ('/${cmd.$1}'.startsWith(typed)) cmd,
          ].take(5).toList()
        : const <(String, String)>[];
    final dark = Theme.of(context).brightness == Brightness.dark;
    final mode = chat.options.where((o) => o.id == 'mode').firstOrNull;
    final settings = [
      for (final o in chat.options)
        if (o.id != 'mode') o,
    ];
    final model = settings.where((o) => o.id == 'model').firstOrNull;
    return Material(
      color: c.bg,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The agent's commands for what's typed after "/".
              if (matches.isNotEmpty)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: c.surface,
                      shape: cardShape(c),
                      clipBehavior: Clip.antiAlias,
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final (name, description) in matches)
                              ListTile(
                                title: Text('/$name', style: codeStyle(c.text)),
                                subtitle: description.isEmpty
                                    ? null
                                    : Text(description, maxLines: 1, overflow: TextOverflow.ellipsis),
                                onTap: () {
                                  Haptics.tick();
                                  _text.text = '/$name ';
                                  _text.selection = TextSelection.collapsed(offset: _text.text.length);
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              // One container: attachments, the growing text, attach and
              // send inside it (the pattern of Messages, Gemini, Claude).
              AnimatedContainer(
                duration: Motion.quick,
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: _focused ? c.outline : c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_files.isNotEmpty)
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: filesRoom),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final f in _files)
                                _AttachmentChip(
                                  attachment: f,
                                  onRemove: () {
                                    setState(() => _files.remove(f));
                                    widget.chat.draftFiles = [..._files];
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                    // The text gets the full width; the controls sit in
                    // a row below (Claude's composer: + on the left, the
                    // model by Send on the right).
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 12, 0),
                      child: TextField(
                        controller: _text,
                        focusNode: _focus,
                        enabled: ready,
                        minLines: 1,
                        maxLines: maxLines,
                        textCapitalization: TextCapitalization.sentences,
                        style: textStyle,
                        decoration: InputDecoration(
                          hintText: 'Message ${chat.name}',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(2, 0, 4, 4),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Attach',
                            onPressed: ready && !_picking ? _attach : null,
                            icon: _picking
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : Icon(AppIcons.attach, color: c.textMuted),
                          ),
                          if (mode != null)
                            Flexible(
                              child: _OptionChip(
                                label: mode.valueName,
                                tooltip: 'Mode',
                                onPressed: () => _choose(context, chat, mode),
                              ),
                            ),
                          const Spacer(),
                          if (settings.isNotEmpty)
                            Flexible(
                              child: _OptionChip(
                                label: model?.valueName ?? settings.first.valueName,
                                tooltip: 'Model',
                                onPressed: () => _chooseSettings(context, chat),
                              ),
                            ),
                          const SizedBox(width: 4),
                          chat.busy
                              ? IconButton(
                                  tooltip: 'Stop',
                                  style: _roundButton(background: c.text, foreground: c.bg, c: c),
                                  onPressed: () {
                                    Haptics.tick();
                                    chat.cancel();
                                  },
                                  icon: const Icon(AppIcons.stop, fill: 1, size: 20),
                                )
                              : IconButton(
                                  tooltip: 'Send',
                                  // Mint either way: the bright accent on dark,
                                  // the tonal pair on light.
                                  style: dark
                                      ? _roundButton(background: c.accent, foreground: c.bg, c: c)
                                      : _roundButton(
                                          background: c.accentContainer,
                                          foreground: c.onAccentContainer,
                                          c: c,
                                        ),
                                  onPressed: canSend ? _send : null,
                                  icon: const Icon(AppIcons.arrowUpward, size: 22),
                                ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A file sent (or about to be) with a message: the picture itself for an
/// image, else its name; × removes it before sending.
class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({required this.attachment, this.onRemove});
  final ChatAttachment attachment;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final file = File(attachment.hostPath);
    final image = attachment.isImage
        ? ClipRRect(
            borderRadius: BorderRadius.circular(Radii.medium),
            child: Image.file(
              file,
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              cacheWidth: 168,
              errorBuilder: (_, _, _) => Icon(AppIcons.description, color: c.textMuted),
            ),
          )
        : null;
    return Semantics(
      label: attachment.name,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(Radii.medium),
          border: Border.all(color: c.border),
        ),
        padding: EdgeInsets.only(left: image == null ? 10 : 0, right: onRemove == null ? 10 : 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?image,
            if (image == null) ...[
              Icon(AppIcons.description, size: 18, color: c.textMuted),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  attachment.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: codeStyle(c.text, size: 12),
                ),
              ),
            ],
            if (onRemove != null)
              IconButton(
                tooltip: 'Remove ${attachment.name}',
                icon: Icon(AppIcons.close, size: 18, color: c.textMuted),
                onPressed: onRemove,
              ),
          ],
        ),
      ),
    );
  }
}

/// Send and Stop: 40dp circles inside the box, 48dp to touch; disabled
/// stays legible (muted on a tone).
ButtonStyle _roundButton({required Color background, required Color foreground, required AppColors c}) =>
    IconButton.styleFrom(
      fixedSize: const Size(40, 40),
      minimumSize: const Size(40, 40),
      tapTargetSize: MaterialTapTargetSize.padded,
      backgroundColor: background,
      foregroundColor: foreground,
      disabledBackgroundColor: c.border,
      disabledForegroundColor: c.textMuted,
    );

/// The chat's moments felt, on the frame they show and only while the chat
/// is on screen with the app in front: a click asking for an answer, a
/// confirm when a turn finishes, a reject when it fails.
class _ChatHaptics extends StatefulWidget {
  const _ChatHaptics({required this.chat, required this.child});
  final AgentChat chat;
  final Widget child;

  @override
  State<_ChatHaptics> createState() => _ChatHapticsState();
}

class _ChatHapticsState extends State<_ChatHaptics> {
  late var _asks = widget.chat.asks.length;
  late var _busy = widget.chat.busy;
  late var _failed = widget.chat.state == ChatState.failed;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_changed);
  }

  @override
  void didUpdateWidget(_ChatHaptics old) {
    super.didUpdateWidget(old);
    if (old.chat != widget.chat) {
      old.chat.removeListener(_changed);
      widget.chat.addListener(_changed);
      _asks = widget.chat.asks.length;
      _busy = widget.chat.busy;
      _failed = widget.chat.state == ChatState.failed;
    }
  }

  @override
  void dispose() {
    widget.chat.removeListener(_changed);
    super.dispose();
  }

  bool get _seen =>
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _changed() {
    final chat = widget.chat;
    final asks = chat.asks.length, busy = chat.busy, failed = chat.state == ChatState.failed;
    final seen = _seen;
    if (seen) {
      if (asks > _asks) {
        // The card needs the screen: the keyboard steps aside.
        FocusManager.instance.primaryFocus?.unfocus();
        Haptics.attention();
      } else if (failed && !_failed) {
        Haptics.reject();
      } else if (_busy && !busy) {
        final last = chat.entries.lastOrNull;
        // Stop was the user's own tap (it clicked already).
        if (last is NoticeEntry && last.error) {
          Haptics.reject();
        } else if (!(last is NoticeEntry && last.text == 'Stopped.')) {
          Haptics.confirm();
        }
      }
    }
    _asks = asks;
    _busy = busy;
    _failed = failed;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
