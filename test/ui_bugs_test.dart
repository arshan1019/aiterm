import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aiterm/agents/acp/acp_agents.dart';
import 'package:aiterm/agents/acp/acp_host.dart';
import 'package:aiterm/agents/acp/agent_chat.dart';
import 'package:aiterm/agents/acp/agent_chats.dart';
import 'package:aiterm/agents/agent_installer.dart';
import 'package:aiterm/app/app.dart';
import 'package:aiterm/app/services.dart';
import 'package:aiterm/git/git_registry.dart';
import 'package:aiterm/git/git_runner.dart';
import 'package:aiterm/git/git_tools.dart';
import 'package:aiterm/git/github_auth.dart';
import 'package:aiterm/terminal/terminal_session.dart';
import 'package:xterm/xterm.dart';
import 'agent_chat_test.dart' show FakeAgent, claudeOptions;

// Bugs found in the UI bug pass, one test each, at phone size.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _FakeGit git;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('aiterm_test');
    git = _FakeGit();
    messenger.setMockMethodCallHandler(const MethodChannel('aiterm/env'), (call) async {
      if (call.method == 'paths') {
        return {'nativeLibDir': '${dir.path}/lib', 'filesDir': dir.path, 'cacheDir': dir.path, 'uptimeMs': '1000'};
      }
      return null;
    });
    var nextId = 1;
    messenger.setMockMethodCallHandler(const MethodChannel('aiterm/pty'), (call) async {
      if (call.method == 'start') return {'id': nextId++};
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel('aiterm/pty/output'),
      MockStreamHandler.inline(onListen: (args, sink) {}),
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A settings write landed mid-delete; it's a temp folder.
    }
  });

  String app(String path) => '${dir.path}/alpine/root/app/$path';
  /// A destination of the bottom navigation on top (the app's own waits
  /// under a project's).
  Finder navTab(String label) =>
      find.descendant(of: find.byType(NavigationBar), matching: find.text(label)).hitTestable();

  // Real file IO finishes only between pumps.
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  /// Lets animations and the debounced saves end.
  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
  }

  /// The app on a phone, with a project ("Weather app", /root/app) and its
  /// agent's chats answered by [agent].
  Future<AppServices> boot(WidgetTester tester, {FakeAgent Function()? agent}) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    Directory(app('src')).createSync(recursive: true);
    File(app('main.dart')).writeAsStringSync('void main() {}');
    File('${dir.path}/alpine/.aiterm-installed').writeAsStringSync('x');
    final now = DateTime.now().millisecondsSinceEpoch;
    File('${dir.path}/projects.json').writeAsStringSync(jsonEncode([
      {'id': '1', 'name': 'Weather app', 'path': '/root/app', 'created': now, 'opened': now},
    ]));
    final s = (await tester.runAsync(AppServices.load))!;
    s.gitTools = GitTools(run: (script, onLine) async => 0);
    await s.gitTools.refresh();
    s.git = GitRegistry(git);
    s.agents = AgentInstaller(
      run: (script, onOutput) async {
        if (script.contains('command -v')) onOutput('claude');
        return 0;
      },
      launch: (_, _, _, _) {},
    );
    await tester.runAsync(s.agents.refresh);
    s.settings.blocks = true;
    late AgentChats chats;
    chats = AgentChats(
      File('${dir.path}/agent_sessions.json'),
      host: (id, cwd) => AcpHost(
        agent: AcpAgent.of(id)!,
        cwd: cwd,
        start: (a, cwd) async => (agent ?? idle)(),
        prepare: (a, onOutput) async => null,
      ),
      chat: (id, cwd, host, number) => AgentChat(
        agent: host.agent,
        name: number == 1 ? 'Claude Code' : 'Claude Code $number',
        cwd: cwd,
        host: host,
        sessions: chats,
        remembers: number == 1,
      ),
    );
    s.chats = chats;
    await tester.pumpWidget(AiTermApp(services: s));
    await settleIo(tester);
    return s;
  }

  Future<void> openWorkspace(WidgetTester tester) async {
    await tester.tap(find.text('Weather app'));
    await settleIo(tester);
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settleIo(tester);
  }

  testWidgets('blocks: an agent that stops mid-chat says why and can be started again', (tester) async {
    late FakeAgent agent;
    final s = await boot(tester, agent: () => agent = scripted());
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await say(tester, 'Add a forecast');
    expect(find.textContaining('Done.', findRichText: true), findsOneWidget);
    agent.log = 'Killed by Android';
    agent.exit(137);
    await settleIo(tester);
    expect(find.text('Killed by Android'), findsOneWidget);
    // Back on the same conversation, once, and it takes messages again.
    await tester.tap(find.text('Retry'));
    await settleIo(tester);
    expect(find.text('Killed by Android'), findsNothing);
    expect(find.text('Add a forecast'), findsOneWidget);
    await say(tester, 'And tests');
    expect(find.textContaining('Done.', findRichText: true), findsNWidgets(2));
    await finish(tester);
  });

  testWidgets('blocks: many attachments leave the message box whole above the keyboard', (tester) async {
    messenger.setMockMethodCallHandler(const MethodChannel('aiterm/phone'), (call) async {
      final names = [for (var i = 0; i < 9; i++) 'a-long-file-name-number-$i.pdf'];
      return switch (call.method) {
        'pickFiles' => [for (final n in names) {'uri': 'content://x/$n', 'name': n, 'tree': false, 'size': 1}],
        'importTo' => [
            for (final n in names)
              (File('${(call.arguments as Map)['dest']}/$n')..writeAsStringSync('x')).path,
          ],
        _ => null,
      };
    });
    final s = await boot(tester);
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await tester.tap(find.byTooltip('Attach'));
    await settleIo(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 1000);
    await settleIo(tester);
    expect(tester.takeException(), isNull);
    final send = tester.getRect(find.byTooltip('Send'));
    expect(send.bottom, lessThanOrEqualTo((2340 - 1000) / 3));
    expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await finish(tester);
  });

  testWidgets('blocks: a draft stays when switching to another chat and back', (tester) async {
    final s = await boot(tester);
    await openWorkspace(tester);
    final first = s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await tester.enterText(find.byType(TextField), 'half a thought');
    await tester.pump();
    s.chats.open('claude', '/root/app', fresh: true);
    await settleIo(tester);
    expect(find.text('half a thought'), findsNothing);
    s.chats.select(first);
    await settleIo(tester);
    expect(find.text('half a thought'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('blocks: the chat you are on is in view in the tab strip', (tester) async {
    final s = await boot(tester);
    await openWorkspace(tester);
    for (var i = 0; i < 5; i++) {
      s.chats.open('claude', '/root/app', fresh: i > 0);
      await settleIo(tester);
    }
    expect(find.text('Claude Code 5').hitTestable(), findsOneWidget);
    s.chats.select(s.chats.inProject('/root/app').first);
    await settleIo(tester);
    expect(find.text('Claude Code').hitTestable(), findsOneWidget);
    await finish(tester);
  });

  testWidgets('blocks: clearing a chat you had scrolled up in leaves no Latest arrow', (tester) async {
    final s = await boot(tester, agent: () => scripted(reply: List.filled(80, 'A line.').join('\n\n')));
    await openWorkspace(tester);
    final chat = s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await say(tester, 'Go');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await settleIo(tester);
    expect(find.byTooltip('Latest').hitTestable(), findsOneWidget);
    chat.restart();
    await settleIo(tester);
    chat.send('Short');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 400));
    final arrow = tester.widget<AnimatedScale>(find.ancestor(of: find.byTooltip('Latest'), matching: find.byType(AnimatedScale)));
    expect(arrow.scale, 0);
    await finish(tester);
  });

  testWidgets('blocks: a finished turn refreshes Changes and Files', (tester) async {
    final s = await boot(tester, agent: () => scripted(work: () {
      git.dirty = true;
      File(app('forecast.dart')).writeAsStringSync('x');
    }));
    await openWorkspace(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    expect(find.text('main.dart'), findsOneWidget);
    await tester.tap(navTab('Agent'));
    await settleIo(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    expect(navTab('1'), findsNothing);
    await say(tester, 'Add a forecast');
    await settleIo(tester);
    expect(navTab('1'), findsOneWidget, reason: 'the Changes badge');
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    expect(find.text('forecast.dart'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('blocks: Open terminal here shows the terminal, not the chat', (tester) async {
    final s = await boot(tester);
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    await tester.tap(find.byTooltip('Folder actions'));
    await settleIo(tester);
    await tester.tap(find.text('Open terminal here'));
    await settleIo(tester);
    expect(find.text('ESC').hitTestable(), findsOneWidget, reason: 'the terminal and its keys');
    // Behind the chat, the terminal isn't "on screen" (its notifications show).
    s.tabs.activeIn('/root/app')!.state.value = SessionState.running;
    s.chats.show('/root/app', AgentView.blocks);
    await settleIo(tester);
    expect(s.shownSession, isNull);
    // A tap on its notification brings it back to the front.
    s.showSession(s.tabs.activeIn('/root/app'));
    await settleIo(tester);
    expect(find.text('ESC').hitTestable(), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a repository made after Changes was opened shows up', (tester) async {
    git.repo = false;
    await boot(tester);
    await openWorkspace(tester);
    await tester.tap(navTab('Changes'));
    await settleIo(tester);
    expect(find.text('Not tracked by git'), findsOneWidget);
    await tester.tap(navTab('Agent'));
    await settleIo(tester);
    git
      ..repo = true
      ..dirty = true; // the agent ran git init
    await tester.tap(navTab('Changes'));
    await settleIo(tester);
    expect(find.text('Not tracked by git'), findsNothing);
    expect(find.text('Changes · 1'), findsOneWidget);
    expect(navTab('1'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Files: the + button leaves Paste here free; an old paste error goes', (tester) async {
    await boot(tester);
    await openWorkspace(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    Future<void> action(String name, String what) async {
      final row = find.ancestor(of: find.text(name), matching: find.byType(ListTile));
      await tester.tap(find.descendant(of: row, matching: find.byTooltip('Actions')));
      await settleIo(tester);
      await tester.tap(find.text(what));
      await settleIo(tester);
    }

    await action('src', 'Copy');
    final paste = tester.getRect(find.widgetWithText(FilledButton, 'Paste here'));
    final add = tester.getRect(find.bySemanticsLabel('Add'));
    expect(add.overlaps(paste), isFalse, reason: '+ $add over Paste $paste');
    await tester.tap(find.text('src').first);
    await settleIo(tester);
    await tester.tap(find.text('Paste here'));
    await settleIo(tester);
    expect(find.textContaining('inside itself'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settleIo(tester);
    await tester.tap(find.byTooltip('Back').hitTestable().last);
    await settleIo(tester);
    await action('main.dart', 'Copy');
    expect(find.text('Paste here'), findsOneWidget);
    expect(find.textContaining('inside itself'), findsNothing);
    await finish(tester);
  });

  testWidgets('Files: a name that is taken says so and overwrites nothing', (tester) async {
    await boot(tester);
    File(app('notes.txt')).writeAsStringSync('keep me');
    await openWorkspace(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    final row = find.ancestor(of: find.text('main.dart'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: row, matching: find.byTooltip('Actions')));
    await settleIo(tester);
    await tester.tap(find.text('Rename'));
    await settleIo(tester);
    await tester.enterText(find.byType(TextField), 'notes.txt');
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await settleIo(tester);
    expect(File(app('notes.txt')).readAsStringSync(), 'keep me');
    expect(File(app('main.dart')).existsSync(), isTrue);
    expect(find.textContaining('already'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Files: a file that is not text says so instead of opening blank', (tester) async {
    await boot(tester);
    File(app('program')).writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0xff, 0xfe, 0x00, 0xc3, 0x28]);
    await openWorkspace(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    await tester.tap(find.text('program'));
    await settleIo(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('Can\'t open'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Files: a link to a folder opens the folder', (tester) async {
    await boot(tester);
    File(app('src/inner.dart')).writeAsStringSync('x');
    Link(app('shortcut')).createSync('src');
    await openWorkspace(tester);
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    await tester.tap(find.text('shortcut'));
    await settleIo(tester);
    expect(find.text('inner.dart'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('deleting a project ends its chats', (tester) async {
    late FakeAgent agent;
    final s = await boot(tester, agent: () => agent = idle());
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await tester.tap(find.byTooltip('Project actions').hitTestable());
    await settleIo(tester);
    await tester.tap(find.text('Delete project and files'));
    await settleIo(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settleIo(tester);
    expect(s.navigation.atTabs, isTrue);
    expect(s.chats.inProject('/root/app'), isEmpty);
    expect(s.chats.sessionFor('claude', '/root/app'), isNull);
    expect(await agent.exitCode, isNotNull);
    await finish(tester);
  });

  testWidgets('Projects: a card shows an agent waiting in blocks', (tester) async {
    final s = await boot(tester, agent: asking);
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await say(tester, 'Go');
    await tester.pageBack();
    await settleIo(tester);
    expect(find.text('Claude Code · needs input'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('git: already signed in, a refused push shows the error, not the sign-in question again', (tester) async {
    git
      ..dirty = true
      ..remote = true;
    final s = await boot(tester);
    s.github = GitHubAuth(
      startLogin: () => throw UnimplementedError(),
      run: (args, {stdin}) async => const GitResult(0, '{"id": 1, "login": "sam"}', ''),
    );
    await s.github.refresh();
    await openWorkspace(tester);
    await tester.tap(navTab('Changes'));
    await settleIo(tester);
    await tester.tap(find.textContaining('Publish branch'));
    await settleIo(tester);
    expect(find.text('Sign in to sync'), findsNothing);
    expect(find.text('Details'), findsOneWidget);
    await finish(tester);
  });

  // ---- One way to do things, everywhere ---------------------------------

  testWidgets('every row with ⋮ opens the same menu on a long press', (tester) async {
    git.dirty = true;
    await boot(tester);
    Future<List<String>> menu(Future<void> Function() open) async {
      await open();
      await settleIo(tester);
      final rows = find.descendant(of: find.byType(BottomSheet), matching: find.byType(ListTile));
      expect(rows, findsWidgets);
      final labels = [for (final t in tester.widgetList<ListTile>(rows)) (t.title! as Text).data!];
      await tester.tap(find.byTooltip('Close').hitTestable());
      await settleIo(tester);
      return labels;
    }

    Future<void> same(String row, String tooltip) async {
      final button = find.descendant(
          of: find.ancestor(of: find.text(row), matching: find.byType(InkWell)).first, matching: find.byTooltip(tooltip));
      final tapped = await menu(() => tester.tap(button));
      final held = await menu(() => tester.longPress(find.text(row)));
      expect(held, tapped, reason: row);
    }

    await same('Weather app', 'Project actions');
    await openWorkspace(tester);
    await tester.tap(navTab('Changes'));
    await settleIo(tester);
    await same('forecast.dart', 'Actions');
    await tester.tap(navTab('Files'));
    await settleIo(tester);
    await same('main.dart', 'Actions');
    // The folder's own ⋮ is the same kind of menu, not a dropdown.
    final folder = await menu(() => tester.tap(find.byTooltip('Folder actions')));
    expect(folder, ['Open terminal here', 'Show hidden', 'Refresh']);
    expect(tester.getCenter(find.byTooltip('Folder actions')).dx, tester.getCenter(find.byTooltip('Actions').first).dx);
    await finish(tester);
  });

  testWidgets('back closes a terminal selection before it leaves the project', (tester) async {
    final s = await boot(tester);
    await openWorkspace(tester);
    s.tabs.open(cwd: '/root/app', project: '/root/app');
    s.chats.show('/root/app', AgentView.terminal);
    await settleIo(tester);
    final session = s.tabs.activeIn('/root/app')!;
    session.terminal.write('\r\n' * 8 + 'hello wonderful world\r\n');
    await tester.pump();
    final view = tester.getTopLeft(find.byType(TerminalView).hitTestable().first);
    final cell = tester.state<TerminalViewState>(find.byType(TerminalView).hitTestable().first).renderTerminal.cellSize;
    await tester.longPressAt(view + Offset(cell.width * 8.5, cell.height * 8.5));
    await settleIo(tester);
    expect(find.text('Copy'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settleIo(tester);
    expect(find.text('Copy'), findsNothing);
    expect(s.navigation.shownProject?.id, '1');
    await tester.binding.handlePopRoute();
    await settleIo(tester);
    expect(s.navigation.atTabs, isTrue);
    await finish(tester);
  });

  testWidgets('blocks: back closes a text selection before it leaves the project', (tester) async {
    final s = await boot(tester);
    await openWorkspace(tester);
    s.chats.open('claude', '/root/app');
    await settleIo(tester);
    await say(tester, 'Go');
    FocusManager.instance.primaryFocus?.unfocus();
    await settleIo(tester);
    await tester.longPress(find.textContaining('Done.', findRichText: true));
    await settleIo(tester);
    expect(find.text('Copy'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settleIo(tester);
    expect(find.text('Copy'), findsNothing);
    expect(s.navigation.shownProject?.id, '1');
    await tester.binding.handlePopRoute();
    await settleIo(tester);
    expect(s.navigation.atTabs, isTrue);
    await finish(tester);
  });
}

FakeAgent idle() => scripted();

/// Replies to every message, doing [work] first.
FakeAgent scripted({String reply = 'Done.', void Function()? work}) => FakeAgent((a, method, p) async {
      switch (method) {
        case 'initialize':
          return {'protocolVersion': 1, 'agentCapabilities': {}};
        case 'session/new':
          return claudeOptions;
        case 'session/prompt':
          work?.call();
          a.update('s1', {'sessionUpdate': 'agent_message_chunk', 'content': {'type': 'text', 'text': reply}});
          return {'stopReason': 'end_turn'};
      }
      return null;
    });

/// Asks for permission and waits.
FakeAgent asking() => FakeAgent((a, method, p) async {
      switch (method) {
        case 'initialize':
          return {'protocolVersion': 1, 'agentCapabilities': {}};
        case 'session/new':
          return claudeOptions;
        case 'session/prompt':
          await a.ask('session/request_permission', {
            'sessionId': 's1',
            'toolCall': {'toolCallId': 't', 'title': 'rm -rf build', 'kind': 'execute'},
            'options': [
              {'optionId': 'allow', 'name': 'Allow', 'kind': 'allow_once'},
            ],
          });
          return {'stopReason': 'end_turn'};
      }
      return null;
    });

class _FakeGit implements GitRunner {
  bool repo = true, dirty = false, remote = false;

  @override
  Future<GitResult> run(String folder, List<String> args, {String? stdin}) async => switch (args.first) {
        'rev-parse' => repo ? const GitResult(0, '/root/app\n', '') : const GitResult(128, '', 'fatal: not a git repository'),
        'status' => GitResult(0, '# branch.oid abc\x00# branch.head main\x00${dirty ? '? forecast.dart\x00' : ''}', ''),
        'log' => const GitResult(1, '', ''),
        'remote' => GitResult(0, remote ? 'origin\n' : '', ''),
        'push' => const GitResult(128, '', 'git@github.com: Permission denied (publickey).'),
        _ => const GitResult(0, '', ''),
      };
}
