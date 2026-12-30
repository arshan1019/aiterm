import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/navigation.dart';
import '../app/services.dart';
import '../app/theme.dart';
import '../agents/acp/agent_chats.dart';
import '../agents/agent_installer.dart';
import '../phone/phone_files.dart';
import '../platform/android_env.dart';
import '../platform/haptics.dart';
import '../git/git_screen.dart';
import '../shared/action_sheet.dart';
import '../shared/form.dart';
import '../shared/more_button.dart';
import '../shared/name_dialog.dart';
import 'file_clipboard.dart';
import 'file_system_service.dart';
import 'files_browser.dart';
import 'text_editor_screen.dart';
import '../editor/editor_screen.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import '../app/icons.dart';

/// Browse files, open text files, and create, rename, copy or delete
/// entries. The Files tab (Linux home and the phone's storage), or a
/// project's Files tab ([project]: rooted at its folder, plus the phone's
/// storage to bring assets in).
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, this.project, this.projectName});

  final ProjectRef? project;
  final String? projectName;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  late final _services = context.services;
  static const _phoneRoot = '/storage/emulated/0';
  late final FilesBrowser _browser = FilesBrowser(
    root: _root,
    rootfs: _services.linux.rootfs,
    locations: [
      FilesLocation(LocationKind.linux, _root, widget.projectName ?? '~'),
      // Chosen folders until all-files access is known to be on.
      const FilesLocation.phone(PhonePath.root),
    ],
    phone: _services.phone,
  );

  ProjectRef? get _project => widget.project;
  String get _root => switch (_project) {
        final p? => _services.linux.hostPath(p.path),
        null => _services.linux.home,
      };
  late final _clipboard = FileClipboard(phone: _services.phone, tempDir: _services.paths.cacheDir);
  bool _phoneAccess = false;
  late final _lifecycle = AppLifecycleListener(onResume: _checkPhoneAccess);

  @override
  void initState() {
    super.initState();
    if (_project == null) _browser.load();
    _lifecycle; // re-check phone access when back from system settings
    _checkPhoneAccess();
    _services.phone.addListener(_onPhoneChoices);
    _services.navigation.addListener(_onNavigation);
    _clipboard.addListener(_onClipboard);
    if (_project == null) {
      _services.linux.addListener(_onLinuxChanged);
      _services.navigation.setBackHandler(AppTab.files, _browser.handleBack);
    } else {
      _services.navigation.workspaceBack[WorkspaceTab.files] = _back;
      // A folder asked for before this tab existed (Show in Files).
      _browser.load().then((_) => _openPending());
    }
  }

  Future<bool> _back() async => _browser.handleBack();

  late bool _showing = _shown;
  bool get _shown {
    final nav = _services.navigation;
    return switch (_project) {
      final p? => nav.workspaceTab == WorkspaceTab.files && nav.shownProject?.id == p.id,
      null => nav.tab == AppTab.files && nav.atTabs,
    };
  }

  void _onNavigation() {
    _openPending();
    // Back on this tab: an agent or a terminal may have changed the folder.
    final shown = _shown;
    if (shown && !_showing && _browser.loaded) _browser.refresh().ignore();
    _showing = shown;
  }

  /// Something else was copied (or nothing is any more).
  void _onClipboard() {
    if (_pasteError != null && mounted) setState(() => _pasteError = null);
  }

  @override
  void dispose() {
    _services.phone.removeListener(_onPhoneChoices);
    _services.navigation.removeListener(_onNavigation);
    if (_project == null) {
      _services.linux.removeListener(_onLinuxChanged);
      _services.navigation.setBackHandler(AppTab.files, null);
    } else if (_services.navigation.workspaceBack[WorkspaceTab.files] == _back) {
      _services.navigation.workspaceBack.remove(WorkspaceTab.files);
    }
    _browser.dispose();
    _clipboard.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _checkPhoneAccess() async {
    bool access;
    try {
      access = await AndroidEnv.storageAccess();
    } catch (_) {
      access = false;
    }
    if (!mounted) return;
    if (access != _phoneAccess) setState(() => _phoneAccess = access);
    // All files: the whole storage; otherwise just the chosen folders.
    await _browser.setLocationRoot(LocationKind.phone, access ? _phoneRoot : PhonePath.root);
    if (access && _browser.location.kind == LocationKind.phone) await _browser.refresh();
  }

  /// Folders or files were chosen or removed.
  void _onPhoneChoices() {
    if (!mounted) return;
    setState(() {});
    if (_browser.current == PhonePath.root) _browser.refresh();
  }

  bool get _onPhoneChoicesRoot => _browser.location.kind == LocationKind.phone && _browser.current == PhonePath.root;

  Future<void> _chooseFolder() async {
    final picked = await _services.phone.pickFolder();
    if (picked != null && _browser.current != PhonePath.root) await _browser.open(PhonePath.root);
  }

  Future<void> _chooseFiles() async {
    final picked = await _services.phone.pickFiles();
    if (picked.isNotEmpty && _browser.current != PhonePath.root) await _browser.open(PhonePath.root);
  }

  /// Copies files (or a folder) picked from the phone into the folder shown:
  /// one step from Downloads to a project.
  Future<void> _addFromPhone({required bool folder}) async {
    final messenger = ScaffoldMessenger.of(context);
    final phone = _services.phone;
    final items = folder
        ? [?await phone.pickFolder(keep: false)]
        : await phone.pickFiles(keep: false);
    if (items.isEmpty) return;
    try {
      final added = await phone.importTo(PhoneFiles.docsOf(items), _browser.current);
      await _browser.refresh();
      _touched();
      messenger.showSnackBar(SnackBar(content: Text(added.length == 1 ? 'Imported ${added.single.split('/').last}' : 'Imported ${added.length} items')));
    } on PlatformException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message ?? 'Couldn\'t copy from the phone')));
    }
  }

  /// Why the last paste failed, shown in the paste bar until the next try.
  String? _pasteError;

  Future<void> _paste() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _pasteError = null);
    try {
      final done = await _clipboard.paste(_browser.current);
      await _browser.refresh();
      _touched();
      messenger.showSnackBar(
        SnackBar(content: Text(done.length == 1 ? 'Pasted 1 item' : 'Pasted ${done.length} items')),
      );
    } on FileSystemException catch (e) {
      if (mounted) setState(() => _pasteError = e.message);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _pasteError = e.message ?? 'Couldn\'t paste');
    }
  }

  void _onLinuxChanged() {
    final home = _services.linux.home;
    if (home != _browser.root) _browser.reset(home);
  }

  /// A folder asked for elsewhere ("show src in files", Show in Files).
  Future<void> _openPending() async {
    final nav = _services.navigation;
    final String? requested;
    if (_project == null) {
      requested = nav.pendingFolder;
      nav.pendingFolder = null;
    } else {
      requested = nav.pendingProjectFolder;
      nav.pendingProjectFolder = null;
    }
    if (requested == null) return;
    final target = _services.linux.hostPath(requested).replaceAll(RegExp(r'/+$'), '');
    if (await _browser.fs.isDirectory(target)) {
      await _browser.open(target);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No folder named $requested here')));
    }
  }

  /// Runs a change to the files here; says so when it fails.
  Future<void> _change(Future<void> Function() change) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await change();
    } on FileSystemException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.osError?.message ?? e.message)));
    } on PlatformException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message ?? 'That didn\'t work')));
    }
    _touched();
  }

  void _open(FsEntry e) {
    if (e.opensFolder) {
      _browser.open(e.path);
    } else if (_browser.fs.looksLikeText(e.name)) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          // The code editor runs in a WebView; without one (tests), plain text.
          builder: (_) => WebViewPlatform.instance != null
              ? EditorScreen(entry: e, fs: _browser.fs)
              : TextEditorScreen(entry: e, fs: _browser.fs),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No viewer for this file type yet')));
    }
  }

  Future<String?> _askName(String title, String action, {FsEntry? renaming}) => showNameDialog(context,
      title: title,
      action: action,
      initial: renaming?.name ?? '',
      hint: 'name',
      problem: (name) => _browser.nameProblem(name, renaming: renaming));

  void _add(String what) => switch (what) {
        'file' => _create(false),
        'folder' => _create(true),
        'phone-files' => _addFromPhone(folder: false),
        _ => _addFromPhone(folder: true),
      };

  Future<void> _create(bool folder) async {
    final name = await _askName(folder ? 'New folder' : 'New file', 'Create');
    if (name != null) await _change(() => _browser.create(name, folder: folder));
  }

  /// A new terminal tab in [folder] (a host path; the current folder by
  /// default), shown right away.
  void _openTerminalHere([String? folder]) {
    final linux = _services.linux;
    final cwd = linux.guestPath(folder ?? _browser.current);
    if (_project case final p?) {
      // Stays in the project: a session in its agent tab, in front of its
      // blocks.
      _services.chats.show(p.path, AgentView.terminal);
      _services.tabs.open(cwd: cwd, project: p.path);
      _services.navigation.openWorkspaceTab(WorkspaceTab.agent);
      return;
    }
    _services.tabs.open(cwd: cwd);
    _services.navigation.open(AppTab.terminal);
  }

  /// Opens [folder] (a host path; the current folder by default) in an
  /// installed AI agent's own tab.
  void _openInAgent(String id, [String? folder]) =>
      _services.agents.open(id, cwd: _services.linux.guestPath(folder ?? _browser.current));

  /// Git changes for the repository [folder] (a host path) is in.
  void _openGit([String? folder]) {
    final guest = _services.linux.guestPath(folder ?? _browser.current);
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GitScreen(folder: guest)));
  }

  /// Adds [folder] (a host path) to Projects and opens it.
  Future<void> _openAsProject([String? folder]) async {
    final project = await _services.projectService.openExisting(_services.linux.guestPath(folder ?? _browser.current));
    _services.showProject(project);
  }

  /// Files changed: repos showing this folder refresh.
  void _touched() => _services.git.touched(_services.linux.guestPath(_browser.current));

  bool get _inLinux => _browser.location.kind == LocationKind.linux;

  Future<bool> _confirmDelete(FsEntry e) => confirmAction(
        context,
        title: 'Delete “${e.name}”?',
        message: e.kind == EntryKind.directory
            ? 'The folder and everything in it will be deleted. This can\'t be undone.'
            : 'This can\'t be undone.',
        action: 'Delete',
        danger: true,
      );

  void _entryActions(FsEntry e) {
    final folder = e.kind == EntryKind.directory;
    final onPhone = PhonePath.isPhone(e.path);
    // A folder or file the user chose: it can be copied, or un-chosen.
    final chosen = onPhone && PhonePath.parentOf(e.path) == PhonePath.root;
    if (chosen) {
      final item = _services.phone.grants.where((g) => g.path == e.path).firstOrNull;
      showActionSheet(context, title: e.name, actions: [
        SheetAction(AppIcons.copy, 'Copy', () => _clipboard.copy([e])),
        null,
        if (item != null) SheetAction(AppIcons.linkOff, 'Remove from Files', () => _services.phone.forget(item)),
      ]);
      return;
    }
    showActionSheet(
      context,
      title: e.name,
      actions: [
        if (folder && !onPhone) ...[
          SheetAction(AppIcons.terminal, 'Open terminal here', () => _openTerminalHere(e.path)),
          if (_project == null && _inLinux)
            for (final agent in _services.agents.installed)
            SheetAction(
              AppIcons.agent,
              'Open in ${agent.name}',
              () => _openInAgent(agent.id, e.path),
              accent: true,
            ),
          if (_inLinux && _project == null) ...[
            SheetAction(AppIcons.project, 'Open as project', () => _openAsProject(e.path)),
            SheetAction(AppIcons.branch, 'Git changes', () => _openGit(e.path)),
          ],
          null,
        ],
        SheetAction(AppIcons.copy, 'Copy', () => _clipboard.copy([e])),
        SheetAction(AppIcons.cut, 'Move', () => _clipboard.cut([e])),
        SheetAction(AppIcons.rename, 'Rename', () async {
          final name = await _askName('Rename', 'Rename', renaming: e);
          if (name != null && name != e.name) await _change(() => _browser.rename(e, name));
        }),
        null,
        SheetAction(AppIcons.delete, 'Delete', () async {
          if (await _confirmDelete(e)) await _change(() => _browser.delete(e));
        }, danger: true),
      ],
    );
  }

  void _showAdd() {
    showActionSheet(context, title: 'Add', actions: [
      SheetAction(AppIcons.description, 'New file', () => _add('file')),
      SheetAction(AppIcons.folderNew, 'New folder', () => _add('folder')),
      if (_browser.location.kind == LocationKind.linux) ...[
        null,
        SheetAction(AppIcons.download, 'Import files from phone', () => _add('phone-files')),
        SheetAction(AppIcons.download, 'Import folder from phone', () => _add('phone-folder')),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: ListenableBuilder(
        listenable: _browser,
        builder: (context, _) => Column(
          children: [
            _LocationSwitcher(browser: _browser),
            _Header(
              browser: _browser,
              agents: _services.agents,
              onOpenTerminal: _openTerminalHere,
              onOpenAgent: _project == null && _inLinux ? _openInAgent : null,
              onGit: _inLinux && _project == null ? _openGit : null,
              onProject: _inLinux && _project == null ? _openAsProject : null,
              phoneChoices: _browser.location.kind == LocationKind.phone && !_phoneAccess,
              onChooseFolder: _chooseFolder,
              onChooseFiles: _chooseFiles,
              onAllFiles: AndroidEnv.requestStorageAccess,
              homeLabel: _project == null ? 'Go home' : 'Project folder',
            ),
            Expanded(
              child: _onPhoneChoicesRoot && !_phoneAccess && _services.phone.grants.isEmpty
                  ? _PhoneAccessPrompt(onAllFiles: AndroidEnv.requestStorageAccess, onChoose: _chooseFolder)
                  : !_browser.loaded
                  ? const SizedBox.expand()
                  : AnimatedSwitcher(
                      duration: Motion.standard,
                      switchInCurve: Motion.enter,
                      switchOutCurve: Motion.exit,
                      transitionBuilder: (child, animation) {
                        // Into a folder: the new listing comes from the right
                        // and the old one leaves left; back/up mirrors that.
                        final incoming = child.key == ValueKey(_browser.current);
                        final side = (_browser.movedDeeper ? 1 : -1) * (incoming ? 1 : -1);
                        return FadeTransition(
                          opacity: animation,
                          child: SlideTransition(
                            position: Tween(begin: Offset(0.06 * side, 0), end: Offset.zero).animate(animation),
                            child: child,
                          ),
                        );
                      },
                      child: _Listing(
                        key: ValueKey(_browser.current),
                        browser: _browser,
                        onOpen: _open,
                        onActions: _entryActions,
                      ),
                    ),
            ),
          ],
        ),
      ),
      // Not in the body: the + button would cover Paste here.
      bottomNavigationBar: ListenableBuilder(
        listenable: _browser,
        builder: (context, _) =>
            _PasteBar(clipboard: _clipboard, onPaste: _onPhoneChoicesRoot ? null : _paste, error: _pasteError),
      ),
      // Nothing can be created among the chosen folders themselves.
      floatingActionButton: ListenableBuilder(
        listenable: _browser,
        builder: (context, _) => _onPhoneChoicesRoot
            ? const SizedBox.shrink()
            : Material(
                color: c.accent,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _showAdd,
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: Icon(AppIcons.add, semanticLabel: 'Add', color: c.bg),
                  ),
                ),
              ),
      ),
    );
  }
}

