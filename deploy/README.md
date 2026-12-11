# FGUTableLink: player devices for Fantasy Grounds

Players at a real table use phones or tablets as their character sheet. The GM runs Fantasy Grounds Unity (FGU) on one computer. Each player's device shows their character sheet, the combat tracker and the chat. Players can tap an attack, skill or spell, or drag it onto a target in the combat tracker. The GM's FGU makes the roll, and the chat shows it under the character's name with the device's name added, e.g. `[via Sam's tablet]`.

## What's in this folder

| File | Goes on | What it is |
|---|---|---|
| `extension/TableLink.ext` | GM's computer | The FGU extension |
| `companion/FGUTableLink-Companion.exe` | GM's computer (Windows) | Connects devices to FGU |
| `companion/FGUTableLink-Companion-macos`, `-linux` | GM's computer (Mac / Linux) | Same, for those systems |
| `companion/FGUTableLink-Companion-Web.exe` (and `-Web-macos`, `-Web-linux`) | GM's computer, instead of the plain one | The same companion, also hosting the player app for web browsers |
| `app/FGUTableLink.apk` | Android phones and tablets (Android 7.0 or newer) | The player app |
| `app/FGUTableLink-Windows.zip` | Windows PCs or laptops | The player app for Windows |
| `app/FGUTableLink-macOS.zip`, `FGUTableLink-Linux.tar.gz` | Mac / Linux | The player app for those systems |

GitHub releases have the player apps and the extension, plus a "Host" zip per GM computer type with the companion, the extension and this guide (a "Host-Web" zip has the -Web companion instead). Every download is linked at the top of the release page.

## GM setup (once)

1. Copy `TableLink.ext` into FGU's `extensions` folder. In FGU, go to Settings → Data Folder → Open, and the `extensions` folder is inside it.
2. In FGU's campaign launcher, tick **Feature: TableLink Player Devices** for your campaign. It works with any CoreRPG ruleset. D&D 5E, Starfinder and Traveller have full sheets; Savage Worlds, Pathfinder 2E, D&D 3.5E / Pathfinder 1E, Daggerheart, AD&D 2E, Old School Essentials, Cypher System (with Numenera and The Strange) and Cyberpunk RED have sheets that are included but not fully tested.
3. Run the companion on the same computer as FGU:
   - **Windows:** double-click `FGUTableLink-Companion.exe`. If Windows Firewall asks, allow it on **private networks**.
   - **macOS:** in Terminal, run `xattr -d com.apple.quarantine FGUTableLink-Companion` once (it isn't notarized), then `./FGUTableLink-Companion`. The first time, macOS asks to allow **Accessibility** for Terminal. Turn it on under System Settings → Privacy & Security → **Accessibility**, or the Shift nudge can't reach FGU.
   - **Linux:** install `xdotool` (`sudo apt install xdotool`) for the Shift nudge, then run `./FGUTableLink-Companion`. The nudge needs X11; on pure Wayland, tap Shift in FGU after a player acts.

   The companion window shows the address devices connect to (for example `192.168.1.20:8765`) and the **pairing PIN** players enter the first time.

   **Players without the app:** run `FGUTableLink-Companion-Web` instead. It does everything the plain companion does and also shows a **Share link** such as `http://192.168.1.20:8765`, with a QR code under it. Players scan the code with their phone camera, or open the link in any browser on the same Wi-Fi. Players already connected can show the same code from ⋮ → *Show join QR code*. Only run one of the two companions.
4. Load the campaign. Typing `/tablelink` in FGU's chat shows the status.

During play, **keep FGU as the active window** on the GM's computer. FGU picks up actions from devices when the companion briefly taps the Shift key, and that only reaches FGU while it is the window in front. If FGU is behind another window, actions wait until you click back into FGU (FGU ignores the keyboard and mouse while it's in the background). Moving the mouse over FGU, chat arriving or dice landing also brings them in, within a second.

**Optional: a table display or remote player through FGU.** If someone joins your game through FGU itself with TableLink installed, for example a PC that shows the map on a TV at the table, logged in as a player, their FGU keeps the GM's FGU awake. Device actions then arrive within a second even while the GM's FGU is in the background. Nothing to set up beyond installing `TableLink.ext` on that PC too. `/tablelink` shows whether that "tick" is running. With just the GM's FGU, everything works as described above. If an action waits more than 20 seconds, the player sees a "FGU did not respond" message. Run the companion with `--test-nudge` to check that the nudge works.

## Player setup (once per device)

