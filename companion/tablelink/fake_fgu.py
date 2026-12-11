"""A stand-in for FGU + the TableLink extension, for developing and demoing
the companion and the app without Fantasy Grounds.

It loads charsheet/combattracker from a campaign db.xml (or a small built-in
party), reads the command inbox, and writes the same outbox/snapshot files the
real extension writes. Rolls are random; there is no rules engine, so attacks
just roll a d20 plus a guessed bonus.

Chat "/rr" from a device opens a Requested Rolls style prompt for that
character, so the prompt flow can be tried too.
"""

from __future__ import annotations

import asyncio
import json
import logging
import random
import time
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

from .fgu_link import INBOX_FILENAME, OUTBOX_FILENAME, SNAPSHOT_FILENAME, atomic_write, read_json
from .state import Store, is_leaf, split, under

log = logging.getLogger("tablelink")

MAX_EVENTS = 400
LEAF_TYPES = {"number", "string", "formattedtext", "token", "dice", "windowreference", "image"}


def xml_to_tree(el: ET.Element) -> Any:
    t = el.get("type")
    if t in LEAF_TYPES:
        if t == "number":
            try:
                v: Any = float(el.text or 0)
                v = int(v) if v == int(v) else v
            except ValueError:
                v = 0
            return [t, v]
        if t == "formattedtext":
            return [t, "".join(ET.tostring(c, encoding="unicode") for c in el)]
        if t == "windowreference":
            return [t, [el.findtext("class") or "", el.findtext("recordname") or ""]]
        if t == "dice":
            return [t, [d for d in (el.text or "").split(",") if d]]
        if t == "image":
            return [t, ""]
        return [t, el.text or ""]
    return {c.tag: xml_to_tree(c) for c in el if c.tag not in ("public", "holder", "category")}


def load_campaign(db_xml: Path) -> Store:
    store = Store()
    root = ET.parse(db_xml).getroot()
    for name in ("charsheet", "combattracker", "partysheet"):
        el = root.find(name)
        store.put(name, xml_to_tree(el) if el is not None else {})
    return store


# What the demo "GM" has shared: (type, record). Paths with @ come from a
# player-allowed module.
DEMO_LIBRARY: dict[str, tuple[str, dict]] = {
    "item.id-00001": ("item", {"name": ["string", "Bag of Holding"], "type": ["string", "Wondrous Item"],
                               "rarity": ["string", "Uncommon"], "weight": ["number", 15],
                               "description": ["formattedtext", "<p>This bag has an interior space considerably larger than its outside dimensions.</p>"]}),
    "item.id-00002": ("item", {"name": ["string", "Grey cloak"], "isidentified": ["number", 0],
                               "notes": ["formattedtext", "<p>A soft grey cloak.</p>"]}),
    "item.id-00001@Player's Handbook": ("item", {"name": ["string", "Longsword"], "type": ["string", "Weapon"],
                                                 "damage": ["string", "1d8 slashing"], "cost": ["string", "15 gp"]}),
    "spell.id-00001@Player's Handbook": ("spell", {"name": ["string", "Fire Bolt"], "level": ["number", 0],
                                                   "school": ["string", "Evocation"], "castingtime": ["string", "1 action"],
                                                   "range": ["string", "120 feet"],
                                                   "description": ["formattedtext", "<p>You hurl a mote of fire at a creature or object within range.</p>"]}),
    "spell.id-00002@Player's Handbook": ("spell", {"name": ["string", "Hunter's Mark"], "level": ["number", 1],
                                                   "school": ["string", "Divination"],
                                                   "description": ["formattedtext", "<p>You choose a creature you can see within range and mystically mark it as your quarry.</p>"]}),
    "class.id-00001@Player's Handbook": ("class", {"name": ["string", "Ranger"], "hddie": ["string", "d10"],
                                                   "text": ["formattedtext", "<p>Far from the bustle of cities and towns...</p>"]}),
    "feat.id-00001@Player's Handbook": ("feat", {"name": ["string", "Alert"],
                                                 "text": ["formattedtext", "<p>Always on the lookout for danger.</p>"]}),
    "race.id-00001@Player's Handbook": ("race", {"name": ["string", "Human"], "speed": ["string", "30 ft."],
                                                 "text": ["formattedtext", "<p>Humans are the most adaptable of people.</p>"]}),
    "npc.id-00001": ("npc", {"name": ["string", "Mira the Guide"], "type": ["string", "Humanoid"],
                             "text": ["formattedtext", "<p>A cheerful halfling who knows every trail in the valley.</p>"]}),
    "encounter.id-00001": ("story", {"name": ["string", "A Letter from the Mayor"],
                                     "text": ["formattedtext", "<p>Brave adventurers, our village needs your help...</p>"]}),
}
LIBRARY_TYPES = [("item", "Items", True), ("spell", "Spells", True), ("feat", "Feats", False), ("class", "Classes", False),
                 ("race", "Species", False),
                 ("npc", "NPCs", False), ("story", "Story", False)]


