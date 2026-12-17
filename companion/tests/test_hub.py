"""Companion tests: the hub against the fake FGU, through the real file formats."""

from __future__ import annotations

import asyncio
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tablelink.ctview import ct_view, health_status  # noqa: E402
from tablelink.devices import DeviceRegistry  # noqa: E402
from tablelink.fake_fgu import FakeFGU, demo_party, xml_to_tree  # noqa: E402
from tablelink.fgu_link import CommandInbox, OutboxReader  # noqa: E402
from tablelink.hub import Client, Hub  # noqa: E402
from tablelink.state import Store  # noqa: E402

RUVEN = "charsheet.id-00001"
GOBLIN = "combattracker.list.id-00003"
OGRE = "combattracker.list.id-00005"


class Rig:
    def __init__(self, tmp: Path, pin=None):
        self.fake = FakeFGU(tmp, demo_party())
        self.fake.start()
        self.inbox = CommandInbox(tmp)
        self.outbox = OutboxReader(tmp)
        self.registry = DeviceRegistry(tmp / "devices.json")
        layouts = {"5e": {"id": "5e", "rulesets": ["5E"]}, "generic": {"id": "generic"}}
        self.hub = Hub(self.inbox, self.outbox, self.registry, layouts, pin=pin)

    def step(self, n=3):
        """Let FGU and the hub exchange files a few times."""
        for _ in range(n):
            self.hub.poll_fgu()
            if self.fake.poll():
                self.fake.flush()
            self.hub.poll_fgu()

    def client(self, device_id="dev1", name="Tablet 1"):
        c = Client()
        self.hub.connect(c)
        self.hub.handle(c, {"t": "hello", "device_id": device_id, "name": name})
        return c


def last(c: Client, t: str):
    return [m for m in c.sent if m["t"] == t][-1]


def all_of(c: Client, t: str):
    return [m for m in c.sent if m["t"] == t]


@pytest.fixture
def rig(tmp_path):
    r = Rig(tmp_path)
    r.step()
    assert r.hub.synced
    return r


def test_welcome_without_pin(rig):
    c = rig.client()
    w = last(c, "welcome")
    assert w["device"]["name"] == "Tablet 1" and w["token"]
    assert last(c, "layouts")["pack"]["id"] == "5e"
    names = [ch["name"] for ch in last(c, "characters")["list"]]
    assert names == ["Brakka", "Ruven"]


def test_pin_pairing_and_token_reconnect(tmp_path):
    rig = Rig(tmp_path, pin="1234")
    rig.step()
    c = rig.client()
    assert last(c, "auth")["need"] == "pin"
    rig.hub.handle(c, {"t": "pair", "pin": "9999"})
    assert last(c, "auth")["error"] == "Wrong PIN"
    rig.hub.handle(c, {"t": "pair", "pin": "1234"})
    token = last(c, "welcome")["token"]
    c2 = Client()
    rig.hub.connect(c2)
    rig.hub.handle(c2, {"t": "hello", "device_id": "dev1", "name": "Tablet 1", "token": token})
    assert last(c2, "welcome")["device"]["id"] == "dev1"
    c3 = Client()
    rig.hub.connect(c3)
    rig.hub.handle(c3, {"t": "hello", "device_id": "dev1", "name": "x", "token": "stolen"})
    assert last(c3, "auth")["need"] == "pin"


def test_ct_view_hides_hidden_foes_and_their_hp(rig):
    c = rig.client()
    ct = last(c, "ct")["v"]
    paths = [e["path"] for e in ct["entries"]]
    assert OGRE not in paths
    goblin = next(e for e in ct["entries"] if e["path"] == GOBLIN)
    assert "hp" not in goblin and goblin["status"] == "Healthy"
    ruven = next(e for e in ct["entries"] if e["record"] == RUVEN)
    assert ruven["hp"]["total"] == 25
    assert [e["init"] for e in ct["entries"]] == sorted([e["init"] for e in ct["entries"]], reverse=True)


