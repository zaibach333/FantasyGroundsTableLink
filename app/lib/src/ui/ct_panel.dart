import 'package:flutter/material.dart';

import '../connection.dart';
import '../format.dart';
import 'drag.dart';
import 'extra_widgets.dart';
import 'rules_screens.dart';

/// The combat tracker as players see it. Tap an entry to target it; drop an
/// action from the sheet on an entry to use it against that entry.
class CTPanel extends StatelessWidget {
  const CTPanel({super.key, required this.link, required this.actor, this.dropOnly = false});
  final TableLink link;
  final String actor;
  final bool dropOnly;

  @override
  Widget build(BuildContext context) {
    final entries = [for (final e in (link.ct['entries'] as List? ?? const [])) if (e is Map<String, dynamic>) e];
    final targets = link.targetsOf(actor).toSet();
    final me = link.ctEntryFor(actor);
    final theme = Theme.of(context);
    if (entries.isEmpty) {
      return const Center(child: Text('The combat tracker is empty.'));
    }
    return Column(children: [
      if (!dropOnly)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
          child: Row(children: [
            Text('Round ${plain(link.ct['round'] as num?)}', style: theme.textTheme.titleSmall),
            const Spacer(),
            if (targets.isNotEmpty) ...[
              Text('${targets.length} targeted'),
              TextButton(onPressed: () => link.clearTargets(actor), child: const Text('Clear')),
            ] else
              Text(me == null ? 'Not in combat' : 'Tap to target', style: theme.textTheme.bodySmall),
          ]),
        ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.all(8),
          itemCount: entries.length,
          itemBuilder: (context, i) => _CTRow(
            link: link,
            actor: actor,
            entry: entries[i],
            targeted: targets.contains(entries[i]['path']),
            isMe: me != null && me['path'] == entries[i]['path'],
            canTarget: me != null,
          ),
        ),
      ),
    ]);
  }
}

class _CTRow extends StatelessWidget {
  const _CTRow({
    required this.link,
    required this.actor,
    required this.entry,
    required this.targeted,
    required this.isMe,
    required this.canTarget,
  });
  final TableLink link;
  final String actor;
  final Map<String, dynamic> entry;
  final bool targeted;
  final bool isMe;
  final bool canTarget;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final path = '${entry['path']}';
    final faction = '${entry['faction']}';
    final active = entry['active'] == true;
    final hp = entry['hp'] as Map<String, dynamic>?;
    final effects = [for (final e in (entry['effects'] as List? ?? const [])) '$e'];
    final factionColor = switch (faction) {
      'friend' => Colors.green,
      'foe' => Colors.red,
      'neutral' => Colors.amber,
      _ => Colors.grey,
    };

    return DragTarget<ActionDrag>(
      onWillAcceptWithDetails: (d) => d.data.actor == actor,
      onAcceptWithDetails: (d) => link.perform(d.data.actor, d.data.action,
          '${d.data.label} → ${entry['name']}', targets: [path]),
      builder: (context, candidates, _) {
        final hovering = candidates.isNotEmpty;
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 3),
          color: hovering
              ? scheme.primaryContainer
              : targeted
                  ? scheme.errorContainer.withValues(alpha: 0.6)
                  : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: hovering ? scheme.primary : (active ? scheme.tertiary : Colors.transparent),
              width: hovering || active ? 2 : 0,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: canTarget ? () => link.toggleTarget(actor, path) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
              child: Row(children: [
                Container(width: 4, height: 40, color: factionColor),
                SizedBox(
                  width: 36,
                  // Savage Worlds: the action card ("K♠") instead of a number.
                  child: Text(entry['initText'] is String ? '${entry['initText']}' : plain(entry['init'] as num?),
                      textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Portrait(link: link, tokenKey: '${entry['token'] ?? ''}', name: '${entry['name']}', size: 32),
                ),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      if (active) Icon(Icons.play_arrow, size: 18, color: scheme.tertiary),
                      Flexible(
                        child: Text('${entry['name']}${isMe ? ' (you)' : ''}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                      ),
                      if (targeted) ...[const SizedBox(width: 6), Icon(Icons.gps_fixed, size: 16, color: scheme.error)],
                    ]),
                    if (effects.isNotEmpty)
                      Wrap(spacing: 4, runSpacing: 2, children: [
                        for (final e in effects)
                          Tooltip(
                            message: 'What does this do?',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: () => openEffect(context, link, e),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                                child: Text(e,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant,
                                        decoration: TextDecoration.underline,
                                        decorationStyle: TextDecorationStyle.dotted)),
                              ),
                            ),
                          ),
                      ]),
                  ]),
                ),
                if (hp != null) _hp(context, hp) else _status(context, '${entry['status'] ?? ''}'),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _hp(BuildContext context, Map<String, dynamic> hp) {
    final total = (hp['total'] as num?) ?? 0;
    final wounds = (hp['wounds'] as num?) ?? 0;
    final temp = (hp['temp'] as num?) ?? 0;
    final current = total - wounds;
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text('${plain(current)}/${plain(total)}', style: const TextStyle(fontWeight: FontWeight.w600)),
      if (temp > 0) Text('+${plain(temp)} temp', style: const TextStyle(fontSize: 12)),
      if (entry['ac'] != null) Text('AC ${plain(entry['ac'] as num?)}', style: const TextStyle(fontSize: 12)),
    ]);
  }

  Widget _status(BuildContext context, String status) => Text(status, style: Theme.of(context).textTheme.bodySmall);
}
