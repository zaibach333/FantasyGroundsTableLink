// Helpers for the FGU tree encoding (see docs/protocol.md):
// an intermediate node is a Map of children; a value node is [type, value].

bool isLeaf(Object? v) => v is List && v.length == 2 && v[0] is String;

List<String> splitPath(String path) =>
    path.split('.').where((p) => p.isNotEmpty).toList();

String joinPath(String base, String rel) {
  if (rel.isEmpty) return base;
  if (base.isEmpty) return rel;
  return '$base.$rel';
}

bool isUnder(String path, String prefix) =>
    path == prefix || path.startsWith('$prefix.');

/// Empty lists arrive for empty nodes (Lua can't tell {} from []).
Object? normalize(Object? v) {
  if (v is List && v.isEmpty) return <String, dynamic>{};
  if (v is Map) {
    return <String, dynamic>{
      for (final e in v.entries) e.key.toString(): normalize(e.value)
    };
  }
  return v;
}

Object? getNode(Object? root, String path) {
  Object? node = root;
  for (final part in splitPath(path)) {
    if (node is! Map || !node.containsKey(part)) return null;
    node = node[part];
  }
  return node;
}

/// Children of an intermediate node (empty if missing or a value node).
Map<String, dynamic> childrenOf(Object? node) =>
    node is Map<String, dynamic> ? node : const {};

Object? leafValue(Object? node) => isLeaf(node) ? (node as List)[1] : null;

String leafType(Object? node) => isLeaf(node) ? (node as List)[0] as String : '';

Object? valueAt(Object? root, String path) => leafValue(getNode(root, path));

num? numAt(Object? root, String path) {
  final v = valueAt(root, path);
  return v is num ? v : null;
}

String textAt(Object? root, String path) {
  final v = valueAt(root, path);
  if (v == null) return '';
  if (v is List) return v.join(', ');
  return v.toString();
}

/// The records a path pattern matches: "*" stands for any child, so
/// "skillsCol.*.listSkillSpecifics.*" is every skill of every group. Each comes
/// with its path and the nodes its "*"s matched.
List<({String path, Object? node, List<MapEntry<String, dynamic>> via})> matchPaths(Object? root, String pattern) {
  var found = [(path: '', node: root, via: <MapEntry<String, dynamic>>[])];
  for (final part in splitPath(pattern)) {
    found = [
      for (final f in found)
        if (part == '*')
          for (final c in childrenOf(f.node).entries)
            if (c.value is Map) (path: joinPath(f.path, c.key), node: c.value, via: [...f.via, c])
            else ...[]
        else if (childrenOf(f.node).containsKey(part))
          (path: joinPath(f.path, part), node: childrenOf(f.node)[part], via: f.via),
    ];
  }
  return found;
}

/// The field with a weapon's damage dice where they're on the weapon itself
/// (Cyberpunk RED): "afDamage" after an autofire attack, otherwise "dmg".
String damageDiceField(Object? weapon) => (numAt(weapon, 'hasAutofired') ?? 0) > 0 ? 'afDamage' : 'dmg';

/// Sets a value inside a mutable tree, creating intermediate maps.
void putNode(Map<String, dynamic> root, String path, Object? value) {
  final parts = splitPath(path);
  if (parts.isEmpty) return;
  var node = root;
  for (final part in parts.sublist(0, parts.length - 1)) {
    final child = node[part];
    if (child is Map<String, dynamic>) {
      node = child;
    } else {
      final created = <String, dynamic>{};
      node[part] = created;
      node = created;
    }
  }
  node[parts.last] = normalize(value);
}

void deleteNode(Map<String, dynamic> root, String path) {
  final parts = splitPath(path);
  if (parts.isEmpty) return;
  final parent = parts.length == 1
      ? root
      : getNode(root, parts.sublist(0, parts.length - 1).join('.'));
  if (parent is Map) parent.remove(parts.last);
}

/// "{node}" / "{key}" placeholders in layout-pack actions.
Map<String, dynamic> fillTemplate(
    Map<String, dynamic> template, Map<String, String> vars) {
  String sub(String s) {
    var out = s;
    vars.forEach((k, v) => out = out.replaceAll('{$k}', v));
    return out;
  }

  return {
    for (final e in template.entries)
      e.key: e.value is String ? sub(e.value as String) : e.value
  };
}

/// Roots of the live data: links into these are the character's own records
/// (e.g. a weapon's link to its inventory item), not library records.
const _liveRoots = ['charsheet', 'combattracker', 'partysheet'];

/// The record a `windowreference` leaf points to, if it's a library record.
String? libraryTarget(Object? leaf) {
  if (leafType(leaf) != 'windowreference') return null;
  final v = leafValue(leaf);
  if (v is! List || v.length != 2) return null;
  final path = '${v[1]}';
  if (path.isEmpty || !path.contains('.')) return null;
  final root = path.split('.').first.split('@').first;
  if (_liveRoots.contains(root)) return null;
  return path;
}

/// Where a link on [actor]'s sheet leads: a record inside the actor's own
/// data (a weapon's inventory item), or a library record. Links to other
/// characters, the combat tracker or the party sheet aren't followed.
String? recordLinkTarget(Object? leaf, String actor) {
  if (leafType(leaf) == 'windowreference') {
    final v = leafValue(leaf);
    if (v is List && v.length == 2) {
      final path = '${v[1]}';
      if (path != actor && isUnder(path, actor)) return path;
    }
  }
  return libraryTarget(leaf);
}

/// A row's link: `shortcut` or `link` first, then any other link field.
String? recordLinkOf(Object? item, String actor) {
  final children = childrenOf(item);
  for (final k in const ['shortcut', 'link']) {
    final t = recordLinkTarget(children[k], actor);
    if (t != null) return t;
  }
  for (final e in children.entries) {
    final t = recordLinkTarget(e.value, actor);
    if (t != null) return t;
  }
  return null;
}

/// What a player sees of an item: unidentified items only show their
/// unidentified name and notes (as in FGU).
bool isUnidentified(Object? item) => (numAt(item, 'isidentified') ?? 1) == 0;

String playerNameOf(Object? item, [String key = 'name']) {
  if (key == 'name' && isUnidentified(item)) {
    final n = textAt(item, 'nonid_name');
    return n.isEmpty ? 'Unidentified item' : n;
  }
  return textAt(item, key);
}

/// FGU links in formatted text can be relative to the record the text is in:
/// "..features.x@Module" inside "reference.class.envoy@Module" means
/// "reference.class.envoy.features.x@Module". Each dot after the first goes
/// up one level from the text field. Absolute paths are returned unchanged.
String resolveRecordLink(String link, String basePath) {
  if (!link.startsWith('.') || basePath.isEmpty) return link;
  final linkAt = link.indexOf('@');
  final baseAt = basePath.indexOf('@');
  final linkBody = linkAt < 0 ? link : link.substring(0, linkAt);
  final module = linkAt >= 0 ? link.substring(linkAt) : (baseAt >= 0 ? basePath.substring(baseAt) : '');
  final baseBody = baseAt < 0 ? basePath : basePath.substring(0, baseAt);
  final dots = RegExp(r'^\.+').firstMatch(linkBody)!.group(0)!.length;
  final rest = linkBody.substring(dots);
  // Start at the text field inside the record, then go up (dots - 1) levels.
  final parts = [...baseBody.split('.'), '<field>'];
  for (var i = 1; i < dots && parts.isNotEmpty; i++) {
    parts.removeLast();
  }
  parts.remove('<field>');
  return [...parts, if (rest.isNotEmpty) rest].join('.') + module;
}