def test_claim_sends_tree_and_patches(rig):
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    assert last(c, "tree")["v"]["name"] == ["string", "Ruven"]
    rig.hub.handle(c, {"t": "cmd", "id": 1, "cmd": {"type": "set_value", "actor": RUVEN,
                                                     "path": RUVEN + ".hp.wounds", "vtype": "number", "value": 6}})
    assert last(c, "cmd_status")["state"] == "sent"
    rig.step()
    assert last(c, "cmd_status") == {"t": "cmd_status", "id": 1, "state": "ok", "error": None}
    ops = [op for m in all_of(c, "patch") for op in m["ops"]]
    assert {"op": "set", "path": RUVEN + ".hp.wounds", "v": ["number", 6]} in ops


def test_cannot_touch_other_characters(rig):
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig.hub.handle(c, {"t": "cmd", "id": 2, "cmd": {"type": "set_value", "path": "charsheet.id-00002.hp.wounds",
                                                     "vtype": "number", "value": 1}})
    assert last(c, "cmd_status")["state"] == "error"
    rig.hub.handle(c, {"t": "cmd", "id": 3, "cmd": {"type": "perform", "actor": "charsheet.id-00002", "kind": "init"}})
    assert last(c, "cmd_status")["state"] == "error"
    rig.hub.handle(c, {"t": "cmd", "id": 4, "cmd": {"type": "perform", "actor": RUVEN, "kind": "attack",
                                                     "node": "charsheet.id-00002.weaponlist.id-00001"}})
    assert "sheet" in last(c, "cmd_status")["error"]
    rig.hub.handle(c, {"t": "cmd", "id": 5, "cmd": {"type": "perform", "actor": RUVEN, "kind": "attack",
                                                     "node": RUVEN + ".weaponlist.id-00001", "targets": [OGRE]}})
    assert last(c, "cmd_status")["error"] == "Unknown target."


def test_attack_on_target_reaches_chat(rig):
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig.hub.handle(c, {"t": "cmd", "id": 7, "cmd": {"type": "perform", "actor": RUVEN, "kind": "attack",
                                                     "node": RUVEN + ".weaponlist.id-00001", "targets": [GOBLIN]}})
    rig.step()
    assert last(c, "cmd_status")["state"] == "ok"
    msg = last(c, "chat")["msgs"][-1]
    assert msg["sender"] == "Ruven"
    assert "[via Tablet 1]" in msg["text"] and "[at Goblin]" in msg["text"]
    sent = [m for m in json.loads(rig.inbox.path.read_text())["commands"] if m.get("type") == "perform"][-1]
    assert sent["device"] == "Tablet 1" and "time" in sent


def test_requested_roll_prompt_flow(rig):
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    other = rig.client("dev2", "Tablet 2")
    rig.hub.handle(c, {"t": "cmd", "id": 8, "cmd": {"type": "chat", "actor": RUVEN, "text": "/rr"}})
    rig.step()
    prompt = last(c, "rr")
    assert prompt["op"] == "open" and prompt["actor"] == RUVEN
    assert not all_of(other, "rr")
    rig.hub.handle(other, {"t": "cmd", "id": 9, "cmd": {"type": "rr_roll", "rr": prompt["id"]}})
    assert last(other, "cmd_status")["state"] == "error"
    rig.hub.handle(c, {"t": "cmd", "id": 10, "cmd": {"type": "rr_roll", "rr": prompt["id"]}})
    rig.step()
    assert last(c, "rr")["op"] == "close"
    assert "requested" in last(c, "chat")["msgs"][-1]["text"]


def test_resync_after_fgu_restart(rig, tmp_path):
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    restarted = FakeFGU(tmp_path, demo_party())
    restarted.store.put(RUVEN + ".name", ["string", "Ruven II"])
    restarted.start()
    rig.fake = restarted
    rig.hub.poll_fgu()      # sees the new session (and its startup snapshot)
    assert rig.hub.synced
    assert last(c, "tree")["v"]["name"] == ["string", "Ruven II"]