- **Android:** copy `FGUTableLink.apk` to the device, open it, and allow installing from this source when asked.
- **Windows:** unzip `FGUTableLink-Windows.zip` anywhere and run `FGUTableLink.exe`. Keep the other files next to it.
- **macOS:** unzip `FGUTableLink-macOS.zip` and move `FGUTableLink.app` to Applications. The first time, right-click it and choose **Open** (it isn't notarized).
- **Linux:** unpack `FGUTableLink-Linux.tar.gz` and run `./FGUTableLink`.
- **Web browser:** nothing to install, if the GM runs `FGUTableLink-Companion-Web`. Open the **Share link** it shows (an `http://` address). The GM's computer is already listed. If the phone or browser asks to **allow access to devices on your local network**, allow it, or the page can't reach the GM's computer. Add it to your home screen if you like.

Then:

1. Join the same Wi-Fi as the GM's computer.
2. Open FGUTableLink and type a name for the device, e.g. "Sam's tablet".
3. Tap the GM's computer when it appears. If it doesn't appear, type the address the companion shows.
4. Enter the PIN from the companion window. The device remembers the pairing.
5. Pick your character. Use the **+** button to also control a familiar, companion or second character.

Choosing **Disconnect** frees your characters for someone else, and the next time you connect you pick again. If a device drops off the network, its characters are freed after 60 seconds. Short Wi-Fi drop-outs reconnect without losing your character.

**Stay connected** is on by default. Turn it off on the connect screen or in the ⋮ menu. While it's on:
- When the app opens again, it rejoins the last table by itself.
- When you come back to the app after the phone slept, it reconnects straight away.
- Closing the app only hangs up, so your characters aren't freed straight away.
- When it rejoins, it takes back the characters you were playing, as long as they're still free. It doesn't take a character back if the GM loaded another campaign or someone else took it.
- **Stop** on the connect screen cancels a rejoin that can't reach the GM's computer.

When the GM loads a different campaign, everyone's characters are freed, because the same character slots now hold other characters. Pictures saved from the old campaign are cleared too.

If the GM's companion is older than your app, a note in the chat says so. The FGU extension posts the same kind of reminder in the GM's chat.

## Playing

- **Tap** an attack, damage, skill, save, ability check, spell or feature to roll it with your current targets. Buttons show what they roll, e.g. "Damage 1d8+3 piercing"; hover (desktop) or long-press (touch) for the full text.
- **Drag** (long-press, then move) an attack, damage or spell action onto a creature in the combat tracker to use it against that creature.
  - Tablets in landscape and desktops show the sheet and combat tracker side by side.
  - On phones, the combat tracker slides up while you drag.
- When the character on screen is healed or damaged, a short **+5** / **−7** pop-up shows the change and the new HP. If a dice result is already showing, the pop-up waits until it's gone. Turn it off with ⋮ → *Show healed / damaged*.
- **Tap a creature** in the Combat tab to target it, or tap it again to clear. Your own entry can be targeted too. These are the same targets FGU shows on the map.
- **Hit points:** tap the HP box in the sheet header on any tab for Damage, Heal, Set current, Temp HP and Max HP.
- **Requested Rolls:** when the GM requests a roll from your character, a bar with a **Roll** button appears at the top.
- **Editing:** spell slots, ammo, item counts, coins, notes and death saves can be changed too. Changes appear in FGU straight away.
- **Chat:** the Chat tab shows FGU's chat, with dice results. Messages you type are posted as your character.
- **Spells:** a spell's **Cast** button spends a spell slot. When more than one slot level has slots left, you pick the level (upcast or ritual).
- **Companions:** the **+** button also lists friendly creatures in the combat tracker (familiars, pets, summons). Take one to roll its attacks and skills and track its HP.
- **Limited uses (5E):** abilities such as Action Surge, Second Wind or Channel Divinity show boxes on the Actions tab. Tap the next box to spend a use, or a ticked box to give it back, just like the boxes on FGU's sheet. Shared pools (Ki, Sorcery Points…) tick for every power in the group. The GM's rests reset them as usual.
- **Ranger companions:** on a companion's sheet, set **Belongs to** to your character. From then on, whoever plays that character automatically gets the companion whenever it's in the combat tracker. The **Summon stats** section (HP tab) can fill the companion's level, modifier, proficiency, attack and DC from your character (5E 2024 Primal Companion and summon spells).
- **Shapeshifting (needs the Polymorphism extension in FGU):** the GM adds forms to your character in FGU as usual. On the Actions tab, pick a form and tap **Transform**. The app switches to the form's sheet; **Revert** turns you back.
- **Library (📚 in the top bar):** browse what the GM shares, as in FGU's own player library: items, spells, classes, subclasses, species, feats and backgrounds first, then shared story entries, NPCs, notes and the rest of the ruleset's record types. Search by name, tap a record to read it, and tap **Add to inventory** (or **Add to my spells** in 5E) to copy it to your character. It lists records the GM has shared, and records from modules the GM allows players to open (FGU's Library → module permissions). Unidentified items stay unidentified. Pull the latest with the refresh button after the GM shares something new.
- **Rules links on your sheet:** your race, theme and classes in the header are underlined when they link to a rules record, and features, feats and traits get a 📖 button. Tap to read the original entry. It works for anything a player could open in FGU (a player-allowed module, or a record the GM shared).
- **How a number is made:** tap ⓘ next to a skill (or a save, or initiative), or tap AC/EAC/KAC in the header (hold Init). You'll see the parts that add up to it, plus the skill's rules text when the GM shares the rules module.
- **Your turn:** when one of your characters becomes active in the combat tracker, the app shows "It's your turn!" and switches to that character. Android tablets buzz (PCs just show the banner; the app never plays sounds). Every tap that sends a roll also gives a light tick on Android. Turn both off in ⋮ → *Buzz on my turn and rolls*.
- **Handouts:** when the GM shares a record (the share button on its window) or a picture in FGU, every device shows *New handout* with an **Open** button. Recent handouts are also at the top of the Library. Shared pictures can be zoomed. Full maps stay on the table screen for now.
- **What does that effect do?** Tap an effect in the combat tracker (*Prone*, *Bless; ATK: 1d4*...). You'll see what FGU's effect codes mean, plus the condition's rules entry if the GM shares the rules module.
- **Going back:** tap ← in the top-left (or Android's back gesture). On a PC, Esc or the mouse's back button also work.
- **Party loot:** items the GM puts in the Party Sheet's inventory appear under Inventory → Party loot. Tap **Take** to move them to your character.
- **Advantage and modifiers (5E):** the "Next roll" bar under the top bar has ADV, DIS, +2, +5, -2 and -5. These work like FGU's desktop buttons: what you select applies to your next roll and then clears.
- **Your own dice:** tap the dice icon on the top bar. While it's filled in, a "Rolling your own dice" strip shows and your rolls ask you to type in your physical dice results. Tap it again to let FGU roll. On a pending roll, **Roll for me** lets FGU roll that one instead.
- **Portraits:** character portraits and combat tracker tokens show when the image is on the GM's computer. Tokens from encrypted official modules don't show.
- **Other rulesets:** D&D 5E, Starfinder and Traveller have full sheets. Savage Worlds, Pathfinder 2E, D&D 3.5E / Pathfinder 1E, Daggerheart, AD&D 2E, Old School Essentials, Cypher System (Numenera, The Strange) and Cyberpunk RED have sheets too; they're included but not fully tested, so tell us what doesn't work. Other rulesets get a generic sheet that finds weapons, powers, spells, abilities, saves and skills by itself, plus an "All data" tab.

## Trying it without Fantasy Grounds

Run `FGUTableLink-Companion --fake-fgu demo --no-pin`. It simulates FGU with two demo characters, a wolf companion and a few goblins, so you can try a device. In chat, `/rr` simulates a Requested Roll.

## Troubleshooting

| Problem | Fix |
|---|---|
| Device doesn't find the GM's computer | Use the same Wi-Fi (guest networks often block devices from seeing each other). Type the address shown in the companion window. Allow the companion through the firewall on private networks. |
| "Waiting for Fantasy Grounds…" | Load the campaign with the TableLink extension enabled. Type `/tablelink` in FGU to check. |
| Actions say "FGU did not respond" | Click into FGU so it's the active window. On macOS, allow Terminal under System Settings → Privacy & Security → Accessibility. On Linux, install `xdotool` (X11 only). Run `FGUTableLink-Companion --test-nudge` to check. |
| Android won't install an update ("App not installed") | The update was signed with a different key. Uninstall FGUTableLink first, then install the new APK. |
| A device was lost or given away | Run `FGUTableLink-Companion --forget-devices` to unpair all devices; players then enter the PIN again. |
| Something looks out of sync | Type `/tablelink resync` in FGU. |
| The browser page opens but can't connect | Allow the browser to reach local network devices. It usually asks the first time; otherwise on iPhone/iPad: Settings → Privacy & Security → Local Network → turn on your browser. In Chrome, tap the icon left of the address and allow local network access. |
| The browser page doesn't open | The GM must run `FGUTableLink-Companion-Web` (the plain companion has no page). Type the address exactly, starting with `http://` (not https). Use the same Wi-Fi. |

Companion options: `--port 8765`, `--pin 1234` (set your own PIN), `--no-pin`, `--name "Dragon Table"`, `--data-dir <FGU data folder>`, `--no-web` (the -Web companion without the browser page).
