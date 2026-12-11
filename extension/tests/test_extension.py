"""Tests for the TableLink FGU extension, run outside FGU with a Lua runtime (lupa).

FGU APIs are stubbed in fgu_stubs.lua, including a small in-memory database.
Run:  companion/.venv/Scripts/python -m pytest extension/tests
"""

import json
import re
import time
import unittest
from pathlib import Path

from lupa import LuaRuntime

HERE = Path(__file__).parent
SCRIPTS = HERE.parent / "TableLink" / "scripts"
STUBS = HERE / "fgu_stubs.lua"
# Global script name -> file, in extension.xml order.
GLOBAL_SCRIPTS = [
    ("TableLinkExport", "tablelink_export.lua"),
    ("TableLinkActions", "tablelink_actions.lua"),
    ("TableLinkCyberpunk", "tablelink_cyberpunk.lua"),
    ("TableLinkRR", "tablelink_rr.lua"),
    ("TableLinkLibrary", "tablelink_library.lua"),
    ("TableLinkWake", "tablelink_wake.lua"),
    ("TableLink", "manager_tablelink.lua"),
]
OUTBOX = "C:/FG/TableLink_outbox.json"
# Not available to scripts in FGU (found the hard way: setmetatable).
MISSING_IN_FGU = ["setmetatable", "getmetatable", "rawget", "rawset", "rawequal", "load", "loadstring",
                  "loadfile", "dofile", "require", "collectgarbage", "io", "debug"]
SNAPSHOT = "C:/FG/TableLink_snapshot.json"


class Harness:
    def __init__(self, initial_commands=None):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        make_env = self.lua.execute(STUBS.read_text(encoding="utf-8"))
        self.E = make_env(self._encode_json, self._decode_json)
        self.T = self.E.T
        self.commands = list(initial_commands or [])
        self.cmd_seq = len(self.commands)
        lua_globals = self.lua.globals()
        envs = []
        # Each FGU global script runs in its own environment; its globals are
        # reachable from other scripts as ScriptName.fn.
        # Like FGU's sandbox, scripts don't get these Lua basics.
        hide = self.lua.eval("function(E, names) for _, n in ipairs(names) do E[n] = false end end")
        hide(self.E, self.lua.table_from(MISSING_IN_FGU))
        for name, file in GLOBAL_SCRIPTS:
            env = self.lua.eval("""function(E) return setmetatable({}, { __index = function(_, k)
                local v = E[k]; if v == false then return nil end; return v end }) end""")(self.E)
            self.E[name] = env
            chunk = lua_globals.load(
                (SCRIPTS / file).read_text(encoding="latin-1"), "@" + file, "t", env)
            chunk()
            envs.append(env)
        self.seed_db()
        self.publish()
        for env in envs:
            if env.onInit:
                env.onInit()
        for env in envs:
            if env.onTabletopInit:
                env.onTabletopInit()

    # --- conversions

    def _py(self, v):
        if self.lua.eval("type")(v) == "table":
            keys = list(v.keys())
            if not keys:
                return []
            if all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
                return [self._py(v[i]) for i in range(1, len(keys) + 1)]
            return {str(k): self._py(v[k]) for k in keys}
        return v

    def _encode_json(self, t):
        return json.dumps(self._py(t))

    def _to_lua(self, v):
        if isinstance(v, dict):
            return self.lua.table_from({k: self._to_lua(x) for k, x in v.items()})
        if isinstance(v, list):
            return self.lua.table_from([self._to_lua(x) for x in v])
        return v

    def _decode_json(self, s):
        return self._to_lua(json.loads(s))

    # --- fixtures

    def set(self, path, vtype, value):
        self.E.DB.setValue(path, vtype, value)

    def seed_db(self):
        s = self.set
        s("charsheet.id-00001.name", "string", "Ruven")
        s("charsheet.id-00001.hp.total", "number", 25)
        s("charsheet.id-00001.hp.wounds", "number", 0)
        s("charsheet.id-00001.weaponlist.id-00001.name", "string", "Longbow")
        s("charsheet.id-00001.weaponlist.id-00001.type", "number", 1)
        s("charsheet.id-00001.weaponlist.id-00001.ammo", "number", 0)
        s("charsheet.id-00001.skilllist.id-00001.name", "string", "Stealth")
        s("charsheet.id-00002.name", "string", "Other")
        s("combattracker.list.id-00001.name", "string", "Ruven")
        s("combattracker.list.id-00001.link", "windowreference",
          self.lua.table_from(["charsheet", "charsheet.id-00001"]))
        s("combattracker.list.id-00002.name", "string", "Goblin")
        s("combattracker.list.id-00003.name", "string", "Goblin 2")
        s("charsheet.id-00001.powers.id-00001.name", "string", "Guiding Bolt")
        s("charsheet.id-00001.powers.id-00001.level", "number", 1)
        s("combattracker.list.id-00004.name", "string", "Wolf")
        s("combattracker.list.id-00004.friendfoe", "string", "friend")
        s("combattracker.list.id-00004.actions.id-00001.name", "string", "Bite")
        s("combattracker.list.id-00004.actions.id-00001.desc", "string", "Melee Attack: +5 to hit, reach 5 ft.")
        s("partysheet.treasureparcelitemlist.id-00001.name", "string", "Potion of Healing")
        s("partysheet.treasureparcelitemlist.id-00001.count", "number", 3)

    companion = re.search(r'__version__ = "([\d.]+)"', (HERE.parent.parent / "companion" / "tablelink" / "__init__.py")
                          .read_text(encoding="utf-8")).group(1)   # an up-to-date companion
    session = "c1"

    def publish(self):
        self.T.inbox = json.dumps({
            "version": 1, "session": self.session, "updated": time.time(), "running": True,
            "companion": self.companion,
            "lastseq": self.cmd_seq, "commands": self.commands,
        })

    def command(self, ctype, **fields):
        self.cmd_seq += 1
        cmd = {"seq": self.cmd_seq, "id": f"c{self.cmd_seq}", "type": ctype, **fields}
        self.commands.append(cmd)
        self.publish()
        self.E.TableLink.onWakeup()
        return cmd["id"]

    # --- reading output

    def outbox(self):
        return json.loads(self.T.files[OUTBOX])

    def events(self, etype=None):
        return [e for e in self.outbox()["events"] if etype is None or e["type"] == etype]

    def ack(self, cid):
        return next(e for e in self.events("ack") if e["id"] == cid)

    def snapshot(self):
        return json.loads(self.T.files[SNAPSHOT])


class CompanionVersionTests(unittest.TestCase):
    def system(self, h):
        return h._py(h.T.system)

    def test_up_to_date_companion_says_nothing(self):
        h = Harness()
        self.assertFalse([m for m in self.system(h) if "Companion" in m])

    def test_old_companion_reminder_once_per_run(self):
        h = Harness()
        h.companion = "0.1.0"
        h.session = "c2"
        h.publish()
        h.E.TableLink.onWakeup()
        h.E.TableLink.onWakeup()
        warnings = [m for m in self.system(h) if "Companion" in m]
        self.assertEqual(len(warnings), 1)
        self.assertIn("version 0.1.0", warnings[0])
        self.assertTrue(h.E.TableLink.isOlderVersion("0.1.9", "0.2.0"))
        self.assertFalse(h.E.TableLink.isOlderVersion("0.10.0", "0.2.0"))


class ExportTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness()

    def test_startup_hello_and_snapshot(self):
        out = self.h.outbox()
        self.assertEqual(out["ruleset"], "5E")
        self.assertIn("attack", out["kinds"])          # in every outbox write, not only in "hello"
        self.assertEqual((out["campaign"], out["campaignid"]), ("", ""))   # an FGU that tells neither
        types = [e["type"] for e in out["events"]]
        self.assertEqual(types[:2], ["hello", "snapshot"])
        snap = self.h.snapshot()
        items = {i["path"]: i.get("v") for i in snap["items"]}
        char = items["charsheet"]["id-00001"]
        self.assertEqual(char["name"], ["string", "Ruven"])
        self.assertEqual(char["hp"]["total"], ["number", 25])
        link = items["combattracker"]["list"]["id-00001"]["link"]
        self.assertEqual(link, ["windowreference", ["charsheet", "charsheet.id-00001"]])

    def test_leaf_change_journals_one_set_event(self):
        before = len(self.h.events())
        self.h.set("charsheet.id-00001.hp.wounds", "number", 7)
        new = self.h.events()[before:]
        self.assertEqual(new, [{"type": "set", "path": "charsheet.id-00001.hp.wounds",
                                "v": ["number", 7], "seq": new[0]["seq"]}])

    def test_add_and_delete(self):
        before = len(self.h.events())
        self.h.set("charsheet.id-00001.inventorylist.id-00009.name", "string", "Rope")
        new = self.h.events()[before:]
        self.assertEqual([e["type"] for e in new], ["add", "add", "add", "set"])
        self.assertEqual(new[0]["path"], "charsheet.id-00001.inventorylist")
        self.h.E.DB.deleteNode("charsheet.id-00001.inventorylist.id-00009")
        self.assertEqual(self.h.events()[-1]["type"], "del")
        self.assertEqual(self.h.events()[-1]["path"], "charsheet.id-00001.inventorylist.id-00009")

    def test_chat_mirror(self):
        self.h.E.Comm.deliverChatMessage(self.h._to_lua({
            "sender": "Ruven", "text": "hello", "dice": [{"type": "d20", "result": 14}],
            "diemodifier": 3}))
        msg = self.h.events("chat")[-1]["msg"]
        self.assertEqual(msg["total"], 17)
        self.assertEqual(msg["dice"], [{"type": "d20", "result": 14}])

    def test_campaign_name_and_id_go_in_every_write(self):
        E = self.h.E
        E.Session.CampaignName = 'Dock "9" \\ Heist'
        E.CampaignRegistry = self.h.lua.table()
        self.h.command("ping")
        out = self.h.outbox()
        self.assertEqual(out["campaign"], 'Dock "9" \\ Heist')
        self.assertRegex(out["campaignid"], r"^[0-9a-f-]{10,}$")
        self.assertEqual(E.CampaignRegistry.tablelinkid, out["campaignid"])   # kept by FGU
        self.h.command("ping")
        self.assertEqual(self.h.outbox()["campaignid"], out["campaignid"])

    def test_chat_dice_restored_when_fgu_strips_them(self):
        """FGU's receive callback gets no dice (just hasdice); dice come from the built action message."""
        h = self.h
        h.T.stripDice = True
        roll = h._to_lua({"sType": "skill", "sDesc": "[SKILL] Insight", "aDice": [{"type": "d20", "result": 15}], "nMod": 3})
        rActor = h.E.ActorManager.resolveActor("charsheet.id-00001")
        built = h.E.ActionsManager.createActionMessage(rActor, roll)
        built.dice = roll.aDice
        built.diemodifier = 3
        built.text = built.text + " [SUCCESS]"   # result handler appends before delivering
        h.E.TableLinkExport.rememberMessageDice(h._to_lua({"sender": "Ruven", "text": "[SKILL] Insight",
                                                          "dice": [{"type": "d20", "result": 15}], "diemodifier": 3}))
        h.E.Comm.deliverChatMessage(h._to_lua({"sender": "Ruven", "text": "[SKILL] Insight [SUCCESS]",
                                               "dice": [{"type": "d20", "result": 15}], "diemodifier": 3}))
        msg = h.events("chat")[-1]["msg"]
        self.assertEqual((msg.get("total"), msg.get("mod")), (18, 3))
        self.assertNotIn("fields", msg)

    def test_chat_dice_kept_for_rulesets_with_their_own_cards(self):
        """Savage Worlds builds its cards itself (no createActionMessage) and edits them
        before delivery: the dice are remembered as the card is delivered."""
        h = self.h
        h.T.stripDice = True
        h.E.Comm.deliverChatMessage(h._to_lua({
            "text": "Agility [via Tablet] (1)", "dice": [{"type": "d8", "result": 8}, {"type": "d8", "result": 3}],
            "diemodifier": 1}))
        msg = h.events("chat")[-1]["msg"]
        self.assertEqual((msg.get("total"), len(msg.get("dice", []))), (12, 2))
        self.assertEqual(msg["text"], "Agility (1) [via Tablet]")   # the tag back at the end
        self.assertNotIn("fields", msg)

    def test_chat_dice_found_when_the_ruleset_edits_the_text(self):
        """5E's damage/heal handler strips " [MOD:...]" after creating the message."""
        h = self.h
        h.T.stripDice = True
        h.E.TableLinkExport.rememberMessageDice(h._to_lua({
            "sender": "Thalia", "text": "[HEAL] Cure Wounds [MOD: 3] [via PaulsPhone]",
            "dice": [{"type": "d8", "result": 6}], "diemodifier": 3}))
        h.E.Comm.deliverChatMessage(h._to_lua({
            "sender": "Thalia", "text": "[HEAL] Cure Wounds [via PaulsPhone]",
            "dice": [{"type": "d8", "result": 6}], "diemodifier": 3}))
        msg = h.events("chat")[-1]["msg"]
        self.assertEqual((msg.get("total"), msg.get("dice")), (9, [{"type": "d8", "result": 6}]))

    def test_chat_dice_fallback_same_roll_type_and_device(self):
        h = self.h
        h.T.stripDice = True
        h.E.TableLinkExport.rememberMessageDice(h._to_lua({
            "sender": "Thalia", "text": "[DAMAGE] Mace [TYPE: bludgeoning (1d6+2=6)] [via PaulsPhone]",
            "dice": [{"type": "d6", "result": 4}], "diemodifier": 2}))
        h.E.Comm.deliverChatMessage(h._to_lua({
            "sender": "Thalia", "text": "[DAMAGE] Mace [TYPE: bludgeoning (1d6+2=6)] [RESISTED] [via PaulsPhone]",
            "dice": [{"type": "d6", "result": 4}], "diemodifier": 2}))
        self.assertEqual(h.events("chat")[-1]["msg"].get("total"), 6)

    def test_chat_dice_in_other_shapes(self):
        # keyed (non-list) dice table, coloured die names, "value" instead of "result"
        self.h.E.Comm.deliverChatMessage(self.h._to_lua({
            "sender": "Ruven", "text": "[SKILL] Insight",
            "dice": {"a": {"type": "gd20", "value": 12}, "b": {"type": "d20", "result": 4, "dropped": True}},
            "diemodifier": 2}))
        msg = self.h.events("chat")[-1]["msg"]
        self.assertEqual(msg["total"], 14)
        self.assertEqual([d["type"] for d in msg["dice"]], ["d20", "d20"])

    def test_chat_copies_delivered_twice_are_mirrored_once(self):
        """Savage Worlds hands each message to receive callbacks twice; devices get it once."""
        h = self.h
        h.T.time = 1000
        def receive(text, result):
            h.lua.eval("""function(T, text, result)
                local m = { sender = "Test", text = text, dice = { { type = "d8", result = result } } }
                for _, fn in ipairs(T.receive) do fn(m) end
            end""")(h.T, text, result)
        before = len(h.events("chat"))
        receive("Agility", 5)
        receive("Agility", 5)          # the copy
        receive("Agility", 3)          # another card of the roll: different dice
        self.assertEqual(len(h.events("chat")) - before, 2)
        h.T.time = 1010
        receive("Agility", 3)          # the same again later: a new message
        self.assertEqual(len(h.events("chat")) - before, 3)

    def test_chat_without_readable_dice_reports_fields(self):
        self.h.E.Comm.deliverChatMessage(self.h._to_lua({"sender": "Ruven", "text": "x", "dice": "weird", "diemodifier": 1}))
        msg = self.h.events("chat")[-1]["msg"]
        self.assertIn("dice:string", msg["fields"])

    def test_requested_snapshot(self):
        cid = self.h.command("snapshot", paths=["charsheet.id-00002", "charsheet.id-00099", "../evil"])
        self.assertTrue(self.h.ack(cid)["ok"])
        items = self.h.snapshot()["items"]
        self.assertEqual([i["path"] for i in items], ["charsheet.id-00002", "charsheet.id-00099"])
        self.assertNotIn("v", items[1])


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness()

    def test_startup_runs_fresh_commands_but_skips_old_ones(self):
        now = time.time()
        h = Harness([
            {"seq": 1, "id": "old", "type": "ping", "time": now - 300},
            {"seq": 2, "id": "new", "type": "ping", "time": now - 2},
            {"seq": 3, "id": "untimed", "type": "ping"},
        ])
        acked = [e["id"] for e in h.events("ack")]
        self.assertEqual(acked, ["new"])

    def test_unknown_command_nacks(self):
        cid = self.h.command("explode")
        self.assertFalse(self.h.ack(cid)["ok"])

    def test_set_value_whitelist(self):
        ok = self.h.command("set_value", path="charsheet.id-00001.hp.wounds", vtype="number", value=4)
        self.assertTrue(self.h.ack(ok)["ok"])
        self.assertEqual(self.h.E.DB.getValue("charsheet.id-00001.hp.wounds"), 4)
        bad = self.h.command("set_value", path="options.REVL", vtype="string", value="on")
        self.assertFalse(self.h.ack(bad)["ok"])
        mismatch = self.h.command("set_value", path="charsheet.id-00001.name", vtype="number", value=1)
        self.assertFalse(self.h.ack(mismatch)["ok"])
        badtype = self.h.command("set_value", path="charsheet.id-00001.link", vtype="windowreference", value="x")
        self.assertFalse(self.h.ack(badtype)["ok"])

    def test_attack_with_dropped_targets_and_device_tag(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack",
                             node="charsheet.id-00001.weaponlist.id-00001", device="Tablet 1",
                             targets=["combattracker.list.id-00002", "combattracker.list.id-00003"])
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        rolls = list(self.h.T.rolls.values())
        self.assertEqual(len(rolls), 2)  # attack targets "each": one roll per target
        self.assertEqual(rolls[0].vTargets[1].sName, "Goblin")
        self.assertEqual(rolls[1].vTargets[1].sName, "Goblin 2")
        self.assertNotIn("[via", rolls[0].rRoll.sDesc)          # roll data untouched
        self.assertIn("[via Tablet 1]", list(self.h.T.messages.values())[0].text)
        self.assertEqual(rolls[0].rSource.sName, "Ruven")
        # ranged weapon used ammo
        self.assertEqual(self.h.E.DB.getValue("charsheet.id-00001.weaponlist.id-00001.ammo"), 1)

    def test_device_rolls_visible_when_gm_rolls_hidden(self):
        self.h.T.hideGMRolls = True
        self.h.command("perform", actor="charsheet.id-00001", kind="save", stat="dexterity", device="T")
        self.assertFalse(list(self.h.T.messages.values())[-1].secret)

    def test_skill_ignores_targets(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="skill",
                             node="charsheet.id-00001.skilllist.id-00001", device="T",
                             targets=["combattracker.list.id-00002"])
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertIsNone(list(self.h.T.targeting.values())[-1].vPreTargeted)

    def test_cannot_use_other_characters_records(self):
        cid = self.h.command("perform", actor="charsheet.id-00002", kind="attack",
                             node="charsheet.id-00001.weaponlist.id-00001", device="T")
        self.assertFalse(self.h.ack(cid)["ok"])

    def test_unsupported_kind(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="init", device="T")
        ack = self.h.ack(cid)
        self.assertFalse(ack["ok"])
        self.assertIn("not supported", ack["error"])

    def test_dice_expression(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="dice", expr="2d6+3",
                             desc="Fireball?", device="T")
        self.assertTrue(self.h.ack(cid)["ok"])
        roll = list(self.h.T.rolls.values())[-1].rRoll
        self.assertEqual(roll.nMod, 3)
        self.assertEqual(len(list(roll.aDice.values())), 2)

    def test_set_targets(self):
        cid = self.h.command("set_targets", actor="charsheet.id-00001",
                             targets=["combattracker.list.id-00003"])
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertEqual(list(self.h.T.ctTargets["combattracker.list.id-00001"].values()),
                         ["combattracker.list.id-00003"])

    def test_chat_as_character(self):
        self.h.command("chat", actor="charsheet.id-00001", text="I hide!", device="T")
        msg = list(self.h.T.chat.values())[-1]
        self.assertEqual(msg.sender, "Ruven")
        self.assertEqual(msg.text, "I hide!")


class NewFeatureTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness()

    def rolls(self):
        return list(self.h.T.rolls.values())

    def test_cast_with_chosen_slot_and_dropped_target(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="cast", level=3,
                             node="charsheet.id-00001.powers.id-00001", device="Tab",
                             targets=["combattracker.list.id-00002"])
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        cast = self.h.T.cast
        self.assertEqual((cast.level, cast.bSlotSelected, cast.nTargets), (3, True, 1))
        # the queued damage roll arrives later, outside the command, and is still tagged
        self.h.T.queue()
        last = self.rolls()[-1].rRoll
        self.assertIn("[DAMAGE]", last.sDesc)
        self.assertEqual(last.sTableLink, "Tab")
        self.assertIn("[via Tab]", list(self.h.T.messages.values())[-1].text)

    def swade_style(self, secret=False):
        """A ruleset (like SWADE) whose result handler builds its own chat card,
        sent as "[GM] <name>" when the host rolls for a PC, plus a follow-up line."""
        lua = self.h.lua.eval("""function(T, Comm, secret) T.resultHandler = function(rSource, _, rRoll)
            Comm.deliverChatMessage({ sender = "[GM] " .. rSource.sName, text = rRoll.sDesc,
                dice = { { type = "d6", result = 4 } }, secret = secret });
            Comm.deliverChatMessage({ sender = "", text = "[Goblin] Toughness: 5 -> Shaken!", secret = true });
        end end""")
        lua(self.h.T, self.h.E.Comm, secret)

    def test_own_chat_card_ruleset_is_tagged_and_sent_as_character(self):
        self.swade_style(secret=True)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="dice", expr="1d6",
                             desc="Fighting", device="Tab")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        card, followup = list(self.h.T.chat.values())[-2:]
        self.assertEqual(card.sender, "Ruven")
        self.assertIn("[via Tab]", card.text)
        self.assertFalse(card.secret)
        # follow-up lines keep their sender and visibility
        self.assertEqual((followup.sender, followup.secret), ("", True))
        self.assertNotIn("[via", followup.text)

    def test_own_chat_card_from_host_roll_is_untouched(self):
        self.swade_style()
        r = self.h.lua.eval('function(AM) AM.roll({ sName = "Ruven" }, nil, { sType = "dice", sDesc = "Fighting" }) end')
        r(self.h.E.ActionsManager)
        card = list(self.h.T.chat.values())[-2]
        self.assertEqual(card.sender, "[GM] Ruven")
        self.assertNotIn("[via", card.text)

    def swade(self):
        """A tiny Savage Worlds: TraitManager rolls go through RollsManager, whose
        custom data carries the sender ("[GM] Ruven" when the host rolls)."""
        self.h.lua.eval("""function(E, T)
            T.sw = {}
            E.CharacterManager = { getActorShortcut = function(sType, node)
                return { class = sType, recordname = E.DB.getPath(node) } end }
            local RM = {}
            E.RollsManager = RM
            function RM.createRollMessage(rRoll)
                return { sender = rRoll.rCustom.sender, text = rRoll.sDesc, secret = true }
            end
            function RM.throwDice(sType, aDices, nMod, sDesc, rCustom, rSource)
                -- the dice land (twice when one aces): a card each time
                for _ = 1, 2 do
                    table.insert(T.sw, { type = sType, actor = rSource, msg = RM.createRollMessage({ sDesc = sDesc, rCustom = rCustom }) })
                end
            end
            local function throw(sType, rActor, node)
                RM.throwDice(sType, {}, 0, E.DB.getValue(node, "name", ""), { sender = "[GM] Ruven" }, rActor)
            end
            E.TraitManager = {
                -- like SWADE: only a die field rolls (skills.*.skill); a skill record rolls nothing
                rollTrait = function(rActor, node)
                    if E.DB.getName(node) ~= "skill" then return end
                    throw("traitdice", rActor, node.parent)
                end,
                rollAttack = function(rActor, node) throw("attackdice", rActor, node) end,
                rollDamage = function(rActor, node) throw("damagedice", rActor, node) end,
                makeAttributeRoll = function(sType, node, sStat)
                    RM.throwDice("traitdice", {}, 0, sStat, { sender = "[GM] Ruven" }, { class = sType, recordname = E.DB.getPath(node) })
                end,
            }
            E.MovementManager = { rollRun = function(rActor)
                RM.throwDice("rundice", {}, 0, "Run", { sender = "[GM] Ruven" }, rActor) end }
            E.TableLinkActions.start()
        end""")(self.h.E, self.h.T)

    def test_swade_rolls_are_sent_by_the_character_and_tagged(self):
        self.swade()
        self.h.set("charsheet.id-00001.skilllist.id-00001.skill", "dice", "d6")
        base = "charsheet.id-00001"
        for kind, extra, typ, text in [
            ("skill", {"node": base + ".skilllist.id-00001"}, "traitdice", "Stealth"),
            ("check", {"stat": "agility"}, "traitdice", "agility"),
            ("check", {"stat": "run"}, "rundice", "Run"),
            ("attack", {"node": base + ".weaponlist.id-00001"}, "attackdice", "Longbow"),
            ("damage", {"node": base + ".weaponlist.id-00001"}, "damagedice", "Longbow"),
        ]:
            cid = self.h.command("perform", actor=base, kind=kind, device="Tab", **extra)
            self.assertTrue(self.h.ack(cid)["ok"], (kind, self.h.ack(cid)))
            rolls = list(self.h.T.sw.values())
            for r in rolls[-2:]:   # the card and the ace's card
                self.assertEqual((r.type, r.actor["class"], r.actor.recordname), (typ, "pc", base))
                self.assertEqual(r.msg.sender, "Ruven")
                self.assertEqual(r.msg.text, text + " [via Tab]")
                self.assertFalse(r.msg.secret)
        # The card gets its dice and more text after it's built; FGU hands chat
        # callbacks a copy without the dice (and without going through any hook).
        card = self.h.E.RollsManager.createRollMessage(self.h._to_lua(
            {"sDesc": "Athletics", "rCustom": {"sender": "Ruven", "tablelink": "Tab"}}))
        card.dice = self.h._to_lua([{"type": "d8", "result": 8}, {"type": "d8", "result": 5}])
        card.diemodifier = -2
        card.text = card.text + ", [Raise!]"
        self.h.lua.eval("""function(T, card)
            local copy = { hasdice = true, sender = card.sender, text = card.text }
            for _, fn in ipairs(T.receive) do fn(copy) end
        end""")(self.h.T, card)
        msg = self.h.events("chat")[-1]["msg"]
        self.assertEqual((msg.get("total"), msg["text"]), (11, "Athletics, [Raise!] [via Tab]"))
        # The GM's own rolls keep "[GM]" and no tag.
        self.h.E.TraitManager.rollTrait({"class": "pc", "recordname": base}, self.h.E.DB.findNode(base + ".skilllist.id-00001.skill"))
        last = list(self.h.T.sw.values())[-1].msg
        self.assertEqual((last.sender, last.text), ("[GM] Ruven", "Stealth"))

    def test_legacy_power_use_spends_slot_and_posts_power(self):
        s = self.h.set
        s("charsheet.id-00001.powers.id-00002.name", "string", "Sacred Flame")
        s("charsheet.id-00001.powers.id-00002.level", "number", 1)
        s("charsheet.id-00001.powers.id-00002.legacy", "number", 1)
        s("charsheet.id-00001.powermeta.spellslots1.max", "number", 1)
        s("charsheet.id-00001.powermeta.spellslots1.used", "number", 0)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="cast", level=1,
                             node="charsheet.id-00001.powers.id-00002", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.h.E.DB.getValue("charsheet.id-00001.powermeta.spellslots1.used"), 1)
        self.assertEqual(list(self.h.T.chat.values())[-1].text, "Sacred Flame")
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="cast", level=1,
                             node="charsheet.id-00001.powers.id-00002", device="T")
        self.assertIn("no level 1 spell slots", self.h.ack(cid)["error"])

    def test_legacy_cast_save_rolls_against_targets(self):
        s = self.h.set
        s("charsheet.id-00001.powers.id-00002.actions.id-00001.type", "string", "cast")
        s("charsheet.id-00001.powers.id-00002.actions.id-00001.savetype", "string", "dexterity")
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="power", sub="save",
                             node="charsheet.id-00001.powers.id-00002.actions.id-00001", device="T",
                             targets=["combattracker.list.id-00002", "combattracker.list.id-00003"])
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        saves = [r for r in self.rolls() if r.rRoll.sType == "powersave"]
        self.assertEqual([r.vTargets[1].sName for r in saves], ["Goblin", "Goblin 2"])
        self.assertEqual(saves[0].rRoll.sTableLink, "T")

    def test_action_texts(self):
        s = self.h.set
        base = "charsheet.id-00001.powers.id-00001.actions."
        s(base + "id-00001.type", "string", "heal")
        s(base + "id-00002.type", "string", "cast")
        s(base + "id-00002.savetype", "string", "dexterity")
        cid = self.h.command("action_texts", actor="charsheet.id-00001")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        texts = self.h.events("action_texts")[-1]["texts"]
        self.assertEqual(texts[base + "id-00001"], "1d8+3")
        self.assertEqual(texts[base + "id-00002#save"], "Dex DC 13")
        self.assertNotIn(base + "id-00002", texts)          # empty texts are left out
        w = "charsheet.id-00001.weaponlist.id-00001"
        self.assertEqual(texts[w + "#attack"], "+5")
        self.assertEqual(texts[w + "#damage"], "1d8+3 piercing + 1d6 fire")

    def test_effect_description_is_not_changed(self):
        """5E encodes effects in the roll description; the device tag must not end up in the effect."""
        E, lua = self.h.E, self.h.lua
        E.ActionSave.performRoll = lua.eval("""function(AM) return function(_, rActor)
            AM.performAction(nil, rActor, { sType = "effect", sDesc = "[EFFECT] Sneak Attack; DMG: 2d6 [ROLL]", aDice = {}, nMod = 0, bSelfTarget = true });
        end end""")(E.ActionsManager)
        self.h.command("perform", actor="charsheet.id-00001", kind="save", stat="x", device="T",
                       targets=["combattracker.list.id-00002"])
        roll = self.rolls()[-1]
        self.assertEqual(roll.rRoll.sDesc, "[EFFECT] Sneak Attack; DMG: 2d6 [ROLL]")
        self.assertEqual(len(list(roll.vTargets.values())), 0)   # self effect: dropped targets not applied

    def test_shapeshift_only_with_polymorphism(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="shapeshift", op="on", device="T")
        self.assertIn("not supported", self.h.ack(cid)["error"])
        self.assertNotIn("shapeshift", self.h.events("hello")[0].get("kinds", []))
        cid = self.h.command("shape_info", actor="charsheet.id-00001")
        self.assertFalse(self.h.ack(cid)["ok"])

    def test_shapeshift_with_polymorphism(self):
        E, lua, s = self.h.E, self.h.lua, self.h.set
        E.CombatManager = lua.eval("""function(E) return { getCombatantNodes = function()
            return E.DB.getChildren("combattracker.list"); end } end""")(E)
        E.PolymorphismManager = lua.eval("""function(E, T) return {
            ClearInternalFlags = function() T.polyCleared = true; end,
            NotifyHostPolymorphismActivated = function(nodeCT, bHost, nHP, bRevert)
                T.poly = { ct = E.DB.getPath(nodeCT), revert = bRevert,
                           selected = E.DB.getValue("charsheet.id-00001.polymorphism_selected", ""),
                           active = E.DB.getValue("charsheet.id-00001.polymorphism.active", -1) };
            end,
            buildPolyFilterList = function() return { "Wild Shape" }; end,
        } end""")(E, self.h.T)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="shapeshift", op="on", device="T")
        self.assertIn("pick a form", self.h.ack(cid)["error"])
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="shapeshift", op="on",
                             form="Wolf (beast)", filter="Wild Shape", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        p = self.h.T.poly
        self.assertEqual((p.ct, p.revert, p.selected, p.active), ("combattracker.list.id-00001", False, "Wolf (beast)", 1))
        self.assertEqual(self.h.E.DB.getValue("charsheet.id-00001.polymorphism_filter"), "Wild Shape")
        # the form's CT entry now stands in for the character
        self.h.E.DB.deleteNode("combattracker.list.id-00001")
        s("combattracker.list.id-00009.name", "string", "Wolf")
        s("combattracker.list.id-00009.polymorphism_originator", "string", "charsheet.id-00001")
        cid = self.h.command("set_targets", actor="charsheet.id-00001", targets=["combattracker.list.id-00002"])
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(list(self.h.T.ctTargets["combattracker.list.id-00009"].values()), ["combattracker.list.id-00002"])
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="shapeshift", op="off", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual((self.h.T.poly.ct, self.h.T.poly.revert, self.h.T.poly.active),
                         ("combattracker.list.id-00009", True, 0))
        cid = self.h.command("shape_info", actor="charsheet.id-00001")
        self.assertEqual(self.h.events("shape_info")[-1]["filters"], ["Wild Shape"])

    def test_modifier_keys_apply_once_and_never_leak(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack", device="T",
                             node="charsheet.id-00001.weaponlist.id-00001", keys=["ADV", "PLUS2", "MINUS5", "bad key"])
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        roll = self.rolls()[-1].rRoll
        self.assertTrue(roll.bADV)
        self.assertEqual((len(list(roll.aDice.values())), roll.nMod), (2, 7))
        # MINUS5 wasn't read by this roll; it must not stay on for the GM's next roll
        self.assertEqual(dict(self.h.T["keys"].items()), {})

    def test_dropped_targets_do_not_leak_to_other_actors(self):
        self.h.command("perform", actor="charsheet.id-00001", kind="save", stat="dex", device="T",
                       targets=["combattracker.list.id-00002"])
        rOther = self.h.E.ActorManager.resolveActor("charsheet.id-00002")
        self.assertEqual(len(list(self.h.E.TargetingManager.getFullTargets(rOther).values())), 0)

    def test_manual_dice_entry(self):
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="skill", manual=True,
                             node="charsheet.id-00001.skilllist.id-00001", device="T")
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertEqual(len(self.rolls()), 0)          # nothing thrown with the 3D dice
        prompt = self.h.events("rr")[-1]
        self.assertEqual((prompt["op"], prompt["slots"], prompt.get("manual")), ("open", ["d20"], True))
        bad = self.h.command("rr_fill", rr=prompt["id"], values=[25])
        self.assertIn("isn't possible", self.h.ack(bad)["error"])
        ok = self.h.command("rr_fill", rr=prompt["id"], values=[17], actor="charsheet.id-00001")
        self.assertTrue(self.h.ack(ok)["ok"])
        entry = list(self.h.T.manual.values())[-1]
        self.assertTrue(entry.submitted)
        self.assertEqual(entry.slots[1].value.getValue(), 17)
        self.assertEqual(self.h.events("rr")[-1]["op"], "close")

    def test_npc_companion_abilities(self):
        cid = self.h.command("actor_actions", actor="combattracker.list.id-00004")
        self.assertTrue(self.h.ack(cid)["ok"])
        ev = self.h.events("actor_actions")[-1]
        self.assertEqual(ev["powers"], {"combattracker.list.id-00004.actions.id-00001": [{"type": "attack", "label": "+5 to hit"}]})
        cid = self.h.command("perform", actor="combattracker.list.id-00004", kind="npcpower",
                             node="combattracker.list.id-00004.actions.id-00001", index=1, device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.nMod, 5)
        # Older 5E rulesets: convertParseAbilityToAction(nodePower, tAbility).
        self.h.E.PowerManager.convertParseAbilityToAction = self.h.lua.eval(
            "function(nodePower, t) if type(t) ~= 'table' then error('old signature') end "
            "return { type = t.type, modifier = t.modifier + 1 } end")
        cid = self.h.command("perform", actor="combattracker.list.id-00004", kind="npcpower",
                             node="combattracker.list.id-00004.actions.id-00001", index=1, device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.nMod, 6)
        # A ruleset that can't convert it: the device hears about it, instead of a silent "ok".
        self.h.E.PowerManager.convertParseAbilityToAction = self.h.lua.eval("function() return nil end")
        cid = self.h.command("perform", actor="combattracker.list.id-00004", kind="npcpower",
                             node="combattracker.list.id-00004.actions.id-00001", index=1, device="T")
        self.assertFalse(self.h.ack(cid)["ok"])
        cid = self.h.command("perform", actor="combattracker.list.id-00004", kind="npcskill",
                             skill="Stealth", bonus=4, device="T")
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[SKILL] Stealth")
        self.assertEqual(list(self.h.T.messages.values())[-1].text, "[SKILL] Stealth [via T]")

    def test_take_item_from_party_sheet(self):
        cid = self.h.command("take_item", actor="charsheet.id-00001",
                             source="partysheet.treasureparcelitemlist.id-00001", count=5)
        self.assertTrue(self.h.ack(cid)["ok"])
        t = self.h.T.transfer
        self.assertEqual((t.list, t.source, t.all, t.count),
                         ("charsheet.id-00001.inventorylist", "partysheet.treasureparcelitemlist.id-00001", True, 3))
        bad = self.h.command("take_item", actor="charsheet.id-00001", source="charsheet.id-00002.inventorylist.id-00001")
        self.assertFalse(self.h.ack(bad)["ok"])

    def test_d20_family_attack_and_skill(self):
        """3.5E/PFRPG/SFRPG: no CharWeaponManager; attack bonus summed or read from attack0."""
        E = self.h.E
        E.CharWeaponManager = None
        lua = self.h.lua
        E.CharManager = lua.eval("""function(E) return {
            getWeaponAttackRollStructures = function(nodeWeapon)
                return nil, { label = E.DB.getValue(nodeWeapon, "name", ""), range = "R", stat = "dexterity" };
            end,
        } end""")(E)
        E.ActionAttack = lua.eval("""function(E, AM) return {
            performRoll = function(_, rActor, r)
                AM.performAction(nil, rActor, { sType = "attack", sDesc = "[ATTACK] " .. r.label, aDice = { { type = "d20" } }, nMod = r.modifier });
            end,
        } end""")(E, E.ActionsManager)
        s = self.h.set
        s("charsheet.id-00001.attackbonus.base", "number", 6)
        s("charsheet.id-00001.abilities.dexterity.bonus", "number", 3)
        s("charsheet.id-00001.attackbonus.ranged.misc", "number", 1)
        s("charsheet.id-00001.weaponlist.id-00001.bonus", "number", 2)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack",
                             node="charsheet.id-00001.weaponlist.id-00001", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.nMod, 12)  # 6 base + 3 dex + 1 ranged misc + 2 weapon
        s("charsheet.id-00001.weaponlist.id-00001.attack0", "number", 9)   # SFRPG stores the total
        self.h.command("perform", actor="charsheet.id-00001", kind="attack",
                       node="charsheet.id-00001.weaponlist.id-00001", device="T")
        self.assertEqual(self.rolls()[-1].rRoll.nMod, 9)
        # Pathfinder 2E stores attack1..3 (multiple attack penalty included) and spends ammo;
        # 3.5E stores attackview1..4. "order" picks which attack.
        w = "charsheet.id-00001.weaponlist.id-00001"
        for n, v in ((1, 7), (2, 2), (3, -3)):
            s(f"{w}.attack{n}", "number", v)
        s(w + ".attacks", "number", 3)
        E.CharManager.decrementAmmo = lua.eval("""function(E) return function(nodeChar, nodeWeapon)
            E.DB.setValue(E.DB.getPath(nodeWeapon) .. ".ammo", "number", E.DB.getValue(nodeWeapon, "ammo", 0) + 1) end end""")(E)
        for order, mod in ((None, 7), (2, 2), (3, -3), (9, -3)):
            extra = {} if order is None else {"order": order}
            self.h.command("perform", actor="charsheet.id-00001", kind="attack", node=w, device="T", **extra)
            self.assertEqual(self.rolls()[-1].rRoll.nMod, mod, order)
        self.assertEqual(E.DB.getValue(w + ".ammo"), 4)
        cid = self.h.command("action_texts", actor="charsheet.id-00001")
        texts = self.h.events("action_texts")[-1]["texts"]
        self.assertEqual((texts[w + "#attack1"], texts[w + "#attack2"], texts[w + "#attack3"]), ("+7", "+2", "-3"))
        # 3.5E full attack: every iterative attack (attackview1..n) in one go, tagged [FULL].
        E.ActionAttack.getRoll = lua.eval("""function() return function(rActor, r)
            return { sType = "attack", sDesc = "[ATTACK #" .. r.order .. "] " .. r.label, aDice = { { type = "d20" } }, nMod = r.modifier };
        end end""")()
        w2 = "charsheet.id-00001.weaponlist.id-00002"
        s(w2 + ".name", "string", "Waraxe")
        s(w2 + ".attacks", "number", 2)
        s(w2 + ".attackview1", "number", 10)
        s(w2 + ".attackview2", "number", 5)
        before = len(self.rolls())
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack", node=w2, order="full", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        full = [r.rRoll for r in self.rolls()[before:]]
        self.assertEqual([(r.sDesc, r.nMod) for r in full],
                         [("[ATTACK #1] Waraxe [FULL]", 10), ("[ATTACK #2] Waraxe [FULL]", 5)])
        # skills via performPCRoll when the ruleset has it
        E.ActionSkill.performPCRoll = lua.eval("""function(E, AM) return function(_, rActor, node)
            AM.performAction(nil, rActor, { sType = "skill", sDesc = "[PC SKILL]", aDice = { { type = "d20" } }, nMod = 0 });
        end end""")(E, E.ActionsManager)
        s("charsheet.id-00001.skilllist.id-00001.label", "string", "Acrobatics")   # 3.5E-family skills have labels
        self.h.command("perform", actor="charsheet.id-00001", kind="skill",
                       node="charsheet.id-00001.skilllist.id-00001", device="T")
        self.assertIn("[PC SKILL]", self.rolls()[-1].rRoll.sDesc)

    def test_daggerheart_trait_and_reaction_rolls(self):
        """Daggerheart: a trait roll is the Hope and Fear dice + the trait, as the sheet makes it;
        a reaction roll is a save against the trait."""
        E, lua = self.h.E, self.h.lua
        E.ActionCheck = None
        lua.eval("""function(E, AM)
            E.ActorManagerDH = { getBaseDice = function() return { "d12", "d12" } end }
            E.PowerManagerDH = { collectStat = function(rActor, s)
                return E.DB.getValue(rActor.sCreatureNode .. ".traits." .. s .. ".total", 0) end }
            E.ActionPower = {
                performAction = function(_, rActor, rAction)
                    local c = rAction.clauses[1]
                    local aDice = {}
                    for _, d in ipairs(c.dice) do table.insert(aDice, { type = d }) end
                    AM.performAction(nil, rActor, { sType = "attack", sDesc = "[DUALITY] " .. rAction.label
                        .. (rAction.bDuality and " hope/fear" or ""), aDice = aDice, nMod = c.modifier })
                end,
                getSaveVsRoll = function(rActor, rAction)
                    return { sType = "save", sDesc = "[REACTION] " .. rAction.save, aDice = { { type = "d20" } }, nMod = 0 }
                end,
            }
        end""")(E, E.ActionsManager)
        self.h.set("charsheet.id-00001.traits.agility.total", "number", 2)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="check", stat="agility", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        r = self.rolls()[-1].rRoll
        self.assertEqual((r.sDesc, r.nMod, len(r.aDice)), ("[DUALITY] agility hope/fear", 2, 2))
        self.h.command("perform", actor="charsheet.id-00001", kind="check", stat="agility", reaction=True, device="T")
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[REACTION] agility")

    def test_adnd2e_weapon_attack_and_damage_entry(self):
        """AD&D 2E: weapons attack through WeaponManagerADND; damage rolls a damagelist entry."""
        E, lua, s = self.h.E, self.h.lua, self.h.set
        E.CharWeaponManager = None
        E.WeaponManagerADND = lua.eval("""function(E, AM) return {
            onAttackAction = function(_, rActor, nodeWeapon)
                AM.performAction(nil, rActor, { sType = "attack", sDesc = "[ATTACK] " .. E.DB.getValue(nodeWeapon, "name", ""), aDice = { { type = "d20" } }, nMod = 0 })
            end,
            onDamageActionSingle = function(_, rActor, nodeDamage)
                AM.performAction(nil, rActor, { sType = "damage", sDesc = "[DAMAGE] " .. E.DB.getPath(nodeDamage), aDice = { { type = "d8" } }, nMod = 0 })
            end,
        } end""")(E, E.ActionsManager)
        w = "charsheet.id-00001.weaponlist.id-00001"
        s(w + ".name", "string", "Long sword")
        s(w + ".damagelist.id-00002.dice", "dice", "d12")
        s(w + ".damagelist.id-00001.dice", "dice", "d8")
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack", node=w, device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[ATTACK] Long sword")
        self.h.command("perform", actor="charsheet.id-00001", kind="damage", node=w, device="T")
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[DAMAGE] " + w + ".damagelist.id-00001")
        self.h.command("perform", actor="charsheet.id-00001", kind="damage", node=w + ".damagelist.id-00002", device="T")
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[DAMAGE] " + w + ".damagelist.id-00002")

    def test_ose_checks_skills_and_initiative_roll_under(self):
        """Old School Essentials: RollManager rolls with the target number as text, like its sheet."""
        E, lua, s = self.h.E, self.h.lua, self.h.set
        E.ActionCheck = None
        E.ActionInit = None
        lua.eval("""function(E, AM)
            E.ActorManagerOSE = {}
            E.RollManager = { performRoll = function(_, rActor, sType, aDice, nBonus, sName, sAction)
                local tDice = {}
                for _, d in ipairs(aDice) do table.insert(tDice, { type = d }) end
                AM.performAction(nil, rActor, { sType = sType, sDesc = sName .. " vs " .. tostring(sAction), aDice = tDice, nMod = nBonus })
            end }
        end""")(E, E.ActionsManager)
        s("charsheet.id-00001.abilities.strength.score", "number", 13)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="check", stat="strength", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        r = self.rolls()[-1].rRoll
        self.assertEqual((r.sType, r.sDesc, r.aDice[1].type), ("check", "Strength vs 13", "d20"))
        sk = "charsheet.id-00001.skilllist.id-00001"
        s(sk + ".name", "string", "pick locks")
        s(sk + ".chance", "number", 15)
        self.h.command("perform", actor="charsheet.id-00001", kind="skill", node=sk, device="T")
        r = self.rolls()[-1].rRoll
        self.assertEqual((r.sDesc, r.aDice[1].type), ("Pick locks vs 15", "d100"))
        self.h.command("perform", actor="charsheet.id-00001", kind="init", device="T")
        r = self.rolls()[-1].rRoll
        self.assertEqual((r.sType, r.aDice[1].type), ("init", "d6"))
        s("charsheet.id-00001.saves.wands.score", "number", 12)
        self.h.command("perform", actor="charsheet.id-00001", kind="save", stat="wands", device="T")
        r = self.rolls()[-1].rRoll
        self.assertEqual((r.sType, r.sDesc), ("save", "Wands vs 12"))

    def test_cypher_stat_defense_skill_init_and_recovery(self):
        """Cypher System: every roll goes through payCostAndRoll with the sheet's action table."""
        E, lua, s = self.h.E, self.h.lua, self.h.set
        E.ActionCheck = None
        lua.eval("""function(E, AM)
            local function roller(sType) return {
                payCostAndRoll = function(_, rActor, r)
                    AM.performAction(nil, rActor, { sType = sType, sDesc = "[" .. sType:upper() .. "] " .. tostring(r.label or r.sStat)
                        .. " t" .. tostring(r.nTraining or "-"), aDice = { { type = "d20" } }, nMod = r.nModifier or 0 })
                end,
                performRoll = function(_, rActor, r)
                    AM.performAction(nil, rActor, { sType = sType, sDesc = "[" .. sType:upper() .. "]", aDice = { { type = "d6" } }, nMod = 0 })
                end } end
            E.ActionStat = roller("stat"); E.ActionDefense = roller("defense"); E.ActionInit = roller("init")
            E.ActionRecovery = roller("recovery")
            E.ActionSkill.payCostAndRoll = roller("skill").payCostAndRoll
            E.ActionSave.performDeathRoll = nil
            E.CharStatManager = {
                getDefense = function(rActor, sStat) return 2, 0, 1 end,
                getInitiative = function(rActor) return 3, 1, 0 end,
            }
        end""")(E, E.ActionsManager)
        def last(**cmd):
            cid = self.h.command("perform", actor="charsheet.id-00001", device="T", **cmd)
            self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
            return self.rolls()[-1].rRoll
        self.assertEqual(last(kind="check", stat="might").sDesc, "[STAT] Might t-")
        r = last(kind="save", stat="speed")
        self.assertEqual((r.sDesc, r.nMod), ("[DEFENSE] Speed t2", 1))
        sk = "charsheet.id-00001.skilllist.id-00001"
        s(sk + ".name", "string", "Stealth")
        s(sk + ".training", "number", 2)
        self.assertEqual(last(kind="skill", node=sk).sDesc, "[SKILL] Stealth t2")
        self.assertEqual(last(kind="init").sDesc, "[INIT] speed t3")
        self.assertEqual(last(kind="death").sDesc, "[RECOVERY]")
        # Weapons (attacklist): attack with ammo, then out of ammo; damage.
        lua.eval("""function(E, AM)
            E.ActionAttack = { performRoll = function() end, payCostAndRoll = function(_, rActor, r)
                AM.performAction(nil, rActor, { sType = "attack", sDesc = "[ATTACK] " .. r.label .. " vs " .. r.sDefenseStat, aDice = { { type = "d20" } }, nMod = r.nModifier })
                return true end }
            E.ActionDamage = { payCostAndRoll = function(_, rActor, r)
                AM.performAction(nil, rActor, { sType = "damage", sDesc = "[DAMAGE] " .. r.label, aDice = {}, nMod = r.nDamage }) end }
        end""")(E, E.ActionsManager)
        w = "charsheet.id-00001.attacklist.id-00001"
        s(w + ".name", "string", "Crossbow")
        s(w + ".damage", "number", 4)
        s(w + ".useammo", "string", "yes")
        s(w + ".maxammo", "number", 1)
        self.assertEqual(last(kind="attack", node=w).sDesc, "[ATTACK] Crossbow vs speed")
        self.assertEqual(E.DB.getValue(w + ".ammo"), 1)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="attack", node=w, device="T")
        self.assertFalse(self.h.ack(cid)["ok"])
        r = last(kind="damage", node=w)
        self.assertEqual((r.sDesc, r.nMod), ("[DAMAGE] Crossbow", 4))

    def test_pf2_recovery_check_for_death_kind(self):
        E, lua = self.h.E, self.h.lua
        E.ActionSave.performDeathRoll = None
        E.ActionRecovery = lua.eval("""function(E, AM) return { performRoll = function(_, rActor, nodeChar)
            AM.performAction(nil, rActor, { sType = "recovery", sDesc = "[RECOVERY] " .. E.DB.getPath(nodeChar), aDice = { { type = "d20" } }, nMod = 0 })
        end } end""")(E, E.ActionsManager)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="death", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.sDesc, "[RECOVERY] charsheet.id-00001")

    def test_traveller_skills_actions_and_characteristics(self):
        """MGT2: skills/misc actions rolled by name and total; characteristics via ActionCharacteristics."""
        E, lua, s = self.h.E, self.h.lua, self.h.set
        E.ActionCheck = None
        E.ActionSkill.performPCRoll = lua.eval("function() return function() error('legacy performPCRoll must not be used') end end")()
        E.ActionSkill.performRoll = lua.eval("""function(E, AM) return function(_, rActor, sName, nTotal, sStat, nDM)
            AM.performAction(nil, rActor, { sType = "skill", sDesc = "[SKILL] " .. tostring(sName) .. " " .. tostring(sStat), aDice = { { type = "d6" }, { type = "d6" } }, nMod = nTotal });
        end end""")(E, E.ActionsManager)
        E.ActionTactics = lua.eval("""function(E, AM) return { performRoll = function(_, rActor, sName, nTotal)
            AM.performAction(nil, rActor, { sType = "tactics", sDesc = "[TACTICS] " .. sName, aDice = { { type = "d6" }, { type = "d6" } }, nMod = nTotal });
        end } end""")(E, E.ActionsManager)
        E.ActionCharacteristics = lua.eval("""function(E, AM) return { performRoll = function(_, rActor, nDice, sStat, nDM)
            AM.performAction(nil, rActor, { sType = "ability", sDesc = "[CHARACTERISTIC] " .. sStat, aDice = { { type = "d6" }, { type = "d6" } }, nMod = nDM });
        end } end""")(E, E.ActionsManager)
        s("charsheet.id-00001.skilllist.id-00002.name", "string", "Pilot")
        s("charsheet.id-00001.skilllist.id-00002.total", "number", 3)
        s("charsheet.id-00001.skilllist.id-00002.characteristic", "string", "dex")
        s("charsheet.id-00001.skilllist.id-00002.characteristicDM", "number", 1)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="skill",
                             node="charsheet.id-00001.skilllist.id-00002", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        roll = self.rolls()[-1].rRoll
        self.assertEqual((roll.sDesc, roll.nMod), ("[SKILL] Pilot dex", 3))
        s("charsheet.id-00001.miscactions.id-00001.name", "string", "Leadership")
        s("charsheet.id-00001.miscactions.id-00001.total", "number", 2)
        s("charsheet.id-00001.miscactions.id-00001.action", "string", "Tactics")
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="miscaction",
                             node="charsheet.id-00001.miscactions.id-00001", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertIn("[TACTICS] Leadership", self.rolls()[-1].rRoll.sDesc)
        s("charsheet.id-00001.attributes.str_mod", "number", 2)
        cid = self.h.command("perform", actor="charsheet.id-00001", kind="check", stat="strength", device="T")
        self.assertTrue(self.h.ack(cid)["ok"], self.h.ack(cid))
        self.assertEqual(self.rolls()[-1].rRoll.nMod, 2)

    def test_party_sheet_is_exported(self):
        items = {i["path"]: i.get("v") for i in self.h.snapshot()["items"]}
        self.assertEqual(items["partysheet"]["treasureparcelitemlist"]["id-00001"]["count"], ["number", 3])


