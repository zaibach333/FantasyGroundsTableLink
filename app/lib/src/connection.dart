import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'format.dart';
import 'platform/link_socket.dart';
import 'settings.dart';
import 'tree.dart';

/// This app's version (same as pubspec.yaml; tools/check_version.py checks).
const appVersion = '0.4.10';

/// True when version [a] is older than [b] ("0.1.9" < "0.2.0").
bool isOlderVersion(String a, String b) {
  List<int> parts(String v) => [for (final m in RegExp(r'\d+').allMatches(v)) int.parse(m.group(0)!)];
  final pa = parts(a), pb = parts(b);
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0, y = i < pb.length ? pb[i] : 0;
    if (x != y) return x < y;
  }
  return false;
}

enum LinkState { disconnected, connecting, needPin, connected }

enum CmdState { sent, ok, error }

class CommandInfo {
  CommandInfo(this.id, this.label);
  final int id;
  final String label;
  CmdState state = CmdState.sent;
  String? error;
}

class CharacterInfo {
  CharacterInfo(this.path, this.name, this.holders, {this.linkedTo = '', this.linkedName = ''});
  final String path;
  final String name;
  final List<String> holders;
  final String linkedTo;     // companions: the character they belong to
  final String linkedName;
}

class ChatMessage {
  /// A note from this app itself, shown in the chat panel only.
  ChatMessage.note(this.text)
      : sender = 'FGUTableLink',
        mode = '',
        font = 'systemfont',
        dice = const [],
        mod = null,
        total = null,
        mine = false;

  ChatMessage(Map<String, dynamic> m)
      : sender = '${m['sender'] ?? ''}',
        text = '${m['text'] ?? ''}',
        mode = '${m['mode'] ?? ''}',
        font = '${m['font'] ?? ''}',
        dice = [
          for (final d in (m['dice'] as List? ?? const []))
            if (d is Map) (type: '${d['type']}', result: (d['result'] as num?) ?? 0, dropped: d['dropped'] == true)
        ],
        mod = m['mod'] as num?,
        total = m['total'] as num?,
        mine = m['mine'] == true;
  final String sender;
  final String text;
  final String mode;
  final String font;
  final List<({String type, num result, bool dropped})> dice;
  final num? mod;
  final num? total;

  /// A roll this device made (the companion matched its "[via ...]" tag).
  final bool mine;
}

class RollPrompt {
  RollPrompt(Map<String, dynamic> m)
      : id = '${m['id']}',
        actor = '${m['actor']}',
        desc = '${m['desc'] ?? ''}',
        dice = '${m['dice'] ?? ''}',
        slots = [for (final s in (m['slots'] as List? ?? const [])) '$s'],
        manual = m['manual'] == true;
  final String id;
  final String actor;
  final String desc;
  final String dice;

  /// Die types to type results for, in order ("d20", "d6"...). Empty when
  /// the roll can only be rolled by FGU (e.g. 4d6d1).
  final List<String> slots;

  /// Opened because this device rolls its own dice (rather than a GM request).
  final bool manual;
}

/// A party loot entry on the GM's party sheet.
class LootItem {
  LootItem(Map m)
      : path = '${m['path']}',
        name = '${m['name']}',
        count = (m['count'] as num?)?.toInt() ?? 1,
        type = '${m['type'] ?? ''}';
  final String path;
  final String name;
  final int count;
  final String type;
}

/// A record or picture the GM shared with players.
class Handout {
  Handout(Map m)
      : path = '${m['path']}',
        name = '${m['name'] ?? 'Handout'}',
        rtype = '${m['rtype'] ?? ''}',
        picture = '${m['picture'] ?? ''}';
  final String path;
  final String name;
  final String rtype;
  final String picture;   // an image asset to show, or ''
}

/// One record in the shared library (see docs/protocol.md, `library`).
class LibraryEntry {
  LibraryEntry(Map m)
      : path = '${m['p']}',
        type = '${m['t']}',
        name = '${m['n'] ?? ''}',
        module = '${m['m'] ?? ''}',
        level = (m['lvl'] as num?)?.toInt(),
        sub = '${m['sub'] ?? ''}';
  /// A record opened from a link on a character sheet (type unknown).
  LibraryEntry.link(this.path, this.name)
      : type = '',
        module = path.contains('@') ? path.substring(path.indexOf('@') + 1) : '',
        level = null,
        sub = '';

  final String path;
  final String type;
  final String name;
  final String module;   // module display name, '' for campaign records
  final int? level;      // spells
  final String sub;      // item type
}

class LibraryType {
  LibraryType(Map m)
      : type = '${m['type']}',
        label = '${m['label'] ?? m['type']}',
        addable = m['add'] == true;
  final String type;
  final String label;
  final bool addable;
}

/// An image the companion sent (portrait or token).
class TokenImage {
  TokenImage(this.bytes);
  final Uint8List? bytes;  // null: not available
}

/// A character's hit points went up or down (healed or damaged).
class HpChange {
  HpChange(this.actor, this.delta, this.current, this.total, this.temp, {this.summary});
  final String actor;
  final num delta;     // + healed, - damaged (temporary HP included)
  final num current;   // after the change: total - wounds
  final num total;
  final num temp;
  /// Rulesets without hit points (Traveller): the health stats after the
  /// change ("END 3/8 · STR 7/7 · DEX 9/9"), shown instead of an HP line.
  final String? summary;

  HpChange merge(HpChange later) =>
      HpChange(actor, delta + later.delta, later.current, later.total, later.temp, summary: later.summary);
}

/// The connection to the TableLink Companion and everything it tells us.
class TableLink extends ChangeNotifier {
  TableLink(this.settings);
  final Settings settings;

