import 'package:flutter/material.dart';

import '../connection.dart';
import '../format.dart';
import '../tree.dart';
import 'drag.dart';
import 'edit_dialogs.dart';
import 'sheet_view.dart';
import 'sheet_widgets.dart';
import 'stat_details.dart';

// ---------------------------------------------------------------- portraits

/// A character portrait or token from the GM's computer, or an initial.
class Portrait extends StatelessWidget {
  const Portrait({super.key, required this.link, required this.tokenKey, required this.name, this.size = 40});
  final TableLink link;
  final String tokenKey;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final img = link.image(tokenKey);
    final bytes = img?.bytes;
    return CircleAvatar(
      radius: size / 2,
      backgroundImage: bytes != null ? MemoryImage(bytes) : null,
      child: bytes == null ? Text(name.isEmpty ? '?' : name[0].toUpperCase()) : null,
    );
  }
}

// ---------------------------------------------------------------- physical dice

/// Type in physical dice results for a pending roll, one box per die.
Future<void> showDiceEntry(BuildContext context, TableLink link, RollPrompt p) async {
  final values = await showDialog<List<int>>(
    context: context,
    builder: (context) => _DiceEntryDialog(prompt: p),
  );
  if (values != null) link.fillPrompt(p, values);
}

class _DiceEntryDialog extends StatefulWidget {
  const _DiceEntryDialog({required this.prompt});
  final RollPrompt prompt;

  @override
  State<_DiceEntryDialog> createState() => _DiceEntryDialogState();
}

class _DiceEntryDialogState extends State<_DiceEntryDialog> {
  late final controllers = [for (final _ in widget.prompt.slots) TextEditingController()];
  String? error;

  int _sides(String die) => int.tryParse(die.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;

  void _submit() {
    final out = <int>[];
    for (var i = 0; i < controllers.length; i++) {
      final n = int.tryParse(controllers[i].text.trim());
      final sides = _sides(widget.prompt.slots[i]);
      if (n == null || n < 1 || (sides > 0 && n > sides)) {
        setState(() => error = 'Die ${i + 1} (${widget.prompt.slots[i]}) needs a number from 1 to $sides.');
        return;
      }
      out.add(n);
    }
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.prompt;
    return AlertDialog(
      title: Text(p.desc.isEmpty ? 'Enter your dice' : cleanRollText(p.desc)),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (p.dice.isNotEmpty) Text('Roll ${p.dice}'),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (var i = 0; i < p.slots.length; i++)
              SizedBox(
                width: 84,
                child: TextField(
                  controller: controllers[i],
                  autofocus: i == 0,
                  keyboardType: TextInputType.number,
                  textInputAction: i == p.slots.length - 1 ? TextInputAction.done : TextInputAction.next,
                  onSubmitted: (_) => i == p.slots.length - 1 ? _submit() : null,
                  decoration: InputDecoration(labelText: p.slots[i], border: const OutlineInputBorder()),
                ),
              ),
          ]),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Later')),
        FilledButton(onPressed: _submit, child: const Text('Submit')),
      ],
    );
  }
}

// ---------------------------------------------------------------- party loot

class LootWidget extends StatelessWidget {
  const LootWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  Future<void> _take(BuildContext context, LootItem item) async {
    var count = 1;
    if (item.count > 1) {
      final n = await editNumber(context, 'Take how many ${item.name}?', item.count,
          help: 'The party has ${item.count}.');
      if (n == null || n < 1) return;
      count = n.toInt().clamp(1, item.count);
    }
    ctx.link.takeItem(ctx.actor, item, count);
  }

  @override
  Widget build(BuildContext context) {
    final loot = ctx.link.loot;
    return Section(
      title: (spec['title'] as String?) ?? 'Party loot',
      child: loot.isEmpty
          ? Text('Nothing on the party sheet. Items the GM puts in the party inventory show up here.',
              style: Theme.of(context).textTheme.bodySmall)
          : Card(
              margin: EdgeInsets.zero,
              child: Column(children: [
                for (final item in loot)
                  ListTile(
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text(item.name),
                    subtitle: item.type.isEmpty ? null : Text(item.type),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (item.count > 1) Text('×${item.count}  '),
                      FilledButton.tonal(onPressed: () => _take(context, item), child: const Text('Take')),
                    ]),
                  ),
              ]),
            ),
    );
  }
}

