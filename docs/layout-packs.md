# Layout packs

A layout pack is a JSON file that tells the app how to draw a ruleset's character sheet. The companion sends packs to devices when they connect, so adding or changing a pack needs no new app build.

The companion loads packs from three places, and later folders override earlier ones:
1. the built-in `layouts/` folder,
2. a `layouts/` folder next to the companion program,
3. the `layouts` folder in the user config: `%APPDATA%\TableLink\layouts` on Windows, `~/Library/Application Support/TableLink/layouts` on macOS, `~/.config/tablelink/layouts` on Linux.

A pack applies when the FGU ruleset name is listed in its `rulesets`. With no matching pack, the app uses `generic.json`, which is an editable tree of the whole record plus a dice tray.

```json
{
  "id": "5e", "name": "D&D 5E", "version": 1, "rulesets": ["5E"],
  "header": { "name": "name", "subtitle": [...], "stats": [...] },
  "tabs": [ { "id": "actions", "title": "Actions", "icon": "swords", "widgets": [ ... ] } ]
}
```

All paths are relative to the character record, e.g. `hp.wounds` means `charsheet.id-00001.hp.wounds`. Actions are `{ "kind": ..., ... }` objects sent to FGU (see `docs/protocol.md`). Inside actions, `{node}` becomes the full path of the list item or record, and `{key}` becomes the ability key.

## Widgets

