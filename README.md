# FGUTableLink

**Player devices for Fantasy Grounds Unity at a real table.** The GM runs Fantasy Grounds Unity (FGU) on one computer. Every player uses a phone, tablet or laptop as their character sheet, with the combat tracker and chat beside it. Players tap an attack, skill or spell, or drag it onto a creature in the combat tracker. **The GM's FGU makes every roll**, with all of the ruleset's own modifiers, effects, advantage, targeting and damage. The chat shows it under the character's name, tagged with the device: `[via Sam's tablet]`.

```
 Player app (Android / Windows / macOS / Linux / web browser)
        │  Wi-Fi
        ▼
 FGUTableLink-Companion  (GM's computer)  ── files + Shift nudge ──▶  TableLink.ext  (inside FGU)
```

## What players can do

- **Character sheet** with all its tabs (5E, Starfinder and Traveller sheets, plus sheets for Savage Worlds, Pathfinder 1E/2E, 3.5E, Daggerheart, AD&D 2E, OSE, Cypher and Cyberpunk RED that are included but not fully tested; a generic sheet for any other CoreRPG ruleset), editable: HP, slots, ammo, items, coins, notes, death saves.
- **Rolls:** attacks, damage, spells and their actions, skills, saves, ability checks, initiative, death saves, free dice. Buttons show what they roll ("Damage 1d8+3 piercing").
- **Targeting** like FGU: tap creatures in the combat tracker, or drag an action onto one.
- **Advantage, disadvantage and +2/+5/-2/-5** for the next roll (5E).
- **Spell casting** that spends the slot level you choose.
- **Requested Rolls** prompts from the GM, answered on the device.
- **Your own dice:** type in physical dice results instead of letting FGU roll.
- **Companions:** take a familiar, pet or summon from the combat tracker, and link it to your character so it comes along in every fight (ranger companions, with their summon stats).
- **Shapeshifting** with the [Polymorphism](https://forge.fantasygrounds.com/) extension (druid Wild Shape, Polymorph...): transform, play the form, revert.
- **Party loot:** take items the GM puts on the party sheet.
- **Library:** browse what the GM shares, like FGU's own player library: items, spells, classes, subclasses, species, feats, backgrounds, plus shared story entries, NPCs and notes, in any ruleset. Add shared items (and spells in 5E) to your character.
- **Limited uses (5E):** tick off Action Surge, Channel Divinity, Ki and so on.
- **Chat** with dice results, posting as your character. Portraits and tokens.

## Download

Get everything from the [latest release](../../releases/latest).

**GM's computer** (the one running FGU): download the Host zip for your system. It holds the companion, the FGU extension and a setup guide.

| System | File | Status |
|---|---|---|
| Windows 10/11 | `FGUTableLink-Host-<version>-windows.zip` | Tested |
| macOS 12+, Apple silicon | `FGUTableLink-Host-<version>-macos-arm64.zip` | **Experimental** |
| macOS 12+, Intel | `FGUTableLink-Host-<version>-macos-x86_64.zip` | **Experimental** |
| Linux x86-64 | `FGUTableLink-Host-<version>-linux-x86_64.zip` | **Experimental** |

Each system also has a **Host-Web** zip (`FGUTableLink-Host-Web-<version>-windows.zip` and so on). Its companion, `FGUTableLink-Companion-Web`, works the same and also hosts the player app, so players can join from a web browser with nothing to install. Use it instead of the plain one if you want that.

**Players:**

| Device | File |
|---|---|
| Android 7.0 or newer | `FGUTableLink.apk` |
| Windows | `FGUTableLink-Windows.zip` |
| macOS | `FGUTableLink-macOS.zip` |
| Linux | `FGUTableLink-Linux.tar.gz` |
| Any web browser | Nothing: open the `http://` address the GM's **-Web** companion shows |

`SHA256SUMS.txt` lists a checksum for every file, and each release has signed build provenance.

## GM setup

1. Copy `TableLink.ext` into FGU's data folder's `extensions` folder. FGU shows the data folder under Settings. The defaults are `%APPDATA%\SmiteWorks\Fantasy Grounds` (Windows), `~/SmiteWorks/Fantasy Grounds` (macOS) and `~/.smiteworks/fgdata` (Linux).
2. Tick **Feature: TableLink Player Devices** when loading your campaign.
3. Run the companion on the same computer and leave it open:
   - **Windows:** double-click `FGUTableLink-Companion.exe`. If Windows Firewall asks, allow it on **private networks**.
   - **macOS:**
     1. In Terminal, in the folder you unzipped, run `xattr -d com.apple.quarantine FGUTableLink-Companion` once. The app isn't notarized.
     2. Run `./FGUTableLink-Companion`.
     3. macOS will ask to let Terminal control the computer. Allow it under **System Settings → Privacy & Security → Accessibility**: turn on the app that runs the companion, such as Terminal or iTerm. Without this the Shift nudge can't reach FGU. The companion notices as soon as you allow it, without a restart.
   - **Linux:** install `xdotool` (e.g. `sudo apt install xdotool`), then run `./FGUTableLink-Companion`. The Shift nudge needs X11; on pure Wayland, tap Shift in FGU yourself after a player acts.

   The companion shows the address devices connect to (e.g. `192.168.1.20:8765`) and the **pairing PIN** for new devices. If FGU's data folder isn't found, pass `--data-dir <folder>`.
4. Load the campaign. `/tablelink` in FGU's chat shows the status.

**Keep FGU as the active window during play.** FGU's Lua can't open network connections or run timers. So the companion hands actions to FGU through files in its data folder, then briefly taps **Shift** to wake it, and that only reaches FGU while it's the window in front. If FGU is behind another window, actions wait until you click back in. FGU ignores all keyboard and mouse input while it's in the background, so the companion can't wake it from behind. The extension also picks actions up (within a second) when the GM mouses over FGU, chat arrives or dice land.

**Hybrid tables: a second FGU keeps things moving.** When a player is connected through FGU with TableLink installed (a remote player, or a PC showing the map on a table display), the two FGUs pass a tiny message back and forth. That keeps the GM's FGU awake, so device actions arrive within a second even while the GM's FGU is in the background. It's optional: with one FGU the Shift nudge works as before. `/tablelink` shows whether this "tick" is running.

`FGUTableLink-Companion --test-nudge` tries each way of sending Shift and reports which one reaches FGU.

## Player setup

- **Android:** open `FGUTableLink.apk` on the device and allow installing from that source.
- **Windows:** unzip `FGUTableLink-Windows.zip` and run `FGUTableLink.exe` (keep the other files next to it).
- **macOS:** unzip, move `FGUTableLink.app` to Applications, then right-click → **Open** the first time (not notarized).
- **Linux:** unpack `FGUTableLink-Linux.tar.gz` and run `./FGUTableLink`.
- **Web browser** (when the GM runs `FGUTableLink-Companion-Web`): open its **Share link**, e.g. `http://192.168.1.20:8765`. The GM's computer is already in the list. Each browser pairs once, like a device. Allow local network access if the phone or browser asks.

Join the GM's Wi-Fi and open the app:

1. Name the device.
2. Pick the GM's computer from the list, or type the address the companion shows.
3. Enter the PIN once.
4. Choose your character.

Characters are freed when a player chooses Disconnect, when the device stays disconnected for 60 seconds, or when the GM loads another campaign. With **Stay connected** (on by default), the app rejoins by itself and takes back the characters it was playing.

The full player and GM guide is [deploy/README.md](deploy/README.md). It's also inside every Host zip.

## Rulesets

| Ruleset | Sheet | Notes |
|---|---|---|
| D&D 5E | Full | Weapons, spells (cast with slot choice), features, NPC companions, ADV/DIS and modifier buttons, Requested Rolls |
| Starfinder (SFRPG) | Full | Weapons, spells, skills, saves, stamina/resolve |
| Traveller (MGT2) | Full | Weapons from inventory, misc actions, skills, characteristics; damage popup follows END/STR/DEX |
| Savage Worlds (SWADE) | Included, not fully tested | Attributes, skills, Run, weapons, powers, allies; combat tracker with action cards; wounds and fatigue popup |
| Pathfinder 2E | Included, not fully tested | Strikes with the multiple attack penalty, activities, spells, skills, recovery checks |
| D&D 3.5E / Pathfinder 1E | Included, not fully tested | Iterative attacks and full attack, spells, skills, saves, CMB/CMD |
| Daggerheart | Included, not fully tested | Trait and reaction rolls (Hope/Fear dice), equipped weapons, domain card loadout, features; HP and Stress popup |
| AD&D 2E | Included, not fully tested | THAC0, weapons, spells, ability checks, saves, non-weapon proficiencies |
| Old School Essentials | Included, not fully tested | Roll-under checks, saves, skills; weapons and spells |
| Cypher System, Numenera, The Strange | Included, not fully tested | Stat, defense and skill rolls (with Effort costs), attacks, abilities, recovery; pool popup |
| Cyberpunk RED | Included, not fully tested | Attacks at a range, aimed shots and autofire, reload and ammo, moves, skills, LUCK, role abilities, programs. Not yet: weapons with several magazines, Lawman backup arrival, Exec loyalty |
| Any other CoreRPG ruleset | Generic | Finds weapons, powers, spells, abilities, saves and skills by itself; "All data" tab for everything else |

Sheets are JSON layout packs in [layouts/](layouts/). A new ruleset needs no app rebuild; see [docs/layout-packs.md](docs/layout-packs.md).

## Build from source

```powershell
# Windows
py -m venv companion\.venv
companion\.venv\Scripts\python -m pip install -r companion\requirements-dev.txt
companion\.venv\Scripts\python -m pytest extension\tests companion\tests    # Lua (via lupa) + companion tests
cd app; flutter test; cd ..

# Try it without FGU (demo party), then run the app against it
companion\.venv\Scripts\python companion\tablelink_companion.py --fake-fgu demo --no-pin
cd app; flutter run -d windows

# The web app: build it, then let the companion host it (open http://localhost:8765)
cd app; flutter build web --no-web-resources-cdn; cd ..
companion\.venv\Scripts\python companion\tablelink_companion.py --fake-fgu demo --no-pin --web app\build\web

# Build the extension, companion, APK and Windows app into deploy\
powershell -ExecutionPolicy Bypass -File tools\build_deploy.ps1
```

On macOS/Linux, `tools/build_deploy.sh` builds that system's companion and app. `tools/make_icons.py` redraws the icons.

| Folder | What |
|---|---|
| `extension/TableLink/` | FGU extension (Lua): exports the sheet, combat tracker, party sheet and chat; runs device actions |
| `companion/` | Host service (Python): file link to FGU, Shift nudge, WebSocket server, LAN discovery, pairing |
| `app/` | Player app (Flutter) |
| `layouts/` | Sheet layout packs |
| `docs/` | [protocol.md](docs/protocol.md) (every message and file), [layout-packs.md](docs/layout-packs.md) |

## Releasing

1. Set the same version in `app/pubspec.yaml`, `companion/tablelink/__init__.py` and `extension/TableLink/extension.xml`. Check with `python tools/check_version.py`.
2. Commit, then push a tag: `git tag v0.2.0 && git push origin v0.2.0`.
3. GitHub Actions builds everything and opens a **draft release**:
   - the companion for Windows, macOS (Apple silicon + Intel) and Linux,
   - the app for Android, Windows, macOS and Linux,
   - the extension, Host bundles and checksums.

   Review the draft and publish it. To build without releasing, run the Release workflow by hand from the Actions tab.

**Android signing:** add these repository secrets so every release is signed with the same key:
- `ANDROID_KEYSTORE_BASE64` (the `.jks` file, base64-encoded)
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Android only installs an update signed with the same key as the installed app. Without the secrets, each build gets a throwaway key and players must uninstall before updating. To create a key: `keytool -genkey -v -keystore upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`.

Locally the key lives in `secrets/` (gitignored: `upload.jks`, its passwords in `android-signing.txt`, and a base64 copy for the GitHub secret). `app/android/key.properties` (also gitignored) points local builds at it; without that file, local builds use the debug key.

## Roadmap

- [x] Ranger companions: companions linked to a character, summon stats
- [x] Shapeshifting via the Polymorphism extension (only when it's loaded)
- [ ] Pathfinder / 3.5E layout packs
- [x] 5E power "use" counters
- [x] Library of shared records, with "Add to character" for items and spells

## Known limitations

- macOS and Linux hosts are experimental. The extension is the same on every platform.
- FGU must be the active window for device actions to arrive (see GM setup).
- Tokens from encrypted official modules can't be shown on devices.
- The web app only runs from the GM's `-Web` companion, over plain `http://` on the local network. A page on the internet (https) can't reach a LAN companion, and browsers can't search the network. Ordinary text works offline; emoji and non-Latin scripts load their fonts from Google's servers, so they need internet.

## License

See [LICENSE.txt](LICENSE.txt).
