import 'dart:async';

import 'package:flutter/material.dart';

import '../connection.dart';
import 'chat_panel.dart';
import 'ct_panel.dart';
import 'drag.dart';
import 'extra_widgets.dart';
import 'dice_shadow.dart';
import 'library_screen.dart';
import 'qr_view.dart';
import 'rules_screens.dart';
import 'sheet_view.dart';

/// The table view: character sheet, combat tracker and chat.
///
/// Wide screens (tablets in landscape, desktops) show the sheet with the
/// combat tracker and chat beside it, so actions can be dragged straight onto
/// targets. Narrow screens use bottom tabs; while dragging an action the
/// combat tracker slides up from the bottom to drop it on.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.link,
    required this.dark,
    required this.onToggleDark,
  });
  final TableLink link;
  final bool dark;
  final VoidCallback onToggleDark;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _drag = DragStatus();
  String? _actor;
  int _tab = 0; // narrow layout: 0 sheet, 1 combat, 2 chat
  int _side = 0; // wide layout side panel: 0 combat, 1 chat
  StreamSubscription<String>? _errSub;
  StreamSubscription<RollPrompt>? _promptSub;
  StreamSubscription<String>? _actorSub;
  StreamSubscription<String>? _turnSub;
  StreamSubscription<Handout>? _handoutSub;

  TableLink get link => widget.link;

  @override
  void initState() {
    super.initState();
    _errSub = link.errors.listen((e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(e), behavior: SnackBarBehavior.floating),
        );
    });
    _promptSub = link.newPrompts.listen((p) {
      if (!mounted || !link.actors.contains(p.actor)) return;
      setState(() => _actor = p.actor);
      if (p.manual && p.slots.isNotEmpty) showDiceEntry(context, link, p);
    });
    // Shapeshifting swaps you into your form's sheet.
    _actorSub = link.newActors.listen((a) {
      if (mounted && link.formOf(a).isNotEmpty) setState(() => _actor = a);
    });
    // Your turn: show that character and say so (the connection buzzes).
    _turnSub = link.turns.listen((a) {
      if (!mounted) return;
      setState(() => _actor = a);
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentMaterialBanner();
      messenger.showMaterialBanner(
        MaterialBanner(
          leading: const Icon(Icons.campaign),
          content: Text(
            "${link.nameOf(a)}, it's your turn!",
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          actions: [
            TextButton(
              onPressed: messenger.hideCurrentMaterialBanner,
              child: const Text('OK'),
            ),
          ],
        ),
      );
      Future<void>.delayed(const Duration(seconds: 8), () {
        if (mounted) messenger.hideCurrentMaterialBanner();
      });
    });
    // The GM shared a handout.
    _handoutSub = link.newHandouts.listen((h) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 10),
            content: Text('New handout: ${h.name}'),
            action: SnackBarAction(
              label: 'Open',
              onPressed: () => openHandout(context, link, h),
            ),
          ),
        );
    });
  }

  @override
  void dispose() {
    _errSub?.cancel();
    _promptSub?.cancel();
    _actorSub?.cancel();
    _turnSub?.cancel();
    _handoutSub?.cancel();
    _drag.dispose();
    super.dispose();
  }

  String? get actor {
    if (_actor != null && link.actors.contains(_actor)) return _actor;
    return link.actors.isEmpty ? null : link.actors.first;
  }

  void _toggleOwnDice() {
    final on = !link.settings.ownDice;
    link.setOwnDice(on);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            on
                ? 'Rolling your own dice: you\'ll type in your physical dice results.'
                : 'Fantasy Grounds rolls your dice again.',
          ),
        ),
      );
  }

  Future<void> _pickCharacter() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Add a character'),
        children: [
          for (final c in link.characters.where(
            (c) => !link.actors.contains(c.path),
          ))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, c.path),
              child: ListTile(
                leading: Portrait(
                  link: link,
                  tokenKey: link.tokens[c.path] ?? '',
                  name: c.name,
                ),
                title: Text(c.name),
                subtitle: c.holders.isEmpty
                    ? null
                    : Text('Also on: ${c.holders.join(', ')}'),
              ),
            ),
          if (link.companions.any((c) => !link.actors.contains(c.path)))
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 12, 24, 4),
              child: Text(
                'Companions in combat',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          for (final c in link.companions.where(
            (c) => !link.actors.contains(c.path),
          ))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, c.path),
              child: ListTile(
                leading: Portrait(
                  link: link,
                  tokenKey: link.tokens[c.path] ?? '',
                  name: c.name,
                ),
                title: Text(c.name),
                subtitle: Text(
                  c.holders.isEmpty
                      ? 'Familiar, pet or summon'
                      : 'Also on: ${c.holders.join(', ')}',
                ),
              ),
            ),
          if (link.characters.every((c) => link.actors.contains(c.path)) &&
              link.companions.every((c) => link.actors.contains(c.path)))
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No other characters or companions to add.'),
            ),
        ],
      ),
    );
    if (picked != null) {
      link.claim(picked);
      setState(() => _actor = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = actor;
    if (a == null) return _CharacterPicker(link: link, onMenu: _menu);
    return DiceShadowOverlay(
      link: link,
      child: RollResultOverlay(
        link: link,
        actor: a,
        child: DragScope(
          status: _drag,
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = box.maxWidth >= 840;
              return Scaffold(
                appBar: _appBar(context, a),
                body: Column(
                  children: [
                    _StatusBar(link: link),
                    _OwnDiceBar(link: link, onTurnOff: _toggleOwnDice),
                    _ModifierBar(link: link),
                    _PromptBanner(link: link),
                    Expanded(
                      child: wide ? _wideBody(a, box.maxWidth) : _narrowBody(a),
                    ),
                  ],
                ),
                bottomNavigationBar: wide
                    ? null
                    : NavigationBar(
                        selectedIndex: _tab,
                        onDestinationSelected: (i) => setState(() => _tab = i),
                        height: 64,
                        destinations: [
                          const NavigationDestination(
                            icon: Icon(Icons.person),
                            label: 'Sheet',
                          ),
                          NavigationDestination(
                            icon: Badge(
                              isLabelVisible: link.targetsOf(a).isNotEmpty,
                              label: Text('${link.targetsOf(a).length}'),
                              child: const Icon(Icons.shield),
                            ),
                            label: 'Combat',
                          ),
                          const NavigationDestination(
                            icon: Icon(Icons.chat),
                            label: 'Chat',
                          ),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _appBar(BuildContext context, String a) {
    return AppBar(
      titleSpacing: 8,
      title: link.actors.length < 2
          ? Text(link.labelOf(a))
          : DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: a,
                isExpanded: true,
                items: [
                  for (final x in link.actors)
                    DropdownMenuItem(value: x, child: Text(link.labelOf(x))),
                ],
                onChanged: (v) => setState(() => _actor = v),
              ),
            ),
      actions: [
        _OwnDiceButton(link: link, onPressed: _toggleOwnDice),
        IconButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => LibraryScreen(link: link, actor: a),
            ),
          ),
          icon: const Icon(Icons.local_library_outlined),
          tooltip: 'Library',
        ),
        IconButton(
          onPressed: _pickCharacter,
          icon: const Icon(Icons.person_add_alt),
          tooltip: 'Add a character',
        ),
        _menu(context, a),
      ],
    );
  }

  Widget _menu(BuildContext context, [String? a]) {
    return PopupMenuButton<String>(
      onSelected: (v) {
        switch (v) {
          case 'release':
            if (a != null) link.release(a);
          case 'dark':
            widget.onToggleDark();
          case 'vibrate':
            link.setVibrate(!link.settings.vibrate);
          case 'shadows':
            link.setDiceShadows(!link.settings.diceShadows);
          case 'hp':
            link.setHpPopups(!link.settings.hpPopups);
          case 'stay':
            link.setStayConnected(!link.settings.stayConnected);
          case 'share':
            showJoinQr(context, link.shareUrl);
          case 'disconnect':
            link.disconnect();
          case 'forget':
            link.forgetPairing();
        }
      },
      itemBuilder: (context) => [
        if (a != null)
          PopupMenuItem(
            value: 'release',
            child: Text('Stop playing ${link.nameOf(a)} here'),
          ),
        PopupMenuItem(
          value: 'dark',
          child: Text(widget.dark ? 'Light theme' : 'Dark theme'),
        ),
        CheckedPopupMenuItem(
          value: 'vibrate',
          checked: link.settings.vibrate,
          child: const Text('Buzz on my turn and rolls'),
        ),
        CheckedPopupMenuItem(
          value: 'shadows',
          checked: link.settings.diceShadows,
          child: const Text('Dice shadows and results'),
        ),
        CheckedPopupMenuItem(
          value: 'hp',
          checked: link.settings.hpPopups,
          child: const Text('Show healed / damaged'),
        ),
        CheckedPopupMenuItem(
          value: 'stay',
          checked: link.settings.stayConnected,
          child: const Text('Stay connected'),
        ),
        if (link.shareUrl.isNotEmpty)
          const PopupMenuItem(value: 'share', child: Text('Show join QR code')),
        const PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
        const PopupMenuItem(
          value: 'forget',
          child: Text('Forget this pairing'),
        ),
      ],
    );
  }

  Widget _wideBody(String a, double width) {
    final sideWidth = width >= 1200 ? 440.0 : 360.0;
    return Row(
      children: [
        Expanded(
          child: SheetView(link: link, actor: a),
        ),
        const VerticalDivider(width: 1),
        SizedBox(
          width: sideWidth,
          child: Column(
            children: [
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                    value: 0,
                    icon: Icon(Icons.shield),
                    label: Text('Combat'),
                  ),
                  ButtonSegment(
                    value: 1,
                    icon: Icon(Icons.chat),
                    label: Text('Chat'),
                  ),
                ],
                selected: {_side},
                onSelectionChanged: (s) => setState(() => _side = s.first),
              ),
              Expanded(
                child: IndexedStack(
                  index: _side,
                  children: [
                    CTPanel(link: link, actor: a),
                    ChatPanel(link: link, actor: a),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _narrowBody(String a) {
    return Stack(
      children: [
        IndexedStack(
          index: _tab,
          children: [
            SheetView(link: link, actor: a),
            CTPanel(link: link, actor: a),
            ChatPanel(link: link, actor: a),
          ],
        ),
        // While dragging from the sheet, slide the combat tracker up to drop on.
        ListenableBuilder(
          listenable: _drag,
          builder: (context, _) {
            final dragging = _drag.current != null && _tab == 0;
            return AnimatedPositioned(
              duration: const Duration(milliseconds: 180),
              left: 0,
              right: 0,
              bottom: dragging ? 0 : -600,
              height: MediaQuery.sizeOf(context).height * 0.5,
              child: Material(
                elevation: 12,
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(16),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        'Drop on a target',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    Expanded(
                      child: dragging
                          ? CTPanel(link: link, actor: a, dropOnly: true)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.link});
  final TableLink link;

  @override
  Widget build(BuildContext context) {
    String? text;
    if (link.state != LinkState.connected) {
      text = link.lastError ?? 'Reconnecting…';
    } else if (!link.synced && link.characters.isEmpty) {
      text = 'Waiting for Fantasy Grounds…';
    }
    if (text == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Text(text, style: TextStyle(color: scheme.onErrorContainer)),
    );
  }
}

/// Requested Rolls prompts for this device's characters.
class _PromptBanner extends StatelessWidget {
  const _PromptBanner({required this.link});
  final TableLink link;

  @override
  Widget build(BuildContext context) {
    final mine = link.prompts.values
        .where((p) => link.actors.contains(p.actor))
        .toList();
    if (mine.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.tertiaryContainer,
      child: Column(
        children: [
          for (final p in mine)
            ListTile(
              dense: true,
              leading: Icon(Icons.casino, color: scheme.onTertiaryContainer),
              title: Text(
                '${link.actors.length > 1 ? '${link.nameOf(p.actor)}: ' : ''}'
                '${p.desc.isEmpty ? 'Roll requested' : p.desc}',
                style: TextStyle(
                  color: scheme.onTertiaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: p.dice.isEmpty
                  ? null
                  : Text(
                      p.dice,
                      style: TextStyle(color: scheme.onTertiaryContainer),
                    ),
              trailing: Wrap(
                spacing: 8,
                children: [
                  if (p.slots.isNotEmpty)
                    OutlinedButton(
                      onPressed: () => showDiceEntry(context, link, p),
                      child: const Text('Enter dice'),
                    ),
                  FilledButton.icon(
                    onPressed: () => link.answerPrompt(p),
                    icon: const Icon(Icons.casino),
                    label: Text(p.manual ? 'Roll for me' : 'Roll'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _CharacterPicker extends StatelessWidget {
  const _CharacterPicker({required this.link, required this.onMenu});
  final TableLink link;
  final Widget Function(BuildContext, [String?]) onMenu;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Choose your character'),
        actions: [onMenu(context)],
      ),
      body: Column(
        children: [
          _StatusBar(link: link),
          Expanded(
            child: link.characters.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        link.synced
                            ? 'This campaign has no characters yet.'
                            : 'The characters show up here once Fantasy Grounds answers. If nothing happens, '
                                  'ask the GM to load the campaign with the TableLink extension enabled.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView(
                    children: [
                      for (final c in link.characters)
                        ListTile(
                          leading: Portrait(
                            link: link,
                            tokenKey: link.tokens[c.path] ?? '',
                            name: c.name,
                          ),
                          title: Text(c.name),
                          subtitle: c.holders.isEmpty
                              ? null
                              : Text('Played on: ${c.holders.join(', ')}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => link.claim(c.path),
                        ),
                      if (link.companions.isNotEmpty)
                        const ListTile(
                          title: Text(
                            'Companions in combat',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      for (final c in link.companions)
                        ListTile(
                          leading: Portrait(
                            link: link,
                            tokenKey: link.tokens[c.path] ?? '',
                            name: c.name,
                          ),
                          title: Text(c.name),
                          subtitle: Text(
                            c.holders.isEmpty
                                ? 'Familiar, pet or summon'
                                : 'Played on: ${c.holders.join(', ')}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => link.claim(c.path),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// Top-bar toggle for entering physical dice results; filled and coloured while on.
class _OwnDiceButton extends StatelessWidget {
  const _OwnDiceButton({required this.link, required this.onPressed});
  final TableLink link;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final on = link.settings.ownDice;
    final scheme = Theme.of(context).colorScheme;
    final button = on
        ? IconButton.filled(
            onPressed: onPressed,
            style: IconButton.styleFrom(
              backgroundColor: scheme.tertiary,
              foregroundColor: scheme.onTertiary,
            ),
            icon: const Icon(Icons.casino),
            tooltip:
                'Rolling your own dice (on). Tap to let Fantasy Grounds roll.',
          )
        : IconButton(
            onPressed: onPressed,
            icon: const Icon(Icons.casino_outlined),
            tooltip:
                'Roll my own dice (off). Tap to type in physical dice results.',
          );
    return button;
  }
}

/// A thin strip under the top bar while physical dice entry is on.
class _OwnDiceBar extends StatelessWidget {
  const _OwnDiceBar({required this.link, required this.onTurnOff});
  final TableLink link;
  final VoidCallback onTurnOff;

  @override
  Widget build(BuildContext context) {
    if (!link.settings.ownDice) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: InkWell(
        onTap: onTurnOff,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              Icon(Icons.casino, size: 16, color: scheme.onTertiaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Rolling your own dice',
                  style: TextStyle(
                    color: scheme.onTertiaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                'Turn off',
                style: TextStyle(
                  color: scheme.onTertiaryContainer,
                  decoration: TextDecoration.underline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One-shot roll modifiers (5E: ADV, DIS, +2, +5, -2, -5), like FGU's desktop
/// buttons: what's selected applies to the next roll from this device, then clears.
class _ModifierBar extends StatelessWidget {
  const _ModifierBar({required this.link});
  final TableLink link;

  @override
  Widget build(BuildContext context) {
    final buttons = link.modifierButtons;
    if (buttons.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Text('Next roll:', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(width: 6),
            for (final m in buttons)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text('${m['label'] ?? m['key']}'),
                  selected: link.pendingKeys.contains(m['key']),
                  onSelected: (_) => link.toggleKey('${m['key']}'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
