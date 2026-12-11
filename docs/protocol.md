# TableLink protocol

```
[Player app] --WebSocket (LAN)--> [Companion, host PC] --JSON files + Shift nudge--> [FGU extension, host]
```

## 1. Companion ↔ FGU extension (files in FGU's data folder)

FGU's Lua has no sockets or timers. The two sides talk through files instead; this approach is inherited from PixelsFGU.

### `TableLink_inbox.json` (companion writes, FGU reads)

The companion rewrites the whole file atomically on every change, then taps **Shift** while FGU is the foreground window. The extension polls the file on the `onShift`, `onControl` and `onAlt` input events.

```json
{"version":1, "session":"<companion run id>", "companion":"0.2.0", "updated":1764460000.1, "running":true, "lastseq":12,
 "devices":[{"name":"Sam's tablet","actors":"Ruven"}],
 "commands":[{"seq":12, "id":"d7", "time":1764460000.0, "type":"perform", "device":"Sam's tablet", ...}]}
```

- The last 50 commands are kept.
- A new `session` restarts the `seq` numbering.
- `companion` is the companion's version. Once per companion session, the extension posts a reminder in the GM's chat if the companion is older than the extension, or if the field is missing.
- On FGU's first read, commands older than 30 seconds are skipped, so nothing queued while FGU was closed is replayed.