def test_journal_gap_requests_snapshot(rig):
    for i in range(500):   # more than the journal holds, without the hub reading
        rig.fake.set(RUVEN + ".exp", "number", i)
    rig.fake.flush()
    rig.hub.poll_fgu()
    assert not rig.hub.synced
    rig.step()
    assert rig.hub.synced
    assert rig.hub.store.value(RUVEN + ".exp") == 499


def test_command_timeout(rig):
    now = [1000.0]
    rig.hub.clock = lambda: now[0]
    c = rig.client()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig.hub.handle(c, {"t": "cmd", "id": 11, "cmd": {"type": "perform", "actor": RUVEN, "kind": "init"}})
    now[0] += 30
    rig.hub.tick()
    assert "active window" in last(c, "cmd_status")["error"]


def test_health_status():
    assert health_status(10, 0) == "Healthy"
    assert health_status(10, 3) == "Moderate"
    assert health_status(10, 10) == "Dying"


def test_xml_loader_types():
    import xml.etree.ElementTree as ET
    el = ET.fromstring('<c><name type="string">A</name><hp><total type="number">7</total></hp>'
                       '<link type="windowreference"><class>npc</class><recordname>npc.id-1</recordname></link></c>')
    assert xml_to_tree(el) == {"name": ["string", "A"], "hp": {"total": ["number", 7]},
                               "link": ["windowreference", ["npc", "npc.id-1"]]}


def test_store_empty_list_is_node():
    s = Store()
    s.put("a.b", [])
    s.put("a.b.c", ["number", 1])
    assert s.value("a.b.c") == 1
    assert ct_view(s) == {"round": 0, "entries": []}


def test_websocket_round_trip(tmp_path):
    from websockets.asyncio.client import connect

    from tablelink.server import run_server

    rig = Rig(tmp_path)
    rig.step()
    # A free port: a fixed one can belong to something else on the machine.
    import socket
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]

    async def go():
        server = asyncio.create_task(run_server(rig.hub, "127.0.0.1", port))
        await asyncio.sleep(0.2)
        try:
            async with connect(f"ws://127.0.0.1:{port}") as ws:
                await ws.send(json.dumps({"t": "hello", "device_id": "d", "name": "WS"}))
                got = [json.loads(await asyncio.wait_for(ws.recv(), 5)) for _ in range(6)]
                assert got[0]["t"] == "welcome"
                assert {m["t"] for m in got} >= {"layouts", "characters", "ct", "chat", "loot"}
        finally:
            server.cancel()

    asyncio.run(go())


def test_savage_worlds_ct_groups_cards_and_wounds():
    """Savage Worlds: combatants in groups, ordered by the group's action card;
    wounds/fatigue instead of hit points, counted only for friends."""
    s = Store()
    g = "combattracker.combatantgroups"
    s.put(g, {
        "id-00001": {
            "initiative": {"value": ["string", "king"], "suit": ["string", "spades"]},
            "combatants": {"id-00001": {
                "name": ["string", "Test"], "friendfoe": ["string", "friend"], "shaken": ["number", 1],
                "main": {"wounds": ["number", -2], "fatigue": ["number", 1]},
                "link": ["windowreference", ["charsheet", RUVEN]], "tokenvis": ["number", 0],
                "targets": {"id-1": {"noderef": ["string", f"{g}.id-00002.combatants.id-00001"]}},
            }},
        },
        "id-00002": {
            "initiative": {"value": ["string", "joker"], "colour": ["string", "Red"]},
            "combatants": {"id-00001": {
                "name": ["string", "Bear"], "friendfoe": ["string", "foe"], "main": {"wounds": ["number", 1]},
            }},
        },
        "id-00003": {
            "initiative": {"value": ["string", "king"], "suit": ["string", "hearts"]},
            "combatants": {"id-00001": {"name": ["string", "Wolf"], "friendfoe": ["string", "friend"]}},
        },
    })
    view = ct_view(s)
    assert [(e["name"], e.get("initText")) for e in view["entries"]] == [
        ("Bear", "Joker"), ("Test", "K♠"), ("Wolf", "K♥")]
    bear, test, wolf = view["entries"]
    assert bear["status"] == "Wounded" and "hp" not in bear
    assert test["status"] == "Shaken · 2 wounds · 1 fatigue"
    assert test["pc"] and test["path"] == f"{g}.id-00001.combatants.id-00001"
    assert test["targets"] == [bear["path"]]
    assert "hp" not in test   # no hit points in Savage Worlds
    # Incapacitated is stored as "inc" (seen in a real campaign).
    s.put(f"{g}.id-00002.combatants.id-00001.inc", ["number", 1])
    assert ct_view(s)["entries"][0]["status"] == "Incapacitated · Wounded"


