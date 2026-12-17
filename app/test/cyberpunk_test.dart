import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tablelink_player/src/tree.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

const inv = '$ruven.inventorylist';
const kinds = ['attack', 'damage', 'skill', 'init', 'death', 'dice', 'cprmove', 'cprrole', 'reload', 'throw', 'reputation', 'luck', 'loadammo'];

Map<String, dynamic> skill(String name, int base, [Map<String, dynamic>? subs]) => {
      'skillName': ['string', name], 'skillAbility': ['string', 'REF'], 'skillBase': ['number', base],
      'hasSubskills': ['number', subs == null ? 0 : 1], 'listSubSkillSpecifics': subs ?? <String, dynamic>{},
    };

/// The shape of a character made in FGU (fields at their default are often missing).
Map<String, dynamic> edgerunner() => {
      'name': ['string', 'Vex'],
      'rolesLevelsString': ['string', 'Tech 4'],
      'hpCurrent': ['number', 40], 'hpMax': ['number', 50],
      'luckCurrent': ['number', 2], 'luckMax': ['number', 6], 'luckBonus': ['number', 0],
      'humanityCurrent': ['number', 30], 'humanityMax': ['number', 30],
      'refCurrent': ['number', 8], 'deathSave': ['number', 8],
      'inventorylist': {
        'id-00001': {'name': ['string', 'Sniper Rifle'], 'gearType': ['string', 'item_ranged'], 'carried': ['number', 0],
                     'weaponSkill': ['string', 'shoulderarms'], 'ammo': ['number', 0], 'magSize': ['number', 4],
                     'ammoCycler': ['string', 'id-00002'], 'dmg': ['dice', ['d6', 'd6', 'd6', 'd6', 'd6']],
                     'dv0to6': ['number', 30], 'dv51to100': ['number', 15], 'dv401to800': ['number', 0]},
        'id-00002': {'name': ['string', 'Basic Rifle'], 'gearType': ['string', 'item_ammo'], 'carried': ['number', 0], 'count': ['number', 20]},
        'id-00003': {'name': ['string', 'Armor-piercing'], 'gearType': ['string', 'item_ammo'], 'carried': ['number', 0], 'count': ['number', 5]},
        'id-00004': {'name': ['string', 'Arrows at home'], 'gearType': ['string', 'item_ammo'], 'carried': ['number', 2], 'count': ['number', 5]},
        'id-00005': {'name': ['string', 'Knife'], 'gearType': ['string', 'item_melee'], 'carried': ['number', 1], 'weaponSkill': ['string', 'meleeweapon']},
        'id-00006': {'name': ['string', 'Leathers (body)'], 'gearType': ['string', 'item_armor'], 'carried': ['number', 0],
                     'armorType': ['string', 'Body'], 'sp': ['number', 4]},
        'id-00007': {'name': ['string', 'Helmet'], 'gearType': ['string', 'item_armor'], 'carried': ['number', 0], 'sp': ['number', 11]},
        'id-00008': {'name': ['string', 'Spare helmet'], 'gearType': ['string', 'item_armor'], 'carried': ['number', 1], 'sp': ['number', 13]},
        'id-00009': {'name': ['string', 'AirHypo'], 'carried': ['number', 1], 'count': ['number', 1]},
      },
      'lArmCyberware': {
        'id-00001': {'name': ['string', 'Popup blade'], 'linkedWeapon': {
          'name': ['string', 'Arm blade'], 'gearType': ['string', 'item_melee'], 'weaponSkill': ['string', 'meleeweapon'], 'dmg': ['dice', ['d6', 'd6']]}},
      },
      'miscOptions': {
        'id-00001': {'name': ['string', 'Brawling'], 'selectedSkill': ['string', 'Brawling'], 'isAttack': ['number', 1], 'dmg': ['dice', ['d6', 'd6']]},
        'id-00002': {'name': ['string', 'Choke'], 'isFlatDamage': ['number', 1], 'effectPattern': ['string', 'Unconscious']},
      },
      'skillsCol': {
        'id-00002': {'groupField': ['string', 'Ranged Weapon Skills'], 'listSkillSpecifics': {'id-00001': skill('Shoulder Arms', 14)}},
        'id-00001': {'groupField': ['string', 'Fighting Skills'], 'listSkillSpecifics': {
          'id-00002': skill('Martial Arts (x2)', 0, {'id-00001': skill('Karate', 11)}), 'id-00001': skill('Brawling', 9)}},
      },
      'classes': {
        'id-00001': {'name': ['string', 'Tech'], 'abilityName': ['string', 'Ability: Maker'], 'classType': ['string', 'class_tech'],
                     'rank': ['number', 4], 'upgExpRank': ['number', 2]},
        'id-00002': {'name': ['string', 'Netrunner'], 'classType': ['string', 'class_netrunner'], 'rank': ['number', 3],
                     'zapDmg': ['dice', ['d6']],
                     'linkedCyberdeck': {'programsHardware': {
                       'id-00001': {'name': ['string', 'Sword'], 'classType': ['string', 'anti_program'], 'atk': ['number', 1],
                                    'dmg': ['dice', ['d6', 'd6', 'd6']], 'rez': ['number', 5], 'maxRez': ['number', 7]},
                       'id-00002': {'name': ['string', 'Flak'], 'classType': ['string', 'defender'], 'rez': ['number', 7]}}}},
      },
    };