| type | fields | does |
|---|---|---|
| `snapshot` | `paths[]` | writes the snapshot file (below) |
| `perform` | `actor, kind, node?, stat?, expr?, desc?, level?, ritual?, index?, skill?, bonus?, targets[], manual?, device` | runs a sheet action (see kinds). `manual`: the device enters its own dice; `keys`: desktop modifier keys for this roll (5E `ADV`, `DIS`, `PLUS2`, `MINUS2`, `PLUS5`, `MINUS5`), cleared afterwards |
| `set_targets` | `actor, targets[]` | sets the actor's combat tracker targets |
| `set_value` | `path, vtype (number/string/formattedtext), value` | edits a value under `charsheet.` / `combattracker.list.` |
| `chat` | `actor?, text, emote?` | speaks as the character |
| `rr_roll` | `rr, actor` | rolls a pending manual-roll / Requested Rolls entry with the host's dice |
| `rr_fill` | `rr, actor, values[]` | submits typed physical dice results, one per slot (checked against each die's sides) |
| `take_item` | `actor, source, count` | moves an item (or part of a stack) from `partysheet.treasureparcelitemlist` to the actor's inventory |
| `actor_actions` | `actor` | journals the rollable abilities parsed from an NPC's text |
| `action_texts` | `actor` | journals the texts FGU shows next to action buttons (damage dice, attack bonus, save DC) |
| `shape_info` | `actor` | Polymorphism extension only: journals the spells/features the character can shapeshift with |
| `library_index` | `types[]?` (default: every record type the ruleset shows in its library sidebar, except `charsheet` and `image`; character-building types first) | writes `TableLink_library.json` with every record players may see, then journals `library` |
| `library_record` | `path` | if players may see it: writes the record (or the part of a record a sheet link points to, e.g. a class feature) to `TableLink_library_records.json`, then journals `library_record`. Visibility is checked on the record the path is in |
| `library_add` | `actor, source, group?` | copies a shared item into a character's inventory (`ItemManager.addItemToList`), or (5E only) a shared spell into its powers (`PowerManager.addPower`, in spell group `group`) |
| `rr_list` | | re-announces open prompts |
| `ping` | | |

Each `perform` `kind` is enabled only when the ruleset has the functions it needs:

| kind | calls |
|---|---|
| `attack` | 5E: `CharWeaponManager.buildAttackAction` (decrements ammo for ranged weapons). 3.5E family (3.5E, PFRPG, SFRPG): `CharManager.getWeaponAttackRollStructures` plus the sheet's bonus sum (or SFRPG's stored `attack0`). Then `ActionAttack.performRoll` |
| `damage` | `CharWeaponManager.buildDamageAction` or `CharManager.getWeaponDamageRollStructures`, then `ActionDamageD20` / `ActionDamage.performRoll` |
| `power` | `PowerManager.performPCPowerAction` or `PowerActionManagerCore.performAction` (one action of a spell or feature) |
| `cast` | 5E: `PowerManager5E.performPowerInternal` for the whole power. Spends a slot of the chosen `level` (or none with `ritual`) and runs all its actions, so FGU's slot dialog never opens on the host |
| `spell` | 3.5E family: `SpellManager.onSpellAction` (one action of a `spellset` spell) |
| `npcpower` | 5E NPC text: `PowerManager.parseNPCPowerDesc` → `convertParseAbilityToAction` → `PowerManager.performAction`. `index` is the ability's position in the `actor_actions` list |
| `npcskill` | `ActionSkill.performNPCRoll(skill, bonus)` |
| `shapeshift` | Polymorphism extension only (`PolymorphismManager` present): `op` on (with `form` = the form's DisplayText, `filter`) or off. Does what its Active button does: sets `polymorphism.active` and calls `NotifyHostPolymorphismActivated`, so the extension swaps the CT entry |
| `skill`, `save`, `check`, `init`, `death` | `ActionSkill.performPCRoll`/`performRoll`, `ActionSave`, `ActionCheck`/`ActionAbility`, `ActionInit`, `ActionSave.performDeathRoll` |
| `cprmove`, `cprrole`, `throw`, `reputation` | Cyberpunk RED only (`tablelink_cyberpunk.lua`): an entry of the Moves list (`sub`: none, `effect` or `critical`), a role ability or Netrunner program (`sub` = which roll, `skill` = the Maker's skill), throwing an object (`sub`: none or `damage`), reputation (`sub`: none or `facedown`) |
| `reload`, `loadammo`, `luck` | Cyberpunk RED only, no dice: reload a weapon, change its ammo (`value` = the ammo's inventory id), spend `value` LUCK points |
| `dice` | `DiceManager.convertStringToDice` + `ActionsManager.performAction` |

Cyberpunk RED uses the shared kinds too. Its `attack` also takes `sub` (the fire mode) and `range` (`0to6` ... `401to800`, checked against the weapon's DV for that range).

Targets: while an action runs, dropped targets replace the actor's targets for `TargetingManager.getFullTargets`, and `ActionsManager.actionDirect` gets them as pre-targeted groups. If the action type targets `each`, every target gets its own roll. The actor's own CT targets are left unchanged.

Impersonation: the roll's source is the character, so the chat sender is the character name. ` [via <device>]` is added to the description. `createActionMessage` keeps device rolls visible to players even when GM rolls are hidden. 5E runs spell actions as a queue (attack first, damage after the result lands), so the device and the `manual` flag are remembered per actor for 20 seconds; follow-up rolls are tagged too.

Physical dice: with `manual`, the actor's rolls go to CoreRPG's manual-roll window instead of the 3D dice (dice expressions excepted). The resulting `rr` prompt is marked `manual`, and the device answers it with `rr_fill`.

### `TableLink_outbox.json` (FGU writes, companion reads)

```json
{"version":1, "session":"<FGU run id>", "wakeups":31, "lastseq":905, "commandseq":12, "inboxsession":"<companion run id>", "ruleset":"5E",
 "campaign":"Phandelver", "campaignid":"<id>",
 "events":[{"seq":905, "type":"set", "path":"charsheet.id-00001.hp.wounds", "v":["number",6]}]}
```

The journal keeps the newest 400 events. The companion resyncs (requests a snapshot) in three cases:
- `session` changed,
- the first new event isn't `lastSeenSeq + 1`,
- it's the companion's first read.

`wakeups` lets the nudger confirm that its Shift tap arrived. It counts only Shift/Ctrl/Alt wake-ups.

`commandseq` is the last inbox command FGU picked up from the companion run `inboxsession`. The extension also reads the inbox (at most once a second) when other things wake its Lua: GM activity (hover, opening windows, chat, dice, combat tracker changes), and a tick with connected FGU players who have TableLink loaded. For the tick, the host sends the OOB message `tablelink_ping` to one player, whose TableLink answers `tablelink_pong`; each answer wakes the host, which pings again. When `commandseq` catches up with the inbox, the nudger drops its pending tap.

| event | fields |
|---|---|
| `hello` | `ruleset, campaign?, kinds[]` (the action kinds this ruleset supports) |
| `snapshot` | `snap, paths` (the data is in the snapshot file) |
| `set` | `path, v` (a value node changed) |
| `add` | `path, v` (a node was created) |
| `del` | `path` |
| `chat` | `msg {sender, text, font, mode, secret, icon, dice[{type,result,dropped?}], mod, total}` |
| `ack` | `id, cmd, ok, error?` |
| `rr` | `op: open/close, id, actor, desc?, dice?, rolltype?, slots[]? (die per slot), manual?` |
| `actor_actions` | `actor, powers {power path: [{type, label}]}` |
| `action_texts` | `actor, texts {node path or path#attack/#damage/#save: text}` |
| `shape_info` | `actor, filters[]` |
| `library` | `lib, count` (the index is in `TableLink_library.json`) |
| `library_record` | `rec, path` (the record is in `TableLink_library_records.json`) |
| `handout` | `path, name, rtype, picture` (the GM shared a record with the window's share button, or shared a picture; `picture` is its image asset, or `""`) |

### `TableLink_snapshot.json` (FGU writes)

`{"snap":3, "session":"...", "items":[{"path":"charsheet", "v":<tree>}, {"path":"charsheet.id-00009"}]}`. An item with no `v` means the node doesn't exist. The file is written before its `snapshot` event, so a reader that sees a newer `snap` than its event skips it and waits for the later event.

### Library files (FGU writes)

Library replies can be large, and the journal is rewritten on every flush, so they go in their own files:

- `TableLink_library.json`: `{"lib":2, "session":"...", "types":[{"type":"item","label":"Items","add":true}], "records":[{"p":"item.id-00001@PHB","t":"item","n":"Longsword","m":"Player's Handbook","sub":"Weapon"}, {"p":"spell.id-00003","t":"spell","n":"Fire Bolt","m":"","lvl":0}]}`
- `TableLink_library_records.json`: `{"session":"...", "records":[{"rec":7, "path":"...", "rtype":"spell", "v":<tree>}]}`, holding the last 12 records asked for.

**What players may see:** a record from a module the GM set to *allow* or *autoload* for players, or a campaign record the GM shared (`DB.isPublic`). The extension checks this on every library command; the companion only reads or adds records that are in the index. Unidentified items show only their unidentified name and notes, and `gmnotes` is never sent.

### Tree encoding

- An intermediate node is an object of children.
- A value node is `[type, value]`:
  - `number`, `string`, `formattedtext`, `token`: the plain value
  - `dice`: an array of die strings
  - `windowreference`: `[class, record]`
  - anything else: `""`
- `[]` (no children) is an empty node, because Lua can't tell `{}` from `[]`.

Change tracking covers `charsheet`, `combattracker` and `partysheet`, down to 8 levels below the root. Paths containing `@` (module data) are skipped.

## 2. Device ↔ Companion (WebSocket, default port 8765)

Discovery: the device broadcasts the UDP datagram `TABLELINK?` to port 47821. The companion replies `{"tablelink":1,"name":"...","port":8765}`.

Every message is a JSON object with a `t` (type) field.

**Device → companion**

| t | fields |
|---|---|
| `hello` | `device_id, name, token?, proto, fresh?` (`fresh`: a new login, so the device starts with no characters; automatic reconnects omit it) |
| `release_all` | (sent when leaving: frees all the device's characters) |
| `pair` | `pin` |
| `claim` / `release` | `actor`: a character (`charsheet.id-…`) or a friendly non-PC combat tracker entry (`combattracker.list.id-…`, a companion) |
| `image` | `key` (a token value the device can see) |
| `link_companion` | `companion` (a CT companion the device controls), `actor` (one of its characters, or `""` to unlink) |
| `library` | `refresh?`: asks for the shared library. The companion answers with its cached index right away, and asks FGU for a new one if it's older than 30 s (or on `refresh`) |
| `library_record` | `path`: a record in the index or a part of one, or a library record that a `windowreference` on one of the device's own sheets links to (race, class, feat, feature...). Records under `charsheet`, `combattracker` and `partysheet` are never served. If FGU refuses (not shared, GM-only module) the device gets `missing: true` |
| `cmd` | `id` (device-chosen int), `cmd` (an inbox command without `seq`/`id`/`device`) |
| `rename`, `resync`, `ping` | |

**Companion → device**

| t | fields |
|---|---|
| `auth` | `need: "pin"`, `error?` |
| `welcome` | `device, actors, token?, server {name, version}, status {fgu, synced, ruleset, kinds[], campaign, campaign_id}` |
| `status` | the same fields as `welcome.status`. Sent whenever they change, for example when FGU syncs or loads another campaign. `campaign` is the loaded campaign folder, or `''` if it isn't known. When it changes, devices drop cached images and library records, because keys such as `portrait_id-00001_token` now mean other pictures |
| `layouts` | `ruleset, pack, generic` |
| `characters` | `list[{path, name, token, holders[]}]`, `companions[...]` (claimable friendly CT creatures) |
| `loot` | `items[{path, name, count, type}]` (party sheet inventory; unidentified items show their non-ID name) |
| `actor_actions` | `actor, powers` (a companion's parsed abilities) |
| `action_texts` | `actor, texts` (button details; refreshed about 1.5 s after the character changes) |
| `image` | `key, mime, data` (base64), or `missing: true` |
| `actors` | `actors[]` |
| `tree` | `path, v` (a full actor record) |
| `patch` | `ops[{op: set/add/del, path, v?}]` (only for the device's actors) |
| `ct` | `v {round, entries[{path, name, record, pc, faction, active, init, status, hp?, ac?, effects[], targets[]}]}` (player-safe view) |
| `chat` | `msgs[]`, `history?` |
| `rr` | `op, id, actor, desc, dice` |
| `cmd_status` | `id, state: sent/ok/error, error?` |
| `library` | `types[{type, label, add}], records[{p, t, n, m, lvl?, sub?}]` |
| `library_record` | `path, v`, or `path, missing: true` |
| `handout` | `path, name, rtype, picture`: the GM just shared this with players |
| `handouts` | `list[...]`: the last 20, sent on connect. Shared records can be read with `library_record`, shared pictures fetched with `image` |

If a device disconnects and doesn't come back within 60 seconds, the companion frees its characters.

Every outbox write carries `campaign` (the folder name) and `campaignid`, a random id the extension makes once per campaign and keeps in FGU's `CampaignRegistry`. The id decides whether it's the same campaign; without one (older extension) the name does. If FGU names no campaign either, the companion guesses the name: it picks the campaign folder whose `db.xml` contains the synced characters' names, then the one whose portraits match. When the campaign differs from the one saved in `devices.json` → `campaign`, or can't be named at all, the companion frees every device's characters, because `charsheet.id-00001` is someone else now. Until FGU has answered, a device that connects gets empty `actors` and `characters` lists, since its saved characters may belong to another campaign; both follow right after the sync. It also clears its chat, handouts and library caches.

With *Stay connected* on, the app remembers which characters it plays at each address, by path and name, together with the campaign. When it rejoins and the companion has freed them, it claims them again with `claim`. It skips any character whose name or campaign no longer matches, or that someone else holds.

A device's actors (`welcome.actors`, `actors`) are the ones it took, plus:
- **Shapeshifted forms:** with the Polymorphism extension, a form's CT entry has `polymorphism_originator` = the character. The player CT view marks it `form: true`, with `record` = the character.
- **Linked companions:** companions linked to its characters, remembered by the companion's NPC record and saved per campaign in `devices.json` → `campaign_links`.

The companion sends a new `actors` message whenever this set changes.

**What the companion enforces:**
- A device can only act as, edit, or answer prompts for characters it has claimed.
- Action nodes must be inside the actor's record.
- Targets must be visible in the player CT view: hidden non-friendly tokens are excluded, and only friends show HP and AC.
- Secret chat messages are never forwarded.