def test_ct_without_hit_points_shows_the_status():
    """Traveller's CT entry has no hit points: no empty HP, the condition shows."""
    s = Store()
    s.put("combattracker.list.id-00001", {
        "name": ["string", "Atlas"], "friendfoe": ["string", "friend"], "status": ["string", "Light"],
        "link": ["windowreference", ["charsheet", RUVEN]]})
    e = ct_view(s)["entries"][0]
    assert "hp" not in e and e["status"] == "Light"


def test_savage_worlds_companion_can_be_claimed(rig):
    g = "combattracker.combatantgroups.id-00009.combatants.id-00001"
    rig.hub.store.put(g, {"name": ["string", "Wolf"], "friendfoe": ["string", "friend"],
                          "link": ["windowreference", ["npc", ""]]})
    assert rig.hub.claimable(g)
    assert g in [c["path"] for c in rig.hub.characters()["companions"]]


def test_pf2_ct_hit_points_and_ac():
    """Pathfinder 2E: total hit points in "hp", the final AC in "ac_final"."""
    s = Store()
    s.put("combattracker.list.id-00001", {
        "name": ["string", "Flanders"], "friendfoe": ["string", "friend"], "hp": ["number", 13],
        "wounds": ["number", 4], "ac": ["number", 15], "ac_final": ["number", 17],
        "link": ["windowreference", ["charsheet", RUVEN]]})
    e = ct_view(s)["entries"][0]
    assert e["hp"]["total"] == 13 and e["hp"]["wounds"] == 4
    assert e["ac"] == 17
    assert e["status"] == "Moderate"


def test_cyberpunk_ct_hit_points_left_and_wound_states():
    """Cyberpunk RED stores the hit points left; foes only show their wound state."""
    s = Store()
    def entry(n, cur, **kw):
        s.put(f"combattracker.list.id-0000{n}", {
            "name": ["string", f"E{n}"], "hpCurrent": ["number", cur], "hpMax": ["number", 35],
            "initresult": ["number", 20 - n], "friendfoe": ["string", "foe"],
            **{k: ["string", v] for k, v in kw.items()}})
    entry(1, 30, friendfoe="friend")
    entry(2, 35)
    entry(3, 18)
    entry(4, 17, health="Healthy")   # FGU's own text can be out of date
    entry(5, 0)
    entry(6, 0, health="Rezzed")
    es = ct_view(s)["entries"]
    assert es[0]["hp"] == {"total": 35, "wounds": 5, "temp": None}
    assert all("hp" not in e for e in es[1:])
    assert [e["status"] for e in es] == ["Lightly Wounded", "Healthy", "Lightly Wounded", "Seriously Wounded",
                                        "Mortally Wounded", "Derezzed"]