// ---------------------------------------------------------------- NPC companions

/// An NPC's traits and actions (5E text blocks), with a chip for every roll
/// FGU found in the text: "+4 to hit", "7 (2d4 + 2) piercing damage"...
class NpcPowersWidget extends StatelessWidget {
  const NpcPowersWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  IconData _icon(String type) => switch (type) {
        'attack' => Icons.gps_fixed,
        'damage' => Icons.flare,
        'heal' => Icons.healing,
        'powersave' => Icons.shield,
        'effect' => Icons.bolt,
        _ => Icons.casino,
      };

  @override
  Widget build(BuildContext context) {
    final lists = [for (final l in (spec['lists'] as List? ?? const [])) if (l is Map) l];
    final parsed = ctx.link.actorActions[ctx.actor] ?? const {};
    final sections = <Widget>[];
    for (final l in lists) {
      final path = '${l['path']}';
      final items = childrenOf(ctx.node(path)).entries.where((e) => e.value is Map).toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      if (items.isEmpty) continue;
      sections.add(Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Text('${l['title']}', style: Theme.of(context).textTheme.titleSmall),
      ));
      sections.add(Card(
        margin: EdgeInsets.zero,
        child: Column(children: [
          for (final e in items)
            _npcPower(context, '$path.${e.key}', e.value, parsed[ctx.abs('$path.${e.key}')] ?? const []),
        ]),
      ));
    }
    if (sections.isEmpty) return const SizedBox.shrink();
    return Section(
      title: spec['title'] as String?,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: sections),
    );
  }

  Widget _npcPower(BuildContext context, String rel, Object? power, List<Map<String, dynamic>> actions) {
    final name = textAt(power, 'name');
    final desc = formattedToPlain(textAt(power, 'desc'));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        if (desc.isNotEmpty) Text(desc, style: Theme.of(context).textTheme.bodySmall),
        if (actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i < actions.length; i++)
                ActionChipButton(
                  link: ctx.link,
                  actor: ctx.actor,
                  action: {'kind': 'npcpower', 'node': ctx.abs(rel), 'index': i + 1},
                  label: '$name: ${actions[i]['label'] ?? actions[i]['type']}',
                  text: '${(actions[i]['label'] ?? '').toString().isEmpty ? capitalize('${actions[i]['type']}') : actions[i]['label']}',
                  icon: _icon('${actions[i]['type']}'),
                ),
            ]),
          ),
      ]),
    );
  }
}

/// Skills written as text ("Perception +3, Stealth +4"), each rollable.
class SkillStringWidget extends StatelessWidget {
  const SkillStringWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  static final _skill = RegExp(r"([A-Za-z][A-Za-z ']*?)\s*([+-]\s*\d+)");

