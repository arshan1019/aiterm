import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../shared/fs_atomic.dart';
import 'acp_host.dart';
import 'agent_chat.dart';

/// What a project's agent tab shows when it has both.
enum AgentView { blocks, terminal }

/// Makes (but doesn't start) a chat with [agent] in [cwd] on [host]: the
/// [number]th with that agent there (1 resumes the remembered session).
typedef ChatFactory = AgentChat Function(String agent, String cwd, AcpHost host, int number);

/// The open agent chats (any number per agent per project, sharing one
/// agent process each), and what to pick up again after a restart: each
/// project's view and agent, and the sessions.
class AgentChats extends ChangeNotifier implements ChatSessions {
  AgentChats(this._file, {required AcpHost Function(String agent, String cwd) host, required ChatFactory chat})
      : _newHost = host,
        _newChat = chat;

  final File _file;
  final AcpHost Function(String agent, String cwd) _newHost;
  final ChatFactory _newChat;

  final _hosts = <String, AcpHost>{};
  final _chats = <AgentChat>[];
  final _numbers = <AgentChat, int>{};
  final _active = <String, AgentChat>{};
  final _views = <String, AgentView>{};

  /// The agent each project's chat was on (none once its chats are closed).
  final _agents = <String, String>{};
  var _sessions = <String, String>{};
  Future<void> _saving = Future.value();

  static String _key(String agent, String cwd) => '$agent\n$cwd';

  Future<void> load() async {
    try {
      final saved = jsonDecode(await _file.readAsString()) as Map;
      // Older files hold only the sessions.
      _sessions = ((saved['sessions'] ?? saved) as Map).cast<String, String>();
      if (saved['views'] case final Map views) {
        for (final MapEntry(:key, :value) in views.entries) {
          if (AgentView.values.asNameMap()[value] case final view?) _views[key as String] = view;
        }
      }
      if (saved['agents'] case final Map agents) {
        _agents.addAll(agents.cast<String, String>());
      } else {
        // Older files: a project with a session was on that agent's blocks.
        for (final key in _sessions.keys) {
          final at = key.indexOf('\n');
          if (at > 0) _agents.putIfAbsent(key.substring(at + 1), () => key.substring(0, at));
        }
      }
    } catch (_) {
      // None yet, or unreadable: start fresh.
    }
  }

  /// The chats in project [cwd], oldest first.
  List<AgentChat> inProject(String cwd) => [for (final c in _chats) if (c.cwd == cwd) c];

  /// The chat project [cwd] shows.
  AgentChat? active(String cwd) => _active[cwd] ?? inProject(cwd).lastOrNull;

  AgentView viewOf(String cwd) => _views[cwd] ?? AgentView.blocks;

  void show(String cwd, AgentView view) {
    if (_views[cwd] == view) return;
    _views[cwd] = view;
    _save();
    notifyListeners();
  }

  /// The agent project [cwd]'s chat was last on.
  String? lastAgent(String cwd) => _agents[cwd];

  /// The agent to reopen when project [cwd] opens with no chat running: it
  /// was left on blocks, or on a terminal ([terminals]) that's since gone.
  String? agentToResume(String cwd, {required bool terminals}) {
    if (inProject(cwd).isNotEmpty) return null;
    if (terminals && _views[cwd] == AgentView.terminal) return null;
    return _agents[cwd];
  }

  /// Opens [agent] in [cwd] and shows it: back to its latest chat there, or
  /// with [fresh] (or none open yet) a new chat on the same agent process.
  ///
  /// [session] opens that past chat (from History), or goes to the chat
  /// already showing it.
  AgentChat open(String agent, String cwd, {bool fresh = false, String? session}) {
    final mine = [for (final c in _chats) if (c.agent.id == agent && c.cwd == cwd) c];
    final showing = session == null ? null : mine.where((c) => c.sessionId == session).firstOrNull;
    final AgentChat chat;
    if (showing != null) {
      chat = showing;
    } else if (mine.isNotEmpty && !fresh && session == null) {
      chat = _active[cwd]?.agent.id == agent ? _active[cwd]! : mine.last;
    } else {
      final host = _hosts[_key(agent, cwd)] ??= _newHost(agent, cwd);
      // The lowest free number: closing "Claude Code 2" frees 2.
      final taken = {for (final c in mine) _numbers[c]};
      var number = 1;
      while (taken.contains(number)) {
        number++;
      }
      chat = _watch(_newChat(agent, cwd, host, number));
      _numbers[chat] = number;
      _chats.add(chat);
      chat.start(load: session);
    }
    _active[cwd] = chat;
    _views[cwd] = AgentView.blocks;
    _agents[cwd] = agent;
    _save();
    notifyListeners();
    return chat;
  }

  /// An agent stopped working in a folder (its turn ended, or it waits for
  /// the user): its files may have changed.
  void Function(String cwd)? onWorked;

  final _seen = <AgentChat, (ChatState, int, int)>{};
  final _listeners = <AgentChat, VoidCallback>{};

