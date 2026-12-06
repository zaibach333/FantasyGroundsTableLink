import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

Map<String, dynamic> cypher() => {
      'name': ['string', 'Ixa'],
      'class': {'descriptor': {'name': ['string', 'Clever']}, 'type': {'name': ['string', 'Explorer']}},
      'stats': {
        'might': {'current': ['number', 10], 'max': ['number', 12], 'edge': ['number', 1]},
        'speed': {'current': ['number', 9], 'max': ['number', 9]},
        'intellect': {'current': ['number', 8], 'max': ['number', 10]},
      },
      'defenses': {'armor': {'total': ['number', 1]}},
      'effort': {'total': ['number', 1]},
      'attacklist': {'id-00001': {'name': ['string', 'Crossbow'], 'atkrange': ['string', 'Long']}},
      'abilitylist': {'id-00001': {'name': ['string', 'Onslaught'], 'group': ['string', 'Type abilities'],
                                   'actions': {'id-00001': {'type': ['string', 'attack']}}}},
      'skilllist': {'id-00001': {'name': ['string', 'Climbing'], 'stat': ['string', 'might']}},
    };

void main() {
  testWidgets('Cypher System: pools roll and pop up, attacks, abilities, defense, recovery', (tester) async {
    final (link, sent) = await makeLink(pack: 'cypher', tree: cypher(), ruleset: 'Numenera');
    link.kinds = ['attack', 'damage', 'skill', 'save', 'check', 'init', 'power', 'death'];
    await pumpHome(tester, link, const Size(1280, 900));
    expect(find.text('10/12'), findsOneWidget);   // Might pool in the header
    await tester.tap(find.text('10/12'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'check'));
    expect(lastCmd(sent)['stat'], 'might');
    await tester.tap(find.textContaining('Attack').first);
    await tester.pump();
    expect(lastCmd(sent)['node'], '$ruven.attacklist.id-00001');
    expect(find.text('Onslaught'), findsOneWidget);

    await tester.tap(find.widgetWithText(Tab, 'Stats'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speed defense'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'save'));
    expect(lastCmd(sent)['stat'], 'speed');
    await tester.tap(find.text('Recovery roll'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'death'));

    Finder inOverlay(String t) =>
        find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));
    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.stats.might.current', 'v': ['number', 6]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Might 6/12 · Speed 9/9 · Intellect 8/10'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