  @override
  Widget build(BuildContext context) {
    final text = ctx.text('${spec['path']}');
    final skills = [
      for (final m in _skill.allMatches(text))
        (name: m.group(1)!.trim(), bonus: int.parse(m.group(2)!.replaceAll(' ', '')))
    ];
    if (skills.isEmpty) return const SizedBox.shrink();
    return Section(
      title: spec['title'] as String?,
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final s in skills)
          ActionChipButton(
            link: ctx.link,
            actor: ctx.actor,
            action: {'kind': 'npcskill', 'skill': s.name, 'bonus': s.bonus},
            label: s.name,
            text: '${s.name} ${signed(s.bonus)}',
            drag: false,
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- auto layouts

/// Finds the usual CoreRPG-family lists in any ruleset's record and offers the
/// rolls FGU says it can do: weapons (attack/damage), powers and spells with
/// actions, plus any dice fields. Used by the generic layout and as a building
/// block for ruleset packs.
class AutoActionsWidget extends StatelessWidget {
  const AutoActionsWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  static String _name(Object? node) {
    for (final k in const ['name', 'label', 'title']) {
      final t = textAt(node, k);
      if (t.isNotEmpty) return t;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final link = ctx.link;
    final out = <Widget>[];
    final only = spec['only'] as String?;
    bool want(String section) => only == null || only == section;

    // Weapons: a weapon list, or (Traveller-style) inventory items whose type is a weapon.
    var weaponPath = 'weaponlist';
    Object? weaponFilter;
    var weapons = childrenOf(ctx.node(weaponPath)).entries.where((e) => e.value is Map).toList();
    if (weapons.isEmpty) {
      weaponPath = 'inventorylist';
      weaponFilter = const {'field': 'type', 'contains': 'weapon'};
      weapons = childrenOf(ctx.node(weaponPath)).entries
          .where((e) => e.value is Map && matchesFilter(e.value, weaponFilter))
          .toList();
    }
    if (want('weapons') && weapons.isNotEmpty && (link.supports('attack') || link.supports('damage'))) {
      out.add(buildSheetWidget(ctx, {
        'type': 'list',
        'title': 'Weapons',
        'path': weaponPath,
        'filter': ?weaponFilter,
        'sort': 'name',
        'row': {
          'title': 'name',
          'subtitle': 'properties',
          'buttons': [
            if (link.supports('attack')) {'label': 'Attack', 'icon': 'target', 'action': {'kind': 'attack', 'node': '{node}'}},
            if (link.supports('damage')) {'label': 'Damage', 'icon': 'burst', 'action': {'kind': 'damage', 'node': '{node}'}},
          ],
        },
      }));
    }

    // Traveller-style "Misc Actions" (named skill/heal/tactics rolls)
    if (want('misc') && childrenOf(ctx.node('miscactions')).isNotEmpty && link.supports('miscaction')) {
      out.add(buildSheetWidget(ctx, {
        'type': 'list',
        'title': 'Misc actions',
        'path': 'miscactions',
        'sort': 'name',
        'row': {
          'title': 'name',
          'subtitle': 'action',
          'value': 'total',
          'format': 'signed',
          'tap': {'kind': 'miscaction', 'node': '{node}'},
        },
      }));
    }

    // CoreRPG-style powers (powers.*.actions.*)
    if (want('powers') && childrenOf(ctx.node('powers')).isNotEmpty) {
      out.add(buildSheetWidget(ctx, {
        'type': 'powers',
        'title': 'Powers & Abilities',
        'path': 'powers',
        'group': 'group',
        'name': 'name',
        'level': 'level',
        'summary': 'shortdescription',
        'description': 'description',
        'actions': 'actions',
        'actionOrder': 'order',
        'actionKind': 'power',
        if (link.supports('cast')) 'cast': {'slotsPath': 'powermeta', 'patterns': ['spellslots{n}', 'pactmagicslots{n}']},
      }));
    }

    // 3.5E-style spell lists (spellset.*.levels.*.spells.*.actions.*)
    final spellRows = <Widget>[];
    childrenOf(ctx.node('spellset')).forEach((setKey, set) {
      final setName = _name(set);
      childrenOf(getNode(set, 'levels')).forEach((levelKey, level) {
        childrenOf(getNode(level, 'spells')).forEach((spellKey, spell) {
          final actions = childrenOf(getNode(spell, 'actions')).entries.where((e) => e.value is Map).toList()
            ..sort((a, b) => (numAt(a.value, 'order') ?? 0).compareTo(numAt(b.value, 'order') ?? 0));
          if (actions.isEmpty) return;
          final rel = 'spellset.$setKey.levels.$levelKey.spells.$spellKey';
          final name = _name(spell);
          spellRows.add(ListTile(
            title: Text(name),
            subtitle: Text([if (setName.isNotEmpty) setName, levelKey.replaceAll('level', 'Level ')].join(' · ')),
            isThreeLine: false,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            trailing: null,
          ));
          spellRows.add(Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final a in actions)
                ActionChipButton(
                  link: link,
                  actor: ctx.actor,
                  action: {'kind': 'spell', 'node': ctx.abs('$rel.actions.${a.key}')},
                  label: '$name: ${capitalize(textAt(a.value, 'type'))}',
                  text: _actionText(a.value),
                ),
            ]),
          ));
        });
      });
    });
    if (want('spells') && spellRows.isNotEmpty && link.supports('spell')) {
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Section(title: 'Spells', child: Card(margin: EdgeInsets.zero, child: Column(children: spellRows))),
      ));
    }

    if (out.isEmpty && only == null) {
      out.add(Text('No weapons, powers or spells found on this character. Rolls stored as dice appear in All data.',
          style: Theme.of(context).textTheme.bodySmall));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: out);
  }

  static String _actionText(Object? a) {
    final type = textAt(a, 'type');
    final label = textAt(a, 'label').split(';').first.replaceAll(RegExp(r'^[\$#\s]+'), '').trim();
    final t = capitalize(type.isEmpty ? 'use' : type);
    return type == 'effect' && label.isNotEmpty ? 'Effect: $label' : t;
  }
}