  /// Passes on only what the workspace shows (state, waiting for the user),
  /// not every streamed chunk; the chat's own view listens to the chat.
  AgentChat _watch(AgentChat chat) {
    void listener() {
      final now = (chat.state, chat.asks.length, chat.turns);
      final before = _seen[chat];
      if (before == now) return;
      _seen[chat] = now;
      final (state, asks, turns) = now;
      final stopped = before != null && before.$1 == ChatState.working && state == ChatState.failed;
      if (stopped || asks > (before?.$2 ?? 0) || turns > (before?.$3 ?? 0)) {
        onWorked?.call(chat.cwd);
      }
      notifyListeners();
    }

    _listeners[chat] = listener;
    chat.addListener(listener);
    return chat;
  }

  void select(AgentChat chat) {
    _active[chat.cwd] = chat;
    _agents[chat.cwd] = chat.agent.id;
    _save();
    notifyListeners();
  }

  /// Ends [chat] (the first chat's session stays remembered for next time);
  /// the agent process stops with the last chat on it.
  void close(AgentChat chat) {
    if (!_chats.remove(chat)) return;
    final listener = _listeners.remove(chat);
    if (listener != null) chat.removeListener(listener);
    _seen.remove(chat);
    _numbers.remove(chat);
    if (_active[chat.cwd] == chat) _active.remove(chat.cwd);
    chat.dispose();
    final key = _key(chat.agent.id, chat.cwd);
    if (!_chats.any((c) => _key(c.agent.id, c.cwd) == key)) _hosts.remove(key)?.dispose();
    if (active(chat.cwd) case final next?) {
      _agents[chat.cwd] = next.agent.id;
    } else {
      // Closed on purpose: it doesn't come back by itself.
      _agents.remove(chat.cwd);
      _views.remove(chat.cwd);
    }
    _save();
    notifyListeners();
  }

  /// Ends the chats in [cwd] and forgets them (the folder is going away).
  void forget(String cwd) {
    for (final chat in inProject(cwd)) {
      close(chat);
    }
    _sessions.removeWhere((key, _) => key.endsWith('\n$cwd'));
    _agents.remove(cwd);
    _views.remove(cwd);
    _save();
  }

  /// [agent]'s past chats in [cwd], newest first (ACP `session/list`);
  /// null when the agent keeps no list. Starts the agent if needed.
  Future<List<PastChat>?> history(String agent, String cwd) async {
    final key = _key(agent, cwd);
    final host = _hosts[key] ??= _newHost(agent, cwd);
    try {
      await host.ensure();
      if (!host.can('list')) return null;
      final found = <PastChat>[];
      String? cursor;
      for (var page = 0; page < 10; page++) {
        final r = await host.request('session/list', {'cwd': cwd, 'cursor': ?cursor});
        for (final s in (r['sessions'] as List? ?? const []).whereType<Map>()) {
          final id = s['sessionId'];
          if (id is! String) continue;
          final title = (s['title'] as String?)?.trim();
          found.add(PastChat(
            id,
            title == null || title.isEmpty ? null : title,
            DateTime.tryParse('${s['updatedAt']}')?.toLocal(),
          ));
        }
        cursor = r['nextCursor'] as String?;
        if (cursor == null) break;
      }
      found.sort((a, b) => (b.updated ?? DateTime(0)).compareTo(a.updated ?? DateTime(0)));
      return found;
    } finally {
      // Started only to list: stop it again.
      if (!_chats.any((c) => _key(c.agent.id, c.cwd) == key)) _hosts.remove(key)?.dispose();
    }
  }

  /// The chat showing session [id] in [cwd], if one is open.
  AgentChat? showing(String cwd, String id) => inProject(cwd).where((c) => c.sessionId == id).firstOrNull;

  /// A chat in [cwd] is waiting for the user (a permission or a question).
  bool needsInput(String cwd) => inProject(cwd).any((c) => c.asks.isNotEmpty);

  @override
  String? sessionFor(String agent, String cwd) => _sessions[_key(agent, cwd)];

  @override
  void remember(String agent, String cwd, String? sessionId) {
    final key = _key(agent, cwd);
    if (_sessions[key] == sessionId) return;
    if (sessionId == null) {
      _sessions.remove(key);
    } else {
      _sessions[key] = sessionId;
    }
    _save();
  }

  void _save() {
    final json = jsonEncode({
      'sessions': _sessions,
      'views': {for (final MapEntry(:key, :value) in _views.entries) key: value.name},
      'agents': _agents,
    });
    _saving = _saving.then((_) => writeFileAtomic(_file.path, json)).catchError((Object _) {});
  }

  @visibleForTesting
  Future<void> get saved => _saving;
}

/// A conversation the agent kept: its session, title and last activity.
class PastChat {
  const PastChat(this.id, this.title, this.updated);
  final String id;
  final String? title;
  final DateTime? updated;
}
