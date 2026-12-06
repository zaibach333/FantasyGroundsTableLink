import 'package:flutter/material.dart';

import '../format.dart';
import '../power_uses.dart';
import '../tree.dart';
import 'drag.dart';
import 'edit_dialogs.dart';
import 'extra_widgets.dart';
import 'formatted_text.dart';
import 'library_screen.dart';
import 'stat_details.dart';
import 'sheet_view.dart';

/// Layout-pack widget types (see docs/layout-packs.md).
Widget buildSheetWidget(SheetCtx ctx, Map<String, dynamic> spec) {
  final w = switch (spec['type']) {
    'list' => ListWidget(ctx: ctx, spec: spec),
    'powers' => PowersWidget(ctx: ctx, spec: spec),
    'abilities' => AbilitiesWidget(ctx: ctx, spec: spec),
    'stats' => StatsWidget(ctx: ctx, spec: spec),
    'hp' => HpWidget(ctx: ctx, spec: spec),
    'deathsaves' => DeathSavesWidget(ctx: ctx, spec: spec),
    'slots' => SlotsWidget(ctx: ctx, spec: spec),
    'field' => FieldWidget(ctx: ctx, spec: spec),
    'dice' => DiceTray(ctx: ctx),
    'tree' => TreeWidget(ctx: ctx, spec: spec),
    'loot' => LootWidget(ctx: ctx, spec: spec),
    'npcpowers' => NpcPowersWidget(ctx: ctx, spec: spec),
    'skillstring' => SkillStringWidget(ctx: ctx, spec: spec),
    'autoActions' => AutoActionsWidget(ctx: ctx, spec: spec),
    'actionTree' => ActionTreeWidget(ctx: ctx, spec: spec),
    'autoSkills' => AutoSkillsWidget(ctx: ctx, spec: spec),
    'shapeshift' => ShapeshiftWidget(ctx: ctx, spec: spec),
    'summon' => SummonWidget(ctx: ctx, spec: spec),
    _ => Text('Unknown widget "${spec['type']}"'),
  };
  return Padding(padding: const EdgeInsets.only(bottom: 16), child: w);
}

class Section extends StatelessWidget {
  const Section({super.key, required this.title, required this.child, this.trailing});
  final String? title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    if (title == null || title!.isEmpty) return child;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(title!.toUpperCase(),
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  letterSpacing: 1.2, color: Theme.of(context).colorScheme.primary)),
        ),
        ?trailing,
      ]),
      const SizedBox(height: 6),
      child,
    ]);
  }
}

String _fmt(num? v, Object? format) => format == 'signed' ? signed(v) : plain(v);

/// A formula from an action's own data, for when FGU has no text for it:
/// damage/heal clause lists (dice + bonus + type), attack modifiers, save DCs.
String actionFormula(Object? node) {
  String clauses(String list) {
    final out = <String>[];
    for (final c in childrenOf(getNode(node, list)).values) {
      final dice = valueAt(c, 'dice');
      var s = dice is List ? _groupDice(dice) : '';
      final bonus = numAt(c, 'bonus') ?? numAt(c, 'modifier') ?? 0;
      if (bonus != 0) s = s.isEmpty ? plain(bonus) : '$s${signed(bonus)}';
      final stat = textAt(c, 'stat');
      if (stat.isNotEmpty && stat != 'none') s = '$s+${stat.substring(0, stat.length.clamp(0, 3)).toUpperCase()}';
      final type = textAt(c, 'type').isNotEmpty ? textAt(c, 'type') : textAt(c, 'dmgtype');
      if (type.isNotEmpty) s = '$s $type';
      if (s.trim().isNotEmpty) out.add(s.trim());
    }
    return out.join(' + ');
  }

  final damage = clauses('damagelist');
  if (damage.isNotEmpty) return damage;
  final heal = clauses('heallist');
  if (heal.isNotEmpty) return heal;
  final atk = numAt(node, 'atkmod');
  if (atk != null && atk != 0) return signed(atk);
  final save = textAt(node, 'savetype');
  if (save.isNotEmpty) {
    final dc = numAt(node, 'savedcmod');
    return '${capitalize(save.substring(0, save.length.clamp(0, 3)))}${dc != null && dc != 0 ? ' DC ${signed(dc)}' : ''}';
  }
  final dice = valueAt(node, 'dice');
  if (dice is List && dice.isNotEmpty) return _groupDice(dice);
  return '';
}

/// ["d6","d6","d8"] -> "2d6+1d8"
String _groupDice(List dice) {
  final counts = <String, int>{};
  for (final d in dice) {
    final s = '$d'.replaceFirst('-', '');
    if (s.isNotEmpty) counts[s] = (counts[s] ?? 0) + 1;
  }
  return counts.entries.map((e) => '${e.value}${e.key}').join('+');
}

/// "Heal" + "1d8+3" -> "Heal 1d8+3". Effects already name themselves.
String _withDetail(String label, String detail, {String? fallback}) {
  if (detail.isEmpty) return fallback ?? label;
  if (label.startsWith('Effect')) return label;
  return '$label $detail';
}

/// List filters: {"field": "type", "contains": "weapon"} and/or {"field": "carried", "min": 1}.
bool matchesFilter(Object? item, Object? filter) {
  final filters = filter is List ? filter : (filter == null ? const [] : [filter]);
  for (final f in filters) {
    if (f is! Map) continue;
    final field = '${f['field']}';
    if (f['contains'] != null && !textAt(item, field).toLowerCase().contains('${f['contains']}'.toLowerCase())) {
      return false;
    }
    if (f['min'] is num && (numAt(item, field) ?? 0) < (f['min'] as num)) return false;
  }
  return true;
}