/// Entries nested in groups, each with a chip per roll it has: Pathfinder 2E's
/// activities (activityset.* > sections.* > activities.* > actions.*). Every
/// group under `path` is a section titled by `groupName`; each list under it
/// named by `levels` (all but the last) is a collapsible part titled by
/// `partName`; the last level holds the entries. Entries without actions are
/// left out unless `showAll`.
class ActionTreeWidget extends StatelessWidget {
  const ActionTreeWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final link = ctx.link;
    final kind = '${spec['actionKind'] ?? 'spell'}';
    if (!link.supports(kind)) return const SizedBox.shrink();
    final levels = [for (final l in (spec['levels'] as List? ?? const [])) '$l'];
    if (levels.isEmpty) return const SizedBox.shrink();
    final groupName = '${spec['groupName'] ?? 'label'}';
    final partName = '${spec['partName'] ?? 'label'}';
    final nameKey = '${spec['name'] ?? 'name'}';
    final actionsKey = '${spec['actions'] ?? 'actions'}';
    final orderKey = '${spec['actionOrder'] ?? 'order'}';
    final showAll = spec['showAll'] == true;
    final root = '${spec['path']}';

    List<MapEntry<String, dynamic>> sorted(Object? node, String by) {
      final l = childrenOf(node).entries.where((e) => e.value is Map).toList();
      l.sort((a, b) {
        final c = textAt(a.value, by).compareTo(textAt(b.value, by));
        return c != 0 ? c : a.key.compareTo(b.key);
      });
      return l;
    }