| type | purpose | main fields |
|---|---|---|
| `list` | rows from a list node (weapons, skills, inventory, features) | `path, title, sort, compact, row{title, subtitle, value, format, valueEditable, prof, tap, drag, buttons[{label, icon, action, drag}], counter{label, used | left, max, hideIfMaxZero}, filter, carried, description, detail, detailLabel, detailEditable}` |
| _(links)_ | list rows get a 📖 button for the record their `shortcut`/`link` points to (turn off with `row.libraryLink: false`); header `subtitle` fields link to `<path>link` (CoreRPG's `racelink`, `themelink`...) or to the field named by `link` | |
| `powers` | spells and abilities grouped by `group`, one chip per action; with `uses`, tappable pips for limited-use powers | `path, group, name, level, summary, description, actions, actionOrder, actionKind, uses {groupsPath, groupName, casterType, groupUses, max, spent, period}` |
| `abilities` | ability score cards; tap for a check, the save strip for a save | `items[{key,label}], score, bonus, save, saveProf, checkAction, saveAction` |
| `stats` | labelled values; with `action`, tap to roll; items without a stored value are hidden unless `always` | `items[{label, path, format, text, editable, action, always, negative}]` (`negative`: stored as a negative count, shown and edited as positive: SWADE wounds/fatigue) |
| `hp` | HP with Damage / Heal / Temp / Max | `total`, then `wounds` (damage taken) or `current` (points left, Cyberpunk RED); `temp` is optional; `maxEditable: false` hides Max |
| `deathsaves` | 3 + 3 boxes and a Roll button | `success, fail, action` |
| `slots` | spell slot pips | `path, groups[{label, pattern}], from, to, max, used` |
| `field` | a text or formatted-text field | `path, title, multiline, editable` |
| `dice` | free dice tray | |
| `tree` | the whole record as an editable tree | |
| `loot` | party sheet items with Take buttons | `title` |
| `npcpowers` | a creature's traits/actions with a chip per roll FGU found in the text | `lists[{title, path}]` |
| `skillstring` | skills written as text ("Perception +3, Stealth +4"), each rollable | `path` |
| `autoActions` | finds weapons, CoreRPG powers and 3.5E-style spells in any record | `only: weapons/powers/spells` |
| `shapeshift` | Polymorphism extension: pick a form and Transform / Revert (hidden without the extension) | `title` |
| `summon` | 5E summon stats on a companion, with "Fill from" its character | `title` |
| `actionTree` | records grouped in nested lists, one chip per action (PF2 activities: `activityset.*.sections.*.activities.*.actions.*`); entries with no action are hidden unless `showAll` | `path, levels, groupName, partName, name, subtitle, actions, actionKind (default spell), actionOrder, groupOrder, showAll, title` |
| `autoSkills` | finds abilities, saves (`saves.*.total`), initiative and skills (`name` or `label`) | `only: abilities/saves/init/skills` |

List row `buttons` take `ifField`: the button only shows on entries where that field has a value (SWADE powers without damage get no Damage button). They also take `if`, a filter like the list's (`{field, min}`...): 3.5E shows the 2nd/3rd/4th iterative attack and Full attack only on weapons with that many attacks (`attacks`).

An `attack` action takes `order`: which of the weapon's attacks to roll (PF2's multiple attack penalty, 3.5E iterative attacks; FGU's stored totals `attack1..3` / `attackview1..4`), or `"full"` for a 3.5E/PF1 full attack. Chips can show those totals with `#attack1`, `#attack2`...

`list` takes `filter`: `{field, contains}` and/or `{field, min}` (or a list of them), e.g. Traveller weapons are inventory items whose `type` contains "weapon".

A filter can also have `equals` or `not`, with a value or a list of values: `{"field": "gearType", "equals": ["item_melee", "item_ranged"]}`. `""` also matches a missing text. A missing number counts as 0.

### Lists in nested or odd places

- `path` may contain `*` for "any entry": `skillsCol.*.listSkillSpecifics` lists the skills of every category. With `groupName` (a field of what the first `*` matched), each category gets its own card.
- `records: [pattern...]` replaces `path` when the records themselves aren't in one list: `["inventorylist.*", "lArmCyberware.*.linkedWeapon"]`.
- `children` names a sub-list shown under its entry (subskills). An entry with children shows no `value` of its own.

### More row options

- `values: [{label, path}]`: numbers on one line ("ATK 2 · DEF 1"); zeros are left out.
- `pickers: [{label, path, choices | choicesFrom, action?, if?}]`: a field the player picks a value for. `choices` is `[{value, label}]`; `choicesFrom` is `{path, filter}` and offers those records by name (the value is the record's id). With `action`, FGU makes the change and gets the choice as `value`; without it, the field is set.
- A button with `pick: {title, as, choices}` asks first and sends the choice as the action's `as` field (default `value`). A choice with `number` shows that field of the entry (after `numberLabel`, default "DV") and is left out when it's 0. Cyberpunk RED uses it for attacks at a given range.
- A button's `dice` names the dice field shown on it ("Zap damage 1d6").
- `carriedStates` renames and reorders what `carried` cycles through (default `["Not carried", "Carried", "Equipped"]`, for 0, 1, 2); `carriedDefault` is the value when none is stored.

`stats` items also take `max` (a path, shown as `current/max`), `choices` / `choicesFrom` (tap to pick, like a picker), and `ask`: a question for a number that is sent as the action's `value` (how many LUCK points to spend). An item with an `action` and no `path` is a plain button.

`powers` also takes `filter` (like a list's), `groupDefault` (the group for entries without one), and `nested`: a sub-list whose entries have their own actions, shown under their parent (Daggerheart weapon and card features).

`abilities` takes `saveLabel` for the save strip (Daggerheart's "Reaction"); leave out `score` to show only the bonus.

`powers` also takes `cast: {slotsPath, patterns[]}`. Each power then gets a Cast/Use button that spends a slot; the player picks the level when several have slots left.

A pack can list `modifiers: [{key, label, exclusive?}]`. These are FGU desktop modifier keys the player can set for their next roll (5E: ADV/DIS, +2/+5/-2/-5). `exclusive` names a key that's turned off when this one is turned on.

A pack can include an `npc` layout (`header` + `tabs`). It's used for companions, i.e. friendly combat tracker creatures a player controls. The generic pack's `npc` layout is the fallback.

Only buttons for action kinds FGU reports as supported (`status.kinds`) are shown by the auto widgets.

Header `stats` entries take `label, path, format ("signed")` and an optional `action`. An entry with `type: "hp"` takes `total, wounds, temp` (or `total, current`) instead of `path`. An entry with `highest: {path, filter, field}` shows the largest `field` among those records (the stopping power of the armor worn). An entry with `max` (a path) shows `current/max`, e.g. Traveller's `END 3/8`.

The "healed / damaged" popup follows the `hp` entry. Rulesets where damage comes off stats instead of hit points can give a top-level `health` list (`[{label, current, max}]`, also allowed in `npc`): the popup then shows the sum of their changes and each stat's `current/max`, with no mention of HP. Traveller uses END, STR and DEX.

A health stat gives either `current` (the amount left) or `taken` (damage taken; its size is used, so Savage Worlds' negative wounds work). `taken` stats show what's left (`max - taken`), or the count itself with `count: true`. `max` is a path or a number. Savage Worlds: `{"label": "Wounds", "taken": "main.wounds", "max": 3, "count": true}` shows "Wounds 2/3"; Starfinder: stamina (`sp.current`) then `{"label": "HP", "taken": "hp.wounds", "max": "hp.total"}`.

Icons: `swords, target, burst, skills, person, backpack, star, notes, dice, magic, heal, effect, shield`.

To support another ruleset, copy `5e.json`, change `rulesets`, and point the paths at that ruleset's `charsheet` fields. To find the field names, open the campaign's `db.xml`, or use the generic tree view in the app.

## Details: how a number is made

Tapping ⓘ on a skill (or a save, initiative...) opens a details page: the parts FGU stores, added up, then the shared rules record with the same name from the library (a skill's entry). Anything the stored parts don't explain (class skill bonuses, armor penalties, effects FGU works out itself) is shown as **Other**.

A pack can describe the parts in a top-level `details` list. Each entry matches a node path relative to the character (`*` = any one part):

```json
"details": [
  {"match": "skilllist.*", "rules": {"type": "skill"},
   "parts": [{"label": "Ranks", "path": "ranks"}, {"ability": "statname"}, {"label": "Misc", "path": "misc"}],
   "otherHint": "Class skill bonus, armor check penalty, effects..."},
  {"match": "ac.sources.*", "totalPath": "ac.totals.{name}", "rules": false,
   "parts": [{"label": "Base", "value": 10}, {"label": "Armor", "path": "armor"}, {"ability": "ability"}]}
]
```

| Part | Meaning |
|---|---|
| `{"label", "path"}` | a number in the node |
| `{"ability": field}` | the node's field names an ability (`"wisdom"`); its bonus is read from `abilityBonus` (default `abilities.{key}.bonus`) |
| `{"label", "abs"}` | a number elsewhere on the character (e.g. `attackbonus.base`) |
| `{"label", "value"}` | a constant (AC's 10) |
| `times` | multiply by another number on the character (5E: `prof` × `profbonus`) |
| `negate` | subtract instead of add |

Entry options: `total` (field in the node, default `total`) or `totalPath` (`{name}` = the node's last part); `rules`: `{"type": record type}` to look the name up in the library, or `false`; `otherHint`.

Without an entry, skill rows still get ⓘ, using CoreRPG-family field names (`base`, `ranks`, `stat`/`statname`/`ability`, `misc`, `temporary`, `armor`, `dodge`...).

Header stats take `"details": "<node>"` (e.g. `"ac.sources.eac"`): a tap opens it, or hold / right-click when the stat also rolls (initiative).

## Formatted text

FGU's formatted text is drawn with headings, bold/italic/underline, bullet lists, boxed frames and bordered tables (a row with one cell spanning the table is drawn as a shaded title row). Links in a `<linklist>` open the record they point to.