// ---------------------------------------------------------------- header stat

class HeaderStat extends StatelessWidget {
  const HeaderStat({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String value;
    if (spec['type'] == 'hp') {
      final total = ctx.number('${spec['total']}') ?? 0;
      final wounds = ctx.number('${spec['wounds']}') ?? 0;
      final temp = ctx.number('${spec['temp']}') ?? 0;
      value = '${plain(total - wounds)}/${plain(total)}${temp > 0 ? ' +${plain(temp)}' : ''}';
    } else {
      value = _fmt(ctx.number('${spec['path']}'), spec['format']);
      // "max": shown as current/max (Traveller: END 3/8).
      if (spec['max'] is String) value = '$value/${plain(ctx.number('${spec['max']}') ?? 0)}';
    }
    final box = Container(
      constraints: const BoxConstraints(minWidth: 64),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('${spec['label']}', style: Theme.of(context).textTheme.labelSmall),
        Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      ]),
    );
    final action = spec['action'];
    // "details": the node whose breakdown to show (hold or right-click; a plain
    // tap when the box has nothing else to do).
    final details = spec['details'] as String?;
    void openDetails() => openStatDetails(context, ctx, details!, '${spec['detailsTitle'] ?? spec['label']}');
    if (action is Map<String, dynamic>) {
      final target = ActionTarget(
          link: ctx.link, actor: ctx.actor, action: ctx.action(action), label: '${spec['label']}', drag: false, child: box);
      if (details == null) return target;
      return GestureDetector(onLongPress: openDetails, onSecondaryTap: openDetails, child: target);
    }
    if (details != null && spec['type'] != 'hp') {
      return Tooltip(
        message: 'How ${spec['label']} is worked out',
        child: InkWell(borderRadius: BorderRadius.circular(8), onTap: openDetails, child: box),
      );
    }
    if (spec['type'] == 'hp') {
      return Tooltip(
        message: 'Change hit points',
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => showHpEditor(context, ctx, spec),
          child: box,
        ),
      );
    }
    return box;
  }
}

/// The HP editor (damage, heal, temp, current, max) in a bottom sheet, from
/// the header's HP box on any tab. Rebuilds as FGU confirms each change.
Future<void> showHpEditor(BuildContext context, SheetCtx ctx, Map<String, dynamic> spec) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => ListenableBuilder(
      listenable: ctx.link,
      builder: (context, _) {
        final tree = ctx.link.trees[ctx.actor];
        if (tree is! Map<String, dynamic>) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: HpWidget(ctx: SheetCtx(ctx.link, ctx.actor, tree), spec: {...spec, 'title': 'Hit points'}),
        );
      },
    ),
  );
}

// ---------------------------------------------------------------- list

class ListWidget extends StatelessWidget {
  const ListWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final path = '${spec['path']}';
    final row = (spec['row'] as Map<String, dynamic>?) ?? const {};
    final titleKey = '${row['title'] ?? 'name'}';
    final items = childrenOf(ctx.node(path)).entries
        .where((e) => e.value is Map && matchesFilter(e.value, spec['filter']))
        .toList();
    if (spec['sort'] != null) {
      final k = '${spec['sort']}';
      items.sort((a, b) => textAt(a.value, k).toLowerCase().compareTo(textAt(b.value, k).toLowerCase()));
    }
    if (items.isEmpty) return const SizedBox.shrink();
    if (spec['compact'] == true) {
      return Section(
        title: spec['title'] as String?,
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in items)
            InputChip(
              label: Text(row['value'] != null
                  ? '${textAt(e.value, titleKey)}: ${plain(numAt(e.value, '${row['value']}'))}'
                  : textAt(e.value, titleKey)),
              onPressed: row['valueEditable'] == true
                  ? () => ctx.editNumberAt(context, '$path.${e.key}.${row['value']}', textAt(e.value, titleKey))
                  : null,
            ),
        ]),
      );
    }
    return Section(
      title: spec['title'] as String?,
      child: Card(
        margin: EdgeInsets.zero,
        child: Column(children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _ListRow(ctx: ctx, row: row, rel: '$path.${items[i].key}', item: items[i].value),
          ],
        ]),
      ),
    );
  }
}

class _ListRow extends StatelessWidget {
  const _ListRow({required this.ctx, required this.row, required this.rel, required this.item});
  final SheetCtx ctx;
  final Map<String, dynamic> row;
  final String rel;
  final Object? item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = playerNameOf(item, '${row['title'] ?? 'name'}');
    final subtitle = row['subtitle'] != null ? capitalize(textAt(item, '${row['subtitle']}')) : '';
    final descRaw = row['description'] != null ? textAt(item, '${row['description']}') : '';
    final desc = formattedToPlain(descRaw);
    final prof = row['prof'] != null ? numAt(item, '${row['prof']}') : null;
    // "ifField": only for entries where that field has a value (SWADE powers
    // without damage get no Damage button).
    final buttons = [
      for (final b in (row['buttons'] as List? ?? const []))
        if (b is Map<String, dynamic> &&
            (b['ifField'] == null || textAt(item, '${b['ifField']}').trim().isNotEmpty) &&
            // "if": a list filter the entry must pass (3.5E: 2nd attack only with "attacks" >= 2)
            matchesFilter(item, b['if']))
          b
    ];
    final tap = row['tap'] as Map<String, dynamic>?;
    final counter = row['counter'] as Map<String, dynamic>?;
    // What this entry links to (a weapon's inventory item, the library record
    // a feat came from...), or with "details": the entry itself.
    final libPath = (row['libraryLink'] == false ? null : recordLinkOf(item, ctx.actor)) ??
        (row['details'] == true ? ctx.abs(rel) : null);

