import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

/// A Savage Worlds character as FGU stores it: traits are dice.
Map<String, dynamic> savage() => {
      'name': ['string', 'Test'],
      'pace': ['number', 6], 'parry': ['number', 5], 'toughness': ['number', 6],
      'agility': ['dice', ['d8']], 'smarts': ['dice', ['d6']], 'spirit': ['dice', ['d6']],
      'strength': ['dice', ['d6']], 'vigor': ['dice', ['d8']], 'rundie': ['dice', ['d6']],
      'main': {'bennies': ['number', 3], 'wounds': ['number', 0], 'fatigue': ['number', 0]},
      'skills': {
        'id-00001': {'name': ['string', 'Notice'], 'skill': ['dice', ['d6']]},
      },
      'weaponlist': {
        'id-00001': {'name': ['string', 'Laser Sword'], 'damage': ['string', 'Str+d6+8'], 'carried': ['number', 2]},
      },
      'powerlist': {
        'id-00001': {'name': ['string', 'Bolt'], 'damage': ['string', '2d6'], 'range': ['string', 'Smarts x2']},
        'id-00002': {'name': ['string', 'Smite'], 'range': ['string', 'Smarts']},
      },
    };

void main() {
  testWidgets('Savage Worlds sheet rolls traits, skills, weapons and powers', (tester) async {
    final (link, sent) = await makeLink(pack: 'swade', tree: savage(), ruleset: 'SavageWorlds');
    link.kinds = ['attack', 'damage', 'skill', 'check'];
    await pumpHome(tester, link, const Size(1280, 900));

    // Traits tab: attributes and skills roll.
    await tester.tap(find.text('Agility'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'check'));
    expect(lastCmd(sent)['stat'], 'agility');
    expect(find.text('d8'), findsWidgets);
    await tester.tap(find.text('Notice'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'skill'));
    expect(lastCmd(sent)['node'], '$ruven.skills.id-00001');

    await tester.tap(find.widgetWithText(Tab, 'Combat'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Attack').first);
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'attack'));
    expect(lastCmd(sent)['node'], '$ruven.weaponlist.id-00001');

    // Powers: Cast for each, Damage only where the power has damage.
    await tester.tap(find.widgetWithText(Tab, 'Powers'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cast'), findsNWidgets(2));
    expect(find.textContaining('Damage'), findsOneWidget);
  });

  testWidgets('Savage Worlds wounds and fatigue pop up like hit points', (tester) async {
    final (link, sent) = await makeLink(pack: 'swade', tree: savage(), ruleset: 'SavageWorlds');
    link.kinds = ['attack', 'damage', 'skill', 'check'];
    await pumpHome(tester, link, const Size(1280, 900));
    Finder inOverlay(String t) =>
        find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));

    // FGU stores them as negatives: two wounds is -2.
    link.handleMessage({'t': 'patch', 'ops': [
      {'op': 'set', 'path': '$ruven.main.wounds', 'v': ['number', -2]},
      {'op': 'set', 'path': '$ruven.main.fatigue', 'v': ['number', -1]},
    ]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven damaged'), findsOneWidget);
    expect(inOverlay('−3'), findsOneWidget);
    expect(inOverlay('Wounds 2/3 · Fatigue 1/2'), findsOneWidget);
    expect(inOverlay('HP'), findsNothing);
    await tester.pump(const Duration(seconds: 2));

    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.main.wounds', 'v': ['number', 0]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven healed'), findsOneWidget);
    expect(inOverlay('Wounds 0/3 · Fatigue 1/2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));

    // The Condition box shows the count; editing stores FGU's negative.
    expect(find.text('Fatigue'), findsWidgets);
    expect(find.text('-1'), findsNothing);
    await tester.tap(find.text('Fatigue').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '2');
    await tester.tap(find.text('OK').last);
    await tester.pumpAndSettle();
    expect(lastCmd(sent), containsPair('value', -2));
  });
}