class CyberpunkTests(unittest.TestCase):
    """Cyberpunk RED: the rolls its sheet windows make, from the database."""

    CHAR = "charsheet.id-00001"
    GUN = "charsheet.id-00001.inventorylist.id-00001"
    AMMO = "charsheet.id-00001.inventorylist.id-00002"

    def setUp(self):
        self.h = Harness()
        E, lua = self.h.E, self.h.lua
        # CommonRolls as the ruleset has it: fixed arguments, and it resolves the actor itself.
        lua.eval("""function(E, AM)
            E.calls = {}
            local function go(sType, node, sDesc, aDice, tDetails)
                table.insert(E.calls, { details = tDetails or {}, desc = sDesc })
                AM.performAction(nil, E.ActorManager.resolveActor(node), { sType = sType, sDesc = sDesc, aDice = aDice, nMod = 0 })
            end
            E.CommonRolls = {
                performSkillRoll = function(_, nodeChar, sSkill, nBase, t)
                    go((t and (t.weaponPath or t.isAttack)) and "attack" or "skillroll", nodeChar, "[SKILL] " .. sSkill .. "(" .. nBase .. ")", { "d10" }, t)
                end,
                performDmgRoll = function(_, nodeChar, w, t)
                    local node = w.getDatabaseNode()
                    local aDice
                    if t and t.isNetDmg then
                        aDice = E.DB.getValue(node, t.rollSpecificType == "zap" and "zapDmg" or "dmg")
                    elseif t and t.rollSpecificType == "throw" then
                        aDice = w.throwDmg.getDice()
                    else
                        aDice = (w.hasAutofired.getValue() > 0) and w.afDamage.getDice() or w.dmg.getDice()
                    end
                    go("dmgroll", nodeChar, "[DAMAGE] " .. (w.name.isVisible() and w.name.getValue() or w.nonid_name.getValue()), aDice, t)
                end,
                performInitRoll = function(_, nodeChar, tEffects)
                    go("initroll", nodeChar, "[Initiative] " .. #tEffects.tInitTrace, { "d10" })
                end,
                performDeathSave = function(_, nodeChar) go("deathsave", nodeChar, "[Death Save]", { "d10" }) end,
                performRepRoll = function(_, nodeChar, rActor, bFacedown)
                    go("reproll", nodeChar, bFacedown and "[Facedown]" or "[Reputation]", { "d10" })
                end,
                performClassRoll = function(_, nodeChar, nodeClass, t, sOverride)
                    go("classroll", nodeChar, (sOverride or E.DB.getValue(nodeClass, "classType", "")) .. " " .. tostring(t and t.rollSpecificType), { "d10" }, t)
                end,
            }
            E.EffectParser = {
                checkCharsheetEffects = function()
                    return { tInitTrace = {}, unstackableAliases = E.scope and { TargetingScope = 1 } or {} }, nil, nil
                end,
                checkWepAmmoExtraEffect = function(_, bAuto) return bAuto and 10 or 1 end,
                checkWepHasScopeEffect = function() return false end,
            }
            E.EffectManager = { hasCondition = function() return E.missed == true end }
        end""")(E, E.ActionsManager)
        s = self.h.set
        s(self.GUN + ".name", "string", "Heavy SMG")
        s(self.GUN + ".gearType", "string", "item_ranged")
        s(self.GUN + ".weaponSkill", "string", "handgun")
        s(self.GUN + ".ammoCycler", "string", "id-00002")
        s(self.GUN + ".ammo", "number", 5)
        s(self.GUN + ".magSize", "number", 40)
        s(self.GUN + ".hasAutofire", "number", 1)
        s(self.GUN + ".dmg", "dice", self.h._to_lua(["d6", "d6", "d6"]))
        s(self.GUN + ".afDamage", "dice", self.h._to_lua(["d6", "d6"]))
        s(self.AMMO + ".name", "string", "Basic")
        s(self.AMMO + ".count", "number", 20)
        ranged = self.CHAR + ".skillsCol.id-00001"
        s(ranged + ".groupField", "string", "Ranged Weapon Skills")
        for i, (name, base) in enumerate([("Handgun", 12), ("Autofire (x2)", 9), ("Athletics", 10)], 1):
            s(f"{ranged}.listSkillSpecifics.id-0000{i}.skillName", "string", name)
            s(f"{ranged}.listSkillSpecifics.id-0000{i}.skillBase", "number", base)
        self.arts = ranged + ".listSkillSpecifics.id-00009"
        s(self.arts + ".skillName", "string", "Martial Arts (x2)")
        s(self.arts + ".hasSubskills", "number", 1)
        for i, (name, base) in enumerate([("Karate", 8), ("Judo", 11)], 1):
            s(f"{self.arts}.listSubSkillSpecifics.id-0000{i}.skillName", "string", name)
            s(f"{self.arts}.listSubSkillSpecifics.id-0000{i}.skillBase", "number", base)

    def do(self, **cmd):
        cid = self.h.command("perform", actor=self.CHAR, device="T", **cmd)
        return self.h.ack(cid)

    def last(self, **cmd):
        before = len(self.h.E.calls)
        ack = self.do(**cmd)
        self.assertTrue(ack["ok"], ack)
        self.assertEqual(len(self.h.E.calls), before + 1)
        call = self.h.E.calls[before + 1]
        return call.desc, dict(call.details), self.h.T.rolls[len(self.h.T.rolls)].rRoll

    def fails(self, text, **cmd):
        before = len(self.h.E.calls)
        ack = self.do(**cmd)
        self.assertFalse(ack["ok"])
        self.assertIn(text, ack["error"])
        self.assertEqual(len(self.h.E.calls), before)

    def test_kinds_only_in_cyberpunk(self):
        A = self.h.E.TableLinkActions
        kinds = ("cprmove", "cprrole", "reload", "throw", "reputation", "luck", "loadammo")
        for k in kinds + ("attack", "damage", "skill", "init", "death"):
            self.assertTrue(A.isKindSupported(k), k)
        other = Harness().E.TableLinkActions
        for k in kinds:
            self.assertFalse(other.isKindSupported(k), k)

    def test_attacks_check_the_ammo_and_are_tagged(self):
        desc, d, _ = self.last(kind="attack", node=self.GUN)
        self.assertEqual(desc, "[SKILL] Handgun(12)")
        self.assertEqual((d["weaponPath"], d["isAutofire"], d["isAimed"]), (self.GUN, 0, False))
        self.assertIn("[via T]", self.h.T.messages[len(self.h.T.messages)].text)
        self.h.set(self.CHAR + ".targetArea", "string", "head")
        self.assertTrue(self.last(kind="attack", node=self.GUN)[1]["isAimed"])
        self.fails("not enough ammo", kind="attack", node=self.GUN, sub="autofire")   # 10 rounds
        self.h.set(self.GUN + ".ammo", "number", 10)
        desc, d, _ = self.last(kind="attack", node=self.GUN, sub="autofire")
        self.assertEqual((desc, d["isAutofire"]), ("[SKILL] Autofire (x2)(9)", 1))
        self.fails("no suppressive fire", kind="attack", node=self.GUN, sub="suppressive")
        self.h.set(self.GUN + ".hasSuppFire", "number", 1)
        self.assertEqual(self.last(kind="attack", node=self.GUN, sub="suppressive")[1]["isSuppFire"], 1)
        self.h.set(self.GUN + ".ammo", "number", 0)
        self.fails("not enough ammo", kind="attack", node=self.GUN)
        self.h.set(self.GUN + ".ammoCycler", "string", "")
        self.fails("no ammo type selected", kind="attack", node=self.GUN)
        self.h.set(self.GUN + ".weaponSkill", "string", "archery")
        self.h.set(self.GUN + ".gearType", "string", "item_melee")
        self.fails("no skill", kind="attack", node=self.GUN)

    def test_smart_ammo_needs_a_scope(self):
        self.h.set(self.AMMO + ".pEffect", "string", "SMARTAMMO")
        self.fails("targeting scope", kind="attack", node=self.GUN)
        self.h.E.scope = True
        self.assertEqual(self.last(kind="attack", node=self.GUN)[1]["isSmartAmmo"], 1)
        self.h.E.scope = False
        self.h.set(self.AMMO + ".pEffect", "string", "SMARTAMMO: Improved")
        self.assertEqual(self.last(kind="attack", node=self.GUN)[1]["isImpSmartAmmo"], 1)
        # A smart round that missed gets its second chance even from an empty magazine.
        self.h.set(self.GUN + ".ammo", "number", 0)
        self.h.E.missed = True
        self.last(kind="attack", node=self.GUN)

    def test_damage_uses_the_autofire_dice_after_autofire(self):
        _, _, roll = self.last(kind="damage", node=self.GUN)
        self.assertEqual(len(roll.aDice), 3)
        self.h.set(self.GUN + ".hasAutofired", "number", 1)
        _, _, roll = self.last(kind="damage", node=self.GUN)
        self.assertEqual(len(roll.aDice), 2)
        self.h.set(self.GUN + ".isidentified", "number", 0)
        self.h.set(self.GUN + ".nonid_name", "string", "Odd gun")
        self.assertEqual(self.last(kind="damage", node=self.GUN)[0], "[DAMAGE] Odd gun")
        self.fails("no damage", kind="damage", node=self.AMMO)

    def test_reload_takes_rounds_from_the_ammo(self):
        self.assertTrue(self.do(kind="reload", node=self.GUN)["ok"])
        v = self.h.E.DB.getValue
        self.assertEqual((v(self.GUN + ".ammo"), v(self.AMMO + ".count")), (25, 0))   # 5 + the 20 that were left
        self.fails("rounds left", kind="reload", node=self.GUN)
        self.h.set(self.AMMO + ".count", "number", 100)
        self.assertTrue(self.do(kind="reload", node=self.GUN)["ok"])
        self.assertEqual((v(self.GUN + ".ammo"), v(self.AMMO + ".count")), (40, 85))
        self.fails("already full", kind="reload", node=self.GUN)

    def test_skills_subskills_init_death_save_and_reputation(self):
        sk = self.CHAR + ".skillsCol.id-00001.listSkillSpecifics.id-00001"
        self.assertEqual(self.last(kind="skill", node=sk)[0], "[SKILL] Handgun(12)")
        self.assertEqual(self.last(kind="skill", node=self.arts)[0], "[SKILL] Judo(11)")   # the best one
        self.assertEqual(self.last(kind="skill", node=self.arts + ".listSubSkillSpecifics.id-00001")[0], "[SKILL] Karate(8)")
        self.assertEqual(self.last(kind="init")[0], "[Initiative] 0")
        self.assertEqual(self.last(kind="death")[0], "[Death Save]")
        self.assertEqual(self.last(kind="reputation")[0], "[Reputation]")
        self.assertEqual(self.last(kind="reputation", sub="facedown")[0], "[Facedown]")

    def test_luck_moves_to_the_next_check_and_back(self):
        s, v = self.h.set, self.h.E.DB.getValue
        s(self.CHAR + ".luckCurrent", "number", 6)
        self.assertTrue(self.do(kind="luck", value=4)["ok"])
        self.assertEqual((v(self.CHAR + ".luckBonus"), v(self.CHAR + ".luckCurrent")), (4, 2))
        self.assertTrue(self.do(kind="luck", value=1)["ok"])
        self.assertEqual((v(self.CHAR + ".luckBonus"), v(self.CHAR + ".luckCurrent")), (1, 5))
        self.fails("only 6 LUCK", kind="luck", value=7)
        self.fails("less than 0", kind="luck", value=-3)

    def test_moves_and_throwing(self):
        s = self.h.set
        m = self.CHAR + ".miscOptions.id-00001"
        s(m + ".name", "string", "Trip")
        s(m + ".selectedSkill", "string", "martialarts")
        s(m + ".dv", "number", 13)
        s(m + ".isAttack", "number", 1)
        desc, d, _ = self.last(kind="cprmove", node=m)
        self.assertEqual((desc, d["actionName"], d["targetDV"], d["isAttack"]), ("[SKILL] Judo(11)", "Trip", 13, True))
        self.fails("no damage", kind="damage", node=m)
        s(self.CHAR + ".bodyCurrent", "number", 7)
        s(m + ".isFlatDamage", "number", 1)
        self.assertEqual(self.last(kind="damage", node=m)[1]["BonusDamage"], 7)
        s(m + ".isSave", "number", 1)
        s(m + ".defenseSkill", "string", "Evasion")
        self.assertTrue(self.do(kind="cprmove", node=m)["ok"])
        self.assertEqual(self.h.T.rolls[len(self.h.T.rolls)].rRoll.sDesc, "[SAVE: Evasion vs DV 13]")
        s(self.CHAR + ".throwRange", "string", "dv7to12")
        s(self.CHAR + ".dv7to12", "number", 15)
        desc, d, _ = self.last(kind="throw")
        self.assertEqual((desc, d["isThrown"], d["targetDV"]), ("[SKILL] Athletics(10)", True, 15))
        self.fails("throw damage", kind="throw", sub="damage")
        s(self.CHAR + ".throwDmg", "dice", self.h._to_lua(["d6"] * 6))
        self.assertEqual(len(self.last(kind="throw", sub="damage")[2].aDice), 6)

    def test_role_abilities_and_programs(self):
        s = self.h.set
        c = self.CHAR + ".classes.id-00001"
        s(c + ".classType", "string", "class_netrunner")
        self.assertEqual(self.last(kind="cprrole", node=c, sub="eyedee")[0], "class_netrunner eyeDee")
        s(c + ".zapDmg", "dice", self.h._to_lua(["d6"]))
        self.assertEqual(self.last(kind="cprrole", node=c, sub="zapdamage")[1]["rollSpecificType"], "zap")
        self.fails("no such roll", kind="cprrole", node=c, sub="surgery")
        prog = c + ".linkedCyberdeck.programsHardware.id-00001"
        s(prog + ".name", "string", "Sword")
        s(prog + ".classType", "string", "anti_program")
        s(prog + ".atk", "number", 1)
        _, d, _ = self.last(kind="cprrole", node=prog, sub="use")
        self.assertEqual((d["rollSpecificType"], d["actionName"], d["attackBonus"]), ("attack", "Sword", 1))
        self.fails("no damage", kind="cprrole", node=prog, sub="damage")
        s(prog + ".classType", "string", "quickhack")
        s(prog + ".quickDv", "number", 9)
        self.assertEqual(self.last(kind="cprrole", node=prog, sub="use")[1]["targetDV"], 9)
        s(prog + ".classType", "string", "defender")
        self.fails("nothing to roll", kind="cprrole", node=prog, sub="use")
        m = self.CHAR + ".classes.id-00002"
        s(m + ".classType", "string", "class_medtech")
        s(m + ".surgerySkillBase", "number", 14)
        self.assertEqual(self.last(kind="cprrole", node=m, sub="surgery")[1]["skillInfo"][2], 14)
        a = m + ".abilities.id-00001"
        s(a + ".name", "string", "Streetwise")
        s(m + ".rank", "number", 4)
        desc, d, _ = self.last(kind="cprrole", node=a, sub="roll")
        self.assertEqual((desc, d["customRollName"], d["rank"]), ("class_custom nil", "Streetwise", 4))
        self.fails("isn't a role", kind="cprrole", node=self.GUN)

    def test_attack_at_a_chosen_range(self):
        """The sheet's range buttons: the DV for that range, without measuring on a map."""
        self.h.set(self.GUN + ".dv26to50", "number", 13)
        _, d, _ = self.last(kind="attack", node=self.GUN, range="26to50")
        self.assertEqual((d["targetDV"], d["nRange"]), (13, 26))
        self.assertNotIn("targetDV", self.last(kind="attack", node=self.GUN)[1])   # from the map
        self.fails("can't reach", kind="attack", node=self.GUN, range="401to800")
        self.fails("can't reach", kind="attack", node=self.GUN, range="nonsense")
        self.h.set(self.GUN + ".ammo", "number", 10)
        self.h.set(self.GUN + ".af0to6", "number", 20)
        self.assertEqual(self.last(kind="attack", node=self.GUN, sub="autofire", range="0to6")[1]["targetDV"], 20)
        # A weapon mod with other ranges counts first.
        mod = self.GUN + ".weaponMods.id-00001"
        self.h.set(mod + ".dv26to50", "number", 17)
        self.h.E.CommonRolls.checkForAltRange = self.h.lua.eval("function(E, s) return function() return E.DB.findNode(s) end end")(self.h.E, mod)
        self.assertEqual(self.last(kind="attack", node=self.GUN, range="26to50")[1]["targetDV"], 17)

    def test_changing_ammo_puts_the_rounds_back(self):
        s, v = self.h.set, self.h.E.DB.getValue
        new = self.CHAR + ".inventorylist.id-00003"
        s(new + ".gearType", "string", "item_ammo")
        self.fails("isn't ammo", kind="loadammo", node=self.GUN, value="id-00001")
        s(self.AMMO + ".gearType", "string", "item_ammo")
        self.assertTrue(self.do(kind="loadammo", node=self.GUN, value="id-00002")["ok"])   # already loaded
        self.assertEqual(v(self.GUN + ".ammo"), 5)
        self.assertTrue(self.do(kind="loadammo", node=self.GUN, value="id-00003")["ok"])
        self.assertEqual((v(self.GUN + ".ammoCycler"), v(self.GUN + ".ammo"), v(self.AMMO + ".count")), ("id-00003", 0, 25))
        # What's thrown: a grenade does 6d6.
        s(new + ".pEffect", "string", "EXPLOSIVES")
        self.assertTrue(self.do(kind="loadammo", value="id-00003")["ok"])
        self.assertEqual(v(self.CHAR + ".throwAmmoCycler"), "id-00003")
        self.assertEqual(len(self.last(kind="throw", sub="damage")[2].aDice), 6)
        self.assertTrue(self.do(kind="loadammo", value="")["ok"])
        self.fails("throw damage", kind="throw", sub="damage")

    def test_move_effects(self):
        m = self.CHAR + ".miscOptions.id-00002"
        self.h.set(m + ".name", "string", "Grab")
        self.fails("no effect", kind="cprmove", node=m, sub="effect")
        self.h.set(m + ".effectPattern", "string", "Grappled")
        self.h.E.EffectManager2 = self.h.lua.eval("""function() return { getEffectActionFor = function(rActor, s, n, sMod, sTarget)
            return { sType = "effect", sDesc = s .. "/" .. sMod, aDice = {}, nMod = 0 } end } end""")()
        self.assertTrue(self.do(kind="cprmove", node=m, sub="effect")["ok"])
        self.assertEqual(self.h.T.rolls[len(self.h.T.rolls)].rRoll.sDesc, "Grab; Grappled/inf")
        self.assertTrue(self.last(kind="cprmove", node=m, sub="critical")[1]["isCriticalInjuryDamage"])

    def test_maker(self):
        """A Tech's rolls, with the fields of a real character."""
        s = self.h.set
        c = self.CHAR + ".classes.id-00001"
        s(c + ".classType", "string", "class_tech")
        s(c + ".fieldExpActive", "number", 1)
        s(c + ".fieldExpRank", "number", 3)
        s(c + ".upgExpRank", "number", 2)
        for i, (cost, dv) in enumerate([("Costly", 13), ("Cheap/Everyday", 9)], 1):
            s(f"{c}.techDvCostList.id-0000{i}.cost", "string", cost)
            s(f"{c}.techDvCostList.id-0000{i}.dv", "number", dv)
        self.fails("no skill", kind="cprrole", node=c, sub="field", skill="cybertech")
        g = self.CHAR + ".skillsCol.id-00002.listSkillSpecifics."
        s(g + "id-00001.skillName", "string", "Cybertech")
        s(g + "id-00002.skillName", "string", "Air Vehicle Tech")
        _, d, _ = self.last(kind="cprrole", node=c, sub="field", skill="cybertech")
        self.assertEqual((d["techSkill"], d["SanitizedSkill"], d["techAbilityRank"], d["fieldExpMod"]), ("Cybertech", "cybertech", 3, 3))
        _, d, _ = self.last(kind="cprrole", node=c, sub="upgrade")
        self.assertEqual((d["targetDV"], d["techAbilityRank"], d["SanitizedSkill"], d["techExpertise"]),
                         (9, 2, "airvehicletech", "Upgrade Expertise"))
        s(c + ".priceCat", "string", "costlyDV")
        s(c + ".repairSkill", "string", "cybertech")
        _, d, _ = self.last(kind="cprrole", node=c, sub="invent")
        self.assertEqual((d["targetDV"], d["SanitizedSkill"], d["techExpertise"]), (13, "cybertech", "Invention Expertise"))

    def test_only_the_own_sheet(self):
        self.h.set("charsheet.id-00002.inventorylist.id-00001.name", "string", "Theirs")
        for kind in ("attack", "damage", "reload", "cprmove", "cprrole", "loadammo"):
            self.fails("does not belong", kind=kind, node="charsheet.id-00002.inventorylist.id-00001")

    def test_critical_dice_are_plain_d10s_in_chat(self):
        """A critical's second die is named "g10" or "r10" (a failure's is subtracted); devices get d10."""
        rec = self.h.E.TableLinkExport
        rec.rememberMessageDice(self.h._to_lua({"sender": "Ruven", "text": "crit", "dice": [
            {"type": "g10", "result": 10}, {"type": "r10", "result": -4}, {"type": "gd20", "result": 2}, {"type": "b6", "result": 1}]}))
        self.h.E.Comm.deliverChatMessage(self.h._to_lua({"sender": "Ruven", "text": "crit", "hasdice": True}))
        msg = self.h.events("chat")[-1]["msg"]
        self.assertEqual([d["type"] for d in msg["dice"]], ["d10", "d10", "d20", "d6"])
        self.assertEqual(msg["total"], 9)


class RequestedRollTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness()

    def request(self):
        rActor = self.h.E.ActorManager.resolveActor("charsheet.id-00001")
        rRoll = self.h._to_lua({"sType": "skill", "sDesc": "[SKILL] Stealth", "RR": True,
                                "aDice": [{"type": "d20"}], "nMod": 5})
        self.h.E.ManualRollManager.addRoll(rRoll, rActor, None)
        return self.h.events("rr")[-1]

    def test_prompt_roll_and_close(self):
        ev = self.request()
        self.assertEqual(ev["op"], "open")
        self.assertEqual(ev["actor"], "charsheet.id-00001")
        self.assertEqual(ev["dice"], "d20+5")
        cid = self.h.command("rr_roll", rr=ev["id"], actor="charsheet.id-00001")
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertTrue(list(self.h.T.manual.values())[-1].rolled)
        close = self.h.events("rr")[-1]
        self.assertEqual((close["op"], close["id"]), ("close", ev["id"]))
        again = self.h.command("rr_roll", rr=ev["id"])
        self.assertFalse(self.h.ack(again)["ok"])

    def test_wrong_actor_cannot_answer(self):
        ev = self.request()
        cid = self.h.command("rr_roll", rr=ev["id"], actor="charsheet.id-00002")
        self.assertFalse(self.h.ack(cid)["ok"])

    def test_list_reannounces(self):
        ev = self.request()
        self.h.command("rr_list")
        self.assertEqual(self.h.events("rr")[-1]["id"], ev["id"])


