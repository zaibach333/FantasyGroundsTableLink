"""The companion's core: keeps the FGU mirror, talks to devices, forwards commands.

Networking lives in server.py; this module only sees `Client` objects with a
non-blocking send(), so it can be tested without sockets.
"""

from __future__ import annotations

import base64
import itertools
import logging
import re
import time
from collections import deque
from dataclasses import dataclass, field
from typing import Any, Callable

from . import __version__
from .ctview import ct_entries, ct_view, is_ct_entry_path, link_record, visible_ct_paths
from .devices import Device, DeviceRegistry
from .fgu_link import CommandInbox, OutboxReader
from .images import ImageResolver
from .library import LibraryCache, links_in, pictures_in
from .state import Store, is_leaf, split, under

log = logging.getLogger("tablelink")

PROTOCOL_VERSION = 1
SYNC_ROOTS = ["charsheet", "combattracker"]          # needed before devices can act
REQUEST_ROOTS = ["charsheet", "combattracker", "partysheet"]
LOOT_PATH = "partysheet.treasureparcelitemlist"
CHAT_HISTORY = 200
HANDOUTS_KEPT = 20
COMMAND_TIMEOUT = 20.0
RESYNC_RETRY = 5.0
RELEASE_AFTER_DISCONNECT = 60.0   # free a device's characters if it doesn't come back
FORWARDED_KINDS = {"attack", "damage", "power", "skill", "save", "check", "init", "death", "dice",
                   "cast", "npcpower", "npcskill", "spell", "miscaction", "shapeshift",
                   "cprmove", "cprrole", "reload", "throw", "reputation", "luck", "loadammo"}


VIA_RE = re.compile(r"\[via ([^\[\]]+)\]\s*$")


def clean_device_name(name: str) -> str:
    """Like the extension's cleanDeviceName: no brackets or newlines, 40 chars."""
    s = re.sub(r"[\[\]\r\n]", "", str(name or "device"))[:40]
    return s or "device"


def roll_tag(text: str) -> str:
    """The device a roll came from: "Stealth ... [via Tablet 1]" -> "Tablet 1"."""
    m = VIA_RE.search(text)
    return m.group(1) if m else ""


class Client:
    """One connected device. server.py subclasses this with a real socket."""

    def __init__(self) -> None:
        self.device: Device | None = None
        self.pending_pair: dict | None = None
        self.sent: list[dict] = []     # used by tests
        self.last_actors: list[str] = []   # the actors this device was last told it controls

    def send(self, msg: dict) -> None:
        self.sent.append(msg)

    @property
    def authed(self) -> bool:
        return self.device is not None


@dataclass
class PendingCommand:
    client: Client
    client_id: Any
    created: float = field(default_factory=time.time)


def _v(node: Any, key: str, default: Any = None) -> Any:
    x = node.get(key) if isinstance(node, dict) else None
    return x[1] if is_leaf(x) else default


def is_companion_entry(entry: Any) -> bool:
    """A friendly, non-PC combat tracker entry a player may control (familiar, pet, summon).
    Shapeshifted forms (Polymorphism) belong to their character and aren't listed."""
    if not isinstance(entry, dict) or _v(entry, "friendfoe") != "friend":
        return False
    if _v(entry, "polymorphism_originator"):
        return False
    link = _v(entry, "link")
    record = link[1] if isinstance(link, list) and len(link) == 2 else ""
    return not str(record).startswith("charsheet.")


def companion_key(entry: Any) -> str:
    """What a companion is remembered by across encounters: its NPC record
    (each new CT entry links the same record), or its name as a fallback."""
    record = link_record(entry) if isinstance(entry, dict) else ""
    if not record:
        src = _v(entry, "sourcelink")
        record = src[1] if isinstance(src, list) and len(src) == 2 else ""
    return record or f"name:{_v(entry, 'name', '')}"


