"""The file link between the companion and the TableLink FGU extension.

    TableLink_inbox.json     we write: commands for FGU (atomic rewrite, last 50 kept)
    TableLink_outbox.json    FGU writes: event journal (last 400 events)
    TableLink_snapshot.json  FGU writes: full subtrees, referenced by "snapshot" events

See docs/protocol.md.
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Callable

from . import __version__

log = logging.getLogger("tablelink")

INBOX_FILENAME = "TableLink_inbox.json"
OUTBOX_FILENAME = "TableLink_outbox.json"
SNAPSHOT_FILENAME = "TableLink_snapshot.json"
FORMAT_VERSION = 1
MAX_COMMANDS_KEPT = 50


def read_json(path: Path) -> Any | None:
    try:
        # utf-8-sig: FGU's File.saveTextFile starts the file with a byte-order mark.
        return json.loads(path.read_text(encoding="utf-8-sig", errors="replace"))
    except (OSError, ValueError):
        return None


def atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text, encoding="utf-8")
    # FGU may hold the file open briefly while reading; retry a few times.
    for attempt in range(20):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            time.sleep(0.025 * (attempt + 1))
    raise PermissionError(f"Could not replace {path}")


class CommandInbox:
    """Commands for FGU. A new `session` tells the extension we restarted."""

    def __init__(self, data_dir: Path, on_write: Callable[[], None] | None = None):
        self.path = Path(data_dir) / INBOX_FILENAME
        self.session = uuid.uuid4().hex
        self.seq = 0
        self.commands: list[dict] = []
        self.devices: list[dict] = []     # shown by /tablelink status in FGU
        self.running = True
        self.on_write = on_write
        self._lock = threading.Lock()

    def send(self, cmd: dict) -> int:
        with self._lock:
            self.seq += 1
            entry = dict(cmd)
            entry["seq"] = self.seq
            entry["time"] = round(time.time(), 3)   # FGU skips old commands on its first read
            self.commands.append(entry)
            del self.commands[:-MAX_COMMANDS_KEPT]
            self._write()
        if self.on_write:
            self.on_write()
        return self.seq

    def heartbeat(self) -> None:
        with self._lock:
            self._write()

    def stop(self) -> None:
        with self._lock:
            self.running = False
            self._write()

    def _write(self) -> None:
        doc = {
            "version": FORMAT_VERSION,
            "session": self.session,
            "companion": __version__,     # the extension warns when it's older than itself
            "updated": round(time.time(), 3),
            "running": self.running,
            "lastseq": self.seq,
            "devices": self.devices,
            "commands": self.commands,
        }
        atomic_write(self.path, json.dumps(doc, indent=1))


class OutboxReader:
    """Follows the extension's event journal.

    poll() returns new events in order. It also reports when we are out of
    sync (first read, FGU restarted, or we fell behind the journal); the
    caller should then request a snapshot and wait for it.
    """

    def __init__(self, data_dir: Path):
        self.path = Path(data_dir) / OUTBOX_FILENAME
        self.snapshot_path = Path(data_dir) / SNAPSHOT_FILENAME
        self._mtime: int | None = None
        self.session: str | None = None
        self.last_seq = 0
        self.wakeups: int | None = None
        self.commandseq = 0           # last inbox command FGU picked up...
        self.inbox_session = ""       # ...from this companion session
        self.ruleset = ""
        self.campaign = ""            # the loaded campaign's name and own id ('' from older extensions)
        self.campaign_id = ""
        self.kinds: list[str] | None = None   # action kinds FGU supports (outbox header)
        self.last_change = 0.0

    def poll(self) -> tuple[list[dict], bool]:
        """(new events, needs_resync)."""
        try:
            mtime = self.path.stat().st_mtime_ns
        except OSError:
            return [], False
        if mtime == self._mtime:
            return [], False
        doc = read_json(self.path)
        if not isinstance(doc, dict):
            return [], False   # mid-write; try again next poll
        self._mtime = mtime
        self.last_change = time.time()
        wakeups = doc.get("wakeups")
        self.wakeups = wakeups if isinstance(wakeups, int) else None
        commandseq = doc.get("commandseq")
        self.commandseq = commandseq if isinstance(commandseq, int) else 0
        self.inbox_session = str(doc.get("inboxsession") or "")
        self.ruleset = str(doc.get("ruleset") or "")
        self.campaign = str(doc.get("campaign") or "")
        self.campaign_id = str(doc.get("campaignid") or "")
        kinds = doc.get("kinds")
        if isinstance(kinds, dict):
            # Older extensions: FGU's JSON encoder wrote the list as {"1": ..., "2": ...}.
            kinds = [v for _, v in sorted(kinds.items(), key=lambda kv: int(kv[0]) if str(kv[0]).isdigit() else 0)]
        if isinstance(kinds, list):
            self.kinds = [str(k) for k in kinds]
        events = [e for e in (doc.get("events") or []) if isinstance(e, dict)]
        resync = False
        if doc.get("session") != self.session:
            self.session = doc.get("session")
            self.last_seq = 0
            resync = True
        new = [e for e in events if int(e.get("seq") or 0) > self.last_seq]
        if new and int(new[0].get("seq") or 0) != self.last_seq + 1:
            resync = True   # some events dropped out of the journal before we read them
        if new:
            self.last_seq = int(new[-1].get("seq") or self.last_seq)
        return new, resync

    def read_snapshot(self) -> dict | None:
        doc = read_json(self.snapshot_path)
        return doc if isinstance(doc, dict) else None

    def current_wakeups(self) -> int | None:
        """For the nudger: re-reads the file if it changed (events are kept for the next poll)."""
        doc = read_json(self.path)
        if isinstance(doc, dict) and isinstance(doc.get("wakeups"), int):
            return doc["wakeups"]
        return self.wakeups