  LinkState state = LinkState.disconnected;
  String address = '';
  String serverName = '';
  String? lastError;
  String? pinError;
  bool fguConnected = false;
  bool synced = false;
  String ruleset = '';

  /// The companion's version, from its welcome.
  String companionVersion = '';

  /// The -Web companion's link for browsers ('' otherwise), shown as a QR
  /// code so other players can join without the app.
  String shareUrl = '';

  /// A reminder when the GM's companion is older than this app, or null.
  String? get companionNote {
    if (companionVersion.isEmpty || !isOlderVersion(companionVersion, appVersion)) return null;
    return "The FGUTableLink-Companion on the GM's computer is version $companionVersion, older than this "
        'app ($appVersion). Ask the GM to update it (and the FGU extension); some features may not work until then.';
  }

  /// The campaign FGU has loaded ('' if the companion can't tell; null
  /// before the first status, or with an older companion).
  String? campaign;

  /// The campaign's own id ('' from an older companion or extension): two
  /// campaigns can look alike, so this decides when both sides have it.
  String campaignId = '';

  Map<String, dynamic>? layoutPack;     // ruleset-specific pack, if any
  Map<String, dynamic>? genericPack;
  List<CharacterInfo> characters = [];
  List<CharacterInfo> companions = [];   // friendly CT creatures that can be controlled
  List<String> kinds = [];                // action kinds FGU supports in this ruleset
  List<LootItem> loot = [];

  /// The shared library (null until first opened), and records fetched from it
  /// (path -> record tree, or null if FGU says it's no longer available).
  List<LibraryType>? libraryTypes;
  List<LibraryEntry> library = [];
  bool libraryLoading = false;
  bool libraryUnsupported = false;   // the companion is too old for the library
  final Map<String, Map<String, dynamic>?> libraryRecords = {};
  final Set<String> _requestedRecords = {};
  final Map<String, Map<String, List<Map<String, dynamic>>>> actorActions = {};  // NPC abilities
  final Map<String, TokenImage> images = {};
  final Map<String, Map<String, String>> actionTexts = {};  // actor -> {node path(#part): FGU's text}

  /// FGU's own text for an action button ("1d8+3", "Melee +5", "Dex DC 13"), or ''.
  String actionText(String actor, String key) => actionTexts[actor]?[key] ?? '';
  final Map<String, String> tokens = {};   // actor path -> token key
  List<String> actors = [];
  final Map<String, dynamic> trees = {};  // actor path -> tree (keyed by full path below root)
  Map<String, dynamic> ct = {'round': 0, 'entries': <dynamic>[]};
  final List<ChatMessage> chat = [];
  final Map<String, RollPrompt> prompts = {};
  final Map<int, CommandInfo> commands = {};
  final Map<String, Set<String>> targets = {};   // actor -> selected CT paths

  /// Desktop modifier keys (ADV, PLUS2...) for the next roll; cleared after it.
  final Set<String> pendingKeys = {};

  /// The pack's modifier buttons: [{key, label, exclusive?}].
  List<Map<String, dynamic>> get modifierButtons =>
      [for (final m in (pack['modifiers'] as List? ?? const [])) if (m is Map<String, dynamic>) m];

  void toggleKey(String key) {
    if (!pendingKeys.remove(key)) {
      pendingKeys.add(key);
      for (final m in modifierButtons) {
        if (m['key'] == key && m['exclusive'] != null) pendingKeys.remove('${m['exclusive']}');
      }
    }
    notifyListeners();
  }

  /// Errors from recent commands, for snackbars.
  final StreamController<String> _errors = StreamController.broadcast();
  Stream<String> get errors => _errors.stream;

  final StreamController<RollPrompt> _newPrompts = StreamController.broadcast();
  Stream<RollPrompt> get newPrompts => _newPrompts.stream;

  /// A roll was just sent: the die sizes to show as tumbling shadows ([20], [8, 8]...).
  final StreamController<List<int>> _rolls = StreamController.broadcast();
  Stream<List<int>> get rolls => _rolls.stream;

  /// Results of this device's own rolls, as they arrive in FGU's chat.
  final StreamController<ChatMessage> _myResults = StreamController.broadcast();
  Stream<ChatMessage> get myResults => _myResults.stream;

  /// One of this device's characters just became active in the combat tracker.
  final StreamController<String> _turns = StreamController.broadcast();
  Stream<String> get turns => _turns.stream;
  String _lastActive = '';
  int _lastRound = -1;

  /// A character's hit points changed (from FGU or an edit on this device).
  final StreamController<HpChange> _hpChanges = StreamController.broadcast();
  Stream<HpChange> get hpChanges => _hpChanges.stream;
  final Map<String, ({num wounds, num temp})> _hpSeen = {};
  final Map<String, List<num>> _healthSeen = {};

  /// Where an actor's HP lives: the layout pack's "hp" widget (or stat), so
  /// every ruleset with a pack works; CoreRPG's usual fields otherwise.
  Map<String, dynamic> hpSpecFor(String actor) {
    var p = pack;
    if (actor.startsWith('combattracker.')) {
      p = (p['npc'] as Map<String, dynamic>?) ?? (genericPack?['npc'] as Map<String, dynamic>?) ?? p;
    }
    Map<String, dynamic>? find(Object? n, int depth) {
      if (depth > 6) return null;
      if (n is Map<String, dynamic> && n['type'] == 'hp' && (n['wounds'] is String || n['current'] is String)) return n;
      final children = n is Map ? n.values : (n is List ? n : const []);
      for (final c in children) {
        final f = find(c, depth + 1);
        if (f != null) return f;
      }
      return null;
    }

    return find(p['header'], 0) ?? find(p, 0) ?? const {'total': 'hp.total', 'wounds': 'hp.wounds', 'temp': 'hp.temporary'};
  }

