import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tablelink_player/src/connection.dart';
import 'package:tablelink_player/src/settings.dart';

import 'app_test.dart' show ruven, pumpHome;
import 'features_test.dart' show makeLink;

Map<String, dynamic> msg(Map<String, dynamic> m) => jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

Map<String, dynamic> welcome({List<String> actors = const [], String campaign = 'A', String version = appVersion}) => {
      't': 'welcome', 'server': {'name': 'GM-PC', 'version': version}, 'device': {'id': 'x', 'name': 'Tablet'},
      'actors': actors, 'status': {'fgu': true, 'synced': true, 'ruleset': '5E', 'campaign': campaign},
    };

Map<String, dynamic> characters(String name, {List<String> holders = const []}) => {
      't': 'characters', 'list': [{'path': ruven, 'name': name, 'holders': holders}], 'companions': [],
    };

Future<(TableLink, List<Map<String, dynamic>>)> rejoiningLink(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  final link = TableLink(await Settings.load());
  final sent = <Map<String, dynamic>>[];
  link.sendHook = sent.add;
  link.address = 'gm:8765';
  return (link, sent);
}

void main() {
  test('rejoining takes back the characters this device played', () async {
    final (link, sent) = await rejoiningLink({
      'played:gm:8765': jsonEncode({'campaign': 'A', 'actors': {ruven: 'Ruven'}}),
    });
    link.handleMessage(msg(welcome()));       // the companion freed them meanwhile
    link.handleMessage(msg(characters('Ruven')));
    expect(sent.where((m) => m['t'] == 'claim').map((m) => m['actor']), [ruven]);
  });

  test('not taken back when the path is someone else now, or the toggle is off', () async {
    for (final (prefs, name, campaign) in [
      (<String, Object>{}, 'Somebody', 'A'),                       // renamed: another character
      (<String, Object>{}, 'Ruven', 'B'),                          // another campaign
      (<String, Object>{'stayConnected': false}, 'Ruven', 'A'),
    ]) {
      final (link, sent) = await rejoiningLink({
        ...prefs,
        'played:gm:8765': jsonEncode({'campaign': 'A', 'actors': {ruven: 'Ruven'}}),
      });
      link.handleMessage(msg(welcome(campaign: campaign)));
      link.handleMessage(msg(characters(name)));
      expect(sent.where((m) => m['t'] == 'claim'), isEmpty, reason: '$prefs $name $campaign');
    }
  });

  test('while FGU has not answered, characters are neither taken back nor forgotten', () async {
    final (link, sent) = await rejoiningLink({
      'played:gm:8765': jsonEncode({'campaign': 'A', 'campaignId': 'a1', 'actors': {ruven: 'Ruven'}}),
    });
    link.handleMessage({
      ...msg(welcome()),
      'status': {'fgu': true, 'synced': false, 'ruleset': '', 'campaign': '', 'campaign_id': ''},
    });
    link.handleMessage(msg({'t': 'characters', 'list': [], 'companions': []}));
    expect(sent.where((m) => m['t'] == 'claim'), isEmpty);
    expect(link.settings.playedAt('gm:8765').actors, {ruven: 'Ruven'});
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': true, 'campaign': 'A', 'campaign_id': 'a1'});
    link.handleMessage(msg(characters('Ruven')));
    expect(sent.where((m) => m['t'] == 'claim').single['actor'], ruven);
  });

  test("the campaign's id decides, even when its name and the character's match", () async {
    for (final (id, taken) in [('a1', true), ('b2', false)]) {
      final (link, sent) = await rejoiningLink({
        'played:gm:8765': jsonEncode({'campaign': 'A', 'campaignId': 'a1', 'actors': {ruven: 'Ruven'}}),
      });
      final w = msg(welcome());
      (w['status'] as Map)['campaign_id'] = id;
      link.handleMessage(w);
      link.handleMessage(msg(characters('Ruven')));
      expect(sent.any((m) => m['t'] == 'claim'), taken, reason: id);
    }
  });

  testWidgets('another campaign frees the character: the choose screen comes up', (tester) async {
    final (link, _) = await makeLink();
    await pumpHome(tester, link, const Size(1280, 900));
    expect(find.text('Choose your character'), findsNothing);
    link.handleMessage({'t': 'actors', 'actors': []});
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': true, 'campaign': 'B', 'campaign_id': 'b2'});
    link.handleMessage(msg(characters('Somebody')));
    link.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Choose your character'), findsOneWidget);
    expect(find.text('Somebody'), findsOneWidget);
  });

  test('what this device plays is remembered for the next rejoin', () async {
    final (link, _) = await rejoiningLink({});
    link.handleMessage(msg(welcome(actors: [ruven])));
    link.handleMessage(msg(characters('Ruven')));
    final played = link.settings.playedAt('gm:8765');
    expect(played.campaign, 'A');
    expect(played.actors, {ruven: 'Ruven'});
    expect(link.settings.resumeAddress, 'gm:8765');
    link.disconnect();                        // leaving on purpose: no rejoin at start-up
    expect(link.settings.resumeAddress, '');
    expect(link.canResume, isFalse);
  });

  test('another campaign drops cached portraits (same keys, other pictures)', () async {
    final (link, _) = await rejoiningLink({});
    link.handleMessage(msg(welcome(actors: [ruven])));
    link.images['portrait_id-00001_token'] = TokenImage(Uint8List(4));
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': true, 'campaign': 'A'});
    expect(link.images, isNotEmpty);
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': true, 'campaign': 'B'});
    expect(link.images, isEmpty);
  });

  test('"missing" images from before FGU synced are asked for again', () async {
    final (link, sent) = await rejoiningLink({});
    link.handleMessage(msg(welcome()));
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': false, 'campaign': ''});
    link.image('tokens/Wolf.png');
    link.handleMessage({'t': 'image', 'key': 'tokens/Wolf.png', 'missing': true});
    link.handleMessage({'t': 'status', 'fgu': true, 'synced': true, 'campaign': ''});
    link.image('tokens/Wolf.png');
    expect(sent.where((m) => m['t'] == 'image').length, 2);
  });

  test('an older companion gets a note in the chat', () async {
    final (link, _) = await rejoiningLink({});
    link.handleMessage(msg(welcome(version: '0.1.0')));
    link.handleMessage({'t': 'chat', 'history': true, 'msgs': []});
    expect(link.chat.single.text, contains('version 0.1.0'));
    final (up, _) = await rejoiningLink({});
    up.handleMessage(msg(welcome()));
    up.handleMessage({'t': 'chat', 'history': true, 'msgs': []});
    expect(up.chat, isEmpty);
    expect(isOlderVersion('0.1.9', '0.2.0'), isTrue);
    expect(isOlderVersion('0.10.0', '0.2.0'), isFalse);
  });

  testWidgets('HP changes pop up for the shown character, after a dice result', (tester) async {
    final (link, _) = await makeLink();
    final changes = <HpChange>[];
    link.hpChanges.listen(changes.add);
    await pumpHome(tester, link, const Size(1280, 900));
    Finder inOverlay(String t) =>
        find.descendant(of: find.byKey(const ValueKey('roll-result')), matching: find.textContaining(t));

    // A roll result is showing when damage lands: the damage waits its turn.
    link.handleMessage({'t': 'chat', 'msgs': [
      {'sender': 'Ruven', 'text': 'Stealth [via Tablet]', 'mine': true, 'total': 17, 'dice': [{'type': 'd20', 'result': 12}]},
    ]});
    link.handleMessage({'t': 'patch', 'ops': [{'op': 'set', 'path': '$ruven.hp.wounds', 'v': ['number', 11]}]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(changes.single.delta, -7);
    expect(inOverlay('17'), findsOneWidget);
    expect(inOverlay('damaged'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven damaged'), findsOneWidget);
    expect(inOverlay('−7'), findsOneWidget);
    expect(inOverlay('HP 14 / 25'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('roll-result')), findsNothing);

    // Healing, and another character's HP (not on screen) stays quiet.
    link.handleMessage({'t': 'patch', 'ops': [
      {'op': 'set', 'path': '$ruven.hp.wounds', 'v': ['number', 6]},
      {'op': 'set', 'path': 'combattracker.list.id-00006.wounds', 'v': ['number', 3]},
    ]});
    await tester.pump(const Duration(milliseconds: 300));
    expect(inOverlay('Ruven healed'), findsOneWidget);
    expect(inOverlay('+5'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('roll-result')), findsNothing);
    expect(changes.map((c) => c.delta), [-7, 5, -3]);
  });
}
