"""What players may see of the combat tracker.

Mirrors what FGU shows player clients: hidden non-friendly tokens are left
out, unidentified NPCs use their non-ID name, and only friends show hit
points (others show a health status word). GM-only effects are dropped.
Field names follow CoreRPG/5E; other rulesets fall back gracefully.
Savage Worlds keeps combatants in groups (combattracker.combatantgroups.*.
combatants.*), orders the groups by their initiative card and has wounds and
fatigue instead of hit points. Cyberpunk RED stores the hit points left
("hpCurrent") instead of the wounds taken.
"""

from __future__ import annotations

import math
from typing import Any

from .state import Store, is_leaf


def _v(entry: dict, key: str, default: Any = None) -> Any:
    x = entry.get(key)
    return x[1] if is_leaf(x) else default


def _num(entry: dict, key: str) -> float | None:
    """A number at `key`; dotted keys ("hp.total") reach into nested nodes."""
    *parents, leaf = key.split(".")
    for part in parents:
        entry = entry.get(part) if isinstance(entry.get(part), dict) else {}
    v = _v(entry, leaf)
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def health_status(total: float | None, wounds: float | None) -> str:
    if not total:
        return ""
    if wounds is None or wounds <= 0:
        return "Healthy"
    pct = wounds / total
    if pct >= 1:
        return "Dying"
    if pct >= 0.75:
        return "Critical"
    if pct >= 0.5:
        return "Heavy"
    if pct >= 0.25:
        return "Moderate"
    return "Light"


def cpr_status(entry: dict, total: float, current: float) -> str:
    """Cyberpunk RED's wound states. Computed here because FGU only updates its
    own text ("health") while the GM's combat tracker is open; programs and
    Black ICE are rezzed or not."""
    if _v(entry, "health") in ("Rezzed", "Derezzed"):
        return "Derezzed" if current <= 0 else "Rezzed"
    if current < 1:
        return "Mortally Wounded"
    if current < math.ceil(total / 2):
        return "Seriously Wounded"
    return "Lightly Wounded" if current < total else "Healthy"


def ct_entries(store: Store) -> list[tuple[str, dict, dict | None]]:
    """Every combat tracker entry: (path, entry, its group or None)."""
    out: list[tuple[str, dict, dict | None]] = []
    for key, entry in store.children("combattracker.list").items():
        if isinstance(entry, dict):
            out.append((f"combattracker.list.{key}", entry, None))
    for gkey, group in store.children("combattracker.combatantgroups").items():
        if not isinstance(group, dict):
            continue
        for key, entry in store.children(f"combattracker.combatantgroups.{gkey}.combatants").items():
            if isinstance(entry, dict):
                out.append((f"combattracker.combatantgroups.{gkey}.combatants.{key}", entry, group))
    return out


def is_ct_entry_path(path: str) -> bool:
    parts = path.split(".")
    return (len(parts) == 3 and parts[:2] == ["combattracker", "list"]) or (
        len(parts) == 5 and parts[:2] == ["combattracker", "combatantgroups"] and parts[3] == "combatants")


