# DeckMini

DeckMini is a lightweight native macOS controller for the six-key
Elgato Stream Deck Mini. It focuses on everyday shortcuts, browser profiles and microphone
controls. It stores layouts locally and runs without plugins or a network service.

**Built with AI (Claude).**

<img src="docs/images/home.png" width="780" alt="The DeckMini editor showing the Home page: six keys for Safari, Music, YouTube, two folders and the microphone, with the settings for the Safari key on the right.">

OpenDeck informed the workflow. See the [project references and notices](ThirdParty/NOTICES.md)
for details on the implementation and vendored HIDAPI library.

Tested on a real Stream Deck Mini: keys, folders, custom icons, tap, double tap, hold and microphone
mute. Found a problem? Please [open an issue](../../issues).

DeckMini is an independent project. It is not affiliated with, endorsed by or sponsored by Elgato or
Corsair. Elgato and Stream Deck are trademarks of their owner. Other product names belong to their
owners too.

## Install

Requires macOS 14 or newer, on Apple silicon or Intel.

1. Download the `.dmg` file from the [latest release](../../releases/latest) and open it.
2. Drag **DeckMini** to Applications. The Chrome extension next to it is
   [optional](#what-it-does).
3. Open DeckMini. macOS blocks it the first time, because this build is not notarized by Apple.
   Close that message without moving the app to the Trash.
4. Open **System Settings › Privacy & Security**, scroll down to the message about DeckMini and
   click **Open Anyway**. Confirm, and enter your password if asked. You only do this once per
   version.

To check the download first, compare the output of `shasum -a 256` on the file with the `.sha256` file
in the release.

## What it does

```
Home (top level)               Inside any folder: Page 1 / Page 2
┌────────┬────────┬────────┐   ┌────────┬────────┬────────┐
│ Action │ Action │ Action │   │ BACK   │ Action │ Action │
├────────┼────────┼────────┤   ├────────┼────────┼────────┤
│ Action │ Action │ Action │   │ DOWN/UP│ Action │ Action │
└────────┴────────┴────────┘   └────────┴────────┴────────┘
```

<img src="docs/images/folder.png" width="780" alt="Inside a folder: Back and Down keys on the left, and Mail, Calendar, Notes and Reminders on Page 1.">

- Home has six action keys and no navigation keys. Every folder inside it has two pages of four
  actions; top-left is Back and bottom-left toggles Page 1 ⇄ Page 2. Folders nest two levels below
  Home: **Home → Folder → Subfolder**. A Folder lives on Home; a Subfolder lives inside a Folder.
  That allows up to 6 × 8 × 8 = 384 action keys if every shallower slot is a folder. Back restores
  the parent's last page.
- Actions: **Open URL**, **Open Application**, **Browser Profile**, **Toggle microphone mute** (default input,
  all microphones, or one you choose), **Open Folder**, **Minimize / Show**, **Quit App**, or empty.
- **Tap, double tap and hold:** each key can have a different action for each. Select the key and
  switch **When you**. Any action works, except that folders only open with a tap. Keys that open an
  app or link start with **tap = open, double tap = Minimize / Show, hold = Quit App**.
  - *Minimize / Show* hides all of the app's windows, like ⌘H, or brings them back. *Quit App* is
    like ⌘Q, so apps can still ask about unsaved work. For a link, both act on the whole browser.
    With a **Waterfox** profile they act on that profile only. Chrome, Brave, Edge and Chromium run
    all their profiles as one app, so there they act on all of them, unless you add the optional
    **DeckMini Helper** extension to a profile (from the disk image, or **Set Up Helper…** in the key's settings). Then
    *Minimize / Show* minimizes only that profile's windows into the Dock, and *Quit App* closes only
    that profile's windows. The extension can't
    see pages or use the internet.
  - Tapping a link key while its browser is hidden brings the browser back as you left it, without
    opening the page again, unless another link key was used in that browser since.
  - A key with a double-tap action waits 0.3 s for a second tap before running its tap (adjustable
    from 0.2 to 1.5 s in **DeckMini › Settings…**, kept per Mac); one with only a hold action
    runs its tap when you let go; all other keys act the moment you press them.
- Each key can have a custom **label**, **icon** (an image file you choose, an installed app's
  icon, or a built-in symbol) and **background colour**. A key can also have a second **pressed
  icon** that is shown only while you hold it; microphone keys already change automatically as
  they mute and unmute. Imported images are copied into DeckMini's own `icons/` folder next to
  the config; nothing is downloaded.
- Links can open in a specific browser ("Open with", e.g. Chrome) instead of the default, and in a
  specific **browser profile**: Chrome, Brave, Edge, Chromium or Waterfox. A **Browser Profile** key
  opens that profile's window, like opening an app. Profile names are read from the browser's own
  files; nothing is changed in the browser.
- **Safari profiles** work for links only, and are set in Safari: open the site there, then
  **Safari › Settings › Websites › Open Links With Profile**. An Open URL key for that site then
  opens in that profile (unless the site is already open in another one). Safari has no way for
  another app to ask for a profile window without Accessibility permission, which DeckMini never uses.
- **Try It** in the inspector runs a key's action from the editor, without the deck.
- **File → Export Layout… / Import Layout…** moves a layout between Macs as one `.deckmini` file
  (folders, keys and imported key images). Import asks before replacing anything, saves the
  current layout as `config.before-import-<date>.json` first, and then lists anything that won't
  work on that Mac (apps not installed, browser profiles not found). Brightness stays per-Mac.
- Editor window with folder tree, live 3 × 2 preview, page selector, inspector and drag & drop.
  While dragging a key, hold it over **Down/Up** to switch page, over **Back** to go up a folder,
  or over a **folder key** to open it, then drop it where you want. A quick drop on Down/Up or
  Back moves the key to the first empty spot on the other page or in the parent folder.
- Menu bar item with device/mic status and a mute toggle.

## What it never does

No network requests, telemetry, analytics, crash upload, update checks, accounts, cloud sync,
plugins, shell commands, scripts, keyboard/mouse simulation, admin prompts, privileged helpers,
kernel or system extensions, or virtual audio drivers. It never records audio and does not request
microphone, Accessibility or Input Monitoring permission (see HARDWARE_TESTS.md HW-PERM-1 for the
one open question). URLs and apps are handed to macOS, which does any network access itself.

`scripts/check-policy.sh` verifies the main rules against the source and the built binary.

## Requirements

- macOS 14 or newer
- Xcode command-line tools with Swift 6 (`swift --version`)
- No Homebrew packages: HIDAPI is vendored in `Sources/CHIDAPI` (BSD license)

## Build and run

Run the tests:

```bash
swift test
```

Build the app bundle (ad-hoc signed, hardened runtime) into `dist/DeckMini.app`:

```bash
scripts/build-app.sh
```

Also build a DMG (`dist/DeckMini-<version>.dmg`):

```bash
scripts/build-app.sh --dmg
```

Regenerate the app icon (writes `Resources/DeckMini.icns`):

```bash
scripts/build-icon.sh
```

The disk image shows the steps: drag `DeckMini.app` to Applications and, to hide or close one Chrome
profile at a time, drag **DeckMini Chrome Extension** there too and load it at `chrome://extensions`.
DeckMini refreshes those files at launch. After upgrading, open `chrome://extensions` in each
configured profile, reload **DeckMini Helper** and check that it shows version 1.2. Reloading clears
the list of minimized windows, so restore them first.

Builds are ad-hoc signed by default, so a downloaded copy needs the **Open Anyway** step under
[Install](#install). To avoid that step, set
`SIGN_IDENTITY="Developer ID Application: …"` and notarize separately.

### Developing without hardware

```bash
DECKMINI_MOCK_HID=1 DECKMINI_DATA_DIR=/tmp/deckmini-dev DECKMINI_LOG_STDERR=1 dist/DeckMini.app/Contents/MacOS/DeckMini
```

- `DECKMINI_MOCK_HID=1` — simulated Stream Deck Mini instead of real HID.
- `DECKMINI_DATA_DIR=/abs/path` — keep config and logs out of your real Library folders.
- `DECKMINI_LOG_STDERR=1` — also print log lines to the terminal.

## Files

| | macOS | Linux (later) |
|---|---|---|
| Config | `~/Library/Application Support/DeckMini/config.json` (+ `config.backup.json`) | `~/.config/deckmini/config.json` |
| Logs | `~/Library/Logs/DeckMini/deckmini.jsonl` (5 MB × 5 rotated files) | `~/.local/state/deckmini/logs/` |

**Help → Collect Logs…** saves `DeckMini-logs-YYYYMMDD-HHMMSS.zip` (logs + `diagnostics.json`)
wherever you choose. Nothing is uploaded. **Help → Reveal Logs in Finder** opens the folder.

Logs are JSON Lines with stable fields (`ts`, `level`, `category`, `event`, `app_version`,
`schema_version`, plus `slot`, `action_type`, `result`, `duration_ms`, `error_code`, …). Only the scheme and
host of a URL are logged, and microphone names are not.

## Microphone notes

DeckMini mutes the **Mac's current input**, **all microphones** or **one you choose** (in the
microphone key's inspector; the choice is per Mac) using CoreAudio properties: the hardware
mute control if the device has a writable one, otherwise input volume set to zero (the exact
previous volume is restored on unmute). In the volume case DeckMini holds the volume at zero until
you unmute with DeckMini, because Chrome raises a zero input volume when a call starts; moving the
slider in System Settings snaps back too. Chrome never treats zero volume as muted, and may not
show the hardware mute either (seen with AirPods), so a call's own mute button doesn't follow. Apps using a microphone that isn't chosen are not
affected. If a device exposes neither control, the key and inspector show “Unsupported”.

## Linux

Not built yet; see [docs/PLAN.md](docs/PLAN.md#linux-phase-not-started). The shared core already
compiles for Linux, and `packaging/linux/70-deckmini.rules` is the (unverified) udev rule.

## Planned (not built yet)

- **Toggle VPN** key for VPNs set up in System Settings. Design and test checklist are in
  [docs/PLAN.md](docs/PLAN.md#planned-features).

## Project docs

- [docs/PLAN.md](docs/PLAN.md) — architecture, milestones, decisions
- [HARDWARE_TESTS.md](HARDWARE_TESTS.md) — validation checklist for the real deck
- [AGENTS.md](AGENTS.md) — conventions for contributors and coding agents
- [ThirdParty/NOTICES.md](ThirdParty/NOTICES.md) — licenses and references

## License

DeckMini is released under the [MIT License](LICENSE). The HIDAPI code in `Sources/CHIDAPI` keeps its
own BSD-style license; see [ThirdParty/NOTICES.md](ThirdParty/NOTICES.md).
