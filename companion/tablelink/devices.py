"""Paired devices and which actors (characters) each one controls. Saved to disk."""

from __future__ import annotations

import json
import logging
import os
import secrets
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path

log = logging.getLogger("tablelink")


def config_dir() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("APPDATA") or Path.home() / "AppData" / "Roaming")
        return base / "TableLink"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "TableLink"
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "tablelink"


@dataclass
class Device:
    id: str
    name: str
    token: str = ""
    actors: list[str] = field(default_factory=list)


class DeviceRegistry:
    def __init__(self, path: Path | None):
        self.path = path
        self.devices: dict[str, Device] = {}
        # The campaign the devices' claims belong to ('' until known): character
        # paths like charsheet.id-00001 mean someone else in another campaign.
        self.campaign = ""
        self.campaign_id = ""   # its own id, when the extension sends one
        # Per campaign: companion key (its NPC record) -> character path.
        self.campaign_links: dict[str, dict[str, str]] = {}
        self.load()

    @property
    def links(self) -> dict[str, str]:
        """The current campaign's companion links."""
        return self.campaign_links.setdefault(self.campaign, {})

    def load(self) -> None:
        if not self.path or not self.path.exists():
            return
        try:
            doc = json.loads(self.path.read_text(encoding="utf-8"))
            self.campaign = str(doc.get("campaign") or "")
            self.campaign_id = str(doc.get("campaign_id") or "")
            for camp, links in (doc.get("campaign_links") or {}).items():
                self.campaign_links[str(camp)] = {str(k): str(v) for k, v in (links or {}).items()}
            if "campaign_links" not in doc:   # saved by an older version
                self.campaign_links[self.campaign] = {
                    str(k): str(v) for k, v in (doc.get("companion_links") or {}).items()}
            for d in doc.get("devices", []):
                dev = Device(id=str(d["id"]), name=str(d.get("name") or "Device"),
                             token=str(d.get("token") or ""), actors=[str(a) for a in d.get("actors", [])])
                self.devices[dev.id] = dev
        except (OSError, ValueError, KeyError) as exc:
            log.warning("Could not read %s: %s", self.path, exc)

    def save(self) -> None:
        if not self.path:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        doc = {"devices": [asdict(d) for d in self.devices.values()], "campaign": self.campaign,
               "campaign_id": self.campaign_id,
               "campaign_links": {k: v for k, v in self.campaign_links.items() if v}}
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(doc, indent=1), encoding="utf-8")
        os.replace(tmp, self.path)

    def get(self, device_id: str) -> Device | None:
        return self.devices.get(device_id)

    def authorize(self, device_id: str, token: str) -> Device | None:
        dev = self.devices.get(device_id)
        if dev and dev.token and secrets.compare_digest(dev.token, token or ""):
            return dev
        return None

    def pair(self, device_id: str, name: str) -> Device:
        dev = self.devices.get(device_id)
        if not dev:
            dev = Device(id=device_id, name=name)
            self.devices[device_id] = dev
        dev.name = name or dev.name
        dev.token = secrets.token_urlsafe(24)
        self.save()
        return dev

    def rename(self, dev: Device, name: str) -> None:
        name = name.strip()[:40]
        if name and name != dev.name:
            dev.name = name
            self.save()

    def claim(self, dev: Device, actor: str) -> None:
        if actor not in dev.actors:
            dev.actors.append(actor)
            self.save()

    def release(self, dev: Device, actor: str) -> None:
        if actor in dev.actors:
            dev.actors.remove(actor)
            self.save()

    def forget(self, device_id: str) -> None:
        if self.devices.pop(device_id, None):
            self.save()

    def set_link(self, key: str, character: str | None) -> None:
        if character:
            self.links[key] = character
        else:
            self.links.pop(key, None)
        self.save()

    def set_campaign(self, name: str, campaign_id: str = "") -> bool:
        """FGU has this campaign loaded. Returns True when it isn't (or may not
        be) the one the claims were made in: the caller then frees them."""
        old = self.campaign
        if campaign_id and self.campaign_id:
            changed = campaign_id != self.campaign_id
        else:
            # By name. A campaign we can't name may be any: don't trust the claims.
            changed = bool(old) and name != old
        if campaign_id != self.campaign_id and (campaign_id or changed):
            self.campaign_id = campaign_id
            self.save()
        if not name or name == old:
            return changed
        if not old and self.campaign_links.get(""):
            # Links made before the campaign was known belong to this one.
            self.campaign_links[name] = {**self.campaign_links.pop(""), **self.campaign_links.get(name, {})}
        self.campaign = name
        self.save()
        return changed

    def holders(self, actor: str) -> list[str]:
        return [d.name for d in self.devices.values() if actor in d.actors]