    Widget? valueWidget;
    if (row['value'] != null) {
      final rel2 = '$rel.${row['value']}';
      final text = Text(_fmt(numAt(item, '${row['value']}'), row['format']),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold));
      valueWidget = row['valueEditable'] == true
          ? InkWell(onTap: () => ctx.editNumberAt(context, rel2, title), child: Padding(padding: const EdgeInsets.all(6), child: text))
          : text;
    }

    Widget main = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(children: [
        if (prof != null) _ProfDot(level: prof),
        if (row['carried'] != null) _CarriedIcon(ctx: ctx, rel: '$rel.${row['carried']}', value: numAt(item, '${row['carried']}')),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            if (subtitle.isNotEmpty) Text(subtitle, style: theme.textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (buttons.isNotEmpty || counter != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  for (final b in buttons)
                    ActionChipButton(
                      link: ctx.link,
                      actor: ctx.actor,
                      action: ctx.action(b['action'] as Map<String, dynamic>, nodeRel: rel),
                      label: '$title: ${b['label']}',
                      text: _withDetail('${b['label']}', () {
                        final kind = (b['action'] as Map)['kind'];
                        // "#attack2": the second attack's total (PF2 / 3.5E sheets)
                        final order = (b['action'] as Map)['order'] ?? '';
                        final fgu = ctx.link.actionText(ctx.actor, '${ctx.abs(rel)}#$kind$order');
                        if (fgu.isNotEmpty) return fgu;
                        return kind == 'damage' ? actionFormula(item) : '';
                      }()),
                      icon: iconNamed(b['icon'] as String?),
                      drag: b['drag'] != false,
                    ),
                  if (counter != null) _Counter(ctx: ctx, rel: rel, item: item, spec: counter),
                ]),
              ),
            if (row['detail'] != null)
              InkWell(
                onTap: row['detailEditable'] == true
                    ? () => ctx.editNumberAt(context, '$rel.${row['detail']}', '${row['detailLabel'] ?? row['detail']}')
                    : null,
                child: Text('${row['detailLabel'] ?? row['detail']}: ${plain(numAt(item, '${row['detail']}'))}',
                    style: theme.textTheme.bodySmall),
              ),
          ]),
        ),
        if (libPath != null)
          RecordLinkButton(link: ctx.link, actor: ctx.actor, path: libPath, name: title)
        else if (StatDetails.forPath(ctx.link.pack, rel) != null || (rel.startsWith('skilllist.') && row['info'] != false))
          StatInfoButton(ctx: ctx, rel: rel, title: title),
        ?valueWidget,
      ]),
    );

    if (tap != null) {
      main = ActionTarget(
        link: ctx.link,
        actor: ctx.actor,
        action: ctx.action(tap, nodeRel: rel),
        label: title,
        drag: row['drag'] == true,
        child: main,
      );
    }
    if (desc.isNotEmpty) {
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedAlignment: Alignment.topLeft,
        title: main,
        children: [FormattedText(descRaw)],
      );
    }
    return main;
  }
}

class _ProfDot extends StatelessWidget {
  const _ProfDot({required this.level});
  final num level;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.primary;
    final icon = switch (level.toInt()) {
      1 => Icons.circle,
      2 => Icons.stars,
      3 => Icons.contrast,
      _ => Icons.circle_outlined,
    };
    return Padding(padding: const EdgeInsets.only(right: 8), child: Icon(icon, size: 14, color: c));
  }
}

/// 5E "carried": 0 not carried, 1 carried, 2 equipped. Tap cycles.
class _CarriedIcon extends StatelessWidget {
  const _CarriedIcon({required this.ctx, required this.rel, required this.value});
  final SheetCtx ctx;
  final String rel;
  final num? value;

  @override
  Widget build(BuildContext context) {
    final v = (value ?? 0).toInt();
    final icon = switch (v) { 2 => Icons.back_hand, 1 => Icons.backpack, _ => Icons.block };
    final tip = switch (v) { 2 => 'Equipped', 1 => 'Carried', _ => 'Not carried' };
    return IconButton(
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 20),
      onPressed: () => ctx.set(rel, (v + 1) % 3, vtype: 'number', label: tip),
    );
  }
}

class _Counter extends StatelessWidget {
  const _Counter({required this.ctx, required this.rel, required this.item, required this.spec});
  final SheetCtx ctx;
  final String rel;
  final Object? item;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final max = numAt(item, '${spec['max']}') ?? 0;
    if (max == 0 && spec['hideIfMaxZero'] == true) return const SizedBox.shrink();
    // "left": the field counts what's left (e.g. rounds in the magazine); "used": what's spent.
    final leftField = spec['left'] as String?;
    final left = leftField != null ? (numAt(item, leftField) ?? 0) : max - (numAt(item, '${spec['used']}') ?? 0);
    return InkWell(
      onTap: () => leftField != null
          ? ctx.editNumberAt(context, '$rel.$leftField', '${spec['label']} left')
          : ctx.editNumberAt(context, '$rel.${spec['used']}', '${spec['label']} used'),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Text('${spec['label']}: ${plain(left)}/${plain(max)}'),
      ),
    );
  }
}