  /// The pack's "health" stats for an actor, for rulesets where damage comes
  /// off stats instead of hit points (Traveller: END, then STR and DEX).
  /// Each is {label, current, max}; empty when the pack has none.
  List<Map<String, dynamic>> healthSpecFor(String actor) {
    var p = pack;
    if (actor.startsWith('combattracker.')) {
      p = (p['npc'] as Map<String, dynamic>?) ?? const {};
    }
    final h = p['health'];
    if (h is! List) return const [];
    return [
      for (final s in h)
        if (s is Map<String, dynamic> && (s['current'] is String || s['taken'] is String) && (s['max'] is String || s['max'] is num)) s,
    ];
  }

  /// One health stat of a pack's `health` list, read from [tree]: how much is
  /// left (higher is healthier), the most it can be, and its "x/max" text.
  /// `current` is the amount left; `taken` is damage taken (Savage Worlds
  /// wounds, stored as -1..-3; Starfinder's hp.wounds), shown as what's left,
  /// or as the count itself with `count: true` ("Wounds 2/3").
  static ({num left, num max, String text})? healthStat(Map<String, dynamic> s, Map<String, dynamic> tree) {
    final m = s['max'];
    final max = m is num ? m : (numAt(tree, '$m') ?? 0);
    String n(num v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    if (s['taken'] is String) {
      final taken = numAt(tree, '${s['taken']}')?.abs();
      if (taken == null) return null;
      final shown = s['count'] == true ? taken : max - taken;
      return (left: max - taken, max: max, text: '${s['label']} ${n(shown)}/${n(max)}');
    }
    final current = numAt(tree, '${s['current']}');
    if (current == null) return null;
    return (left: current, max: max, text: '${s['label']} ${n(current)}/${n(max)}');
  }

  /// Like the HP check, for a pack's health stats: the change is the sum of
  /// the stats' changes.
  bool _checkHealth(String a, Map<String, dynamic> tree) {
    final spec = healthSpecFor(a);
    if (spec.isEmpty) return false;
    final stats = [for (final s in spec) healthStat(s, tree)];
    if (stats.any((v) => v == null)) return true;
    final current = [for (final v in stats) v!.left];
    final max = [for (final v in stats) v!.max];
    final before = _healthSeen[a];
    _healthSeen[a] = current;
    if (before == null || before.length != current.length) return true;
    num delta = 0;
    for (var i = 0; i < current.length; i++) {
      delta += current[i] - before[i];
    }
    if (delta != 0 && settings.hpPopups) {
      final summary = [for (final v in stats) v!.text].join(' · ');
      _hpChanges.add(HpChange(a, delta, current.fold<num>(0, (x, y) => x + y), max.fold<num>(0, (x, y) => x + y), 0,
          summary: summary));
    }
    return true;
  }

  /// Compares each actor's HP with what was last seen and reports changes.
  void _checkHp() {
    _hpSeen.removeWhere((k, _) => !actors.contains(k));
    _healthSeen.removeWhere((k, _) => !actors.contains(k));
    for (final a in actors) {
      final tree = trees[a];
      if (tree is! Map<String, dynamic>) continue;
      if (_checkHealth(a, tree)) continue;
      final spec = hpSpecFor(a);
      final temp = numAt(tree, '${spec['temp'] ?? ''}') ?? 0;
      final total = numAt(tree, '${spec['total'] ?? ''}') ?? 0;
      // Rulesets that store what's left (Cyberpunk RED) count as 0 - current
      // here, so a new maximum isn't reported as damage.
      final left = spec['current'] is String ? numAt(tree, '${spec['current']}') : null;
      final wounds = left != null ? -left : numAt(tree, '${spec['wounds'] ?? ''}');
      if (wounds == null) continue;
      final before = _hpSeen[a];
      _hpSeen[a] = (wounds: wounds, temp: temp);
      if (before == null) continue;
      final delta = (before.wounds - wounds) + (temp - before.temp);
      if (delta != 0 && settings.hpPopups) _hpChanges.add(HpChange(a, delta, left ?? total - wounds, total, temp));
    }
  }

  /// Records and pictures the GM shared with players (newest last).
  final List<Handout> handouts = [];
  final StreamController<Handout> _newHandouts = StreamController.broadcast();
  Stream<Handout> get newHandouts => _newHandouts.stream;

  /// Actors this device just gained (e.g. a shapeshifted form, a linked companion).
  final StreamController<String> _newActors = StreamController.broadcast();
  Stream<String> get newActors => _newActors.stream;

  /// Polymorphism extension: the spells/features each character can shapeshift with.
  final Map<String, List<String>> shapeFilters = {};

  /// The character a shapeshifted form (Polymorphism) belongs to, or ''.
  String formOf(String actor) => textAt(trees[actor], 'polymorphism_originator');

  /// "Wolf (Ruven's form)" for forms; the plain name otherwise.
  String labelOf(String actor) {
    final owner = formOf(actor);
    return owner.isEmpty ? nameOf(actor) : '${nameOf(actor)} (${nameOf(owner)}\'s form)';
  }

  int shapeshift(String actor, {required bool on, String? form, String? filter}) => _command({
        'type': 'perform', 'kind': 'shapeshift', 'actor': actor, 'op': on ? 'on' : 'off',
        'form': ?form, 'filter': ?filter, 'targets': <String>[],
      }, on ? 'Shapeshift' : 'Revert');

  /// Remember a companion as belonging to a character ('' to unlink).
  void linkCompanion(String companion, String character) =>
      _send({'t': 'link_companion', 'companion': companion, 'actor': character});

  CharacterInfo? companionInfo(String path) {
    for (final c in companions) {
      if (c.path == path) return c;
    }
    return null;
  }

  LinkSocket? _ws;
  int _nextCmd = 1;
  bool _wantConnected = false;
  Timer? _retry;
  int _retryDelay = 1;
  String _pendingPinName = '';

  Map<String, dynamic> get pack => layoutPack ?? genericPack ?? const {};

  /// True from the first welcome until the user disconnects, including while
  /// reconnecting, so the table view stays up through Wi-Fi blips.
  bool get inSession => _wantConnected && _welcomed && state != LinkState.needPin;
  bool _welcomed = false;

  // ------------------------------------------------------------ lifecycle

  Future<void> connect(String addr, {String? name}) async {
    _wantConnected = true;
    _suspended = false;
    _fresh = true;   // a new login starts without characters; auto-reconnects keep them
    final full = addr.contains(':') ? addr : '$addr:8765';
    if (full != address) {
      _forgetCampaign();   // another table: its images are other pictures
      campaign = null;
      campaignId = '';
    }
    address = full;
    if (name != null && name.trim().isNotEmpty) settings.deviceName = name.trim();
    settings.lastAddress = address;
    await _open();
  }

  /// Stay connected: whether there is a table to rejoin by itself.
  bool get canResume =>
      settings.stayConnected &&
      settings.resumeAddress.isNotEmpty &&
      settings.tokenFor(settings.resumeAddress).isNotEmpty;

  /// Rejoins the last table (app start-up), keeping this device's characters
  /// or taking them back if the companion freed them meanwhile.
  Future<void> resume() async {
    if (!canResume || _wantConnected) return;
    _wantConnected = true;
    _suspended = false;
    _fresh = false;
    if (settings.resumeAddress != address) {
      _forgetCampaign();
      campaign = null;
      campaignId = '';
    }
    address = settings.resumeAddress;
    _retryDelay = 1;
    await _open();
  }

  /// Automatically rejoining (not yet at the table): the connect screen
  /// offers to stop.
  bool get rejoining => _wantConnected && !_fresh && !inSession && state != LinkState.needPin;

  /// The app is closing. Stay connected: just hang up, so the characters are
  /// kept for a while and taken back next time. Otherwise leave the table.
  void leaveApp() {
    if (!settings.stayConnected) {
      disconnect();
      return;
    }
    _wantConnected = false;
    _suspended = true;
    _retry?.cancel();
    _closeSocket();
    state = LinkState.disconnected;
  }

  bool _suspended = false;

  /// The app is in front again: reconnect now rather than at the next retry
  /// (phones often drop the connection while asleep).
  void wake() {
    if (_suspended) {
      _suspended = false;
      resume();
    } else if (_wantConnected && state == LinkState.disconnected) {
      _retryDelay = 1;
      _open();
    }
  }

  void setHpPopups(bool v) {
    settings.hpPopups = v;
    notifyListeners();
  }

  void setStayConnected(bool v) {
    settings.stayConnected = v;
    notifyListeners();
  }

  int _socketGen = 0;

  Future<void> _open() async {
    _retry?.cancel();
    _closeSocket();
    final gen = ++_socketGen;
    state = LinkState.connecting;
    lastError = null;
    notifyListeners();
    try {
      final ws = await LinkSocket.connect('ws://$address', timeout: const Duration(seconds: 6));
      if (gen != _socketGen || !_wantConnected) {
        ws.close();   // a newer connect (or a disconnect) happened while this one was opening
        return;
      }
      _ws = ws;
      _retryDelay = 1;
      ws.listen(_onData, onDone: () => _onClosed(gen));
      _send({
        't': 'hello',
        'proto': 1,
        'device_id': settings.deviceId,
        'name': deviceName,
        'token': settings.tokenFor(address),
        'app': appVersion,
        if (_fresh) 'fresh': true,
      });
    } catch (e) {
      if (gen != _socketGen) return;
      lastError = 'Could not reach $address';
      _onClosed(gen);
    }
  }

  String get deviceName {
    final n = settings.deviceName;
    if (n.isNotEmpty) return n;
    return defaultDeviceName();
  }

  void _onClosed(int gen) {
    if (gen != _socketGen) return;   // an old socket closing after a new one opened
    _ws = null;
    final wasConnected = state == LinkState.connected;
    if (state != LinkState.needPin) state = LinkState.disconnected;
    for (final c in commands.values.where((c) => c.state == CmdState.sent)) {
      c.state = CmdState.error;
      c.error = 'Connection lost';
    }
    if (wasConnected) lastError = 'Connection lost. Reconnecting…';
    notifyListeners();
    if (_wantConnected && state != LinkState.needPin) {
      _retry?.cancel();
      _retry = Timer(Duration(seconds: _retryDelay), _open);
      _retryDelay = (_retryDelay * 2).clamp(1, 15);
    }
  }

  bool _fresh = false;

  /// Leaving the table: free this device's characters, then disconnect.
  void disconnect() {
    if (state == LinkState.connected) _send({'t': 'release_all'});
    _wantConnected = false;
    _suspended = false;
    _welcomed = false;
    _restorePending = false;
    settings.resumeAddress = '';   // left on purpose: don't rejoin at start-up
    _retry?.cancel();
    _socketGen++;
    _closeSocket();
    state = LinkState.disconnected;
    lastError = null;
    notifyListeners();
  }

  void _closeSocket() {
    final ws = _ws;
    _ws = null;
    ws?.close();
  }

  void forgetPairing() {
    settings.clearToken(address);
    disconnect();
  }

  void submitPin(String pin) {
    pinError = null;
    if (_ws == null) {
      // The socket closed while waiting; reconnect and the server will ask again.
      _pendingPinName = pin;
      _open();
      return;
    }
    _send({'t': 'pair', 'pin': pin});
  }

  /// Tests capture outgoing messages here instead of a socket.
  @visibleForTesting
  void Function(Map<String, dynamic> msg)? sendHook;

  bool get _canSend => _ws != null || sendHook != null;

  void _send(Map<String, dynamic> msg) {
    if (sendHook != null) {
      sendHook!(msg);
      return;
    }
    final ws = _ws;
    if (ws == null) return;
    ws.add(jsonEncode(msg));
  }

  // ------------------------------------------------------------ incoming

  void _onData(dynamic raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    handleMessage(decoded);
    notifyListeners();
  }

  @visibleForTesting
  void handleMessage(Map<String, dynamic> m) {
    _handle(m);
    if (const {'tree', 'patch', 'actors'}.contains(m['t'])) _checkHp();
  }

  void _handle(Map<String, dynamic> m) {
    switch (m['t']) {
      case 'auth':
        state = LinkState.needPin;
        serverName = '${m['server'] ?? serverName}';
        pinError = m['error'] as String?;
        if (_pendingPinName.isNotEmpty) {
          final pin = _pendingPinName;
          _pendingPinName = '';
          _send({'t': 'pair', 'pin': pin});
        }
      case 'welcome':
        state = LinkState.connected;
        final wasFresh = _fresh;
        _fresh = false;
        _welcomed = true;
        lastError = null;
        pinError = null;
        final token = m['token'];
        if (token is String && token.isNotEmpty) settings.setToken(address, token);
        settings.resumeAddress = address;
        serverName = '${(m['server'] as Map?)?['name'] ?? ''}';
        actors = [for (final a in (m['actors'] as List? ?? const [])) '$a'];
        trees.removeWhere((k, _) => !actors.contains(k));
        _applyStatus(m['status']);
        chat.clear();
        prompts.clear();
        companionVersion = '${(m['server'] as Map?)?['version'] ?? ''}';
        shareUrl = '${(m['server'] as Map?)?['share'] ?? ''}';
        _requestedImages.removeWhere((k) => !images.containsKey(k));  // ask again after a reconnect
        // Rejoining after the companion freed this device's characters (it was
        // away too long, or the app was closed): take them back once the
        // character list arrives.
        _restorePending = !wasFresh && actors.isEmpty && settings.stayConnected &&
            settings.playedAt(address).actors.isNotEmpty;
      case 'layouts':
        ruleset = '${m['ruleset'] ?? ''}';
        layoutPack = m['pack'] as Map<String, dynamic>?;
        genericPack = m['generic'] as Map<String, dynamic>?;
      case 'characters':
        List<CharacterInfo> read(Object? list) => [
              for (final c in (list as List? ?? const []))
                if (c is Map)
                  CharacterInfo('${c['path']}', '${c['name']}', [for (final h in (c['holders'] as List? ?? const [])) '$h'],
                      linkedTo: '${c['linked_to'] ?? ''}', linkedName: '${c['linked_name'] ?? ''}')
            ];
        characters = read(m['list']);
        companions = read(m['companions']);
        for (final c in [...(m['list'] as List? ?? const []), ...(m['companions'] as List? ?? const [])]) {
          if (c is Map && '${c['token'] ?? ''}'.isNotEmpty) tokens['${c['path']}'] = '${c['token']}';
        }
        if (!synced) {
          // Still waiting for FGU: which campaign is loaded isn't known yet, so
          // neither take characters back nor forget them.
        } else if (_restorePending) {
          _restorePending = false;
          // Remembered again when the companion confirms the claims.
          if (!_restoreCharacters()) _rememberPlayed();
        } else {
          _rememberPlayed();
        }
      case 'loot':
        loot = [for (final i in (m['items'] as List? ?? const [])) if (i is Map) LootItem(i)];
      case 'library':
        libraryTypes = [for (final t in (m['types'] as List? ?? const [])) if (t is Map) LibraryType(t)];
        library = [for (final r in (m['records'] as List? ?? const [])) if (r is Map) LibraryEntry(r)]
          ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        libraryLoading = false;
      case 'library_record':
        final path = '${m['path']}';
        _requestedRecords.remove(path);
        final v = normalize(m['v']);
        libraryRecords[path] = m['missing'] == true || v is! Map<String, dynamic> ? null : v;
      case 'actor_actions':
        final powers = <String, List<Map<String, dynamic>>>{};
        final raw = m['powers'];
        if (raw is Map) {
          raw.forEach((k, v) {
            powers['$k'] = [for (final a in (v as List? ?? const [])) if (a is Map<String, dynamic>) a];
          });
        }
        actorActions['${m['actor']}'] = powers;
      case 'action_texts':
        final raw = m['texts'];
        actionTexts['${m['actor']}'] = {
          if (raw is Map) for (final e in raw.entries) '${e.key}': '${e.value}',
        };
      case 'image':
        final key = '${m['key']}';
        final data = m['data'];
        images[key] = TokenImage(data is String ? base64Decode(data) : null);
      case 'actors':
        final before = actors.toSet();
        actors = [for (final a in (m['actors'] as List? ?? const [])) '$a'];
        trees.removeWhere((k, _) => !actors.contains(k));
        for (final a in actors) {
          if (!before.contains(a)) _newActors.add(a);
        }
        _rememberPlayed();
      case 'shape_info':
        shapeFilters['${m['actor']}'] = [for (final f in (m['filters'] as List? ?? const [])) '$f'];
      case 'tree':
        final path = '${m['path']}';
        final v = normalize(m['v']);
        if (v is Map<String, dynamic>) {
          trees[path] = v;
        } else {
          trees.remove(path);
        }
      case 'patch':
        for (final op in (m['ops'] as List? ?? const [])) {
          if (op is Map) _applyOp(op);
        }
      case 'ct':
        final v = m['v'];
        if (v is Map<String, dynamic>) {
          ct = v;
          _checkTurn();
        }
      case 'handout':
        final h = Handout(m);
        handouts.removeWhere((x) => x.path == h.path);
        handouts.add(h);
        if (handouts.length > 20) handouts.removeAt(0);
        _newHandouts.add(h);
      case 'handouts':
        handouts
          ..clear()
          ..addAll([for (final h in (m['list'] as List? ?? const [])) if (h is Map) Handout(h)]);
      case 'chat':
        final history = m['history'] == true;
        if (history) {
          chat.clear();
          final note = companionNote;
          if (note != null) chat.add(ChatMessage.note(note));
        }
        for (final msg in (m['msgs'] as List? ?? const [])) {
          if (msg is! Map<String, dynamic>) continue;
          final cm = ChatMessage(msg);
          chat.add(cm);
          // This device's own roll just landed: show the result briefly.
          if (!history && cm.mine && cm.total != null && settings.diceShadows) _myResults.add(cm);
        }
        if (chat.length > 300) chat.removeRange(0, chat.length - 300);
      case 'rr':
        if (m['op'] == 'open') {
          final p = RollPrompt(m);
          final isNew = !prompts.containsKey(p.id);
          prompts[p.id] = p;
          if (isNew) _newPrompts.add(p);
        } else {
          prompts.remove('${m['id']}');
        }
      case 'cmd_status':
        final c = commands[(m['id'] as num?)?.toInt()];
        if (c != null) {
          final s = m['state'];
          if (s == 'ok') {
            c.state = CmdState.ok;
          } else if (s == 'error') {
            c.state = CmdState.error;
            c.error = '${m['error'] ?? 'Failed'}';
            _errors.add('${c.label}: ${c.error}');
          }
        }
      case 'status':
        _applyStatus(m);
      case 'error':
        final err = '${m['error']}';
        if (err.startsWith('unknown message: library')) {
          libraryUnsupported = true;
          libraryLoading = false;
        } else {
          _errors.add(err);
        }
    }
  }

  void _applyStatus(Object? s) {
    if (s is Map) {
      final wasSynced = synced;
      fguConnected = s['fgu'] == true;
      synced = s['synced'] == true;
      if (s['kinds'] is List) kinds = [for (final k in s['kinds'] as List) '$k'];
      ruleset = '${s['ruleset'] ?? ruleset}';
      if (s.containsKey('campaign')) {
        final c = '${s['campaign'] ?? ''}';
        // Another campaign: the same image keys (portrait_id-00001_token) and
        // record paths now mean other characters' pictures and records.
        final id = '${s['campaign_id'] ?? ''}';
        if ((campaign != null && c != campaign) || (campaignId.isNotEmpty && id != campaignId)) _forgetCampaign();
        campaign = c;
        campaignId = id;
      }
      if (synced && !wasSynced) {
        // Images asked for before FGU was synced may have come back "missing".
        images.removeWhere((_, v) => v.bytes == null);
        _requestedImages.removeWhere((k) => !images.containsKey(k));
      }
    }
  }

  /// Drops everything that belongs to one campaign (or one companion).
  void _forgetCampaign() {
    _hpSeen.clear();
    images.clear();
    _requestedImages.clear();
    libraryTypes = null;
    library = [];
    libraryRecords.clear();
    _requestedRecords.clear();
    actorActions.clear();
    actionTexts.clear();
    shapeFilters.clear();
    handouts.clear();
    targets.clear();
  }

  bool _restorePending = false;

  /// Stay connected: what this device plays, to take back after a rejoin.
  void _rememberPlayed() {
    if (_restorePending || !_welcomed || !synced || address.isEmpty) return;
    final before = settings.playedAt(address).actors;
    final now = <String, String>{};
    for (final a in actors) {
      if (!a.startsWith('charsheet.')) continue;   // forms and companions follow their character
      final info = characters.where((c) => c.path == a).firstOrNull;
      now[a] = info?.name ?? before[a] ?? '';
    }
    settings.setPlayedAt(address, campaign ?? '', now, campaignId: campaignId);
  }

  /// Claims the characters this device played before, if they are still the
  /// same characters (same campaign and name) and nobody else took them.
  bool _restoreCharacters() {
    final played = settings.playedAt(address);
    if (played.campaignId.isNotEmpty && campaignId.isNotEmpty) {
      if (played.campaignId != campaignId) return false;
    } else if (played.campaign.isNotEmpty && (campaign ?? '').isNotEmpty && played.campaign != campaign) {
      return false;
    }
    var any = false;
    for (final e in played.actors.entries) {
      final c = characters.where((c) => c.path == e.key).firstOrNull;
      if (c == null || c.holders.isNotEmpty) continue;
      if (e.value.isNotEmpty && c.name != e.value) continue;
      claim(e.key);
      any = true;
    }
    return any;
  }

  void _applyOp(Map op) {
    final path = '${op['path']}';
    for (final actor in actors) {
      if (!isUnder(path, actor)) continue;
      final tree = trees[actor];
      if (tree is! Map<String, dynamic>) continue;
      final rel = path.length > actor.length ? path.substring(actor.length + 1) : '';
      if (rel.isEmpty) {
        if (op['op'] == 'del') trees.remove(actor);
        continue;
      }
      if (op['op'] == 'del') {
        deleteNode(tree, rel);
      } else {
        putNode(tree, rel, op['v']);
      }
    }
  }

  // ------------------------------------------------------------ actions

  void claim(String actor) => _send({'t': 'claim', 'actor': actor});
  void release(String actor) => _send({'t': 'release', 'actor': actor});

  int _command(Map<String, dynamic> cmd, String label) {
    final id = _nextCmd++;
    final info = CommandInfo(id, label);
    commands[id] = info;
    if (commands.length > 50) commands.remove(commands.keys.first);
    if (!_canSend) {
      info.state = CmdState.error;
      info.error = 'Not connected';
      _errors.add('$label: not connected');
    } else {
      _send({'t': 'cmd', 'id': id, 'cmd': cmd});
    }
    notifyListeners();
    return id;
  }

  /// Runs a sheet action (attack, skill...). [targets]: CT paths, or null for
  /// the actor's selected targets.
  int perform(String actor, Map<String, dynamic> action, String label, {List<String>? targets}) {
    tapFeedback();
    final t = targets ?? targetsOf(actor);
    // Actions that roll nothing show no dice and leave the modifiers for the next roll.
    final rolls = !const {'reload', 'luck', 'loadammo'}.contains(action['kind']);
    final keys = rolls ? pendingKeys.toList() : const <String>[];
    if (rolls) {
      showRoll(diceFor(actor, action, keys));
      pendingKeys.clear();
    }
    return _command({
      ...action,
      'type': 'perform',
      'actor': actor,
      'targets': t,
      if (settings.ownDice) 'manual': true,
      if (keys.isNotEmpty) 'keys': keys,
    }, keys.isEmpty ? label : '$label (${keys.map(_keyLabel).join(' ')})');
  }

  String _keyLabel(String key) {
    for (final m in modifierButtons) {
      if (m['key'] == key) return '${m['label'] ?? key}';
    }
    return key;
  }

  /// Whether FGU can perform this action kind in the current ruleset (unknown
  /// before FGU reports its kinds: then assume yes).
  bool supports(String kind) => kinds.isEmpty || kinds.contains(kind);

  /// Requests an image once; listeners are notified when it arrives.
  TokenImage? image(String key) {
    if (key.isEmpty) return null;
    final have = images[key];
    if (have != null) return have;
    if (!_requestedImages.contains(key) && _canSend) {
      _requestedImages.add(key);
      _send({'t': 'image', 'key': key});
    }
    return null;
  }

  final Set<String> _requestedImages = {};

  int takeItem(String actor, LootItem item, int count) => _command(
      {'type': 'take_item', 'actor': actor, 'source': item.path, 'count': count}, 'Take ${item.name}');

  /// Opens (or refreshes) the shared library; the companion answers with `library`.
  void openLibrary({bool refresh = false}) {
    if (!_canSend) return;
    libraryLoading = libraryTypes == null || refresh;
    _send({'t': 'library', if (refresh) 'refresh': true});
    notifyListeners();
  }

  /// A library record: cached, or requested (listeners are notified when it
  /// arrives). Returns null while loading; check [libraryRecords] for "missing".
  Map<String, dynamic>? libraryRecord(String path, {bool reload = false}) {
    if (!reload && libraryRecords.containsKey(path)) return libraryRecords[path];
    if (_canSend && (reload || !_requestedRecords.contains(path))) {
      _requestedRecords.add(path);
      _send({'t': 'library_record', 'path': path});
    }
    return null;
  }

  int addFromLibrary(String actor, LibraryEntry e, {String? group}) => _command(
      {'type': 'library_add', 'actor': actor, 'source': e.path, 'group': ?group}, 'Add ${e.name}');

  int fillPrompt(RollPrompt p, List<int> values) {
    tapFeedback();
    showRoll(parseDiceSizes(p.slots.isNotEmpty ? p.slots.join('+') : p.dice));
    return _command({'type': 'rr_fill', 'rr': p.id, 'values': values}, p.desc.isEmpty ? 'Roll' : p.desc);
  }

  void setOwnDice(bool v) {
    settings.ownDice = v;
    notifyListeners();
  }

  /// The actor's current targets: FGU's combat tracker targets when the actor
  /// is in the CT (so targets set by the GM or on the map show up too),
  /// otherwise the ones picked on this device.
  List<String> targetsOf(String actor) {
    final e = ctEntryFor(actor);
    if (e != null) return [for (final t in (e['targets'] as List? ?? const [])) '$t'];
    return (targets[actor] ?? const <String>{}).toList();
  }

  int setValue(String actor, String path, String vtype, Object value, {String? label}) {
    final tree = trees[actor];
    if (tree is Map<String, dynamic> && isUnder(path, actor) && path != actor) {
      putNode(tree, path.substring(actor.length + 1), [vtype, value]);  // optimistic
      _checkHp();
    }
    return _command({'type': 'set_value', 'actor': actor, 'path': path, 'vtype': vtype, 'value': value},
        label ?? 'Edit');
  }

  int say(String? actor, String text, {bool emote = false}) =>
      _command({'type': 'chat', 'actor': ?actor, 'text': text, if (emote) 'emote': true}, 'Chat');

  int answerPrompt(RollPrompt p) {
    tapFeedback();
    showRoll(parseDiceSizes(p.slots.isNotEmpty ? p.slots.join('+') : p.dice));
    return _command({'type': 'rr_roll', 'rr': p.id}, p.desc.isEmpty ? 'Roll' : p.desc);
  }

  /// A light tick so players feel that a roll was sent (Android; nothing on desktop).
  void tapFeedback() {
    if (settings.vibrate) HapticFeedback.lightImpact();
  }

  void showRoll(List<int> dice) {
    if (settings.diceShadows && dice.isNotEmpty) _rolls.add(dice);
  }

  void setDiceShadows(bool v) {
    settings.diceShadows = v;
    notifyListeners();
  }

  /// The dice a roll will most likely use, before FGU rolls it: the dice in
  /// the action's formula (FGU's button text, a dice-tray expression), or the
  /// system's usual dice (d20; 2d6 in Traveller), doubled for ADV/DIS.
  List<int> diceFor(String actor, Map<String, dynamic> action, List<String> keys) {
    final kind = '${action['kind'] ?? ''}';
    var text = '';
    if (kind == 'dice') {
      text = '${action['expr'] ?? ''}';
    } else {
      final node = '${action['node'] ?? ''}';
      if (node.isNotEmpty) {
        final sub = action['sub'] != null ? '#${action['sub']}' : '#$kind';
        text = actionText(actor, '$node$sub');
        if (text.isEmpty && const {'damage', 'cast', 'heal'}.contains(kind)) text = actionText(actor, node);
      }
    }
    // Damage and healing: the dice stored on the sheet under the weapon or
    // power (CoreRPG "dice" fields, e.g. damagelist.*.dice = ["d8"]) are exact.
    if (const {'damage', 'heal', 'power', 'npcpower', 'cast'}.contains(kind) && action['sub'] == null) {
      final fromSheet = sheetDice(actor, '${action['node'] ?? ''}');
      if (fromSheet.isNotEmpty) return fromSheet;
    }
    final dice = parseDiceSizes(text);
    if (dice.isNotEmpty) return dice;
    if (ruleset.toUpperCase().startsWith('MGT') || ruleset.toLowerCase().contains('traveller')) {
      return keys.any((k) => k == 'BOON' || k == 'BANE') ? [6, 6, 6] : [6, 6];
    }
    if (kind == 'damage') return [6];
    if (ruleset.toLowerCase().startsWith('cyberpunk')) {
      return '${action['sub'] ?? ''}'.endsWith('damage') ? [6] : [10];
    }
    return keys.any((k) => k == 'ADV' || k == 'DIS') ? [20, 20] : [20];
  }

  /// The die sizes in the "dice" fields under a node of the actor's sheet.
  List<int> sheetDice(String actor, String node) {
    if (node.isEmpty || !isUnder(node, actor) || node == actor) return const [];
    final out = <int>[];
    void walk(Object? n, int depth) {
      if (out.length >= 8 || depth > 4) return;
      if (leafType(n) == 'dice') {
        final v = leafValue(n);
        if (v is List) out.addAll(parseDiceSizes(v.map((d) => '$d'.replaceAll(RegExp(r'^[^dD]*'), '1')).join('+')));
        return;
      }
      if (n is Map) {
        for (final c in n.values) {
          walk(c, depth + 1);
        }
      }
    }

    final record = getNode(trees[actor], node.substring(actor.length + 1));
    // Cyberpunk RED: the dice are on the weapon itself, autofire's apart.
    final own = getNode(record, damageDiceField(record));
    walk(leafType(own) == 'dice' ? own : record, 0);
    return out.length > 8 ? out.sublist(0, 8) : out;
  }

  void setVibrate(bool v) {
    settings.vibrate = v;
    notifyListeners();
  }

  /// Fires [turns] when one of this device's actors becomes the active
  /// combatant (a new turn, or the same actor again in a new round).
  void _checkTurn() {
    final round = (ct['round'] as num?)?.toInt() ?? 0;
    String active = '';
    String mine = '';
    for (final e in (ct['entries'] as List? ?? const [])) {
      if (e is! Map || e['active'] != true) continue;
      active = '${e['path']}';
      for (final a in actors) {
        if (e['record'] == a || e['path'] == a) mine = a;
      }
    }
    final changed = active != _lastActive || round != _lastRound;
    final first = _lastRound < 0;
    _lastActive = active;
    _lastRound = round;
    if (changed && !first && mine.isNotEmpty) {
      _turns.add(mine);
      if (settings.vibrate) _turnBuzz();
    }
  }

  Future<void> _turnBuzz() async {
    await HapticFeedback.vibrate();
    for (var i = 0; i < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 180));
      await HapticFeedback.heavyImpact();
    }
  }

  void toggleTarget(String actor, String ctPath) {
    final list = targetsOf(actor);
    if (!list.remove(ctPath)) list.add(ctPath);
    _setTargets(actor, list);
  }

  void clearTargets(String actor) => _setTargets(actor, []);

  void _setTargets(String actor, List<String> list) {
    targets[actor] = list.toSet();
    final e = ctEntryFor(actor);
    if (e == null) {
      notifyListeners();  // not in the CT: targets only live on this device
      return;
    }
    e['targets'] = list;  // optimistic; FGU's CT update follows
    _command({'type': 'set_targets', 'actor': actor, 'targets': list}, 'Target');
  }

  String nameOf(String path) {
    for (final c in [...characters, ...companions]) {
      if (c.path == path) return c.name;
    }
    final t = trees[path];
    final n = valueAt(t, 'name');
    return n?.toString() ?? path;
  }

  /// The CT entry linked to an actor (for highlighting "you" and their targets).
  Map<String, dynamic>? ctEntryFor(String actor) {
    for (final e in (ct['entries'] as List? ?? const [])) {
      if (e is Map<String, dynamic> && (e['record'] == actor || e['path'] == actor)) return e;
    }
    return null;
  }

  @override
  void dispose() {
    _wantConnected = false;
    _socketGen++;
    _retry?.cancel();
    _closeSocket();
    _errors.close();
    _newPrompts.close();
    _newActors.close();
    _turns.close();
    _rolls.close();
    _myResults.close();
    _newHandouts.close();
    _hpChanges.close();
    super.dispose();
  }
}