# Savage Worlds action cards: value, then suit (spades high); jokers beat all.
_CARD_VALUES = {"two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                "ten": 10, "jack": 11, "queen": 12, "king": 13, "ace": 14}
_CARD_NAMES = {11: "J", 12: "Q", 13: "K", 14: "A"}
_SUITS = {"spades": (4, "♠"), "hearts": (3, "♥"), "diamonds": (2, "♦"), "clubs": (1, "♣")}


def action_card(group: dict | None) -> tuple[float | None, str]:
    """A group's initiative card as (sort score, label), e.g. (134, "K♠")."""
    card = group.get("initiative") if isinstance(group, dict) else None
    if not isinstance(card, dict):
        return None, ""
    value = str(_v(card, "value", "") or "").lower()
    if value == "joker":
        return 1000, "Joker"
    n = _CARD_VALUES.get(value)
    if n is None:
        return None, ""
    rank, symbol = _SUITS.get(str(_v(card, "suit", "") or "").lower(), (0, ""))
    return n * 10 + rank, f"{_CARD_NAMES.get(n, str(n))}{symbol}"


def sw_status(entry: dict, friend: bool) -> str:
    """Savage Worlds condition: friends see counts, others only how it looks."""
    main = entry.get("main") if isinstance(entry.get("main"), dict) else {}
    wounds = abs(_num(main, "wounds") or 0)
    fatigue = abs(_num(main, "fatigue") or 0)
    words = []
    if _v(entry, "inc", 0) == 1 or _v(entry, "incapacitated", 0) == 1:   # SWADE stores it as "inc"
        words.append("Incapacitated")
    if _v(entry, "shaken", 0) == 1:
        words.append("Shaken")
    if friend:
        if wounds:
            words.append(f"{wounds:g} wound{'s' if wounds != 1 else ''}")
        if fatigue:
            words.append(f"{fatigue:g} fatigue")
    elif wounds:
        words.append("Wounded")
    return " · ".join(words)


def link_record(entry: dict) -> str:
    link = _v(entry, "link")
    if isinstance(link, list) and len(link) == 2:
        return str(link[1] or "")
    return ""


def entry_view(path: str, entry: dict, group: dict | None = None) -> dict | None:
    friendfoe = str(_v(entry, "friendfoe", "") or "")
    record = link_record(entry)
    # Polymorphism extension: a character's shapeshifted form has its own CT
    # entry pointing back to the character; treat it as that character's entry.
    originator = str(_v(entry, "polymorphism_originator", "") or "")
    if originator:
        record = originator
    is_pc = record.startswith("charsheet.")
    friend = friendfoe == "friend" or is_pc
    if not friend and _v(entry, "tokenvis", 1) == 0:
        return None
    name = str(_v(entry, "name", "") or "")
    if not friend and _v(entry, "isidentified", 1) == 0:
        name = str(_v(entry, "nonid_name", "") or "") or "Unidentified"
    # Pathfinder 2E keeps the total in "hp" and the AC in "ac_final";
    # Daggerheart nests them (hp.total, hp.wounds).
    total = _num(entry, "hptotal")
    if total is None:
        total = _num(entry, "hp")
    if total is None:
        total = _num(entry, "hp.total")
    wounds = _num(entry, "wounds")
    if wounds is None:
        wounds = _num(entry, "hp.wounds")
    savage = group is not None
    status = str(_v(entry, "status", "") or "")
    left, most = _num(entry, "hpCurrent"), _num(entry, "hpMax")
    if total is None and left is not None and most is not None:
        total, wounds = most, max(most - left, 0)
        status = status or (cpr_status(entry, most, left) if most > 0 else "")
    if not status:
        status = sw_status(entry, friend) if savage else health_status(total, wounds)
    init, init_text = action_card(group) if savage else (_num(entry, "initresult"), "")
    view: dict[str, Any] = {
        "path": path,
        "name": name,
        "record": record if friend else "",
        "pc": is_pc,
        "faction": friendfoe or ("friend" if is_pc else ""),
        "active": _v(entry, "active", 0) == 1,
        "init": init,
        "status": status,
        "token": str(_v(entry, "token", "") or ""),
        "form": bool(originator),
    }
    if init_text:
        view["initText"] = init_text
    # Without hit points (Traveller's CT keeps only a condition) the status shows instead.
    if friend and not savage:
        if total is not None:
            view["hp"] = {"total": total, "wounds": wounds, "temp": _num(entry, "hptemp")}
        view["ac"] = _num(entry, "ac_final") if _num(entry, "ac_final") is not None else _num(entry, "ac")
    effects = []
    for eff in (entry.get("effects") or {}).values():
        if not isinstance(eff, dict):
            continue
        if _v(eff, "isgmonly", 0) == 1 or _v(eff, "isactive", 1) == 0:
            continue
        label = str(_v(eff, "label", "") or "")
        if label:
            effects.append(label)
    view["effects"] = effects
    view["targets"] = [str(_v(t, "noderef", "")) for t in (entry.get("targets") or {}).values()
                       if isinstance(t, dict) and _v(t, "noderef")]
    return view


def ct_view(store: Store) -> dict:
    entries = []
    for path, entry, group in ct_entries(store):
        view = entry_view(path, entry, group)
        if view:
            entries.append(view)
    visible = {e["path"] for e in entries}
    for e in entries:
        e["targets"] = [t for t in e["targets"] if t in visible]
    # Initiative order, highest first; ties by name. Entries without initiative last.
    entries.sort(key=lambda e: (e["init"] is None, -(e["init"] or 0), e["name"].lower()))
    return {"round": store.value("combattracker.round", 0), "entries": entries}


def visible_ct_paths(view: dict) -> set[str]:
    return {e["path"] for e in view["entries"]}