void main() {
  test('path patterns and filters', () {
    final t = edgerunner();
    expect({for (final m in matchPaths(t, 'skillsCol.*.listSkillSpecifics.*')) m.path}, {
      'skillsCol.id-00002.listSkillSpecifics.id-00001',
      'skillsCol.id-00001.listSkillSpecifics.id-00001',
      'skillsCol.id-00001.listSkillSpecifics.id-00002',
    });
    expect(matchPaths(t, 'lArmCyberware.*.linkedWeapon').single.path, 'lArmCyberware.id-00001.linkedWeapon');
    expect(matchPaths(t, 'nothing.*.here.*'), isEmpty);
    expect(matchPaths(t, 'name.*'), isEmpty);
  });

  testWidgets('Cyberpunk RED: header, hit points, luck, modifiers', (tester) async {
    final (link, sent) = await makeLink(pack: 'cyberpunkred', tree: edgerunner(), ruleset: 'CyberpunkRED');
    link.kinds = kinds;
    await pumpHome(tester, link, const Size(1280, 1600));
    expect(find.text('40/50'), findsOneWidget);
    expect(find.text('2/6'), findsOneWidget);   // LUCK
    // Stopping power of the armor worn: the spare helmet (13) isn't on.
    expect(find.descendant(of: find.ancestor(of: find.text('SP head'), matching: find.byType(Column)).first, matching: find.text('11')), findsOneWidget);
    expect(find.descendant(of: find.ancestor(of: find.text('SP body'), matching: find.byType(Column)).first, matching: find.text('4')), findsOneWidget);

    // Damage comes off the points left, never below 0.
    await tester.tap(find.text('40/50'));
    await tester.pumpAndSettle();
    expect(find.text('Max HP'), findsNothing);
    expect(find.text('Temp HP'), findsNothing);
    await tester.tap(find.text('Damage').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '60');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('path', '$ruven.hpCurrent'), containsPair('value', 0)));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Spending LUCK rolls nothing, so the modifier stays for the next roll.
    link.toggleKey('PLUS2');
    await tester.tap(find.text('Spend LUCK'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '2');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('kind', 'luck'), containsPair('value', 2)));
    expect(lastCmd(sent).containsKey('keys'), isFalse);
    // Initiative rolls from the header and from the Combat tab's Rolls box.
    expect(find.text('Initiative'), findsNWidgets(2));
    await tester.tap(find.text('Initiative').first);
    await tester.pump();
    expect(lastCmd(sent), allOf(containsPair('kind', 'init'), containsPair('keys', ['PLUS2'])));
    await tester.tap(find.text('Initiative').last);
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'init'));
    expect(link.diceFor(ruven, {'kind': 'init'}, const []), [10]);
    expect(link.diceFor(ruven, {'kind': 'damage', 'node': '$inv.id-00001'}, const []), [6, 6, 6, 6, 6]);

    // The popup when FGU reports damage; a new maximum alone is no change.
    Finder popup(String t) => find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));
    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.hpMax', 'v': ['number', 55]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(popup('55'), findsNothing);
    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.hpCurrent', 'v': ['number', 33]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(popup('33'), findsWidgets);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Cyberpunk RED: weapons, ranges, ammo and moves', (tester) async {
    final (link, sent) = await makeLink(pack: 'cyberpunkred', tree: edgerunner(), ruleset: 'CyberpunkRED');
    link.kinds = kinds;
    await pumpHome(tester, link, const Size(1280, 1600));
    expect(find.text('Sniper Rifle'), findsOneWidget);
    // In the bag: listed under "Not equipped", with no Attack, and equipped from there.
    expect(find.text('NOT EQUIPPED'), findsOneWidget);
    expect(find.text('Knife'), findsOneWidget);
    expect(find.text('Spare helmet'), findsOneWidget);
    await tester.tap(find.descendant(of: find.ancestor(of: find.text('Knife'), matching: find.byType(Row)).first, matching: find.text('Unequipped')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Equipped').last);
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('path', '$inv.id-00005.carried'), containsPair('value', 0)));
    expect(find.text('Arm blade'), findsOneWidget);   // from the cyberarm
    expect(find.text('Damage 5d6'), findsOneWidget);
    expect(find.text('Ammo: 0/4'), findsOneWidget);
    expect(find.text('Autofire'), findsNothing);

    // Equipped now, so the Knife moves up to Weapons (first by name) with an Attack.
    await tester.tap(find.text('Attack').first);
    await tester.pump();
    expect(lastCmd(sent), allOf(containsPair('kind', 'attack'), containsPair('node', '$inv.id-00005')));
    await tester.tap(find.text('Attack').at(1));
    await tester.pump();
    expect(lastCmd(sent), allOf(containsPair('kind', 'attack'), containsPair('node', '$inv.id-00001')));
    expect(lastCmd(sent).containsKey('range'), isFalse);
    await tester.tap(find.text('At range…'));   // only the rifle's
    await tester.pumpAndSettle();
    expect(find.text('401–800 m · DV 0'), findsNothing);
    await tester.tap(find.text('51–100 m · DV 15'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('kind', 'attack'), containsPair('range', '51to100')));

    await tester.tap(find.text('Reload'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'reload'));
    await tester.tap(find.text('Loaded: Basic Rifle'));
    await tester.pumpAndSettle();
    expect(find.text('Arrows at home'), findsNothing);
    await tester.tap(find.text('Armor-piercing').last);
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('kind', 'loadammo'), containsPair('node', '$inv.id-00001'), containsPair('value', 'id-00003')));

    await tester.tap(find.text('Aim at'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Head (-8)'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('path', '$ruven.targetArea'), containsPair('value', 'head')));

    await tester.tap(find.text('Roll'));
    await tester.pump();
    expect(lastCmd(sent), allOf(containsPair('kind', 'cprmove'), containsPair('node', '$ruven.miscOptions.id-00001')));
    await tester.tap(find.text('BODY damage'));
    await tester.pump();
    expect(lastCmd(sent), allOf(containsPair('kind', 'damage'), containsPair('node', '$ruven.miscOptions.id-00002')));
    await tester.tap(find.text('Effect'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('sub', 'effect'));
  });

  testWidgets('Cyberpunk RED: skills by category, roles, gear', (tester) async {
    final (link, sent) = await makeLink(pack: 'cyberpunkred', tree: edgerunner(), ruleset: 'CyberpunkRED');
    link.kinds = kinds;
    await pumpHome(tester, link, const Size(1280, 1600));
    await tester.tap(find.widgetWithText(Tab, 'Skills'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('FIGHTING SKILLS')).dy, lessThan(tester.getTopLeft(find.text('RANGED WEAPON SKILLS')).dy));
    expect(find.text('0'), findsNothing);   // a skill with subskills has no base of its own
    await tester.tap(find.text('Karate'));
    await tester.pump();
    expect(lastCmd(sent)['node'], '$ruven.skillsCol.id-00001.listSkillSpecifics.id-00002.listSubSkillSpecifics.id-00001');

    await tester.tap(find.widgetWithText(Tab, 'Role'));
    await tester.pumpAndSettle();
    expect(find.text('Upgrade 2'), findsOneWidget);
    await tester.tap(find.text('Field expertise…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weaponstech'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('kind', 'cprrole'), containsPair('sub', 'field'), containsPair('skill', 'weaponstech')));
    await tester.tap(find.text("Item's price: Cheap/Everyday"));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Luxury'));
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('path', '$ruven.classes.id-00001.priceCat'), containsPair('value', 'luxuryDV')));
    await tester.tap(find.text('Use'));
    await tester.pump();
    expect(lastCmd(sent)['node'], '$ruven.classes.id-00002.linkedCyberdeck.programsHardware.id-00001');
    expect(find.text('REZ: 5/7'), findsOneWidget);
    expect(find.text('Zap damage 1d6'), findsOneWidget);
    expect(find.text('Charismatic Impact'), findsNothing);

    await tester.tap(find.widgetWithText(Tab, 'Gear'));
    await tester.pumpAndSettle();
    expect(find.text('AirHypo'), findsOneWidget);   // gear without a type
    // 0 is equipped here; the menu takes it off (1, "Unequipped").
    await tester.tap(find.descendant(of: find.ancestor(of: find.text('Helmet'), matching: find.byType(Row)).first, matching: find.byTooltip('Equipped: tap to change')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unequipped').last);
    await tester.pumpAndSettle();
    expect(lastCmd(sent), allOf(containsPair('path', '$inv.id-00007.carried'), containsPair('value', 1)));
  });
}
