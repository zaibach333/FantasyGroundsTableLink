import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

/// A Daggerheart character, with the fields the ruleset's sheet uses.
Map<String, dynamic> dagger() => {
      'name': ['string', 'Rowan'],
      'level': ['number', 1],
      'class': {'name': ['string', 'Ranger']},
      'hp': {'total': ['number', 6], 'wounds': ['number', 1]},
      'stress': {'total': ['number', 6], 'wounds': ['number', 0]},
      'hope': {'value': ['number', 2], 'total': ['number', 6]},
      'combat': {'evasion': {'total': ['number', 12]}, 'armor': {'total': ['number', 3], 'wounds': ['number', 0]}},
      'traits': {'agility': {'total': ['number', 2]}, 'knowledge': {'total': ['number', -1]}},
      'experiences': {'id-00001': {'name': ['string', 'Tracker'], 'bonus': ['number', 2]}},
      'inventorylist': {
        'id-00001': {
          'name': ['string', 'Shortbow'], 'type': ['string', 'Weapon'], 'carried': ['number', 2],
          'actions': {'id-00001': {'type': ['string', 'attack'], 'order': ['number', 1]}},
          'features': {'id-00001': {'name': ['string', 'Reliable'],
                                    'actions': {'id-00001': {'type': ['string', 'effect'], 'label': ['string', 'Reliable']}}}},
        },
        'id-00002': {'name': ['string', 'Dagger'], 'type': ['string', 'Weapon'], 'carried': ['number', 1],
                     'actions': {'id-00001': {'type': ['string', 'attack']}}},
      },
      'cardlist': {
        'id-00001': {'name': ['string', 'Gifted Tracker'], 'domain': ['string', 'Sage'], 'level': ['number', 1], 'active': ['number', 1],
                     'actions': {'id-00001': {'type': ['string', 'effect'], 'label': ['string', 'Tracked']}}},
        'id-00002': {'name': ['string', 'Vault Card'], 'domain': ['string', 'Sage'], 'active': ['number', 0]},
      },
    };

void main() {
  testWidgets('Daggerheart: trait and reaction rolls, equipped weapons, loadout, HP and Stress popup', (tester) async {
    final (link, sent) = await makeLink(pack: 'daggerheart', tree: dagger(), ruleset: 'Daggerheart');
    link.kinds = ['check', 'power', 'dice'];
    await pumpHome(tester, link, const Size(1280, 900));

    expect(find.text('5/6'), findsOneWidget);   // HP left
    await tester.tap(find.text('Agility'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'check'));
    expect(lastCmd(sent)['stat'], 'agility');
    expect(lastCmd(sent).containsKey('reaction'), isFalse);
    await tester.tap(find.text('Reaction +2'));
    await tester.pump();
    expect(lastCmd(sent)['reaction'], true);
    expect(find.text('Tracker'), findsOneWidget);

    // Weapons: only the equipped one, with its feature's own action.
    await tester.tap(find.widgetWithText(Tab, 'Weapons'));
    await tester.pumpAndSettle();
    expect(find.text('Shortbow'), findsOneWidget);
    expect(find.text('Reliable'), findsOneWidget);
    expect(find.text('Dagger'), findsNothing);
    await tester.tap(find.textContaining('Attack').first);
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'power'));
    expect(lastCmd(sent)['node'], '$ruven.inventorylist.id-00001.actions.id-00001');

    // Cards: the loadout only.
    await tester.tap(find.widgetWithText(Tab, 'Cards'));
    await tester.pumpAndSettle();
    expect(find.text('Gifted Tracker'), findsOneWidget);
    expect(find.text('Vault Card'), findsNothing);

    Finder inOverlay(String t) =>
        find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));
    link.handleMessage({'t': 'patch', 'ops': [
      {'op': 'set', 'path': '$ruven.hp.wounds', 'v': ['number', 3]},
      {'op': 'set', 'path': '$ruven.stress.wounds', 'v': ['number', 1]},
    ]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('HP 3/6 · Stress 1/6'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