class _Header extends StatefulWidget {
  const _Header({
    required this.browser,
    required this.agents,
    required this.onOpenTerminal,
    this.onOpenAgent,
    this.onGit,
    this.onProject,
    required this.homeLabel,
    this.phoneChoices = false,
    this.onChooseFolder,
    this.onChooseFiles,
    this.onAllFiles,
  });

  final String homeLabel;

  /// Showing the chosen phone folders: offer choosing more, or all files.
  final bool phoneChoices;
  final VoidCallback? onChooseFolder, onChooseFiles, onAllFiles;

  /// Only in Linux storage (git doesn't work on the phone's storage).
  final VoidCallback? onGit, onProject;

  final FilesBrowser browser;
  final VoidCallback onOpenTerminal;
  final void Function(String agentId)? onOpenAgent;
  final AgentInstaller agents;

  @override
  State<_Header> createState() => _HeaderState();
}

class _HeaderState extends State<_Header> {
  final _crumbScroll = ScrollController();

  @override
  void dispose() {
    _crumbScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_Header old) {
    super.didUpdateWidget(old);
    // Keep the current folder (the last crumb) in view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_crumbScroll.hasClients) {
        _crumbScroll.animateTo(_crumbScroll.position.maxScrollExtent, duration: Motion.standard, curve: Motion.move);
      }
    });
  }

  /// The folder shown: the same menu, in the same order, as a folder's row.
  void _menu(BuildContext context) {
    final b = widget.browser;
    showActionSheet(context, title: b.crumbs.last.label, actions: [
      if (widget.phoneChoices) ...[
        SheetAction(AppIcons.folderNew, 'Choose folders', () => widget.onChooseFolder?.call()),
        SheetAction(AppIcons.description, 'Choose files', () => widget.onChooseFiles?.call()),
        SheetAction(AppIcons.folderOpen, 'Allow all files', () => widget.onAllFiles?.call()),
      ] else
        SheetAction(AppIcons.terminal, 'Open terminal here', widget.onOpenTerminal),
      if (widget.onOpenAgent case final open?)
        for (final agent in widget.agents.installed)
          SheetAction(AppIcons.agent, 'Open in ${agent.name}', () => open(agent.id), accent: true),
      if (widget.onProject case final open?) SheetAction(AppIcons.project, 'Open as project', open),
      if (widget.onGit case final git?) SheetAction(AppIcons.branch, 'Git changes', git),
      null,
      if (b.current != b.location.root)
        SheetAction(AppIcons.home, widget.homeLabel, () => b.open(b.location.root)),
      SheetAction(b.showHidden ? AppIcons.checkBox : AppIcons.checkBoxBlank, 'Show hidden', b.toggleHidden),
      SheetAction(AppIcons.refresh, 'Refresh', () => b.refresh().ignore()),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = widget.browser;
    final crumbs = b.crumbs;
    return Container(
      height: 42,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
      ),
      child: Row(
        children: [
          _NavButton(icon: AppIcons.arrowBack, tooltip: 'Back', onTap: b.canGoBack ? b.back : null),
          _NavButton(icon: AppIcons.arrowForward, tooltip: 'Forward', onTap: b.canGoForward ? b.forward : null),
          _NavButton(icon: AppIcons.arrowUpward, tooltip: 'Up a folder', onTap: b.canGoUp ? b.up : null),
          const SizedBox(width: 4),
          Expanded(
            child: ListView.builder(
              controller: _crumbScroll,
              scrollDirection: Axis.horizontal,
              itemCount: crumbs.length,
              itemBuilder: (context, i) {
                final last = i == crumbs.length - 1;
                return Row(
                  children: [
                    if (i > 0) Icon(AppIcons.chevronRight, size: 14, color: c.border),
                    InkWell(
                      onTap: last ? null : () => b.open(crumbs[i].path),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                        child: Text(
                          crumbs[i].label,
                          style: TextStyle(
                            color: last ? c.text : c.textMuted,
                            fontSize: 13,
                            fontWeight: last ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          MoreButton(tooltip: 'Folder actions', onPressed: () => _menu(context)),
        ],
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      width: 38,
      child: IconButton(
        tooltip: tooltip,
        iconSize: 19,
        onPressed: onTap,
        icon: AnimatedOpacity(
          duration: Motion.quick,
          opacity: onTap == null ? 0.35 : 1,
          child: Icon(icon, color: c.text),
        ),
      ),
    );
  }
}

/// One folder's entries. Each folder gets its own list (and scroll
/// position), so the old and new listings can animate side by side.
class _Listing extends StatefulWidget {
  const _Listing({super.key, required this.browser, required this.onOpen, required this.onActions});

  final FilesBrowser browser;
  final ValueChanged<FsEntry> onOpen;
  final ValueChanged<FsEntry> onActions;

  @override
  State<_Listing> createState() => _ListingState();
}

class _ListingState extends State<_Listing> {
  late final String _path = widget.browser.current;
  late final _scroll = ScrollController(initialScrollOffset: widget.browser.offsets[_path] ?? 0);

  @override
  void dispose() {
    if (_scroll.hasClients) widget.browser.offsets[_path] = _scroll.offset;
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final entries = widget.browser.entries;
    return RefreshIndicator(
      onRefresh: widget.browser.refresh,
      color: c.accent,
      backgroundColor: c.surface,
      child: entries.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const SizedBox(height: 140),
                Center(
                  child: Text('Empty folder', style: TextStyle(color: c.textMuted)),
                ),
              ],
            )
          : ListView.builder(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(top: 4, bottom: 96),
              itemCount: entries.length,
              // List rows size themselves (56/72dp, compact 48/64dp) and
              // grow with the text size.
              itemBuilder: (context, i) {
                final e = entries[i];
                final dir = e.opensFolder;
                return ListTile(
                  // The ⋮ lines up with the header's.
                  contentPadding: const EdgeInsets.only(left: 16),
                  leading: Icon(
                    dir ? AppIcons.folder : AppIcons.description,
                    fill: dir ? 1 : 0,
                    color: dir ? c.accent : c.textMuted,
                  ),
                  title: Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14),
                  ),
                  subtitle: dir ? null : Text(_size(e.size), style: TextStyle(color: c.textMuted, fontSize: 11)),
                  // Actions are always a visible tap away; long-press is
                  // only a shortcut to the same menu.
                  trailing: MoreButton(onPressed: () => widget.onActions(e)),
                  onTap: () => widget.onOpen(e),
                  onLongPress: () {
                    Haptics.longPress();
                    widget.onActions(e);
                  },
                );
              },
            ),
    );
  }

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Linux | Phone: which storage Files shows.
class _LocationSwitcher extends StatelessWidget {
  const _LocationSwitcher({required this.browser});

  final FilesBrowser browser;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<LocationKind>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
              value: LocationKind.linux,
              icon: Icon(AppIcons.terminal, size: 16),
              label: Text('Linux'),
            ),
            ButtonSegment(
              value: LocationKind.phone,
              icon: Icon(AppIcons.smartphone, size: 16),
              label: Text('Phone'),
            ),
          ],
          selected: {browser.location.kind},
          onSelectionChanged: (s) => browser.switchTo(s.first),
        ),
      ),
    );
  }
}

