import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

Map<String, dynamic> traveller() => {
      'name': ['string', 'Jax'],
      'attributes': {
        'strength': ['number', 7], 'str_mod': ['number', 0],
        'dexterity': ['number', 9], 'dex_mod': ['number', 1],
        'endurance': ['number', 8], 'end_mod': ['number', 0],
      },
      'woundtrack': {'str': ['number', 7], 'dex': ['number', 9], 'end': ['number', 6]},
      'skilllist': {
        'id-00001': {'name': ['string', 'Pilot'], 'total': ['number', 3], 'characteristic': ['string', 'dex'],
                     'characteristicDM': ['number', 1]},
      },
      'miscactions': {
        'id-00001': {'name': ['string', 'Leadership'], 'total': ['number', 2], 'action': ['string', 'Tactics']},
      },
      'inventorylist': {
        'id-00001': {'name': ['string', 'Autopistol'], 'type': ['string', 'Weapons'], 'carried': ['number', 2],
                     'attack': ['number', 1], 'damage': ['string', '3D-3'], 'ammo': ['number', 12], 'magazine': ['number', 15]},
        'id-00002': {'name': ['string', 'Medkit'], 'type': ['string', 'Equipment'], 'carried': ['number', 1]},
      },
    };

const kinds = ['attack', 'damage', 'skill', 'check', 'miscaction'];

void main() {
  for (final pack in ['mgt2', 'generic']) {
    testWidgets('Traveller character with the $pack layout', (tester) async {
      final (link, sent) = await makeLink(pack: pack, tree: traveller(), ruleset: 'MGT2');
      link.kinds = kinds;
      await pumpHome(tester, link, const Size(1280, 900));

      // Weapons come from the inventory; equipment isn't listed with them.
      expect(find.text('Autopistol'), findsOneWidget);
      expect(find.text('Medkit'), findsNothing);
      if (pack == 'mgt2') expect(find.text('Ammo: 12/15'), findsOneWidget);
      await tester.tap(find.text('Attack'));
      await tester.pump();
      expect(lastCmd(sent), containsPair('kind', 'attack'));
      expect(lastCmd(sent)['node'], '$ruven.inventorylist.id-00001');

      await tester.tap(find.text('Leadership'));
      await tester.pump();
      expect(lastCmd(sent), containsPair('kind', 'miscaction'));

      await tester.tap(find.text('Skills'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pilot'));
      await tester.pump();
      expect(lastCmd(sent), containsPair('kind', 'skill'));
      expect(lastCmd(sent)['node'], '$ruven.skilllist.id-00001');
      await tester.tap(find.text('DEX 9 (+1)'));
      await tester.pump();
      expect(lastCmd(sent), {'kind': 'check', 'stat': 'dexterity', 'type': 'perform', 'actor': ruven, 'targets': []});
    });
  }

  testWidgets('Traveller damage to END/STR/DEX pops up without HP', (tester) async {
    final (link, _) = await makeLink(pack: 'mgt2', tree: traveller(), ruleset: 'MGT2');
    link.kinds = kinds;
    await pumpHome(tester, link, const Size(1280, 900));
    expect(find.text('6/8'), findsOneWidget);   // header END: current/max
    Finder inOverlay(String t) =>
        find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));

    link.handleMessage({'t': 'patch', 'ops': [
      {'op': 'set', 'path': '$ruven.woundtrack.end', 'v': ['number', 0]},
      {'op': 'set', 'path': '$ruven.woundtrack.str', 'v': ['number', 5]},
    ]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven damaged'), findsOneWidget);
    expect(inOverlay('−8'), findsOneWidget);
    expect(inOverlay('END 0/8 · STR 5/7 · DEX 9/9'), findsOneWidget);
    expect(inOverlay('HP'), findsNothing);
    await tester.pump(const Duration(seconds: 2));

    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.woundtrack.end', 'v': ['number', 4]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven healed'), findsOneWidget);
    expect(inOverlay('+4'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