// ---------------------------------------------------------------- powers

class PowersWidget extends StatelessWidget {
  const PowersWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final path = '${spec['path']}';
    final groupKey = '${spec['group'] ?? 'group'}';
    final nameKey = '${spec['name'] ?? 'name'}';
    final levelKey = '${spec['level'] ?? 'level'}';
    final groupDefault = '${spec['groupDefault'] ?? 'Powers'}';
    final nestedKey = spec['nested'] as String?;
    final actionsKey = '${spec['actions'] ?? 'actions'}';
    final groups = <String, List<MapEntry<String, dynamic>>>{};
    for (final e in childrenOf(ctx.node(path)).entries) {
      if (e.value is! Map || !matchesFilter(e.value, spec['filter'])) continue;
      final g = textAt(e.value, groupKey);
      groups.putIfAbsent(g.isEmpty ? groupDefault : g, () => []).add(e);
    }
    // `nested`: sub-entries (a Daggerheart weapon's or card's features) with
    // actions of their own, listed right under their parent.
    List<(String, Object?)> withNested(String rel, Object? power) => [
          (rel, power),
          if (nestedKey != null)
            for (final n in childrenOf(getNode(power, nestedKey)).entries)
              if (n.value is Map && childrenOf(getNode(n.value, actionsKey)).isNotEmpty) ('$rel.$nestedKey.${n.key}', n.value),
        ];
    if (groups.isEmpty) return const SizedBox.shrink();
    final names = groups.keys.toList()..sort();
    final usesSpec = spec['uses'] is Map ? PowerUsesSpec(Map<String, dynamic>.from(spec['uses'] as Map)) : null;
    final uses = usesSpec == null
        ? const <String, PowerUses>{}
        : powerUsesFor(ctx.node(path), ctx.node(usesSpec.groupsPath), usesSpec);
    return Section(
      title: spec['title'] as String?,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final g in names) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(g, style: Theme.of(context).textTheme.titleSmall),
          ),
          Card(
            margin: EdgeInsets.zero,
            child: Column(children: [
              for (final p in (groups[g]!
                ..sort((a, b) {
                  final l = (numAt(a.value, levelKey) ?? 0).compareTo(numAt(b.value, levelKey) ?? 0);
                  return l != 0 ? l : textAt(a.value, nameKey).compareTo(textAt(b.value, nameKey));
                })))
                for (final (rel, power) in withNested('$path.${p.key}', p.value))
                  _PowerRow(
                      ctx: ctx, spec: spec, rel: rel, power: power,
                      uses: rel == '$path.${p.key}' ? uses[p.key] : null, usesSpec: usesSpec),
            ]),
          ),
        ],
      ]),
    );
  }
}

class _PowerRow extends StatelessWidget {
  const _PowerRow(
      {required this.ctx, required this.spec, required this.rel, required this.power, this.uses, this.usesSpec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;
  final String rel;
  final Object? power;
  final PowerUses? uses;
  final PowerUsesSpec? usesSpec;

  String _actionLabel(Object? a) {
    final type = textAt(a, 'type');
    switch (type) {
      case 'cast':
        return 'Cast';
      case 'attack':
        return 'Attack';
      case 'powersave':
        return 'Save';
      case 'damage':
        return 'Damage';
      case 'heal':
        return 'Heal';
      case 'effect':
        final label = textAt(a, 'label').split(';').first.replaceAll(RegExp(r'^[\$#\s]+'), '').trim();
        return label.isEmpty ? 'Effect' : 'Effect: $label';
      default:
        return capitalize(type.isEmpty ? 'Use' : type);
    }
  }

  IconData _actionIcon(String type) => switch (type) {
        'cast' => Icons.auto_awesome,
        'attack' => Icons.gps_fixed,
        'damage' => Icons.flare,
        'heal' => Icons.healing,
        'effect' => Icons.bolt,
        _ => Icons.play_arrow,
      };

  @override
  Widget build(BuildContext context) {
    final name = textAt(power, '${spec['name'] ?? 'name'}');
    final level = numAt(power, '${spec['level'] ?? 'level'}') ?? 0;
    final summary = textAt(power, '${spec['summary'] ?? 'shortdescription'}');
    final descRaw = textAt(power, '${spec['description'] ?? 'description'}');
    final desc = formattedToPlain(descRaw);
    final actionsKey = '${spec['actions'] ?? 'actions'}';
    final orderKey = '${spec['actionOrder'] ?? 'order'}';
    final kind = '${spec['actionKind'] ?? 'power'}';
    final actions = childrenOf(getNode(power, actionsKey)).entries.where((e) => e.value is Map).toList()
      ..sort((a, b) => (numAt(a.value, orderKey) ?? 0).compareTo(numAt(b.value, orderKey) ?? 0));

    final cast = spec['cast'] as Map<String, dynamic>?;
    final header = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text(name,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: uses != null && uses!.left == 0 ? Theme.of(context).disabledColor : null)),
        ),
        if (uses != null) UsePips(ctx: ctx, rel: rel, name: name, uses: uses!, field: usesSpec!.spent),
        if (level > 0) Text('Lvl ${plain(level)}  ', style: Theme.of(context).textTheme.bodySmall),
        if (cast != null && ctx.link.supports('cast') && actions.isNotEmpty)
          _CastButton(ctx: ctx, rel: rel, name: name, level: level.toInt(), spec: cast),
      ]),
      if (summary.isNotEmpty) Text(summary, style: Theme.of(context).textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
      if (actions.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final a in actions) ...[
              ActionChipButton(
                link: ctx.link,
                actor: ctx.actor,
                action: {'kind': kind, 'node': ctx.abs('$rel.$actionsKey.${a.key}')},
                label: '$name: ${_actionLabel(a.value)}',
                text: _withDetail(_actionLabel(a.value), () {
                  final fgu = ctx.link.actionText(ctx.actor, ctx.abs('$rel.$actionsKey.${a.key}'));
                  return fgu.isNotEmpty || textAt(a.value, 'type') == 'cast' ? fgu : actionFormula(a.value);
                }()),
                icon: _actionIcon(textAt(a.value, 'type')),
              ),
              // Older 5E data keeps the saving throw on the cast action: offer it separately.
              if (textAt(a.value, 'type') == 'cast' && textAt(a.value, 'savetype').isNotEmpty)
                ActionChipButton(
                  link: ctx.link,
                  actor: ctx.actor,
                  action: {'kind': kind, 'node': ctx.abs('$rel.$actionsKey.${a.key}'), 'sub': 'save'},
                  label: '$name: ${capitalize(textAt(a.value, 'savetype'))} save',
                  text: _withDetail('Save',
                      ctx.link.actionText(ctx.actor, '${ctx.abs('$rel.$actionsKey.${a.key}')}#save'),
                      fallback: '${capitalize(textAt(a.value, 'savetype'))} save'),
                  icon: Icons.shield,
                ),
            ],
          ]),
        ),
    ]);

    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedAlignment: Alignment.topLeft,
      title: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: header),
      children: [desc.isEmpty ? const Text('No description.') : FormattedText(descRaw)],
    );
  }
}