/// The phone tab before anything is allowed: all files, or only the
/// folders the user chooses.
class _PhoneAccessPrompt extends StatelessWidget {
  const _PhoneAccessPrompt({required this.onAllFiles, required this.onChoose});

  final VoidCallback onAllFiles;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(AppIcons.folderShared, size: 40, color: c.accent),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onChoose,
                icon: const Icon(AppIcons.folderNew, size: 18),
                label: const Text('Choose folders'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: onAllFiles,
                icon: const Icon(AppIcons.folderOpen, size: 18),
                label: const Text('Allow all files'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown while something is copied or cut; stays across folders and
/// locations so it can be pasted anywhere.
class _PasteBar extends StatelessWidget {
  const _PasteBar({required this.clipboard, required this.onPaste, this.error});

  final FileClipboard clipboard;
  /// Null where nothing can be pasted (the list of chosen phone folders).
  final VoidCallback? onPaste;

  /// Why the last paste failed.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: clipboard,
      builder: (context, _) => AnimatedSize(
        duration: Motion.standard,
        curve: Motion.move,
        child: !clipboard.hasItems
            ? const SizedBox(width: double.infinity)
            : Material(
                color: c.surface,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (error case final e?)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(e, style: TextStyle(color: c.danger, fontSize: 13)),
                          ),
                        Row(
                      children: [
                        Icon(
                          clipboard.mode == ClipMode.cut ? AppIcons.cut : AppIcons.copy,
                          size: 16,
                          color: c.accent,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${clipboard.mode == ClipMode.cut ? 'Move' : 'Copy'} '
                            '${clipboard.items.length == 1 ? clipboard.items.first.name : '${clipboard.items.length} items'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: c.text, fontSize: 13),
                          ),
                        ),
                        TextButton(
                          onPressed: clipboard.clear,
                          child: Text('Cancel', style: TextStyle(color: c.textMuted)),
                        ),
                        FilledButton(onPressed: onPaste, child: const Text('Paste here')),
                      ],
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
