import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_test.dart' show ruven, lastCmd, pumpHome;
import 'features_test.dart' show makeLink;

/// A 3.5E / Pathfinder 1E character as FGU stores it (fields from a real campaign).
Map<String, dynamic> d20() => {
      'name': ['string', 'Durgan'],
      'race': ['string', 'Dwarf'],
      'level': ['number', 6],
      'hp': {'total': ['number', 50], 'wounds': ['number', 8], 'temporary': ['number', 0]},
      'ac': {'totals': {'general': ['number', 18], 'touch': ['number', 11], 'flatfooted': ['number', 17], 'cmd': ['number', 21]}},
      'attackbonus': {'base': ['number', 6]},
      'initiative': {'total': ['number', 1]},
      'speed': {'final': ['number', 20]},
      'weaponlist': {
        'id-00001': {'name': ['string', 'Waraxe'], 'attacks': ['number', 2],
                     'attackview1': ['number', 10], 'attackview2': ['number', 5]},
        'id-00002': {'name': ['string', 'Sling'], 'attacks': ['number', 1], 'attackview1': ['number', 7]},
      },
    };

void main() {
  testWidgets('3.5E / PF1: iterative attacks only where the weapon has them, full attack', (tester) async {
    final (link, sent) = await makeLink(pack: 'd20', tree: d20(), ruleset: '3.5E');
    link.kinds = ['attack', 'damage', 'skill', 'save', 'check', 'init', 'spell'];
    await pumpHome(tester, link, const Size(1280, 900));

    expect(find.text('42/50'), findsOneWidget);
    expect(find.textContaining('2nd'), findsOneWidget);   // Waraxe only
    expect(find.textContaining('3rd'), findsNothing);
    expect(find.textContaining('Full attack'), findsOneWidget);
    await tester.tap(find.textContaining('Full attack'));
    await tester.pump();
    expect(lastCmd(sent), containsPair('kind', 'attack'));
    expect(lastCmd(sent)['order'], 'full');
    expect(lastCmd(sent)['node'], '$ruven.weaponlist.id-00001');
  });
}