    Widget entry(String rel, Object? node) {
      final name = textAt(node, nameKey);
      final actions = sorted(getNode(node, actionsKey), orderKey);
      final sub = spec['subtitle'] != null ? textAt(node, '${spec['subtitle']}') : '';
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          if (sub.isNotEmpty) Text(sub, style: Theme.of(context).textTheme.bodySmall),
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final a in actions)
                  ActionChipButton(
                    link: link,
                    actor: ctx.actor,
                    action: {'kind': kind, 'node': ctx.abs('$rel.$actionsKey.${a.key}')},
                    label: '$name: ${capitalize(textAt(a.value, 'type'))}',
                    text: AutoActionsWidget._actionText(a.value),
                  ),
              ]),
            ),
        ]),
      );
    }

    // Walks the remaining levels below a part, collecting its entries.
    void collect(String rel, Object? node, int depth, List<Widget> out) {
      final listKey = levels[depth];
      for (final e in sorted(getNode(node, listKey), nameKey)) {
        final childRel = '$rel.$listKey.${e.key}';
        if (depth == levels.length - 1) {
          if (showAll || childrenOf(getNode(e.value, actionsKey)).isNotEmpty) out.add(entry(childRel, e.value));
        } else {
          collect(childRel, e.value, depth + 1, out);
        }
      }
    }

    final sections = <Widget>[];
    for (final g in sorted(ctx.node(root), spec['groupOrder'] as String? ?? 'order')) {
      final gRel = '$root.${g.key}';
      final parts = <Widget>[];
      if (levels.length == 1) {
        final rows = <Widget>[];
        collect(gRel, g.value, 0, rows);
        parts.addAll(rows);
      } else {
        for (final part in sorted(getNode(g.value, levels.first), partName)) {
          final rows = <Widget>[];
          collect('$gRel.${levels.first}.${part.key}', part.value, 1, rows);
          if (rows.isEmpty) continue;
          parts.add(ExpansionTile(
            title: Text(textAt(part.value, partName)),
            subtitle: Text('${rows.length}'),
            childrenPadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (var i = 0; i < rows.length; i++) ...[if (i > 0) const Divider(height: 1), rows[i]]],
          ));
        }
      }
      if (parts.isEmpty) continue;
      sections.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Section(
          title: textAt(g.value, groupName),
          child: Card(margin: EdgeInsets.zero, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: parts)),
        ),
      ));
    }
    if (sections.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (spec['title'] != null) Section(title: '${spec['title']}', child: const SizedBox.shrink()),
      ...sections,
    ]);
  }
}

/// Ability checks, saves, skills and initiative for any CoreRPG-family record.
class AutoSkillsWidget extends StatelessWidget {
  const AutoSkillsWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  static const _abilityOrder = ['strength', 'dexterity', 'constitution', 'intelligence', 'wisdom', 'charisma'];

  @override
  Widget build(BuildContext context) {
    final link = ctx.link;
    final out = <Widget>[];
    final only = spec['only'] as String?;
    bool want(String section) => only == null || only == section;

    // Abilities: any abilities.<name> with a score or bonus.
    final abilities = childrenOf(ctx.node('abilities')).entries
        .where((e) => e.value is Map && (numAt(e.value, 'score') != null || numAt(e.value, 'bonus') != null))
        .map((e) => e.key)
        .toList()
      ..sort((a, b) {
        final ia = _abilityOrder.indexOf(a), ib = _abilityOrder.indexOf(b);
        return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
      });
    if (want('abilities') && abilities.isNotEmpty) {
      out.add(buildSheetWidget(ctx, {
        'type': 'abilities',
        'title': 'Abilities',
        'items': [for (final a in abilities) {'key': a, 'label': a.length > 3 ? a.substring(0, 3).toUpperCase() : a.toUpperCase()}],
        'score': 'abilities.{key}.score',
        'bonus': 'abilities.{key}.bonus',
        if (abilities.any((a) => numAt(ctx.node('abilities.$a'), 'save') != null)) 'save': 'abilities.{key}.save',
        if (link.supports('check')) 'checkAction': {'kind': 'check', 'stat': '{key}'},
        if (link.supports('save') && abilities.any((a) => numAt(ctx.node('abilities.$a'), 'save') != null))
          'saveAction': {'kind': 'save', 'stat': '{key}'},
      }));
    }

    // Traveller-style characteristics: attributes.strength with attributes.str_mod.
    final attrs = childrenOf(ctx.node('attributes'));
    final characteristics = [
      for (final e in attrs.entries)
        if (leafType(e.value) == 'number' && e.key.length > 3 && attrs.containsKey('${e.key.substring(0, 3)}_mod'))
          e.key
    ];
    if (want('abilities') && abilities.isEmpty && characteristics.isNotEmpty) {
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Section(
          title: 'Characteristics',
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in characteristics)
              ActionChipButton(
                link: link,
                actor: ctx.actor,
                action: {'kind': 'check', 'stat': c},
                label: capitalize(c),
                text: '${c.substring(0, 3).toUpperCase()} ${plain(numAt(attrs[c], ''))} '
                    '(${signed(numAt(attrs['${c.substring(0, 3)}_mod'], ''))})',
                drag: false,
              ),
          ]),
        ),
      ));
    }

    // Separate saves (3.5E family: saves.fortitude.total...)
    final saves = childrenOf(ctx.node('saves')).entries.where((e) => numAt(e.value, 'total') != null).toList();
    if (want('saves') && saves.isNotEmpty && link.supports('save')) {
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Section(
          title: 'Saves',
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in saves)
              Row(mainAxisSize: MainAxisSize.min, children: [
                ActionChipButton(
                  link: link,
                  actor: ctx.actor,
                  action: {'kind': 'save', 'stat': s.key},
                  label: '${capitalize(s.key)} save',
                  text: '${capitalize(s.key)} ${signed(numAt(s.value, 'total'))}',
                  drag: false,
                ),
                StatInfoButton(ctx: ctx, rel: 'saves.${s.key}', title: '${capitalize(s.key)} save'),
              ]),
          ]),
        ),
      ));
    }

    // Initiative
    final init = ctx.number('initiative.total') ?? ctx.number('initiative');
    if (want('init') && init != null && link.supports('init')) {
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            ActionChipButton(
              link: link,
              actor: ctx.actor,
              action: const {'kind': 'init'},
              label: 'Initiative',
              text: 'Initiative ${signed(init)}',
              drag: false,
            ),
            if (ctx.node('initiative') is Map) StatInfoButton(ctx: ctx, rel: 'initiative', title: 'Initiative'),
          ]),
        ),
      ));
    }

    // Skills: skilllist entries named by "name" or "label".
    final skills = childrenOf(ctx.node('skilllist'));
    if (want('skills') && skills.isNotEmpty) {
      final titleKey = skills.values.any((v) => textAt(v, 'name').isNotEmpty) ? 'name' : 'label';
      out.add(buildSheetWidget(ctx, {
        'type': 'list',
        'title': 'Skills',
        'path': 'skilllist',
        'sort': titleKey,
        'row': {
          'title': titleKey,
          'subtitle': 'stat',
          'value': 'total',
          'format': 'signed',
          if (link.supports('skill')) 'tap': {'kind': 'skill', 'node': '{node}'},
        },
      }));
    }

    if (out.isEmpty && only == null) {
      out.add(Text('No abilities or skills found on this character.', style: Theme.of(context).textTheme.bodySmall));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: out);
  }
}