class ModifierKeyTests(unittest.TestCase):
    """The companion's wake-up key must not reach FGU's rolls (Shift = critical damage)."""

    def test_commands_wait_until_the_wake_up_key_is_released(self):
        h = Harness()
        h.T.shift = True                       # the nudge's key-down
        cid = h.command("ping")
        self.assertFalse([e for e in h.events("ack") if e["id"] == cid])
        wakeups = h.outbox()["wakeups"]
        h.T.shift = False                      # the key-up event
        h.E.TableLink.onWakeup()
        self.assertTrue(h.ack(cid)["ok"])
        self.assertGreater(h.outbox()["wakeups"], wakeups - 1)

    def test_a_held_ctrl_also_waits(self):
        h = Harness()
        h.T.control = True
        cid = h.command("ping")
        self.assertFalse([e for e in h.events("ack") if e["id"] == cid])
        h.T.control = False
        h.E.TableLink.onWakeup()
        self.assertTrue(h.ack(cid)["ok"])


class WakeFallbackTests(unittest.TestCase):
    """Commands also run when something other than the Shift nudge wakes FGU."""

    def setUp(self):
        self.h = Harness()
        self.h.T.time = 1000
        self.W = self.h.E.TableLinkWake

    def queue(self, ctype="ping"):
        """A command in the inbox, without the Shift nudge."""
        h = self.h
        h.cmd_seq += 1
        h.commands.append({"seq": h.cmd_seq, "id": f"c{h.cmd_seq}", "type": ctype})
        h.publish()
        return f"c{h.cmd_seq}"

    def acked(self, cid):
        return any(e["id"] == cid for e in self.h.events("ack"))

    def pings(self):
        return [(e.msg.type, e.user) for e in self.h.T.oobSent.values()]

    def test_activity_runs_commands_once_a_second_and_is_no_wakeup(self):
        h = self.h
        wakeups = h.outbox()["wakeups"]
        first = self.queue()
        self.W.onActivity()                    # e.g. the GM hovers over a window
        self.assertTrue(self.acked(first))
        second = self.queue()
        self.W.onActivity()                    # same second: the inbox isn't read again
        self.assertFalse(self.acked(second))
        h.T.time = 1001
        self.W.onActivity()
        self.assertTrue(self.acked(second))
        self.assertEqual(h.outbox()["wakeups"], wakeups)   # only nudges confirm the nudge
        self.assertEqual(h.outbox()["commandseq"], h.cmd_seq)
        self.assertEqual(h.outbox()["inboxsession"], h.session)

    def test_chat_from_a_command_does_not_poll_inside_the_poll(self):
        h = self.h
        cid = self.queue("chat")
        h.T.time = 1001
        self.W.onActivity()
        self.assertTrue(self.acked(cid))

    def test_a_held_modifier_waits(self):
        h = self.h
        h.T.shift = True
        cid = self.queue()
        self.W.onActivity()
        self.assertFalse(self.acked(cid))
        h.T.shift = False
        h.T.time = 1001
        self.W.onActivity()
        self.assertTrue(self.acked(cid))

    def test_tick_with_a_player_whose_tablelink_answers(self):
        h = self.h
        h.T.users = h.lua.table_from(["gm", "alice", "bob"])
        self.W.onActivity()
        self.assertEqual(self.pings(), [("tablelink_ping", "alice")])
        cid = self.queue()
        h.T.time = 1001
        h.T.oob["tablelink_pong"](h.lua.table_from({"type": "tablelink_pong", "user": "alice"}))
        self.assertTrue(self.acked(cid))      # the answer woke us, and the inbox was read
        self.assertEqual(self.pings()[-1], ("tablelink_ping", "alice"))   # and the next ping went out
        h.T.oob["tablelink_pong"](h.lua.table_from({"type": "tablelink_pong", "user": "alice"}))
        self.assertEqual(len(self.pings()), 3)  # it keeps going by itself
        self.assertIn("tick with alice", self.W.describe())

    def test_a_player_without_tablelink_is_skipped(self):
        h = self.h
        h.T.users = h.lua.table_from(["gm", "alice", "bob"])
        self.W.onActivity()
        self.W.onActivity()                   # alice hasn't answered: no second ping yet
        self.assertEqual(self.pings(), [("tablelink_ping", "alice")])
        h.T.time = 1002
        self.W.onActivity()
        self.assertEqual(self.pings()[-1], ("tablelink_ping", "bob"))

    def test_no_tick_without_the_companion_or_players(self):
        h = self.h
        self.W.onActivity()                   # nobody else connected
        self.assertEqual(self.pings(), [])
        h.T.users = h.lua.table_from(["gm", "alice"])
        h.T.inbox = json.dumps({"version": 1, "session": "c1", "updated": time.time(), "running": False,
                                "lastseq": 0, "commands": []})
        h.T.time = 1001
        self.W.onActivity()
        self.assertEqual(self.pings(), [])

    def test_player_fgu_answers_pings(self):
        h = Harness()
        h.E.Session.IsHost = False
        h.T.oob["tablelink_ping"](h.lua.table_from({"type": "tablelink_ping"}))
        self.assertEqual([(e.msg.type, e.user) for e in h.T.oobSent.values()], [("tablelink_pong", "")])