// ---------------------------------------------------------------- abilities

class AbilitiesWidget extends StatelessWidget {
  const AbilitiesWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final items = [for (final i in (spec['items'] as List? ?? const [])) if (i is Map) i];
    String p(String key, String k) => '${spec[key]}'.replaceAll('{key}', k);
    return Section(
      title: spec['title'] as String?,
      child: LayoutBuilder(builder: (context, box) {
        final perRow = box.maxWidth >= 600 ? 6 : 3;
        final w = (box.maxWidth - (perRow - 1) * 8) / perRow;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final i in items)
            SizedBox(
              width: w,
              child: _AbilityCard(ctx: ctx, label: '${i['label']}', abilityKey: '${i['key']}', spec: spec, path: p),
            ),
        ]);
      }),
    );
  }
}

class _AbilityCard extends StatelessWidget {
  const _AbilityCard({required this.ctx, required this.label, required this.abilityKey, required this.spec, required this.path});
  final SheetCtx ctx;
  final String label;
  final String abilityKey;
  final Map<String, dynamic> spec;
  final String Function(String key, String k) path;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = ctx.number(path('score', abilityKey));
    final bonus = ctx.number(path('bonus', abilityKey));
    final save = spec['save'] != null ? ctx.number(path('save', abilityKey)) : null;
    final saveProf = spec['saveProf'] != null ? (ctx.number(path('saveProf', abilityKey)) ?? 0) : 0;
    final check = spec['checkAction'] as Map<String, dynamic>?;
    final saveAction = spec['saveAction'] as Map<String, dynamic>?;
    final name = capitalize(abilityKey);
    return Card(
      margin: EdgeInsets.zero,
      child: Column(children: [
        ActionTarget(
          link: ctx.link,
          actor: ctx.actor,
          action: check == null ? const {} : ctx.action(check, key: abilityKey),
          label: '$name check',
          drag: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(children: [
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              Text(signed(bonus), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              if (spec['score'] != null) Text(plain(score), style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ),
        if (saveAction != null && save != null)
          ActionTarget(
            link: ctx.link,
            actor: ctx.actor,
            action: ctx.action(saveAction, key: abilityKey),
            label: '$name ${'${spec['saveLabel'] ?? 'save'}'.toLowerCase()}',
            drag: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                color: saveProf > 0 ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12)),
              ),
              child: Text('${spec['saveLabel'] ?? 'Save'} ${signed(save)}', textAlign: TextAlign.center),
            ),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- stats

class StatsWidget extends StatelessWidget {
  const StatsWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final items = [
      for (final i in (spec['items'] as List? ?? const []))
        // `always`: shown even without a stored value (a roll that needs none).
        if (i is Map<String, dynamic> && (ctx.node('${i['path']}') != null || i['always'] == true)) i
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Section(
      title: spec['title'] as String?,
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final i in items)
          if (i['action'] is Map<String, dynamic>)
            // "action": tap to roll (SWADE attributes).
            ActionTarget(
                link: ctx.link,
                actor: ctx.actor,
                action: ctx.action(i['action'] as Map<String, dynamic>),
                label: '${i['label']}',
                drag: false,
                child: _box(context, i))
          else
            InkWell(
              onTap: i['editable'] == true
                  ? () => i['text'] == true
                      ? ctx.editTextAt(context, '${i['path']}', '${i['label']}')
                      : i['negative'] == true
                          ? _editNegative(context, i)
                          : ctx.editNumberAt(context, '${i['path']}', '${i['label']}')
                  : null,
              child: _box(context, i),
            ),
      ]),
    );
  }

  /// `negative`: FGU stores the count as a negative number (Savage Worlds
  /// wounds and fatigue are -1, -2...); shown and edited as a plain count.
  Future<void> _editNegative(BuildContext context, Map<String, dynamic> i) async {
    final rel = '${i['path']}';
    final v = await editNumber(context, '${i['label']}', (ctx.number(rel) ?? 0).abs());
    if (v != null) ctx.set(rel, -v.abs(), vtype: 'number', label: '${i['label']}');
  }

  Widget _box(BuildContext context, Map<String, dynamic> i) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('${i['label']}', style: Theme.of(context).textTheme.labelSmall),
          Text(
              i['text'] == true
                  ? ctx.text('${i['path']}')
                  : _fmt(i['negative'] == true ? ctx.number('${i['path']}')?.abs() : ctx.number('${i['path']}'), i['format']),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ]),
      );
}