def test_daggerheart_ct_nested_hit_points():
    """Daggerheart nests the CT's hit points: hp.total, hp.wounds."""
    s = Store()
    s.put("combattracker.list.id-00001", {
        "name": ["string", "Rowan"], "friendfoe": ["string", "friend"],
        "hp": {"total": ["number", 6], "wounds": ["number", 2]},
        "stress": {"total": ["number", 6], "wounds": ["number", 1]},
        "link": ["windowreference", ["charsheet", RUVEN]]})
    e = ct_view(s)["entries"][0]
    assert e["hp"]["total"] == 6 and e["hp"]["wounds"] == 2


def restart(tmp_path, campaign, campaign_id="", keep_hello=False, characters=None):
    """FGU loads a campaign, then the companion starts and a device rejoins
    before FGU has answered."""
    rig = Rig(tmp_path)
    rig.fake.campaign, rig.fake.campaign_id = campaign, campaign_id
    if not keep_hello:   # a long session: "hello" dropped out of the journal
        rig.fake.events = [e for e in rig.fake.events if '"hello"' not in e]
    if characters is not None:
        rig.fake.store.put("charsheet", characters)
    rig.fake.flush()
    rig.hub.poll_fgu()
    assert not rig.hub.synced
    c = Client()
    rig.hub.connect(c)
    dev = rig.registry.get("dev1")
    rig.hub.handle(c, {"t": "hello", "device_id": "dev1", "name": "Tablet 1", "token": dev.token if dev else ""})
    return rig, c


def test_saved_characters_wait_until_the_campaign_is_known(tmp_path):
    rig, c = restart(tmp_path, "A", "a1")
    rig.step()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})

    # The same campaign: nothing until FGU answers, then the character is back.
    rig, c = restart(tmp_path, "A", "a1")
    assert last(c, "welcome")["actors"] == [] and last(c, "characters")["list"] == []
    assert not all_of(c, "tree")
    rig.step()
    assert last(c, "actors")["actors"] == [RUVEN] and last(c, "tree")["path"] == RUVEN
    assert last(c, "characters")["list"]
    assert last(c, "status")["campaign_id"] == "a1"

    # Another campaign, with the same name and characters: never handed over.
    rig, c = restart(tmp_path, "A", "b2")
    assert last(c, "welcome")["actors"] == []
    rig.step()
    assert not any(m["actors"] for m in all_of(c, "actors")) and not all_of(c, "tree")
    assert rig.registry.get("dev1").actors == []
    assert all(not ch["holders"] for ch in last(c, "characters")["list"])


def test_without_an_id_the_campaign_name_decides(tmp_path):
    rig, c = restart(tmp_path, "A")
    rig.step()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig, c = restart(tmp_path, "A")
    rig.step()
    assert last(c, "actors")["actors"] == [RUVEN]
    for other in ("", "B"):   # one we can't name isn't trusted either
        rig, c = restart(tmp_path, "A")
        rig.step()
        rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
        rig, c = restart(tmp_path, other)
        rig.step()
        assert rig.registry.get("dev1").actors == [], other


def test_a_character_that_is_gone_is_freed(tmp_path):
    rig, c = restart(tmp_path, "A", "a1")
    rig.step()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig, c = restart(tmp_path, "A", "a1", characters={"id-00099": {"name": ["string", "Newcomer"]}})
    rig.step()
    assert rig.registry.get("dev1").actors == []
    assert [ch["name"] for ch in last(c, "characters")["list"]] == ["Newcomer"]


def test_switching_campaign_while_playing_frees_the_character(rig):
    c = rig.client()
    rig.fake.campaign, rig.fake.campaign_id = "A", "a1"
    rig.fake.start()
    rig.step()
    rig.hub.handle(c, {"t": "claim", "actor": RUVEN})
    rig.fake.start()   # the GM reloads the same campaign
    rig.step()
    assert last(c, "actors")["actors"] == [RUVEN]
    rig.fake.campaign, rig.fake.campaign_id = "B", "b2"
    rig.fake.start()
    rig.step()
    assert last(c, "actors")["actors"] == []
