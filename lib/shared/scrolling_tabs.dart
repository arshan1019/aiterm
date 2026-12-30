import 'package:flutter/material.dart';
import '../app/theme.dart';

/// A row of tabs that scrolls sideways and keeps the active one in view,
/// however it became active (a tap, a new tab, a notification).
class ScrollingTabs extends StatefulWidget {
  const ScrollingTabs({super.key, required this.active, required this.tabs});

  /// The active tab's id.
  final Object? active;

  /// (id, tab), in order.
  final List<(Object, Widget)> tabs;

  @override
  State<ScrollingTabs> createState() => _ScrollingTabsState();
}

class _ScrollingTabsState extends State<ScrollingTabs> {
  final _keys = <Object, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _reveal(Duration.zero);
  }

  @override
  void didUpdateWidget(ScrollingTabs old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.tabs.length != widget.tabs.length) _reveal(Motion.standard);
  }

  void _reveal(Duration duration) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tab = _keys[widget.active]?.currentContext;
      if (!mounted || tab == null || !tab.mounted) return;
      // Only as far as needed: whichever edge is cut off.
      for (final policy in [ScrollPositionAlignmentPolicy.keepVisibleAtEnd, ScrollPositionAlignmentPolicy.keepVisibleAtStart]) {
        Scrollable.ensureVisible(tab, duration: duration, curve: Motion.move, alignmentPolicy: policy);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ids = {for (final (id, _) in widget.tabs) id};
    _keys.removeWhere((id, _) => !ids.contains(id));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(6, 5, 0, 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (id, tab) in widget.tabs) KeyedSubtree(key: _keys.putIfAbsent(id, GlobalKey.new), child: tab),
        ],
      ),
    );
  }
}