class Hub:
    def __init__(self, inbox: CommandInbox, outbox: OutboxReader, registry: DeviceRegistry,
                 layouts: dict[str, dict], pin: str | None = None, server_name: str = "TableLink",
                 clock: Callable[[], float] = time.time, images: ImageResolver | None = None):
        self.inbox = inbox
        self.outbox = outbox
        self.registry = registry
        self.layouts = layouts
        self.pin = pin
        self.server_name = server_name
        self.share_url = ""          # the -Web companion's link for browsers (apps can show it as a QR code)
        self.clock = clock
        self.images = images
        self.store = Store()
        self.clients: list[Client] = []
        self.synced = False
        self.resync_requested_at: float | None = None
        self.ruleset = ""
        self.kinds: list[str] = []
        self.chat: deque[dict] = deque(maxlen=CHAT_HISTORY)
        self.prompts: dict[str, dict] = {}       # open Requested Rolls / manual dice prompts by id
        self.actor_actions: dict[str, dict] = {}  # NPC actor -> parsed abilities per power
        self.pending: dict[str, PendingCommand] = {}
        self._ids = itertools.count(1)
        self._ct_last: dict | None = None
        self._chars_last: dict | None = None
        self._loot_last: list | None = None
        self._release_at: dict[str, float] = {}   # device id -> when to free its characters
        self.action_texts: dict[str, dict] = {}   # actor -> {node path(#part): text}
        self.shape_info: dict[str, list] = {}     # character -> Polymorphism filters
        self._texts_due: dict[str, float] = {}    # actor -> when to ask FGU for fresh texts
        self.library = LibraryCache(outbox.path.parent)
        self._library_waiters: set[Client] = set()
        self._record_waiters: dict[str, set[Client]] = {}
        self._record_cmds: dict[str, str] = {}      # library_record command id -> path
        self._followable: dict[Client, set[str]] = {}   # records a device may open via links it was shown
        self._record_pictures: dict[Client, set[str]] = {}   # images in records a device was shown
        self.handouts: deque[dict] = deque(maxlen=HANDOUTS_KEPT)   # records/pictures the GM shared
        self.campaign = ""                  # the campaign FGU has loaded ('' if unknown)
        self._hello_campaign = ""           # its name, when FGU's hello said it
        self._campaign_session: str | None = None
        self.campaign_id = ""               # its own id ('' from older extensions)
        self._campaign_pending = True       # work out the campaign at the next sync
        self._status_last: dict | None = None
        self._first_poll = True

    # ------------------------------------------------------------------ FGU side

    def poll_fgu(self) -> None:
        events, resync = self.outbox.poll()
        if self._first_poll:
            # Written before we started, perhaps by an earlier FGU run with
            # another campaign: ask for a snapshot instead of trusting that one.
            self._first_poll = False
            events = [e for e in events if e.get("type") != "snapshot"]
        if self.outbox.ruleset and self.outbox.ruleset != self.ruleset:
            self.ruleset = self.outbox.ruleset
            for c in self.authed_clients():
                self.send_layouts(c)
        if self.outbox.kinds is not None and self.outbox.kinds != self.kinds:
            self.set_kinds(self.outbox.kinds)
        if resync:
            if self.synced:
                log.info("FGU session changed or journal gap; resyncing.")
            self.synced = False
            self.prompts.clear()
            if self.outbox.session != self._campaign_session:
                # FGU (re)loaded a campaign, maybe another one.
                self._campaign_session = self.outbox.session
                self._hello_campaign = ""
                self._campaign_pending = True
        self.handle_events(events)
        if not self.synced:
            self.request_resync()
        elif self._campaign_pending:
            self.settle_campaign()
            self.refresh_actor_sets()
            self.broadcast_characters(force=True)
        self.tick()
        self.broadcast_status()

    def request_resync(self) -> None:
        now = self.clock()
        if self.resync_requested_at and now - self.resync_requested_at < RESYNC_RETRY:
            return
        self.resync_requested_at = now
        self.send_fgu({"type": "snapshot", "paths": REQUEST_ROOTS, "reason": "companion"})
        self.send_fgu({"type": "rr_list"})

    def send_fgu(self, cmd: dict) -> None:
        cmd.setdefault("id", f"s{next(self._ids)}")
        self.inbox.send(cmd)

    def handle_events(self, events: list[dict]) -> None:
        patches: dict[Client, list[dict]] = {}
        ct_dirty = chars_dirty = loot_dirty = False
        for ev in events:
            etype = ev.get("type")
            if etype == "snapshot":
                if self.load_snapshot(ev):
                    ct_dirty = chars_dirty = loot_dirty = True
            elif etype in ("set", "add", "del"):
                path = str(ev.get("path") or "")
                if not self.synced or not path:
                    continue
                if etype == "del":
                    self.store.delete(path)
                elif etype == "add":
                    if self.store.get(path) is None:
                        self.store.put(path, ev.get("v") or {})
                else:
                    self.store.put(path, ev.get("v"))
                parts = split(path)
                if parts[:1] == ["combattracker"]:
                    ct_dirty = True
                    # an entry, or one of its fields (Savage Worlds: two levels deeper)
                    chars_dirty = chars_dirty or len(parts) <= (6 if parts[1:2] == ["combatantgroups"] else 4)
                if parts[:1] == ["charsheet"] and (len(parts) <= 2 or parts[2:] in (["name"], ["token"])):
                    chars_dirty = True
                if under(path, LOOT_PATH):
                    loot_dirty = True
                op = {"op": etype, "path": path}
                if etype != "del":
                    op["v"] = self.store.get(path)
                for c in self.authed_clients():
                    if any(under(path, a) for a in c.last_actors):
                        patches.setdefault(c, []).append(op)
                for a in self.claimed_actors():
                    if under(path, a):
                        self.request_texts(a, delay=1.5)
            elif etype == "chat":
                self.on_chat(ev.get("msg") or {})
            elif etype == "ack":
                self.on_ack(ev)
            elif etype == "rr":
                self.on_prompt(ev)
            elif etype == "actor_actions":
                self.on_actor_actions(ev)
            elif etype == "action_texts":
                self.on_action_texts(ev)
            elif etype == "shape_info":
                self.on_shape_info(ev)
            elif etype == "library":
                self.on_library_index(ev)
            elif etype == "library_record":
                self.on_library_record(ev)
            elif etype == "handout":
                self.on_handout(ev)
            elif etype == "hello":
                self.ruleset = str(ev.get("ruleset") or self.ruleset)
                if ev.get("kinds"):
                    self.set_kinds([str(k) for k in ev["kinds"]])
                self._hello_campaign = str(ev.get("campaign") or "")
                self._campaign_pending = True
        for c, ops in patches.items():
            c.send({"t": "patch", "ops": ops})
        if ct_dirty:
            self.broadcast_ct()
            self.refresh_actor_sets()
        if chars_dirty:
            self.broadcast_characters()
        if loot_dirty:
            self.broadcast_loot()

    def load_snapshot(self, ev: dict) -> bool:
        doc = self.outbox.read_snapshot()
        if not doc or doc.get("snap") != ev.get("snap"):
            # A newer snapshot overwrote this one; its own event follows in the journal.
            return False
        roots = set()
        for item in doc.get("items") or []:
            path = str(item.get("path") or "")
            if not path:
                continue
            if "v" in item and item["v"] is not None:
                self.store.put(path, item["v"])
            else:
                self.store.delete(path)
            roots.add(path)
        if set(SYNC_ROOTS) <= roots and not self.synced:
            self.synced = True
            self.resync_requested_at = None
            log.info("Synced with FGU (%s): %d characters.", self.ruleset or "unknown ruleset",
                     len(self.store.children("charsheet")))
            self.settle_campaign()
            self.broadcast_characters(force=True)   # devices that joined meanwhile got none
        for c in self.authed_clients():
            for actor in c.last_actors:
                if any(under(actor, r) for r in roots):
                    self.send_tree(c, actor)
        for actor in self.claimed_actors():
            self.request_texts(actor)
            self.request_extras(actor)
        self.refresh_actor_sets()
        return True

    def settle_campaign(self) -> None:
        """After syncing with a new FGU session: find out which campaign is
        loaded. Image keys (portrait_id-00001_token) and character paths
        (charsheet.id-00001) mean other things in another campaign, so a
        change frees everyone's characters and drops what was cached. Until
        this has run, devices that join get no characters (see welcome)."""
        self._campaign_pending = False
        name = self.outbox.campaign or self._hello_campaign
        campaign_id = self.outbox.campaign_id
        if self.images:
            self.images.reset(name)
            if not self.images.campaign:
                self.images.guess_campaign({k: str(_v(n, "name", "") or "")
                                            for k, n in self.store.children("charsheet").items()
                                            if isinstance(n, dict)})
            name = self.images.campaign or name
        changed = name != self.campaign or (self.campaign_id and campaign_id != self.campaign_id)
        self.campaign, self.campaign_id = name, campaign_id
        if self.registry.set_campaign(name, campaign_id):
            log.info("Campaign changed to %s; freeing everyone's characters.", name or "(unknown)")
            for dev in list(self.registry.devices.values()):
                self.release_all(dev, notify=False)
            self._release_at.clear()
        # Characters that no longer exist can't be played either.
        for dev in self.registry.devices.values():
            for a in [a for a in dev.actors if a.startswith("charsheet.") and self.store.get(a) is None]:
                self.registry.release(dev, a)
        if changed and (name or campaign_id):
            self.chat.clear()
            self.handouts.clear()
            self.actor_actions.clear()
            self.action_texts.clear()
            self.shape_info.clear()
            self._followable.clear()
            self._record_pictures.clear()
            self.library = LibraryCache(self.outbox.path.parent)
            for c in self.authed_clients():
                c.send({"t": "chat", "msgs": [], "history": True})
                c.send({"t": "handouts", "list": []})
        self.broadcast_status()

    def broadcast_status(self) -> None:
        """Tell devices when FGU connects, syncs or changes campaign."""
        st = self.status()
        if st == self._status_last:
            return
        self._status_last = st
        for c in self.authed_clients():
            c.send({"t": "status", **st})

    def tag_for(self, dev: Device) -> str:
        """The name FGU tags this device's rolls with ("[via NAME]"); made
        unique when two devices share a name, so results go to the right one."""
        name = clean_device_name(dev.name)
        if any(d.id != dev.id and clean_device_name(d.name) == name for d in self.registry.devices.values()):
            name = clean_device_name(f"{dev.name[:33]} ({dev.id[:4]})")
        return name

    def for_client(self, c: Client, msg: dict) -> dict:
        """A chat message as this device sees it: "mine" when its own roll."""
        tag = roll_tag(str(msg.get("text") or ""))
        if tag and c.device and tag == self.tag_for(c.device):
            return {**msg, "mine": True}
        return msg

    def on_chat(self, msg: dict) -> None:
        if msg.get("secret"):
            return
        self.chat.append(msg)
        for c in self.authed_clients():
            c.send({"t": "chat", "msgs": [self.for_client(c, msg)]})

    def on_ack(self, ev: dict) -> None:
        path = self._record_cmds.pop(str(ev.get("id")), None)
        if path is not None and not ev.get("ok"):
            # FGU wouldn't show it to players (not shared, or a GM-only module).
            self.library.record_requests.pop(path, None)
            for c in self._record_waiters.pop(path, set()):
                if c in self.clients and c.authed:
                    c.send({"t": "library_record", "path": path, "missing": True})
            return
        p = self.pending.pop(str(ev.get("id")), None)
        if not p:
            return
        state = "ok" if ev.get("ok") else "error"
        p.client.send({"t": "cmd_status", "id": p.client_id, "state": state, "error": ev.get("error")})

    def on_prompt(self, ev: dict) -> None:
        pid = str(ev.get("id") or "")
        actor = str(ev.get("actor") or "")
        if ev.get("op") == "open":
            prompt = {"id": pid, "actor": actor, "desc": ev.get("desc", ""), "dice": ev.get("dice", ""),
                      "rolltype": ev.get("rolltype", ""), "slots": list(ev.get("slots") or []),
                      "manual": bool(ev.get("manual"))}
            self.prompts[pid] = prompt
            msg = {"t": "rr", "op": "open", **prompt}
        else:
            self.prompts.pop(pid, None)
            msg = {"t": "rr", "op": "close", "id": pid, "actor": actor}
        for c in self.authed_clients():
            if actor in c.last_actors:
                c.send(msg)

    def on_actor_actions(self, ev: dict) -> None:
        actor = str(ev.get("actor") or "")
        powers = ev.get("powers")
        if not isinstance(powers, dict):
            powers = {}
        self.actor_actions[actor] = powers
        for c in self.authed_clients():
            if actor in c.last_actors:
                c.send({"t": "actor_actions", "actor": actor, "powers": powers})

    def claimed_actors(self) -> set[str]:
        return {a for c in self.authed_clients() for a in c.last_actors}

    def actors_of(self, dev: Device | None) -> list[str]:
        """Everything a device controls: the actors it took, plus the shapeshifted
        forms (Polymorphism) of its characters and the companions linked to them."""
        if not dev:
            return []
        out = list(dev.actors)
        base = set(dev.actors)
        for path, entry, _ in ct_entries(self.store):
            if path in base:
                continue
            originator = _v(entry, "polymorphism_originator")
            if originator and originator in base:
                out.append(path)
            elif is_companion_entry(entry) and self.registry.links.get(companion_key(entry)) in base:
                out.append(path)
        return out

    def refresh_actor_sets(self) -> None:
        for c in self.authed_clients():
            self.refresh_client(c)

    def refresh_client(self, c: Client, force: bool = False) -> None:
        """Tell a device when its actors change (a form appears, a linked companion
        joins combat...) and send it what it needs for the new ones."""
        new = self.actors_of(c.device)
        if self._campaign_pending:   # maybe another campaign: nothing new until we know
            new = [a for a in new if a in c.last_actors]
        if new == c.last_actors and not force:
            return
        added = [a for a in new if a not in c.last_actors]
        c.last_actors = new
        c.send({"t": "actors", "actors": new})
        for actor in added:
            self.actor_added(c, actor)
        self.update_device_summary()

    def actor_added(self, c: Client, actor: str) -> None:
        self.send_tree(c, actor)
        if actor in self.action_texts:
            c.send({"t": "action_texts", "actor": actor, "texts": self.action_texts[actor]})
        else:
            self.request_texts(actor)
        if actor in self.actor_actions:
            c.send({"t": "actor_actions", "actor": actor, "powers": self.actor_actions[actor]})
        if actor in self.shape_info:
            c.send({"t": "shape_info", "actor": actor, "filters": self.shape_info[actor]})
        self.request_extras(actor)
        for p in self.prompts.values():
            if p["actor"] == actor:
                c.send({"t": "rr", "op": "open", **p})

    def request_extras(self, actor: str) -> None:
        """NPC abilities for creatures; Polymorphism forms for characters (if loaded)."""
        if not self.synced:
            return
        if actor.startswith("combattracker."):
            self.send_fgu({"type": "actor_actions", "actor": actor})
        elif actor.startswith("charsheet.") and "shapeshift" in self.kinds:
            self.send_fgu({"type": "shape_info", "actor": actor})

    def set_kinds(self, kinds: list[str]) -> None:
        """FGU's supported action kinds changed (or we learned them late): tell
        devices, and ask for anything that depends on them (Polymorphism forms)."""
        gained_shapes = "shapeshift" in kinds and "shapeshift" not in self.kinds
        self.kinds = list(kinds)
        for c in self.authed_clients():
            c.send({"t": "status", **self.status()})
        if gained_shapes:
            for actor in self.claimed_actors():
                if actor.startswith("charsheet."):
                    self.request_extras(actor)

    def on_shape_info(self, ev: dict) -> None:
        actor = str(ev.get("actor") or "")
        filters = [str(f) for f in (ev.get("filters") or []) if isinstance(f, str)]
        self.shape_info[actor] = filters
        for c in self.authed_clients():
            if actor in c.last_actors:
                c.send({"t": "shape_info", "actor": actor, "filters": filters})

    def request_texts(self, actor: str, delay: float = 0.0) -> None:
        """Ask FGU for button texts soon (debounced, so a burst of edits asks once)."""
        self._texts_due[actor] = self.clock() + delay

    def on_action_texts(self, ev: dict) -> None:
        actor = str(ev.get("actor") or "")
        texts = ev.get("texts") if isinstance(ev.get("texts"), dict) else {}
        self.action_texts[actor] = texts
        for c in self.authed_clients():
            if actor in c.last_actors:
                c.send({"t": "action_texts", "actor": actor, "texts": texts})

    def tick(self) -> None:
        now = self.clock()
        if self.synced:
            for actor, when in list(self._texts_due.items()):
                if now >= when:
                    self._texts_due.pop(actor, None)
                    if actor in self.claimed_actors():
                        self.send_fgu({"type": "action_texts", "actor": actor})
        for device_id, when in list(self._release_at.items()):
            if now >= when:
                self._release_at.pop(device_id, None)
                dev = self.registry.get(device_id)
                if dev and dev.actors and not any(c.device is dev for c in self.authed_clients()):
                    log.info("Device %s stayed away; freeing its characters.", dev.name)
                    self.release_all(dev)
        for cid, p in list(self.pending.items()):
            if now - p.created > COMMAND_TIMEOUT:
                self.pending.pop(cid, None)
                p.client.send({"t": "cmd_status", "id": p.client_id, "state": "error",
                               "error": "FGU did not respond. Is Fantasy Grounds the active window?"})

    # ------------------------------------------------------------------ views

    def authed_clients(self) -> list[Client]:
        return [c for c in self.clients if c.authed]

    def characters(self) -> dict:
        chars = []
        for key, node in self.store.children("charsheet").items():
            if not isinstance(node, dict):
                continue
            path = f"charsheet.{key}"
            chars.append({"path": path, "name": _v(node, "name", key), "token": _v(node, "token", "") or "",
                          "holders": self.registry.holders(path)})
        chars.sort(key=lambda c: str(c["name"]).lower())
        companions = []
        for path, entry, _ in ct_entries(self.store):
            if is_companion_entry(entry):
                key = path.rsplit(".", 1)[-1]
                owner = self.registry.links.get(companion_key(entry), "")
                companions.append({"path": path, "name": _v(entry, "name", key), "token": _v(entry, "token", "") or "",
                                   "holders": self.registry.holders(path), "linked_to": owner,
                                   "linked_name": self.store.value(owner + ".name", "") if owner else ""})
        companions.sort(key=lambda c: str(c["name"]).lower())
        return {"list": chars, "companions": companions}

    def broadcast_characters(self, force: bool = False) -> None:
        chars = self.characters()
        if chars == self._chars_last and not force:
            return
        self._chars_last = chars
        for c in self.authed_clients():
            c.send({"t": "characters", **chars})

    def broadcast_ct(self) -> None:
        view = ct_view(self.store)
        if view == self._ct_last:
            return
        self._ct_last = view
        for c in self.authed_clients():
            c.send({"t": "ct", "v": view})

    def loot(self) -> list[dict]:
        items = []
        for key, item in self.store.children(LOOT_PATH).items():
            if not isinstance(item, dict):
                continue
            identified = _v(item, "isidentified", 1) != 0
            name = _v(item, "name", "") if identified else (_v(item, "nonid_name", "") or "Unidentified item")
            items.append({"path": f"{LOOT_PATH}.{key}", "name": str(name or "Item"),
                          "count": _v(item, "count", 1) or 1,
                          "type": str((_v(item, "type", "") if identified else "") or "")})
        items.sort(key=lambda i: i["name"].lower())
        return items

    def broadcast_loot(self) -> None:
        loot = self.loot()
        if loot == self._loot_last:
            return
        self._loot_last = loot
        for c in self.authed_clients():
            c.send({"t": "loot", "items": loot})

    def send_tree(self, c: Client, actor: str) -> None:
        c.send({"t": "tree", "path": actor, "v": self.store.get(actor)})

    def layout_for(self, ruleset: str) -> dict | None:
        key = (ruleset or "").lower()
        for name, pack in self.layouts.items():
            rulesets = [r.lower() for r in pack.get("rulesets", [name])]
            if key in rulesets:
                return pack
        return None

    def send_layouts(self, c: Client) -> None:
        c.send({"t": "layouts", "ruleset": self.ruleset, "pack": self.layout_for(self.ruleset),
                "generic": self.layouts.get("generic")})

    def status(self) -> dict:
        return {"fgu": self.outbox.session is not None, "synced": self.synced, "ruleset": self.ruleset,
                "kinds": self.kinds, "campaign": self.campaign, "campaign_id": self.campaign_id}

    def visible_tokens(self, dev: Device) -> set[str]:
        """Token keys a device may fetch: what its views show."""
        tokens = set()
        chars = self.characters()
        for c in chars["list"] + chars["companions"]:
            if c["token"]:
                tokens.add(c["token"])
        for e in (self._ct_last or ct_view(self.store))["entries"]:
            if e.get("token"):
                tokens.add(e["token"])
        for h in self.handouts:          # pictures the GM shared with everyone
            if h.get("picture"):
                tokens.add(h["picture"])
        return tokens

    # ------------------------------------------------------------------ device side

    def connect(self, c: Client) -> None:
        self.clients.append(c)

    def disconnect(self, c: Client) -> None:
        if c in self.clients:
            self.clients.remove(c)
        self._followable.pop(c, None)
        self._record_pictures.pop(c, None)
        if c.device and c.device.actors and not any(o.device is c.device for o in self.authed_clients()):
            self._release_at[c.device.id] = self.clock() + RELEASE_AFTER_DISCONNECT
        for cid, p in list(self.pending.items()):
            if p.client is c:
                self.pending.pop(cid, None)
        self.update_device_summary()

    def update_device_summary(self) -> None:
        self.inbox.devices = [{"name": c.device.name, "actors": ", ".join(
            str(self.store.value(a + ".name", a)) for a in c.last_actors)} for c in self.authed_clients()]

    def handle(self, c: Client, msg: dict) -> None:
        t = msg.get("t")
        if not c.authed:
            if t == "hello":
                self.on_hello(c, msg)
            elif t == "pair":
                self.on_pair(c, msg)
            else:
                c.send({"t": "error", "error": "say hello first"})
            return
        handler = {
            "claim": self.on_claim, "release": self.on_release, "cmd": self.on_cmd,
            "rename": self.on_rename, "resync": self.on_resync, "image": self.on_image,
            "release_all": lambda c, m: self.release_all(c.device),
            "link_companion": self.on_link_companion,
            "library": self.on_library, "library_record": self.on_library_get,
            "ping": lambda c, m: c.send({"t": "pong"}),
        }.get(t)
        if handler:
            handler(c, msg)
        else:
            c.send({"t": "error", "error": f"unknown message: {t}"})

    def on_hello(self, c: Client, msg: dict) -> None:
        device_id = str(msg.get("device_id") or "")[:64]
        name = str(msg.get("name") or "Device").strip()[:40] or "Device"
        if not device_id:
            c.send({"t": "error", "error": "missing device_id"})
            return
        dev = self.registry.authorize(device_id, str(msg.get("token") or ""))
        fresh = bool(msg.get("fresh"))
        if dev:
            self.registry.rename(dev, name)
            self.welcome(c, dev, token=None, fresh=fresh)
        elif self.pin is None:
            self.welcome(c, self.registry.pair(device_id, name), token=True, fresh=fresh)
        else:
            c.pending_pair = {"device_id": device_id, "name": name, "fresh": fresh}
            c.send({"t": "auth", "need": "pin", "server": self.server_name})

    def on_pair(self, c: Client, msg: dict) -> None:
        if not c.pending_pair:
            c.send({"t": "error", "error": "say hello first"})
            return
        if self.pin is not None and str(msg.get("pin") or "").strip() != self.pin:
            c.send({"t": "auth", "need": "pin", "error": "Wrong PIN", "server": self.server_name})
            return
        dev = self.registry.pair(c.pending_pair["device_id"], c.pending_pair["name"])
        fresh = c.pending_pair.get("fresh", False)
        c.pending_pair = None
        self.welcome(c, dev, token=True, fresh=fresh)

    def release_all(self, dev: Device | None, notify: bool = True) -> None:
        """Free every character a device holds (on login, exit, or after it stays away)."""
        if not dev or not dev.actors:
            return
        for actor in list(dev.actors):
            self.registry.release(dev, actor)
        for c in self.authed_clients():
            if c.device is dev:
                c.last_actors = []
                c.send({"t": "actors", "actors": []})
        if notify:
            self.broadcast_characters(force=True)
        self.update_device_summary()

    def welcome(self, c: Client, dev: Device, token: bool | None, fresh: bool = False) -> None:
        self._release_at.pop(dev.id, None)
        if fresh:
            # A new login starts with no characters; reconnects after a Wi-Fi blip keep them.
            self.release_all(dev, notify=False)
        c.device = dev
        # Until we know which campaign FGU has loaded, the saved characters may be
        # another campaign's (same paths). They follow when it's settled.
        c.last_actors = [] if self._campaign_pending else self.actors_of(dev)
        log.info("Device connected: %s", dev.name)
        server = {"name": self.server_name, "version": __version__}
        if self.share_url:
            server["share"] = self.share_url
        msg = {"t": "welcome", "proto": PROTOCOL_VERSION, "server": server,
               "device": {"id": dev.id, "name": dev.name}, "actors": list(c.last_actors), "status": self.status()}
        if token:
            msg["token"] = dev.token
        c.send(msg)
        self.send_layouts(c)
        c.send({"t": "characters", **({"list": [], "companions": []} if self._campaign_pending else self.characters())})
        c.send({"t": "ct", "v": self._ct_last or ct_view(self.store)})
        c.send({"t": "loot", "items": self.loot()})
        c.send({"t": "chat", "msgs": [self.for_client(c, m) for m in self.chat], "history": True})
        c.send({"t": "handouts", "list": list(self.handouts)})
        for actor in c.last_actors:
            self.actor_added(c, actor)
        self.update_device_summary()

    def on_rename(self, c: Client, msg: dict) -> None:
        self.registry.rename(c.device, str(msg.get("name") or ""))
        self.broadcast_characters(force=True)

    def on_resync(self, c: Client, msg: dict) -> None:
        for actor in c.last_actors:
            self.send_tree(c, actor)
            self.request_extras(actor)
        c.send({"t": "ct", "v": self._ct_last or ct_view(self.store)})
        c.send({"t": "loot", "items": self.loot()})

    def claimable(self, actor: str) -> bool:
        parts = split(actor)
        if len(parts) == 2 and parts[0] == "charsheet":
            return isinstance(self.store.get(actor), dict)
        if is_ct_entry_path(actor):
            return is_companion_entry(self.store.get(actor))
        return False

    def on_claim(self, c: Client, msg: dict) -> None:
        actor = str(msg.get("actor") or "")
        if not self.claimable(actor):
            c.send({"t": "error", "error": "You can only take characters, or friendly creatures in the combat tracker."})
            return
        self.registry.claim(c.device, actor)
        self.refresh_client(c, force=True)
        self.broadcast_characters(force=True)

    def on_release(self, c: Client, msg: dict) -> None:
        self.registry.release(c.device, str(msg.get("actor") or ""))
        self.refresh_client(c, force=True)
        self.broadcast_characters(force=True)

    def on_link_companion(self, c: Client, msg: dict) -> None:
        """Remember that a companion belongs to one of this device's characters
        (or forget it, with no character). Whoever plays that character then
        gets the companion whenever it's in the combat tracker."""
        companion = str(msg.get("companion") or "")
        character = str(msg.get("actor") or "")
        entry = self.store.get(companion)
        if companion not in c.last_actors or not is_companion_entry(entry):
            c.send({"t": "error", "error": "You can only link a companion you control."})
            return
        if character and (character not in c.device.actors or not character.startswith("charsheet.")):
            c.send({"t": "error", "error": "You can only link a companion to your own character."})
            return
        self.registry.set_link(companion_key(entry), character or None)
        self.broadcast_characters(force=True)
        self.refresh_actor_sets()

    # ------------------------------------------------------------------ library

    def on_library(self, c: Client, msg: dict) -> None:
        """A device opened the library (or pulled to refresh): send what we have,
        and ask FGU for a fresh index if ours is old."""
        now = self.clock()
        if self.library.index is not None:
            c.send({"t": "library", **self.library.index})
        if self.library.index_fresh(now) and not msg.get("refresh"):
            return
        self._library_waiters.add(c)
        if self.synced and self.library.should_request_index(now):
            self.library.index_requested_at = now
            self.send_fgu({"type": "library_index"})

    def on_library_index(self, ev: dict) -> None:
        if not self.library.load_index(ev, self.clock()):
            return
        waiters, self._library_waiters = self._library_waiters, set()
        for c in waiters:
            if c in self.clients and c.authed:
                c.send({"t": "library", **self.library.index})

    def linked_from_sheet(self, c: Client, path: str) -> bool:
        """One of the device's own sheets links (windowreference) to this path,
        or to the record it is part of (a class's features)."""
        base, _, module = path.partition("@")

        def within(target: str) -> bool:
            t_base, _, t_module = target.partition("@")
            return bool(t_base) and t_module == module and (base == t_base or base.startswith(t_base + "."))

        def walk(node: Any) -> bool:
            if is_leaf(node):
                return (node[0] == "windowreference" and isinstance(node[1], list)
                        and len(node[1]) == 2 and isinstance(node[1][1], str) and within(node[1][1]))
            if isinstance(node, dict):
                return any(walk(v) for v in node.values())
            return False
        return any(walk(self.store.get(a)) for a in c.last_actors)

    def on_handout(self, ev: dict) -> None:
        """The GM shared a record or picture with players: tell every device."""
        path = str(ev.get("path") or "")
        if not path or split(path)[0] in ("charsheet", "combattracker", "partysheet"):
            return
        h = {"path": path, "name": str(ev.get("name") or "Handout"), "rtype": str(ev.get("rtype") or ""),
             "picture": str(ev.get("picture") or ""), "time": round(self.clock())}
        for old in list(self.handouts):
            if old["path"] == path:
                self.handouts.remove(old)
        self.handouts.append(h)
        self.library.records.pop(path, None)     # it may have changed since we cached it
        for c in self.authed_clients():
            c.send({"t": "handout", **h})

    def on_library_get(self, c: Client, msg: dict) -> None:
        path = str(msg.get("path") or "")
        # A record players can see in the library, or one their sheet links
        # to (FGU still checks it's shared or from an allowed module).
        own = any(path == a or under(path, a) for a in c.last_actors)
        shared = any(path == h["path"] or under(path.partition("@")[0], h["path"].partition("@")[0])
                     and path.partition("@")[2] == h["path"].partition("@")[2] for h in self.handouts)
        followed = path in self._followable.get(c, ())
        if own or not (self.library.covers(path) or shared or followed or self.linked_from_sheet(c, path)):
            c.send({"t": "library_record", "path": path, "missing": True})
            return
        now = self.clock()
        cached = self.library.cached_record(path, now)
        if cached is not None:
            self.send_record(c, path, cached)
            return
        self._record_waiters.setdefault(path, set()).add(c)
        if self.library.should_request_record(path, now):
            self.library.record_requests[path] = now
            cmd = {"type": "library_record", "path": path}
            self.send_fgu(cmd)
            self._record_cmds[cmd["id"]] = path

    def on_library_record(self, ev: dict) -> None:
        got = self.library.load_record(ev, self.clock())
        if not got:
            return
        path, value = got
        for c in self._record_waiters.pop(path, set()):
            if c in self.clients and c.authed:
                self.send_record(c, path, value)

    def send_record(self, c: Client, path: str, value: dict) -> None:
        """Sends a record, and lets the device follow the links in it (as a
        player can click through rules in FGU; FGU still checks each one)."""
        c.send({"t": "library_record", "path": path, "v": value})
        pics = self._record_pictures.setdefault(c, set())
        pics |= pictures_in(value)
        if len(pics) > 2000:
            pics.clear()
            pics |= pictures_in(value)
        links = {x for x in links_in(value, path) if split(x)[0] not in ("charsheet", "combattracker", "partysheet")}
        known = self._followable.setdefault(c, set())
        known |= links
        if len(known) > 5000:
            known.clear()
            known |= links

    def on_image(self, c: Client, msg: dict) -> None:
        key = str(msg.get("key") or "")
        reply: dict[str, Any] = {"t": "image", "key": key}
        found = None
        allowed = (key in self.visible_tokens(c.device) or key in self._record_pictures.get(c, ())
                   or any(key in pictures_in(self.store.get(a)) for a in c.last_actors))
        if self.images and allowed:
            found = self.images.get(key)
        if found:
            data, mime = found
            reply["mime"] = mime
            reply["data"] = base64.b64encode(data).decode("ascii")
        else:
            reply["missing"] = True
        c.send(reply)

    # ------------------------------------------------------------------ commands

    def validate(self, c: Client, cmd: dict) -> str | None:
        """Returns an error message, or None if the device may do this."""
        ctype = cmd.get("type")
        actors = self.actors_of(c.device)
        actor = str(cmd.get("actor") or "")
        if ctype in ("perform", "set_targets", "take_item", "library_add") or (ctype == "chat" and actor):
            if actor not in actors:
                return "You don't control that character."
        visible = visible_ct_paths(self._ct_last or ct_view(self.store))
        if ctype == "perform":
            if cmd.get("kind") not in FORWARDED_KINDS:
                return "Unknown action."
            node = str(cmd.get("node") or "")
            if node and not under(node, actor):
                return "That isn't on your character sheet."
            if any(t not in visible for t in cmd.get("targets") or []):
                return "Unknown target."
            cmd["manual"] = bool(cmd.get("manual"))
            if cmd.get("kind") == "shapeshift":
                if not actor.startswith("charsheet.") or cmd.get("op") not in ("on", "off"):
                    return "Only characters can shapeshift."
                if "shapeshift" not in self.kinds:
                    return "Shapeshifting needs the Polymorphism extension in Fantasy Grounds."
            keys = cmd.get("keys")
            if keys is not None:
                if (not isinstance(keys, list) or len(keys) > 8
                        or not all(isinstance(k, str) and k.isascii() and k.replace("_", "").isalnum() and k.isupper() for k in keys)):
                    return "Bad modifier."
        elif ctype == "set_targets":
            if any(t not in visible for t in cmd.get("targets") or []):
                return "Unknown target."
        elif ctype == "set_value":
            path = str(cmd.get("path") or "")
            if not any(path.startswith(a + ".") for a in actors):
                return "You can only edit your own character."
            if cmd.get("vtype") not in ("number", "string", "formattedtext"):
                return "That field can't be edited."
        elif ctype == "chat":
            if not str(cmd.get("text") or "").strip():
                return "Empty message."
        elif ctype in ("rr_roll", "rr_fill"):
            prompt = self.prompts.get(str(cmd.get("rr") or ""))
            if not prompt:
                return "That roll is no longer pending."
            if prompt["actor"] not in actors:
                return "That roll is for another character."
            cmd["actor"] = prompt["actor"]
            if ctype == "rr_fill":
                values = cmd.get("values")
                if (not isinstance(values, list) or len(values) != len(prompt["slots"])
                        or not all(isinstance(v, int) and not isinstance(v, bool) for v in values)):
                    return "Enter one result for each die."
        elif ctype == "library_add":
            if not actor.startswith("charsheet."):
                return "Only characters can take things from the library."
            if not self.library.addable(str(cmd.get("source") or "")):
                return "That can't be added to a character."
            group = cmd.get("group")
            if group is not None and (not isinstance(group, str) or len(group) > 100):
                return "Bad spell group."
        elif ctype == "take_item":
            source = str(cmd.get("source") or "")
            if split(source)[:2] != split(LOOT_PATH) or len(split(source)) != 3 or not isinstance(self.store.get(source), dict):
                return "That item is no longer on the party sheet."
            count = cmd.get("count", 1)
            if not isinstance(count, int) or isinstance(count, bool) or count < 1:
                return "Bad item count."
        else:
            return "Unknown command."
        return None

    def on_cmd(self, c: Client, msg: dict) -> None:
        client_id = msg.get("id")
        cmd = msg.get("cmd")
        if not isinstance(cmd, dict):
            c.send({"t": "cmd_status", "id": client_id, "state": "error", "error": "bad command"})
            return
        cmd = {k: v for k, v in cmd.items() if k not in ("seq", "id", "device", "time")}
        error = self.validate(c, cmd)
        if error:
            c.send({"t": "cmd_status", "id": client_id, "state": "error", "error": error})
            return
        if not self.synced:
            c.send({"t": "cmd_status", "id": client_id, "state": "error",
                    "error": "Not connected to Fantasy Grounds yet."})
            return
        server_id = f"d{next(self._ids)}"
        cmd["id"] = server_id
        cmd["device"] = self.tag_for(c.device)
        self.pending[server_id] = PendingCommand(c, client_id, created=self.clock())
        self.inbox.send(cmd)
        c.send({"t": "cmd_status", "id": client_id, "state": "sent"})