// ---------------------------------------------------------------- hit points

class HpWidget extends StatelessWidget {
  const HpWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final totalP = '${spec['total']}', woundsP = '${spec['wounds']}', tempP = '${spec['temp']}';
    final total = ctx.number(totalP) ?? 0;
    final wounds = ctx.number(woundsP) ?? 0;
    final temp = ctx.number(tempP) ?? 0;
    final current = total - wounds;
    final scheme = Theme.of(context).colorScheme;

    Future<void> damage() async {
      final n = await editNumber(context, 'Take damage', null, help: 'Temporary hit points are used first.');
      if (n == null || n <= 0) return;
      var left = n;
      if (temp > 0) {
        final fromTemp = left < temp ? left : temp;
        ctx.set(tempP, temp - fromTemp, vtype: 'number', label: 'Temp HP');
        left -= fromTemp;
      }
      if (left > 0) ctx.set(woundsP, wounds + left, vtype: 'number', label: 'Damage');
    }

    Future<void> heal() async {
      final n = await editNumber(context, 'Heal', null);
      if (n == null || n <= 0) return;
      ctx.set(woundsP, (wounds - n) < 0 ? 0 : wounds - n, vtype: 'number', label: 'Heal');
    }

    Future<void> setCurrent() async {
      final n = await editNumber(context, 'Current hit points', current, help: 'Maximum is ${plain(total)}.');
      if (n == null) return;
      final clamped = n.clamp(0, total);
      ctx.set(woundsP, total - clamped, vtype: 'number', label: 'Hit points');
    }

    return Section(
      title: spec['title'] as String?,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Row(children: [
              Text('${plain(current)} / ${plain(total)}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
              const SizedBox(width: 12),
              if (temp > 0) Chip(label: Text('+${plain(temp)} temp')),
              const Spacer(),
            ]),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: total > 0 ? (current / total).clamp(0, 1).toDouble() : 0,
              minHeight: 8,
              color: current / (total == 0 ? 1 : total) < 0.34 ? scheme.error : scheme.primary,
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(onPressed: damage, icon: const Icon(Icons.remove), label: const Text('Damage')),
              FilledButton.tonalIcon(onPressed: heal, icon: const Icon(Icons.add), label: const Text('Heal')),
              OutlinedButton(onPressed: setCurrent, child: const Text('Set current')),
              OutlinedButton(onPressed: () => ctx.editNumberAt(context, tempP, 'Temporary HP'), child: const Text('Temp HP')),
              OutlinedButton(onPressed: () => ctx.editNumberAt(context, totalP, 'Max HP'), child: const Text('Max HP')),
            ]),
          ]),
        ),
      ),
    );
  }
}

class DeathSavesWidget extends StatelessWidget {
  const DeathSavesWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  Widget _boxes(BuildContext context, String label, String rel, Color color) {
    final n = (ctx.number(rel) ?? 0).toInt();
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(width: 72, child: Text(label)),
      for (var i = 1; i <= 3; i++)
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: Icon(n >= i ? Icons.check_circle : Icons.radio_button_unchecked, color: n >= i ? color : null),
          onPressed: () => ctx.set(rel, n >= i ? i - 1 : i, vtype: 'number', label: label),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final action = spec['action'] as Map<String, dynamic>?;
    return Section(
      title: spec['title'] as String?,
      trailing: action == null
          ? null
          : ActionTarget(
              link: ctx.link,
              actor: ctx.actor,
              action: ctx.action(action),
              label: 'Death save',
              drag: false,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.casino, size: 18), SizedBox(width: 4), Text('Roll')]),
              ),
            ),
      child: Wrap(spacing: 16, children: [
        _boxes(context, 'Successes', '${spec['success']}', Colors.green),
        _boxes(context, 'Failures', '${spec['fail']}', Colors.red),
      ]),
    );
  }
}

class SlotsWidget extends StatelessWidget {
  const SlotsWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final from = (spec['from'] as num?)?.toInt() ?? 1;
    final to = (spec['to'] as num?)?.toInt() ?? 9;
    final rows = <Widget>[];
    for (final g in (spec['groups'] as List? ?? const [])) {
      if (g is! Map) continue;
      for (var n = from; n <= to; n++) {
        final base = '${spec['path']}.${'${g['pattern']}'.replaceAll('{n}', '$n')}';
        final max = (ctx.number('$base.${spec['max']}') ?? 0).toInt();
        if (max <= 0) continue;
        final usedRel = '$base.${spec['used']}';
        final used = (ctx.number(usedRel) ?? 0).toInt();
        rows.add(Row(children: [
          SizedBox(width: 96, child: Text('${g['label']} $n')),
          Expanded(
            child: Wrap(children: [
              for (var i = 1; i <= max; i++)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: i <= used ? 'Used' : 'Available',
                  icon: Icon(i <= used ? Icons.circle_outlined : Icons.circle,
                      color: i <= used ? null : Theme.of(context).colorScheme.primary),
                  onPressed: () => ctx.set(usedRel, i <= used ? i - 1 : i, vtype: 'number', label: 'Spell slot'),
                ),
            ]),
          ),
        ]));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Section(title: spec['title'] as String?, child: Column(children: rows));
  }
}