// ---------------------------------------------------------------- shapeshifting

/// Polymorphism extension (5E Wild Shape, Polymorph...): pick a form the GM
/// added to the character in FGU and transform, or revert. Shown only when FGU
/// has the extension and the character has forms.
class ShapeshiftWidget extends StatefulWidget {
  const ShapeshiftWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  State<ShapeshiftWidget> createState() => _ShapeshiftWidgetState();
}

class _ShapeshiftWidgetState extends State<ShapeshiftWidget> {
  String? _form;
  String? _filter;

  @override
  Widget build(BuildContext context) {
    final ctx = widget.ctx;
    final link = ctx.link;
    if (!link.kinds.contains('shapeshift')) return const SizedBox.shrink();
    final forms = [
      for (final e in childrenOf(ctx.node('polymorphism')).values)
        if (e is Map && textAt(e, 'DisplayText').isNotEmpty && numAt(e, 'valid') != 0) textAt(e, 'DisplayText')
    ]..sort();
    final active = ctx.number('polymorphism.active') == 1;
    final current = ctx.text('polymorphism_selected').replaceFirst(':::', '');
    final filters = link.shapeFilters[ctx.actor] ?? const <String>[];
    if (forms.isEmpty && !active) return const SizedBox.shrink();
    final form = _form ?? (forms.contains(current) ? current : (forms.isEmpty ? null : forms.first));
    final savedFilter = ctx.text('polymorphism_filter');
    final filter = _filter ?? (filters.contains(savedFilter) ? savedFilter : (filters.isEmpty ? null : filters.first));
    final formEntry = link.actors.where((a) => link.formOf(a) == ctx.actor).firstOrNull;

    return Section(
      title: (widget.spec['title'] as String?) ?? 'Shapeshift',
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: active || formEntry != null
              ? Row(children: [
                  const Icon(Icons.pets),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Shapeshifted into ${current.isEmpty ? 'a form' : current}')),
                  FilledButton.tonal(
                    onPressed: () => link.shapeshift(ctx.actor, on: false),
                    child: const Text('Revert'),
                  ),
                ])
              : Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (filters.length > 1)
                    DropdownButton<String>(
                      value: filter,
                      items: [for (final f in filters) DropdownMenuItem(value: f, child: Text(f))],
                      onChanged: (v) => setState(() => _filter = v),
                    ),
                  DropdownButton<String>(
                    value: form,
                    hint: const Text('Pick a form'),
                    items: [for (final f in forms) DropdownMenuItem(value: f, child: Text(f))],
                    onChanged: (v) => setState(() => _form = v),
                  ),
                  FilledButton.icon(
                    onPressed: form == null ? null : () => link.shapeshift(ctx.actor, on: true, form: form, filter: filter),
                    icon: const Icon(Icons.pets),
                    label: const Text('Transform'),
                  ),
                ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- summoned companions

/// 5E summon stats on a companion (2024 rules: Primal Companion, summon spells):
/// level, modifier, proficiency, attack and DC, which its abilities use.
/// "Fill from" copies them from the character the companion belongs to.
class SummonWidget extends StatelessWidget {
  const SummonWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  static const _fields = [
    ('summon_level', 'Level'),
    ('summon_mod', 'Modifier'),
    ('summon_pb', 'Proficiency'),
    ('summon_attack', 'Attack'),
    ('summon_dc', 'Save DC'),
  ];

  @override
  Widget build(BuildContext context) {
    if (ctx.node('summon') == null && ctx.node('summon_level') == null) return const SizedBox.shrink();
    final owner = ctx.link.companionInfo(ctx.actor)?.linkedTo ?? '';
    final ownerTree = ctx.link.trees[owner];
    return Section(
      title: (spec['title'] as String?) ?? 'Summon stats',
      trailing: ownerTree == null
          ? null
          : TextButton.icon(
              onPressed: () => _fillFrom(ownerTree),
              icon: const Icon(Icons.download, size: 18),
              label: Text('Fill from ${ctx.link.nameOf(owner)}'),
            ),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (field, label) in _fields)
          InkWell(
            onTap: () => ctx.editNumberAt(context, field, label),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: Theme.of(context).textTheme.labelSmall),
                Text(plain(ctx.number(field)), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
      ]),
    );
  }

  /// Rangers use their ranger level and Wisdom; anyone else their total level
  /// and best spellcasting ability (Int, Wis or Cha).
  void _fillFrom(Map<String, dynamic> owner) {
    var level = numAt(owner, 'level') ?? 0;
    String? stat;
    for (final c in childrenOf(getNode(owner, 'classes')).values) {
      if (textAt(c, 'name').toLowerCase().contains('ranger')) {
        level = numAt(c, 'level') ?? level;
        stat = 'wisdom';
      }
    }
    if (stat == null) {
      num best = -99;
      for (final s in const ['intelligence', 'wisdom', 'charisma']) {
        final b = numAt(owner, 'abilities.$s.bonus') ?? -99;
        if (b > best) {
          best = b;
          stat = s;
        }
      }
    }
    final mod = numAt(owner, 'abilities.$stat.bonus') ?? 0;
    final pb = numAt(owner, 'profbonus') ?? 2;
    ctx.set('summon', 1, vtype: 'number', label: 'Summon');
    ctx.set('summon_level', level, vtype: 'number', label: 'Summon level');
    ctx.set('summon_mod', mod, vtype: 'number', label: 'Summon modifier');
    ctx.set('summon_pb', pb, vtype: 'number', label: 'Summon proficiency');
    ctx.set('summon_attack', mod + pb, vtype: 'number', label: 'Summon attack');
    ctx.set('summon_dc', 8 + mod + pb, vtype: 'number', label: 'Summon DC');
  }
}
