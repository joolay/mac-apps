# JoolzArcade

Native Intel Mac app that manages the game catalogue of retro handhelds. No games, BIOS files or card data belong in this repository.

## 0.1: Android R36S clone (board PS202)

1. Open the catalogue: the SD card in the Mac, or the console over USB or Wi-Fi.
2. Mark games to remove, add game files, then save. The old catalogue is backed up first.
3. Put the card in the console, connect it and press "Reload menu on console".

Undo: the game list is backed up when first opened. The Backups page can copy the whole card and put it back, and
games can be copied into the Mac library. The console's internal favourites, history and settings can't be backed up.

How the reload works: when the card holds `gameconsole.db.state`, the menu app (`com.xugame.gameconsoleMenu`) imports
the card's `gameconsole.db` if it has no catalogue of its own. Reload clears that app's data and starts it again.

Next: play games on the Mac with RetroArch, then the y3506 R36S clone and the GameStick 4K Lite.

## 0.7.0
- Games page: cover-art library with a featured game, category rows, search and a details card. The old table is under "List".
- Backups page: firmware backup and restore of the console's internal memory, using mtkclient (downloaded on first use with its own copy of Python).
- Companion app: signed with the public AOSP platform key so Android 4.4 lets it write to the SD card. Untested on the console until installed.
- 0.7.1: firmware backup copies the whole memory directly (no partition list, which broke on MT6572) and avoids the tool's fast USB reads.
- 0.7.2: delete any backup; one original is kept of each kind per device, with a button to remove extra copies and failed attempts (moved to the Trash).
- 0.8.0: device picker with pictures and Add device; cards are recognised (Android menu, EASYROMS folders, RetroArch stick), opened automatically and remember their settings; the library shows without a device.
- 0.8.1: one Connect over Wi-Fi button (the companion); wireless debugging in its own section; remove the companion; a Wi-Fi link check and clearer connection errors.
- 0.9.0: Non-English category; adult and strong violence flags (from names) with review and removal; no Chinese names in the list view.
- 0.9.1: Wi-Fi check also tests the connection from the console side and the Mac network route.
- 0.9.2: Non-English row moved to the end; the featured banner picks an English game.
- 0.10.0: Scrape all, with a choice of artwork per game (originals kept); the companion contacts the Mac so Wi-Fi connects.
- 0.11.0: Reload the console menu over Wi-Fi, or from a button in the companion app on the console.
- 0.12.0: Install a changed launcher that opens JoolzArcade, with automatic and manual restore of the original.
- 0.13.0: Update to vamanOS (the open-source R36S PS202 firmware by Nayam Amarshe), only offered when the console reports the exact supported model/build. Downloads and assembles the official installer, runs its own doctor/install/verify steps, and always shows its live confirmation code for you to approve or cancel before anything is written. A separate button restores the original boot area (undoes root only; EmulationStation and the rest stay on the card).
- 0.13.1: Fix "vamanOS couldn't be put together" - assembling the bundle pointed the installer at a bare `adb` it couldn't find; it now uses the same adb JoolzArcade already has.
- 0.13.2: Fix vamanOS's install step failing to push RetroArch to the card on a freshly-restored stock console (it stages the APK in a "cache" folder that its own installer hasn't created yet at that point); JoolzArcade now makes that one empty folder first.
- 0.13.3: Fix a vamanOS update silently hanging forever if the installer (or the adb it drives) stalls after its mid-install reboot. It now gives up after 8 minutes with no new output and says plainly that the console may already have finished anyway.
- 0.14.0: Recognises a vamanOS console over USB (its EmulationStation app replaces the maker's menu, which the old check relied on) and switches that device to a new "vamanOS" card layout (games under `roms/<system>`; saves, states and firmware backups keep working the same way). "Prepare a new SD card…" erases and partitions a blank card the way a device expects — one games partition for Android/vamanOS/RetroArch-stick devices, or BOOT + EASYROMS for the folder-based clone — writes its device-identity file, and can copy your whole library onto it in one step.