class FieldWidget extends StatelessWidget {
  const FieldWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    final rel = '${spec['path']}';
    final node = ctx.node(rel);
    final raw = ctx.text(rel);
    final text = leafType(node) == 'formattedtext' ? formattedToPlain(raw) : raw;
    final editable = spec['editable'] == true;
    if (node == null && !editable) return const SizedBox.shrink();
    return Section(
      title: spec['title'] as String?,
      trailing: editable
          ? IconButton(
              icon: const Icon(Icons.edit, size: 18),
              onPressed: () => ctx.editTextAt(context, rel, '${spec['title'] ?? rel}', multiline: spec['multiline'] == true),
            )
          : null,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: text.isEmpty
              ? const Text('—')
              : (leafType(node) == 'formattedtext' ? FormattedText(raw) : SelectableText(text)),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- dice tray

class DiceTray extends StatefulWidget {
  const DiceTray({super.key, required this.ctx});
  final SheetCtx ctx;

  @override
  State<DiceTray> createState() => _DiceTrayState();
}

class _DiceTrayState extends State<DiceTray> {
  final Map<int, int> _dice = {};
  int _mod = 0;
  final _desc = TextEditingController();

  String get expr {
    final parts = [
      for (final e in (_dice.entries.toList()..sort((a, b) => b.key.compareTo(a.key))))
        if (e.value > 0) '${e.value}d${e.key}'
    ];
    if (parts.isEmpty) return '';
    return parts.join('+') + (_mod > 0 ? '+$_mod' : (_mod < 0 ? '$_mod' : ''));
  }

  @override
  Widget build(BuildContext context) {
    final e = expr;
    return Section(
      title: 'Dice',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final d in const [4, 6, 8, 10, 12, 20, 100])
            ActionChip(
              avatar: _dice[d] != null && _dice[d]! > 0 ? CircleAvatar(child: Text('${_dice[d]}')) : null,
              label: Text('d$d'),
              onPressed: () => setState(() => _dice[d] = (_dice[d] ?? 0) + 1),
            ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          IconButton(onPressed: () => setState(() => _mod--), icon: const Icon(Icons.remove)),
          Text('Modifier ${signed(_mod)}'),
          IconButton(onPressed: () => setState(() => _mod++), icon: const Icon(Icons.add)),
          const Spacer(),
          TextButton(onPressed: () => setState(() { _dice.clear(); _mod = 0; }), child: const Text('Clear')),
        ]),
        TextField(
          controller: _desc,
          decoration: const InputDecoration(labelText: 'What is it for? (optional)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: e.isEmpty
              ? null
              : () => widget.ctx.link.perform(widget.ctx.actor, {'kind': 'dice', 'expr': e, 'desc': _desc.text}, e),
          icon: const Icon(Icons.casino),
          label: Text(e.isEmpty ? 'Pick dice' : 'Roll $e'),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- generic tree

/// Shows any record as an editable tree: the fallback for rulesets without a
/// layout pack. Dice fields can be rolled.
class TreeWidget extends StatelessWidget {
  const TreeWidget({super.key, required this.ctx, required this.spec});
  final SheetCtx ctx;
  final Map<String, dynamic> spec;

  @override
  Widget build(BuildContext context) {
    return Section(
      title: spec['title'] as String?,
      child: Card(margin: EdgeInsets.zero, child: Column(children: _children(context, ctx.tree, ''))),
    );
  }

  List<Widget> _children(BuildContext context, Map<String, dynamic> node, String rel) {
    final keys = node.keys.toList()
      ..sort((a, b) {
        final la = isLeaf(node[a]), lb = isLeaf(node[b]);
        if (la != lb) return la ? -1 : 1;
        final na = textAt(node[a], 'name'), nb = textAt(node[b], 'name');
        return (na.isEmpty ? a : na).compareTo(nb.isEmpty ? b : nb);
      });
    return [
      for (final k in keys)
        if (isLeaf(node[k])) _leaf(context, k, joinPath(rel, k), node[k] as List)
        else if (node[k] is Map<String, dynamic>)
          ExpansionTile(
            title: Text(textAt(node[k], 'name').isNotEmpty ? textAt(node[k], 'name') : k),
            subtitle: textAt(node[k], 'name').isNotEmpty ? Text(k) : null,
            childrenPadding: const EdgeInsets.only(left: 12),
            children: _children(context, node[k] as Map<String, dynamic>, joinPath(rel, k)),
          ),
    ];
  }

  Widget _leaf(BuildContext context, String key, String rel, List leaf) {
    final type = leaf[0] as String;
    final v = leaf[1];
    final display = switch (type) {
      'formattedtext' => formattedToPlain('$v'),
      'dice' => (v as List).join('+'),
      'windowreference' => '→ ${(v as List).last}',
      'token' || 'image' => '(image)',
      _ => '$v',
    };
    VoidCallback? onTap;
    final libPath = recordLinkTarget(leaf, ctx.actor);
    if (libPath != null) {
      onTap = () => openRecordLink(context, ctx.link, ctx.actor, libPath, key);
    } else if (type == 'number') {
      onTap = () => ctx.editNumberAt(context, rel, key);
    } else if (type == 'string' || type == 'formattedtext') {
      onTap = () => ctx.editTextAt(context, rel, key, multiline: type == 'formattedtext');
    }
    final tile = ListTile(
      dense: true,
      title: Text(key),
      subtitle: Text(display, maxLines: 3, overflow: TextOverflow.ellipsis),
      trailing: type == 'dice'
          ? const Icon(Icons.casino)
          : (libPath != null ? const Icon(Icons.menu_book_outlined) : null),
      onTap: onTap,
    );
    if (type == 'dice' && (v as List).isNotEmpty) {
      return ActionTarget(
        link: ctx.link,
        actor: ctx.actor,
        action: {'kind': 'dice', 'expr': v.join('+'), 'desc': key},
        label: key,
        child: tile,
      );
    }
    return tile;
  }
}


/// Casts/uses the whole power: spends a spell slot (the player picks the level
/// when several are available) and runs all its actions, like FGU's cast button.
class _CastButton extends StatelessWidget {
  const _CastButton({required this.ctx, required this.rel, required this.name, required this.level, required this.spec});
  final SheetCtx ctx;
  final String rel;
  final String name;
  final int level;
  final Map<String, dynamic> spec;

  /// Slot levels with slots left, at or above the spell's level.
  List<int> _available() {
    final out = <int>{};
    final base = '${spec['slotsPath'] ?? 'powermeta'}';
    for (final pattern in (spec['patterns'] as List? ?? const ['spellslots{n}'])) {
      for (var n = level; n <= 9; n++) {
        final p = '$base.${'$pattern'.replaceAll('{n}', '$n')}';
        final max = (ctx.number('$p.max') ?? 0).toInt();
        final used = (ctx.number('$p.used') ?? 0).toInt();
        if (max - used > 0) out.add(n);
      }
    }
    return out.toList()..sort();
  }

  Future<void> _cast(BuildContext context, Offset? where) async {
    final label = level > 0 ? 'Cast $name' : 'Use $name';
    if (level <= 0) {
      ctx.link.perform(ctx.actor, {'kind': 'cast', 'node': ctx.abs(rel)}, label);
      return;
    }
    final levels = _available();
    final ritual = ctx.number('$rel.ritual') == 1;
    if (levels.isEmpty && !ritual) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No spell slots left for $name.')));
      return;
    }
    if (levels.length == 1 && !ritual) {
      ctx.link.perform(ctx.actor, {'kind': 'cast', 'node': ctx.abs(rel), 'level': levels.first}, label);
      return;
    }
    final choice = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Cast $name'),
        children: [
          for (final n in levels)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, n),
              child: Text(n == level ? 'Level $n slot' : 'Level $n slot (upcast)'),
            ),
          if (ritual)
            SimpleDialogOption(onPressed: () => Navigator.pop(context, -1), child: const Text('As a ritual (no slot)')),
        ],
      ),
    );
    if (choice == null) return;
    ctx.link.perform(ctx.actor, {
      'kind': 'cast',
      'node': ctx.abs(rel),
      if (choice > 0) 'level': choice,
      if (choice < 0) 'ritual': true,
    }, label);
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
      onPressed: () => _cast(context, null),
      icon: const Icon(Icons.auto_awesome, size: 16),
      label: Text(level > 0 ? 'Cast' : 'Use'),
    );
  }
}

