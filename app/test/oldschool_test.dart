import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

Map<String, dynamic> adnd() => {
      'name': ['string', 'Grimwald'],
      'hp': {'total': ['number', 24], 'wounds': ['number', 4]},
      'defenses': {'ac': {'total': ['number', 4]}},
      'combat': {'thaco': {'score': ['number', 17]}},
      'abilities': {'strength': {'score': ['number', 17]}},
      'saves': {'paralyzation': {'score': ['number', 13]}},
      'weaponlist': {'id-00001': {'name': ['string', 'Long sword'], 'damagelist': {'id-00001': {'dice': ['dice', ['d8']]}}}},
      'skilllist': {'id-00001': {'name': ['string', 'Tracking'], 'stat': ['string', 'wisdom'], 'total': ['number', 12]}},
    };

Map<String, dynamic> ose() => {
      'name': ['string', 'Bree'],
      'hp': {'total': ['number', 6], 'wounds': ['number', 0]},
      'ac': ['number', 7], 'attack': ['number', 19],
      'abilities': {'dexterity': {'score': ['number', 16], 'bonus': ['number', 2]}},
      'saves': {'wands': {'score': ['number', 14]}},
      'skilllist': {'id-00001': {'name': ['string', 'pick locks'], 'chance': ['number', 15], 'dice': ['string', 'd100']}},
    };

void main() {
  testWidgets('AD&D 2E: THAC0 header, ability checks, saves, weapons, proficiencies', (tester) async {
    final (link, sent) = await makeLink(pack: '2e', tree: adnd(), ruleset: '2E');
    link.kinds = ['attack', 'damage', 'skill', 'save', 'check', 'init', 'power'];
    await pumpHome(tester, link, const Size(1280, 900));
    expect(find.text('20/24'), findsOneWidget);
    expect(find.text('17'), findsWidgets);   // THAC0 and STR
    await tester.tap(find.textContaining('Damage').first);
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'damage'));
    expect(lastCmd(sent)['node'], '$ruven.weaponlist.id-00001');

    await tester.tap(find.widgetWithText(Tab, 'Main'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paralyzation / Poison / Death'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'save'));
    expect(lastCmd(sent)['stat'], 'paralyzation');
    await tester.tap(find.text('Strength'));
    await tester.pump();
    expect(lastCmd(sent)['stat'], 'strength');

    await tester.tap(find.widgetWithText(Tab, 'Skills'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tracking'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'skill'));
  });

  testWidgets('Old School Essentials: roll-under checks, saves and skills', (tester) async {
    final (link, sent) = await makeLink(pack: 'ose', tree: ose(), ruleset: 'Old School Essentials');
    link.kinds = ['attack', 'damage', 'skill', 'save', 'check', 'init', 'power'];
    await pumpHome(tester, link, const Size(1280, 900));
    await tester.tap(find.widgetWithText(Tab, 'Main'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DEX'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'check'));
    expect(lastCmd(sent)['stat'], 'dexterity');
    await tester.tap(find.text('Wands'));
    await tester.pump();
    expect(lastCmd(sent)['stat'], 'wands');
    await tester.tap(find.text('pick locks'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'skill'));
    expect(lastCmd(sent)['node'], '$ruven.skilllist.id-00001');
  });
}
