import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

/// A Pathfinder 2E character as FGU stores it (fields from a real campaign).
Map<String, dynamic> pf2() => {
      'name': ['string', 'Flanders'],
      'race': ['string', 'Elf'],
      'level': ['number', 1],
      'hero': ['number', 1],
      'hp': {'total': ['number', 13], 'wounds': ['number', 2], 'temporary': ['number', 0], 'dying': ['number', 1], 'wounded': ['number', 0]},
      'ac': {'totals': {'general': ['number', 16]}},
      'speed': {'total': ['number', 30]},
      'initiative': {'total': ['number', 5]},
      'abilities': {'wisdom': {'score': ['number', 14], 'bonus': ['number', 2]}},
      'saves': {'will': {'total': ['number', 7]}},
      'skilllist': {'id-00001': {'label': ['string', 'Religion'], 'total': ['number', 5], 'statname': ['string', 'wisdom']}},
      'weaponlist': {
        'id-00001': {'name': ['string', 'Battle Axe'], 'traits': ['string', 'Sweep'], 'attacks': ['number', 3],
                     'attack1': ['number', 7], 'attack2': ['number', 2], 'attack3': ['number', -3]},
      },
      'activityset': {
        'id-00001': {
          'label': ['string', 'Encounter Activities'], 'order': ['string', '05'],
          'sections': {'id-00001': {
            'label': ['string', 'Basic Actions'],
            'activities': {
              'id-00001': {'name': ['string', 'Sense Motive'], 'traits': ['string', 'Concentrate, Secret'],
                           'actions': {'id-00001': {'type': ['string', 'skill'], 'order': ['number', 0]}}},
              'id-00002': {'name': ['string', 'Step'], 'traits': ['string', 'Move']},
            },
          }},
        },
      },
    };

void main() {
  testWidgets('Pathfinder 2E: strikes by attack, activities, recovery check', (tester) async {
    final (link, sent) = await makeLink(pack: 'pfrpg2', tree: pf2(), ruleset: 'PFRPG2');
    link.kinds = ['attack', 'damage', 'skill', 'save', 'check', 'init', 'spell', 'death'];
    link.handleMessage({'t': 'action_texts', 'actor': ruven, 'texts': {
      '$ruven.weaponlist.id-00001#attack1': '+7',
      '$ruven.weaponlist.id-00001#attack2': '+2',
      '$ruven.weaponlist.id-00001#attack3': '-3',
    }});
    await pumpHome(tester, link, const Size(1280, 900));

    expect(find.text('11/13'), findsOneWidget);   // HP in the header
    // Second strike: the multiple attack penalty is FGU's (stored total), chosen by order.
    expect(find.textContaining('+2'), findsWidgets);
    await tester.tap(find.textContaining('2nd'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'attack'));
    expect(lastCmd(sent)['order'], 2);
    expect(lastCmd(sent)['node'], '$ruven.weaponlist.id-00001');

    // Activities: grouped; only ones with a roll are listed.
    await tester.tap(find.widgetWithText(Tab, 'Activities'));
    await tester.pumpAndSettle();
    expect(find.text('ENCOUNTER ACTIVITIES'), findsOneWidget);
    await tester.tap(find.text('Basic Actions'));
    await tester.pumpAndSettle();
    expect(find.text('Sense Motive'), findsOneWidget);
    expect(find.text('Step'), findsNothing);
    await tester.tap(find.textContaining('Skill').last);
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'spell'));
    expect(lastCmd(sent)['node'], '$ruven.activityset.id-00001.sections.id-00001.activities.id-00001.actions.id-00001');

    // Main: recovery check while dying.
    await tester.tap(find.widgetWithText(Tab, 'Main'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recovery check'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'death'));
  });
}