class LibraryTests(unittest.TestCase):
    """Only records players could open in FGU are listed, read or added."""

    def setUp(self):
        self.h = Harness()
        s, E = self.h.set, self.h.E
        # Campaign items: one shared, one not, one shared but unidentified
        s("item.id-00001.name", "string", "Shared Sword")
        s("item.id-00001.type", "string", "Weapon")
        s("item.id-00001.gmnotes", "string", "secret")
        E.DB.setPublic("item.id-00001", True)
        s("item.id-00002.name", "string", "GM Only Wand")
        s("item.id-00003.name", "string", "Cloak of Elvenkind")
        s("item.id-00003.nonid_name", "string", "Grey cloak")
        s("item.id-00003.nonid_notes", "string", "A soft grey cloak.")
        s("item.id-00003.isidentified", "number", 0)
        E.DB.setPublic("item.id-00003", True)
        # Module records: allowed module vs GM-only module
        s("spell.id-00001@PHB.name", "string", "Fire Bolt")
        s("spell.id-00001@PHB.level", "number", 0)
        s("spell.id-00002@DMG.name", "string", "Secret Spell")
        s("class.id-00001@PHB.name", "string", "Ranger")
        # Other record types players can see in CoreRPG's library
        s("npc.id-00001.name", "string", "Friendly Guide")
        E.DB.setPublic("npc.id-00001", True)
        s("npc.id-00002.name", "string", "Villain")
        s("encounter.id-00001.name", "string", "The Letter")
        E.DB.setPublic("encounter.id-00001", True)
        s("secret.id-00001.name", "string", "Hidden type record")
        E.DB.setPublic("secret.id-00001", True)
        s("image.id-00001.name", "string", "Map")
        E.DB.setPublic("image.id-00001", True)
        self.h.T.modules = self.h._to_lua({
            "PHB": {"name": "PHB", "displayname": "Player's Handbook", "permission": "allow"},
            "DMG": {"name": "DMG", "displayname": "Dungeon Master's Guide", "permission": "disallow"},
        })

    def index(self):
        cid = self.h.command("library_index")
        self.assertTrue(self.h.ack(cid)["ok"])
        ev = self.h.events("library")[-1]
        doc = json.loads(self.h.T.files["C:/FG/TableLink_library.json"])
        self.assertEqual(doc["lib"], ev["lib"])
        return doc

    def test_index_lists_only_player_visible_records(self):
        doc = self.index()
        names = {r["n"]: r for r in doc["records"]}
        self.assertEqual(set(names), {"Shared Sword", "Grey cloak", "Fire Bolt", "Ranger", "Friendly Guide", "The Letter"})
        self.assertEqual(names["Fire Bolt"]["m"], "Player's Handbook")
        self.assertEqual(names["Fire Bolt"]["lvl"], 0)
        self.assertEqual(names["Shared Sword"]["sub"], "Weapon")
        self.assertNotIn("sub", names["Grey cloak"])           # unidentified: no type either
        types = {t["type"]: t for t in doc["types"]}
        # Character-building types first, then the rest by name; hidden types, images and characters never.
        self.assertEqual([t["type"] for t in doc["types"]], ["item", "spell", "class", "npc", "story"])
        self.assertTrue(types["item"]["add"])
        self.assertFalse(types["class"]["add"])

    def record(self, path):
        cid = self.h.command("library_record", path=path)
        ack = self.h.ack(cid)
        if not ack["ok"]:
            return None
        doc = json.loads(self.h.T.files["C:/FG/TableLink_library_records.json"])
        rec = self.h.events("library_record")[-1]["rec"]
        return next(r for r in doc["records"] if r["rec"] == rec)

    def test_record_hides_gm_fields_and_unidentified_details(self):
        sword = self.record("item.id-00001")
        self.assertEqual(sword["v"]["name"], ["string", "Shared Sword"])
        self.assertNotIn("gmnotes", sword["v"])
        cloak = self.record("item.id-00003")
        self.assertEqual(cloak["v"]["name"], ["string", "Grey cloak"])
        self.assertEqual(cloak["v"]["notes"], ["formattedtext", "A soft grey cloak."])
        self.assertEqual(set(cloak["v"]), {"name", "notes", "isidentified"})

    def test_part_of_a_visible_record_can_be_read(self):
        """Sheet links can point inside a record, e.g. a class feature."""
        s = self.h.set
        s("class.id-00001@PHB.features.id-00002.name", "string", "Favored Enemy")
        s("class.id-00001@PHB.features.id-00002.text", "formattedtext", "<p>Hunter's Mark.</p>")
        s("item.id-00002.parts.id-00001.name", "string", "Wand tip")
        feature = self.record("class.id-00001.features.id-00002@PHB")
        self.assertEqual(feature["v"]["name"], ["string", "Favored Enemy"])
        self.assertEqual(feature["rtype"], "class")
        self.assertIsNone(self.record("item.id-00002.parts.id-00001"))    # inside an unshared record
        self.assertIsNone(self.record("class.id-00001.nothing@PHB"))       # no such node

    def test_records_of_unlisted_types_follow_fgu_rules(self):
        """Starfinder class features are a hidden type players reach by links."""
        s = self.h.set
        s("reference.classfeature.expertise@PHB.name", "string", "Additional Skill Expertise")
        s("reference.classfeature.secret@DMG.name", "string", "GM thing")
        s("notes.id-00001.name", "string", "Shared note")
        s("notes.id-00001.parts.id-00001.name", "string", "Part of a shared note")
        s("notes.id-00002.name", "string", "Private note")
        self.h.E.DB.setPublic("notes.id-00001", True)
        self.assertEqual(self.record("reference.classfeature.expertise@PHB")["v"]["name"],
                         ["string", "Additional Skill Expertise"])            # player-allowed module
        self.assertIsNone(self.record("reference.classfeature.secret@DMG"))   # GM-only module
        self.assertIsNotNone(self.record("notes.id-00001.parts.id-00001"))     # inside a shared record
        self.assertIsNone(self.record("notes.id-00002"))                      # not shared
        self.h.E.DB.setPublic("charsheet.id-00002", True)
        self.assertIsNone(self.record("charsheet.id-00002"))                   # live data: never

    def test_hidden_records_cannot_be_read(self):
        self.assertIsNone(self.record("item.id-00002"))
        self.assertIsNone(self.record("spell.id-00002@DMG"))
        self.assertIsNone(self.record("charsheet.id-00002"))     # not a library type
        self.assertIsNone(self.record("npc.id-00002"))           # not shared
        # A type the sidebar hides isn't listed, but a shared one opens from links (as in FGU).
        self.assertNotIn("secret.id-00001", [r["p"] for r in self.index()["records"]])
        self.assertIsNotNone(self.record("secret.id-00001"))
        self.assertEqual(self.record("npc.id-00001")["v"]["name"], ["string", "Friendly Guide"])

    def test_add_item_and_spell(self):
        cid = self.h.command("library_add", actor="charsheet.id-00001", source="item.id-00001")
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertEqual(self.h._py(self.h.T.transfer)["source"], "item.id-00001")
        self.assertEqual(self.h._py(self.h.T.transfer)["list"], "charsheet.id-00001.inventorylist")
        cid = self.h.command("library_add", actor="charsheet.id-00001", source="spell.id-00001@PHB", group="Spells")
        self.assertTrue(self.h.ack(cid)["ok"])
        self.assertEqual(self.h._py(self.h.T.addedPower),
                         {"class": "reference_spell", "source": "spell.id-00001@PHB",
                          "char": "charsheet.id-00001", "group": "Spells"})

    def share(self, path):
        node = self.h.E.DB.findNode(path)
        self.h.E.WindowMenuManager.performMenuShare(self.h._to_lua({"window": {}}))   # no node: ignored
        c = self.h.lua.table_from({"window": self.h.lua.table_from({"node": node})})
        self.h.E.WindowMenuManager.performMenuShare(c)

    def test_sharing_a_record_announces_a_handout(self):
        self.h.set("encounter.id-00002.name", "string", "Secret Letter")
        self.share("encounter.id-00002")
        ev = self.h.events("handout")[-1]
        self.assertEqual((ev["path"], ev["name"], ev["rtype"], ev["picture"]),
                         ("encounter.id-00002", "Secret Letter", "story", ""))
        # Pressing it again unshares: no new handout.
        self.share("encounter.id-00002")
        self.assertEqual(len(self.h.events("handout")), 1)
        self.assertFalse(self.h.E.DB.isPublic("encounter.id-00002"))

    def test_sharing_a_picture_announces_it(self):
        self.h.set("picture.id-00001.name", "string", "Wanted Poster")
        self.h.set("picture.id-00001.picture", "string", "images/wanted.png@Adventure")
        self.h.E.PictureManager.sendPictureShare(self.h.E.DB.findNode("picture.id-00001"))
        self.assertEqual(self.h._py(self.h.T.pictureShared), "picture.id-00001")    # FGU's own share still runs
        ev = self.h.events("handout")[-1]
        self.assertEqual((ev["name"], ev["picture"]), ("Wanted Poster", "images/wanted.png@Adventure"))

    def test_spells_are_only_addable_in_5e(self):
        self.h.T.ruleset = "SFRPG"
        doc = self.index()
        types = {t["type"]: t["add"] for t in doc["types"]}
        self.assertEqual((types["item"], types["spell"]), (True, False))
        cid = self.h.command("library_add", actor="charsheet.id-00001", source="spell.id-00001@PHB")
        self.assertFalse(self.h.ack(cid)["ok"])

    def test_cannot_add_hidden_or_non_addable_records(self):
        for source in ("item.id-00002", "spell.id-00002@DMG", "class.id-00001@PHB"):
            cid = self.h.command("library_add", actor="charsheet.id-00001", source=source)
            self.assertFalse(self.h.ack(cid)["ok"], source)
        cid = self.h.command("library_add", actor="combattracker.list.id-00004", source="item.id-00001")
        self.assertFalse(self.h.ack(cid)["ok"])


if __name__ == "__main__":
    unittest.main()