def demo_party() -> Store:
    s = Store()
    def char(cid, name, hp, ac, weapons, skills):
        base = f"charsheet.{cid}"
        s.put(base, {
            "name": ["string", name], "level": ["number", 3], "race": ["string", "Human"],
            "racelink": ["windowreference", ["reference_race", "race.id-00001@Player's Handbook"]],
            "featlist": {"id-00001": {"name": ["string", "Alert"],
                                      "shortcut": ["windowreference", ["reference_feat", "feat.id-00001@Player's Handbook"]]}},
            "hp": {"total": ["number", hp], "wounds": ["number", 0], "temporary": ["number", 0]},
            "defenses": {"ac": {"total": ["number", ac]}}, "profbonus": ["number", 2],
            "speed": {"total": ["number", 30]}, "initiative": {"total": ["number", 2]},
            "abilities": {a: {"score": ["number", sc], "bonus": ["number", (sc - 10) // 2],
                              "save": ["number", (sc - 10) // 2]}
                          for a, sc in zip(["strength", "dexterity", "constitution", "intelligence", "wisdom", "charisma"],
                                           [14, 16, 12, 10, 13, 8])},
            "weaponlist": {f"id-{i:05d}": {"name": ["string", w], "type": ["number", 0],
                                            "properties": ["string", ""], "attackbonus": ["number", 0]}
                           for i, w in enumerate(weapons, 1)},
            "skilllist": {f"id-{i:05d}": {"name": ["string", sk], "total": ["number", 3], "prof": ["number", 1],
                                           "stat": ["string", "dexterity"]}
                          for i, sk in enumerate(skills, 1)},
            "inventorylist": {"id-00001": {"name": ["string", "Rope, Hempen"], "count": ["number", 1],
                                           "weight": ["number", 10], "carried": ["number", 1]}},
            "powers": {
                "id-00001": {"name": ["string", "Cure Wounds"], "group": ["string", "Spells"], "level": ["number", 1],
                             "actions": {"id-00001": {"type": ["string", "heal"], "order": ["number", 1]}}},
                # Limited-use abilities (use pips in the app)
                "id-00002": {"name": ["string", "Second Wind"], "group": ["string", "Class Features"],
                             "prepared": ["number", 1], "cast": ["number", 0], "usesperiod": ["string", "enc"],
                             "actions": {"id-00001": {"type": ["string", "heal"], "order": ["number", 1]}}},
                "id-00003": {"name": ["string", "Action Surge"], "group": ["string", "Class Features"],
                             "prepared": ["number", 2], "cast": ["number", 1], "usesperiod": ["string", "enc"]},
                "id-00004": {"name": ["string", "Flurry of Blows"], "group": ["string", "Ki"],
                             "cast": ["number", 1]},
                "id-00005": {"name": ["string", "Patient Defense"], "group": ["string", "Ki"],
                             "cast": ["number", 0]},
            },
            "powergroup": {
                "id-00001": {"name": ["string", "Spells"], "castertype": ["string", "memorization"]},
                "id-00002": {"name": ["string", "Class Features"]},
                "id-00003": {"name": ["string", "Ki"], "uses": ["number", 4], "usesperiod": ["string", "enc"]},
            },
            "powermeta": {"spellslots1": {"max": ["number", 3], "used": ["number", 0]},
                          "spellslots2": {"max": ["number", 1], "used": ["number", 0]}},
            "notes": ["string", ""],
            "polymorphism": {"id-00001": {"DisplayText": ["string", "Wolf (beast)"], "Record": ["string", "npc.wolf"],
                                          "class": ["string", "npc"], "valid": ["number", 1]},
                             "id-00002": {"DisplayText": ["string", "Brown Bear (beast)"], "Record": ["string", "npc.bear"],
                                          "class": ["string", "npc"], "valid": ["number", 1]}},
            "polymorphism_selected": ["string", ""],
        })
    char("id-00001", "Ruven", 25, 14, ["Longbow", "Dagger"], ["Stealth", "Perception", "Survival"])
    char("id-00002", "Brakka", 31, 16, ["Greataxe", "Javelin"], ["Athletics", "Intimidation"])
    ct = {}
    for i, (name, ff, rec, hp, init) in enumerate([
        ("Ruven", "friend", "charsheet.id-00001", 25, 17), ("Brakka", "friend", "charsheet.id-00002", 31, 12),
        ("Goblin", "foe", "", 7, 15), ("Goblin Boss", "foe", "", 21, 9), ("Hidden Ogre", "foe", "", 59, 5),
        ("Wolf", "friend", "", 11, 14)], 1):
        ct[f"id-{i:05d}"] = {
            "name": ["string", name], "friendfoe": ["string", ff], "hptotal": ["number", hp],
            "wounds": ["number", 0], "initresult": ["number", init], "active": ["number", 1 if i == 1 else 0],
            "tokenvis": ["number", 0 if name == "Hidden Ogre" else 1], "ac": ["number", 13],
            "link": ["windowreference", ["charsheet" if rec else "npc", rec]],
        }
    ct["id-00006"].update({
        "abilities": {"dexterity": {"score": ["number", 15], "bonus": ["number", 2]}},
        "skills": ["string", "Perception +3, Stealth +4"], "speed": ["string", "40 ft."],
        "actions": {"id-00001": {"name": ["string", "Bite"],
                                 "desc": ["string", "Melee Weapon Attack: +4 to hit, reach 5 ft. Hit: 7 (2d4 + 2) piercing damage."]}},
        "traits": {"id-00001": {"name": ["string", "Pack Tactics"], "desc": ["string", "Advantage when an ally is near."]}},
    })
    s.put("combattracker", {"list": ct, "round": ["number", 1]})
    s.put("partysheet", {"treasureparcelitemlist": {
        "id-00001": {"name": ["string", "Potion of Healing"], "count": ["number", 3], "isidentified": ["number", 1],
                     "type": ["string", "Potion"]},
        "id-00002": {"name": ["string", "Ring of Protection"], "nonid_name": ["string", "Plain ring"],
                     "count": ["number", 1], "isidentified": ["number", 0]},
    }})
    return s


class FakeFGU:
    KINDS = ["attack", "damage", "power", "cast", "skill", "save", "check", "init", "death", "dice",
             "npcpower", "npcskill", "shapeshift"]

    def __init__(self, data_dir: Path, store: Store, ruleset: str = "5E"):
        self.data_dir = Path(data_dir)
        self.store = store
        self.ruleset = ruleset
        self.campaign = ""          # sent when set (FGU's campaign folder)
        self.campaign_id = ""
        self.session = uuid.uuid4().hex
        self.events: list[str] = []
        self.seq = 0
        self.snap = 0
        self.wakeups = 0
        self.inbox_session: str | None = None
        self.last_cmd = 0
        self.prompts: dict[str, str] = {}
        self._next_prompt = 0
        self._inbox_mtime: int | None = None

    # --- journal

    def emit(self, ev: dict) -> None:
        self.seq += 1
        ev["seq"] = self.seq
        self.events.append(json.dumps(ev))
        del self.events[:-MAX_EVENTS]

    def flush(self) -> None:
        text = ('{"version":1,"session":"%s","wakeups":%d,"lastseq":%d,"commandseq":%d,"ruleset":"%s","campaign":%s,"campaignid":"%s","kinds":%s,"events":[%s]}'
                % (self.session, self.wakeups, self.seq, self.last_cmd, self.ruleset,
                   json.dumps(self.campaign), self.campaign_id, json.dumps(self.KINDS),
                   ",".join(self.events)))
        atomic_write(self.data_dir / OUTBOX_FILENAME, text)

    def snapshot(self, paths: list[str]) -> None:
        self.snap += 1
        items = []
        for p in paths:
            v = self.store.get(p)
            item: dict[str, Any] = {"path": p}
            if v is not None:
                item["v"] = v
            items.append(item)
        atomic_write(self.data_dir / SNAPSHOT_FILENAME,
                     json.dumps({"snap": self.snap, "session": self.session, "items": items}))
        self.emit({"type": "snapshot", "snap": self.snap, "paths": paths})

    def set(self, path: str, vtype: str, value: Any) -> None:
        if self.store.get(path) is None:
            parent = ".".join(split(path)[:-1])
            if parent and self.store.get(parent) is None:
                self.store.put(parent, {})
                self.emit({"type": "add", "path": parent, "v": {}})
            self.store.put(path, [vtype, value])
            self.emit({"type": "add", "path": path, "v": [vtype, value]})
        self.store.put(path, [vtype, value])
        self.emit({"type": "set", "path": path, "v": [vtype, value]})

    def chat(self, sender: str, text: str, dice: list[tuple[str, int]] | None = None, mod: int = 0) -> None:
        msg: dict[str, Any] = {"sender": sender, "text": text, "font": "systemfont", "mode": "", "secret": False, "icon": ""}
        if dice:
            msg["dice"] = [{"type": d, "result": r} for d, r in dice]
            msg["mod"] = mod
            msg["total"] = sum(r for _, r in dice) + mod
        self.emit({"type": "chat", "msg": msg})

    # --- lifecycle

    def start(self) -> None:
        self.emit({"type": "hello", "ruleset": self.ruleset, "version": 1, "campaign": self.campaign,
                   "kinds": ["attack", "damage", "power", "cast", "skill", "save", "check", "init", "death", "dice",
                             "npcpower", "npcskill", "shapeshift"]})
        self.snapshot(["charsheet", "combattracker", "partysheet"])
        self.flush()

    async def run(self) -> None:
        self.start()
        while True:
            await asyncio.sleep(0.05)
            try:
                if self.poll():
                    self.flush()
            except Exception:  # noqa: BLE001 - keep the simulator alive
                log.exception("fake FGU error")

    def poll(self) -> bool:
        path = self.data_dir / INBOX_FILENAME
        try:
            mtime = path.stat().st_mtime_ns
        except OSError:
            return False
        if mtime == self._inbox_mtime:
            return False
        self._inbox_mtime = mtime
        doc = read_json(path)
        if not isinstance(doc, dict):
            return False
        first = False
        if doc.get("session") != self.inbox_session:
            first = self.inbox_session is None
            self.inbox_session = doc.get("session")
            self.last_cmd = 0
        handled = False
        for cmd in doc.get("commands") or []:
            seq = int(cmd.get("seq") or 0)
            if seq > self.last_cmd:
                self.last_cmd = seq
                if first and time.time() - float(cmd.get("time") or 0) > 30:
                    continue   # same rule as the extension: old commands aren't replayed
                self.dispatch(cmd)
                handled = True
        return handled

    # --- commands

    def name_of(self, path: str) -> str:
        return str(self.store.value(path + ".name", path))

    def dispatch(self, cmd: dict) -> None:
        ok, err = True, None
        try:
            ctype = cmd.get("type")
            if ctype == "snapshot":
                self.snapshot([p for p in cmd.get("paths") or ["charsheet", "combattracker"]])
            elif ctype == "set_value":
                path = str(cmd.get("path"))
                if not (path.startswith("charsheet.") or path.startswith("combattracker.list.")):
                    raise ValueError("path not writable: " + path)
                value = cmd.get("value")
                if cmd.get("vtype") == "number":
                    value = float(value or 0)
                    value = int(value) if value == int(value) else value
                self.set(path, str(cmd.get("vtype")), value)
            elif ctype == "perform":
                self.perform(cmd)
            elif ctype == "set_targets":
                self.set_targets(cmd)
            elif ctype == "chat":
                text = str(cmd.get("text") or "")
                if text.strip() == "/rr" and cmd.get("actor"):
                    self.open_prompt(str(cmd["actor"]), "[SKILL] Perception", ["d20"], 3)
                elif text.strip() == "/handout":
                    # Demo: the "GM" shares a story entry with the players.
                    self.emit({"type": "handout", "path": "encounter.id-00001", "name": "A Letter from the Mayor",
                               "rtype": "story", "picture": ""})
                else:
                    sender = self.name_of(cmd["actor"]) if cmd.get("actor") else str(cmd.get("device"))
                    self.chat(sender, text)
            elif ctype == "rr_roll":
                rid = str(cmd.get("rr"))
                prompt = self.prompts.pop(rid, None)
                if not prompt:
                    raise ValueError("that roll is no longer pending")
                actor, slots, desc, mod = prompt
                self.chat(self.name_of(actor), desc + " (requested)",
                          [(d, random.randint(1, int(d[1:]))) for d in slots], mod)
                self.emit({"type": "rr", "op": "close", "id": rid, "actor": actor})
            elif ctype == "rr_list":
                for rid, (actor, slots, desc, mod) in self.prompts.items():
                    self.emit({"type": "rr", "op": "open", "id": rid, "actor": actor, "desc": desc,
                               "dice": "+".join(slots) + (f"+{mod}" if mod else ""), "rolltype": "skill", "slots": slots})
            elif ctype == "rr_fill":
                rid = str(cmd.get("rr"))
                prompt = self.prompts.pop(rid, None)
                if not prompt:
                    raise ValueError("that roll is no longer pending")
                actor, slots, desc, mod = prompt
                values = [int(v) for v in cmd.get("values") or []]
                if len(values) != len(slots):
                    raise ValueError(f"expected {len(slots)} dice results")
                self.chat(self.name_of(actor), desc, list(zip(slots, values)), mod)
                self.emit({"type": "rr", "op": "close", "id": rid, "actor": actor})
            elif ctype == "take_item":
                self.take_item(cmd)
            elif ctype == "actor_actions":
                self.actor_actions(str(cmd.get("actor")))
            elif ctype == "action_texts":
                self.action_texts(str(cmd.get("actor")))
            elif ctype == "shape_info":
                self.emit({"type": "shape_info", "actor": cmd.get("actor"), "filters": ["Wild Shape"]})
            elif ctype == "library_index":
                self.library_index()
            elif ctype == "library_record":
                self.library_record(str(cmd.get("path") or ""))
            elif ctype == "library_add":
                self.library_add(cmd)
            elif ctype == "ping":
                pass
            else:
                raise ValueError(f"unknown command: {ctype}")
        except Exception as exc:  # noqa: BLE001
            ok, err = False, str(exc)
        ack: dict[str, Any] = {"type": "ack", "id": cmd.get("id"), "cmd": cmd.get("type"), "ok": ok}
        if err:
            ack["error"] = err
        self.emit(ack)

    def open_prompt(self, actor: str, desc: str, slots: list[str], mod: int = 0, manual: bool = False) -> None:
        self._next_prompt += 1
        rid = f"rr-{self._next_prompt}"
        self.prompts[rid] = (actor, slots, desc, mod)
        self.emit({"type": "rr", "op": "open", "id": rid, "actor": actor, "desc": desc,
                   "dice": "+".join(slots) + (f"+{mod}" if mod else ""), "rolltype": "skill",
                   "slots": slots, "manual": manual or None})

    def take_item(self, cmd: dict) -> None:
        source = str(cmd.get("source"))
        item = self.store.get(source)
        if not source.startswith("partysheet.treasureparcelitemlist.") or not isinstance(item, dict):
            raise ValueError("that item is no longer on the party sheet")
        have = int(self.store.value(source + ".count", 1) or 1)
        n = max(1, min(int(cmd.get("count") or 1), have))
        actor = str(cmd.get("actor"))
        new = f"{actor}.inventorylist.id-{random.randint(10000, 99999)}"
        self.set(new + ".name", "string", self.store.value(source + ".name", "Item"))
        self.set(new + ".count", "number", n)
        if n >= have:
            self.store.delete(source)
            self.emit({"type": "del", "path": source})
        else:
            self.set(source + ".count", "number", have - n)
        self.chat("", f"[Party] -> [{self.name_of(actor)}] : {self.store.value(new + '.name')}" + (f" ({n}x)" if n > 1 else ""))

    # --- library (see tablelink_library.lua)

    library: dict[str, tuple[str, dict]] = DEMO_LIBRARY

    def library_index(self) -> None:
        self._lib = getattr(self, "_lib", 0) + 1
        records = []
        for path, (rtype, rec) in self.library.items():
            unid = rec.get("isidentified") == ["number", 0]
            e = {"p": path, "t": rtype, "n": rec["name"][1], "m": path.split("@", 1)[1] if "@" in path else ""}
            if rtype == "spell":
                e["lvl"] = rec.get("level", ["number", 0])[1]
            elif rtype == "item" and not unid:
                e["sub"] = rec.get("type", ["string", ""])[1]
            records.append(e)
        types = [{"type": t, "label": label, "add": add} for t, label, add in LIBRARY_TYPES
                 if any(r["t"] == t for r in records)]
        atomic_write(self.data_dir / "TableLink_library.json",
                     json.dumps({"lib": self._lib, "session": self.session, "types": types, "records": records}))
        self.emit({"type": "library", "lib": self._lib, "count": len(records)})

    def library_record(self, path: str) -> None:
        if path not in self.library:
            raise ValueError("record not available")
        self._rec = getattr(self, "_rec", 0) + 1
        recent = getattr(self, "_recent", [])
        recent.append({"rec": self._rec, "path": path, "rtype": self.library[path][0], "v": self.library[path][1]})
        self._recent = recent[-12:]
        atomic_write(self.data_dir / "TableLink_library_records.json",
                     json.dumps({"session": self.session, "records": self._recent}))
        self.emit({"type": "library_record", "rec": self._rec, "path": path})

    def library_add(self, cmd: dict) -> None:
        source = str(cmd.get("source"))
        actor = str(cmd.get("actor"))
        if source not in self.library or self.library[source][0] not in ("item", "spell"):
            raise ValueError("only shared items and spells can be added")
        rtype, rec = self.library[source]
        key = f"id-{random.randint(10000, 99999)}"
        if rtype == "item":
            base = f"{actor}.inventorylist.{key}"
            self.set(base + ".name", "string", rec["name"][1])
            self.set(base + ".count", "number", 1)
        else:
            base = f"{actor}.powers.{key}"
            self.set(base + ".name", "string", rec["name"][1])
            self.set(base + ".level", "number", rec.get("level", ["number", 0])[1])
            self.set(base + ".group", "string", str(cmd.get("group") or "Spells"))

    def shapeshift(self, actor: str, cmd: dict) -> None:
        """Like the Polymorphism extension: the character's CT entry is swapped
        for a form entry pointing back at the character, and swapped back."""
        ct = self.store.children("combattracker.list")
        mine = next((k for k, e in ct.items() if is_leaf(e.get("link")) and e["link"][1][1] == actor), None)
        form = next((k for k, e in ct.items() if self.store.value(f"combattracker.list.{k}.polymorphism_originator") == actor), None)
        if cmd.get("op") == "on":
            name = str(cmd.get("form") or self.store.value(actor + ".polymorphism_selected", "") or "")
            if not name:
                raise ValueError("pick a form first")
            if mine is None:
                raise ValueError("add the character to the combat tracker first")
            self.set(actor + ".polymorphism_selected", "string", name)
            base = f"combattracker.list.{mine}"
            init = self.store.value(base + ".initresult", 10)
            self.store.delete(base)
            self.emit({"type": "del", "path": base})
            new = "combattracker.list.id-00099"
            self.store.put(new, {"name": ["string", name.split(" (")[0]], "friendfoe": ["string", "friend"],
                                 "hptotal": ["number", 11], "wounds": ["number", 0], "initresult": ["number", init],
                                 "polymorphism_originator": ["string", actor],
                                 "link": ["windowreference", ["npc", "npc.wolf"]],
                                 "actions": {"id-00001": {"name": ["string", "Bite"],
                                             "desc": ["string", "Melee Weapon Attack: +4 to hit. Hit: 7 (2d4 + 2) piercing damage."]}}})
            self.emit({"type": "add", "path": new, "v": self.store.get(new)})
            self.set(actor + ".polymorphism.active", "number", 1)
            self.chat("", f"{self.name_of(actor)} shapeshifts into {name}.")
        else:
            if form is None:
                raise ValueError("not shapeshifted")
            path = f"combattracker.list.{form}"
            self.store.delete(path)
            self.emit({"type": "del", "path": path})
            back = "combattracker.list.id-00001"
            self.store.put(back, {"name": ["string", self.name_of(actor)], "friendfoe": ["string", "friend"],
                                  "hptotal": ["number", 25], "wounds": ["number", 0], "initresult": ["number", 17],
                                  "link": ["windowreference", ["charsheet", actor]]})
            self.emit({"type": "add", "path": back, "v": self.store.get(back)})
            self.set(actor + ".polymorphism.active", "number", 0)
            self.chat("", f"{self.name_of(actor)} returns to their own form.")

    def action_texts(self, actor: str) -> None:
        texts = {}
        for wkey in self.store.children(f"{actor}.weaponlist"):
            texts[f"{actor}.weaponlist.{wkey}#attack"] = "+5"
            texts[f"{actor}.weaponlist.{wkey}#damage"] = "1d8+3 slashing"
        for pkey in self.store.children(f"{actor}.powers"):
            for akey, a in self.store.children(f"{actor}.powers.{pkey}.actions").items():
                t = self.store.value(f"{actor}.powers.{pkey}.actions.{akey}.type", "")
                texts[f"{actor}.powers.{pkey}.actions.{akey}"] = {"heal": "1d8+3", "damage": "2d6 fire"}.get(t, "")
        self.emit({"type": "action_texts", "actor": actor, "texts": {k: v for k, v in texts.items() if v}})

    def actor_actions(self, actor: str) -> None:
        powers = {}
        for lst in ("traits", "actions", "bonusactions", "reactions"):
            for key in self.store.children(f"{actor}.{lst}"):
                desc = str(self.store.value(f"{actor}.{lst}.{key}.desc", ""))
                found = []
                hit = desc.find("to hit")
                if hit >= 0:
                    start = desc.rfind(" ", 0, hit - 1) + 1
                    found.append({"type": "attack", "label": desc[start:hit + 6]})
                dmg = desc.find("damage")
                if dmg >= 0:
                    start = desc.find(":", hit if hit >= 0 else 0)
                    start = start + 2 if start >= 0 else 0
                    found.append({"type": "damage", "label": desc[start:dmg + 6]})
                if found:
                    powers[f"{actor}.{lst}.{key}"] = found
        self.emit({"type": "actor_actions", "actor": actor, "powers": powers})

    def set_targets(self, cmd: dict) -> None:
        actor = str(cmd.get("actor"))
        for key, entry in self.store.children("combattracker.list").items():
            link = entry.get("link") if isinstance(entry, dict) else None
            if is_leaf(link) and link[1][1:] and link[1][1] == actor:
                base = f"combattracker.list.{key}.targets"
                self.store.put(base, {})
                self.emit({"type": "del", "path": base})
                for i, t in enumerate(cmd.get("targets") or [], 1):
                    self.set(f"{base}.id-{i:05d}.noderef", "string", t)

    def perform(self, cmd: dict) -> None:
        actor = str(cmd.get("actor"))
        name = self.name_of(actor)
        kind = cmd.get("kind")
        node = str(cmd.get("node") or "")
        device = str(cmd.get("device") or "device")
        targets = [self.name_of(t) for t in cmd.get("targets") or []]
        label = self.name_of(node) if node else str(cmd.get("stat") or kind)
        tag = f"[via {device}]"
        if cmd.get("keys"):
            tag = " ".join(f"[{k}]" for k in cmd["keys"]) + " " + tag
        if cmd.get("manual"):
            dice = ["d8"] if kind == "damage" else ["d20"]
            self.open_prompt(actor, f"[{str(kind).upper()}] {label} {tag}", dice, 3, manual=True)
            return
        if kind == "cast":
            level = int(cmd.get("level") or self.store.value(node + ".level", 1) or 1)
            used = int(self.store.value(f"{actor}.powermeta.spellslots{level}.used", 0) or 0)
            have = int(self.store.value(f"{actor}.powermeta.spellslots{level}.max", 0) or 0)
            if used >= have:
                raise ValueError(f"no level {level} spell slots left")
            self.set(f"{actor}.powermeta.spellslots{level}.used", "number", used + 1)
            self.chat(name, f"[CAST] {label} (level {level}) {tag}")
            return
        if kind == "shapeshift":
            self.shapeshift(actor, cmd)
            return
        if kind == "npcskill":
            self.chat(name, f"[SKILL] {cmd.get('skill')} {tag}", [("d20", random.randint(1, 20))], int(cmd.get("bonus") or 0))
            return
        if kind == "damage":
            r = random.randint(1, 8)
            self.chat(name, f"[DAMAGE] {label} {tag}" + "".join(f"\n[at {t}]" for t in targets), [("d8", r)], 3)
            return
        if kind == "dice":
            n = random.randint(1, 6)
            self.chat(name, f"{cmd.get('desc') or cmd.get('expr')} {tag}", [("d6", n)], 0)
            return
        bonus = int(self.store.value(node + ".total", 0) or 0) if node else 0
        prefix = {"attack": "[ATTACK]", "skill": "[SKILL]", "save": "[SAVE]", "check": "[CHECK]",
                  "init": "[INIT]", "power": "[POWER]", "death": "[DEATH]"}.get(kind, "[ROLL]")
        for t in targets or [None]:
            r = random.randint(1, 20)
            text = f"{prefix} {label} {tag}" + (f"\n[at {t}]" if t else "")
            self.chat(name, text, [("d20", r)], bonus or 5)