// ---------------------------------------------------------------- power uses

/// A row of pips for a limited-use power; tap to spend or give back a use.
class UsePips extends StatelessWidget {
  const UsePips({super.key, required this.ctx, required this.rel, required this.name, required this.uses, required this.field});
  final SheetCtx ctx;
  final String rel;
  final String name;
  final PowerUses uses;
  final String field;

  void _tap(int i) {
    final v = uses.tap(i);
    if (v != null) ctx.set('$rel.$field', v, vtype: 'number', label: '$name uses');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tip = '${uses.left} of ${uses.max} left${uses.pooled ? ' (shared pool)' : ''}'
        ' · recharges: ${usesPeriodLabel(uses.period)}';
    // Large pools (Ki, Sorcery Points) read better as a number with -/+ buttons.
    if (uses.max > 8) {
      return Tooltip(
        message: tip,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Spend a use',
            icon: const Icon(Icons.remove_circle_outline, size: 20),
            onPressed: uses.left > 0 ? () => _tap(uses.spent + 1) : null,
          ),
          Text('${uses.left}/${uses.max}', style: const TextStyle(fontWeight: FontWeight.w600)),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Give back a use',
            icon: const Icon(Icons.add_circle_outline, size: 20),
            onPressed: uses.ownSpent > 0 ? () => _tap(1) : null,
          ),
        ]),
      );
    }
    return Tooltip(
      message: tip,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 1; i <= uses.max; i++)
          InkResponse(
            key: ValueKey('pip-$rel-$i'),
            radius: 16,
            onTap: () => _tap(i),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Icon(
                i <= uses.spent ? Icons.check_box : Icons.check_box_outline_blank,
                size: 22,
                color: i <= uses.spent ? scheme.outline : scheme.primary,
              ),
            ),
          ),
        const SizedBox(width: 6),
      ]),
    );
  }
}
