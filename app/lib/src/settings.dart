import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Device identity and remembered connection details.
class Settings {
  Settings._(this._prefs);
  final SharedPreferences _prefs;

  static Future<Settings> load() async =>
      Settings._(await SharedPreferences.getInstance());

  String get deviceId {
    var id = _prefs.getString('deviceId');
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      _prefs.setString('deviceId', id);
    }
    return id;
  }

  String get deviceName => _prefs.getString('deviceName') ?? '';
  set deviceName(String v) => _prefs.setString('deviceName', v);

  String get lastAddress => _prefs.getString('lastAddress') ?? '';
  set lastAddress(String v) => _prefs.setString('lastAddress', v);

  String tokenFor(String address) => _prefs.getString('token:$address') ?? '';
  void setToken(String address, String token) =>
      _prefs.setString('token:$address', token);
  void clearToken(String address) => _prefs.remove('token:$address');

  /// Stay connected: rejoin the table by itself (when the app starts again,
  /// comes back from the background or the Wi-Fi drops) and take back the
  /// characters this device was playing.
  bool get stayConnected => _prefs.getBool('stayConnected') ?? true;
  set stayConnected(bool v) => _prefs.setBool('stayConnected', v);

  /// The table to rejoin at start-up: '' after leaving it on purpose.
  String get resumeAddress => _prefs.getString('resumeAddress') ?? '';
  set resumeAddress(String v) => _prefs.setString('resumeAddress', v);

  /// What this device last played at a table: the campaign ('' if unknown)
  /// and its characters (path -> name, so a path that now belongs to someone
  /// else is not taken back).
  ({String campaign, String campaignId, Map<String, String> actors}) playedAt(String address) {
    try {
      final m = jsonDecode(_prefs.getString('played:$address') ?? '{}');
      if (m is Map) {
        final a = m['actors'];
        return (
          campaign: '${m['campaign'] ?? ''}',
          campaignId: '${m['campaignId'] ?? ''}',
          actors: {if (a is Map) for (final e in a.entries) '${e.key}': '${e.value}'},
        );
      }
    } catch (_) {}
    return (campaign: '', campaignId: '', actors: const {});
  }

  void setPlayedAt(String address, String campaign, Map<String, String> actors, {String campaignId = ''}) =>
      _prefs.setString(
          'played:$address', jsonEncode({'campaign': campaign, 'campaignId': campaignId, 'actors': actors}));

  /// Enter physical dice results on this device instead of FGU rolling them.
  bool get ownDice => _prefs.getBool('ownDice') ?? false;
  set ownDice(bool v) => _prefs.setBool('ownDice', v);

  /// Buzz when it's your turn, and a light tick when a roll is sent (Android).
  bool get vibrate => _prefs.getBool('vibrate') ?? true;
  set vibrate(bool v) => _prefs.setBool('vibrate', v);

  /// Dice shadows tumble across the screen when a roll is sent.
  bool get diceShadows => _prefs.getBool('diceShadows') ?? true;
  set diceShadows(bool v) => _prefs.setBool('diceShadows', v);

  /// Show "Healed" / "Damaged" when the shown character's hit points change.
  bool get hpPopups => _prefs.getBool('hpPopups') ?? true;
  set hpPopups(bool v) => _prefs.setBool('hpPopups', v);

  bool get darkMode => _prefs.getBool('darkMode') ?? true;
  set darkMode(bool v) => _prefs.setBool('darkMode', v);

  double get textScale => _prefs.getDouble('textScale') ?? 1.0;
  set textScale(double v) => _prefs.setDouble('textScale', v);
}
