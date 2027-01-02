# DeckMini plan and decisions

## Status (2026-12-06)

| Milestone | Status |
|-----------|--------|
| 1. Scaffold & probes (package, mock HID, non-mutating mic probe, no network deps) | Done |
| 2. Shared core (folder tree, two-page nav, back stack, actions, config, tests) | Done |
| 3. macOS editor (folder tree, 3×2 preview, page selector, inspector, drag & drop) | Done; tested with mock HID only |
| 4. macOS actions (URL, application, folder, mic mute) | Done; microphone hardware tests pending |
| 5. Logging & diagnostics (JSONL, rotation, bundle, Help menu) | Done |
| 6. Linux frontend (GTK4 via SwiftGtk, hidraw/udev, PulseAudio/PipeWire) | Not started |
| 7. Packaging (macOS DMG; Linux tarball/AppImage later) | macOS DMG script done (ad-hoc signed) |

**Hardware:** in use on a real Stream Deck Mini, but the full checklist is not complete. See `HARDWARE_TESTS.md`.

## Architecture

```
DeckHID    StreamDeckMiniProtocol  ← every device constant lives here (unverified)
           HIDTransport protocol   ← MacHIDTransport (IOKit) / MockHIDTransport (tests, dev)
           DeckDeviceService       ← owns one device on a background thread; reconnect loop
   │
DeckCore   Models (Action, Page, Folder, DeckConfig) · DeckNavigator · validation
           ConfigStore (migration, atomic write, backup) · DeckLogger (JSONL, rotation, redaction)
           MicrophoneController (state machine over MicrophoneBackend) · Diagnostics/ZipWriter
   │
DeckMac    SwiftUI + AppKit app: editor window, menu bar extra, CoreAudio backend,
           key renderer, LaunchServices action performer, Help-menu log collection
DeckLinux  (later) GTK4 via SwiftGtk
```

DeckCore has no platform dependencies beyond Foundation and is the part the Linux frontend reuses.

### Threading

- `AppModel` is `@MainActor`.
- `DeckDeviceService` runs a dedicated thread that flushes queued writes and waits for input.
  On macOS, queued output and shutdown also wake the wait, with a one-second fallback.
  Other transports without interruption keep a 50 ms timeout. Device I/O stays on the
  device thread. A `@Sendable` callback delivers events to the main actor.
- Images are queued per key (latest wins) so slow USB writes never block the UI.

## Decisions (simplest secure option where the brief was ambiguous)

1. **Config shape.** Folders are stored flat and linked by `open_folder` actions. The validator
   enforces a strict tree: one root, each other folder linked from exactly one slot, no cycles,
   no orphans, no dangling links. Slots are a non-optional `[Action]` with an explicit `empty`
   case; JSON `null` slots decode as `empty`.
2. **Folder actions own their folder.** Clearing a folder slot deletes that folder and its
   subtree (with a confirmation dialog). The “folder picker” in the inspector *moves* an existing
   folder link (swap) rather than creating a second link, so the tree invariant holds.
3. **URL policy.** Allowed: `http`, `https` (must have a host, no embedded credentials) and
   `mailto`. Everything else is rejected — including `file:`, `javascript:`, `data:`, and custom
   app schemes (these can trigger arbitrary app behaviour). Bare hosts get `https://`.
4. **Application policy.** Only `.app` bundles, identified by bundle ID (preferred) and/or an
   absolute path without `..`. Before launch the resolved URL must have UTType
   `com.apple.application`. No arguments, no executables, no scripts.
5. **Back/page keys.** Fixed inside folders: key 0 = Back, key 3 = page toggle. Not stored in
   config. **Home has no navigation keys**: it is one
   page of six action keys (`FolderLayout.home`); nested folders are 2 × 4 (`FolderLayout.nested`).
6. **Mic mute policy.** Prefer the hardware mute property; else zero every writable input-volume
   element and save the exact prior values per device UID. On default-device change nothing is
   changed automatically (the new device's real state is shown). Unmuting a volume-muted device
   with no saved state sets volume to 1.0. While muted by volume, DeckMini holds the volume at 0
   until unmuted from DeckMini, because Chrome raises a zero input volume when a call starts. The
   mute property is not held, so a headset's own button still works. The user picks the default
   input, all physical microphones, or one device; the choice is per Mac (`mic-choice.json`), not
   part of the layout. "All" shows muted only if every controllable microphone is muted.
7. **Mini image format is BMP, not JPEG.** The brief said JPEG; every reference implementation
   uses 80×80 BMP for the Mini family. Implemented as BMP, flagged as HW-IMG-1.
8. **Log bundle zip** is written in-process by a small store-only ZIP writer (no `zip`/`ditto`
   subprocess) to honour “no shell execution”.
9. **Config recovery.** A corrupt config is moved aside to `config.corrupt-<ts>.json` (never
   deleted), then the backup is tried, then a fresh default.
10. **Development override.** `DECKMINI_DATA_DIR=/abs/path` relocates config and logs;
    `DECKMINI_MOCK_HID=1` uses the mock transport with a simulated Mini. Both are env-only.
12. **Schema v2** (2026-12-06): Home becomes 1 × 6; each slot may carry a `style`
    (label / icon / background). Migration v1 → v2 keeps Home page-1 actions on their physical
    keys; Home page-2 actions go to the freed corner keys if there are ≤ 2, otherwise all of
    page 2 moves into a new "More" folder on key 0. Nothing is dropped.
13. **Key icons.** Imported images are decoded locally, scaled to fit 256 × 256, re-encoded as
    PNG and stored as `icons/<uuid>.png` next to the config; the config stores only that id, never
    a path. Unreferenced icons (not used by the config or its backup) are deleted at launch.
14. **Pressed icon (schema v4, 2026-12-12).** A key's style may carry an optional `pressedIcon`,
    shown only while the physical key is held; the normal icon returns on release. It uses the
    same `KeyIcon` types, validation and fallback rules as the main icon and is included in icon
    cleanup and layout export/import. Microphone keys keep changing automatically with their live
    mute state, so they do not need one. v3 → v4 is a no-op migration; the version bump stops
    older builds from loading (and silently dropping) the field.
    Brand logos (YouTube, etc.) are not bundled or fetched: the user supplies the image.
15. **Layout files** (`.deckmini`, 2026-12-06): a store-method ZIP with `manifest.json`,
    `layout.json` and `icons/<uuid>.png` only. Import rejects any other entry, path tricks,
    compression/encryption/ZIP64, CRC mismatches, files over 64 MB and newer formats; the layout
    goes through the normal migration + validation; missing images fall back to automatic icons.
    The Open panel filters by extension (not by UTI) so it works before LaunchServices has
    registered the `local.deckmini.layout` type declared in Info.plist.
14. **Open with.** URL actions may name a browser app (validated like application actions);
    the default key icon is then that browser's icon.
11. **Menu bar presence** via `MenuBarExtra`; closing the editor keeps the app running.
    There is no login item (launch-at-login would add a background registration; not requested).

17. **Double tap and hold (schema v5 and v7, 2026-12-26).** A key may carry extra actions, `double`
    and `hold`. `PressTracker` waits only as long as the key's own actions need: hold 0.5 s, double tap
    0.3 s after release (`doubleTapMs`, schema v8: 0.2–1.5 s in Settings, not taken from imported
    layouts), otherwise the tap runs on press. Pressing another key settles a waiting tap at
    once. Extras can't be folders, because each folder belongs to exactly one key. A page change, layout
    edit or disconnect cancels an undecided press. The key drops its pressed look when a hold runs.

18. **Minimize / Show and Quit (schema v6 and v7, 2026-12-26).** `minimize` hides or shows, and `quit`
    quits, the app that another action of the same key opens. They use `NSRunningApplication`
    `hide`/`unhide`/`terminate` (like ⌘H and ⌘Q), which need no permission; quitting is never forced and
    Finder is refused. Minimizing single windows (⌘M) needs Accessibility, which the hard rules forbid.
    Keys that open an app or link default to double tap = minimize, hold = quit: set when the key is
    made. Migrations v5 → v6 → v7 give existing keys the same, unless their hold was changed or removed.
    Choosing None sticks. A link whose browser is hidden is not opened again: the browser is just shown
    (`LinkMemory`), unless a different link was used in that browser last, because keys can share one.
    Profiles: Waterfox runs each profile as its own process, found through the lock it holds on
    `.parentlock` (`F_GETLK`, read-only), so only that one is hidden or quit. Chromium browsers run all
    profiles in one process; macOS can only hide whole apps. For those the user can add
    `Resources/ChromeHelper`, a small extension (only the `storage` permission, not web accessible) to a
    profile. DeckMini opens its page there with the usual launch arguments, and it minimizes, restores or
    closes that profile's windows, then goes away. The disk image also offers it, for Applications (Downloads has no
    path that works for every user). Copies the user set up are updated at launch, if their manifest has
    our key. `scripts/dmg-layout.swift` draws the disk image's window and writes its `.DS_Store`
    directly, so building needs no Finder automation and no packages.
    Its content security policy blocks all network access, other extensions can't message it, and it
    accepts only toggle, show and close. Attacked in Chromium 162 on 2026-12-26 from a website (13 ways:
    links, popups, frames, redirects, fetch, messages; all blocked) and a rogue extension, which can only
    trigger the same three commands, as it could do by itself. Known limit: browsers don't verify unpacked
    extensions, so software already running as the user could edit the files. DeckMini puts its own
    files back at each launch; only publishing in the Chrome Web Store would remove this. DeckMini only checks that the extension's storage folder exists.
    This is not a DeckMini plugin: no outside code runs in the app and nothing is sent back to it.

16. **Folder nesting limit (2026-12-12).** To keep the UI and terminology clear: depth 0 is
    **Home**, depth 1 is a **Folder**, and depth 2 is a **Subfolder**. Folders may be created only
    down to depth 2 (Home → Folder → Subfolder), giving at most 6 × 8² = 384 action keys when
    every shallower slot is a folder. This is enforced in `ConfigEditing` (create and move) and
    the editor UI, **not** in `ConfigValidator`: hard-validating depth would make `ConfigStore`
    reject an older or imported layout that already contains deeper folders and fall back to a
    backup/default. Such layouts still load and work, but cannot be made deeper. The editor's
    creation command changes from “New Folder” on Home to “New Subfolder” inside a Folder and is
    disabled at the Subfolder level. The existing tree/cycle checks continue to run for every save.

## App Sandbox decision

v1 ships **non-sandboxed with the hardened runtime**. Its only entitlements are Apple's Enhanced Security
keys, which add restrictions (see below). Reasons for no sandbox:

- HID access to the deck from a sandbox needs `com.apple.security.device.usb` at minimum, and
  IOHIDManager access to non-keyboard HID devices from a sandbox has historically been
  inconsistent. This must be proven on hardware first (HW-PERM-6).
- The app writes only to `~/Library/Application Support/DeckMini` and `~/Library/Logs/DeckMini`.

Revisit after the HID feasibility test. If the sandbox works with only the USB entitlement,
switch to it.

## Microphone: Altair reference

Altair (MIT) was used as a behavioural reference only (mute property first, volume fallback,
default-device listener). No code was copied. CoreAudio *property* reads/writes do not open an
input stream, so no audio is captured and no TCC microphone prompt is expected (HW-PERM-3).

## Linux phase (not started)

- UI: GTK4 through SwiftGtk (`DeckLinux` target, Linux-only in `Package.swift`). **If SwiftGtk
  proves impractical, stop and report** — do not substitute a web UI, Tauri or Electron.
- HID: a `HIDTransport` on the kernel's hidraw devices, still to be written. Needs the udev rule in
  `packaging/linux/70-deckmini.rules` to run without root.
- Mic: `MicrophoneBackend` implementation over libpulse (works on PipeWire via pipewire-pulse):
  get/set mute on `@DEFAULT_SOURCE@`, no recording, no shell-out to `pactl`.
- Apps: launch `.desktop` entries via GIO (`g_app_info_launch`), validated like macOS bundles.
- URLs: `g_app_info_launch_default_for_uri` with the same URL policy.
- Paths: `$XDG_CONFIG_HOME/deckmini/config.json`, `$XDG_STATE_HOME/deckmini/logs/` (already in `AppPaths`).

## Planned features

- **F1 (VPN toggle)** is deferred until hardware validation passes.
- **F2 (Chrome profiles)** is implemented in schema v3. See the test results below.

### F1. Toggle VPN key

**Goal:** one key connects/disconnects a VPN the user already set up in System Settings › VPN,
and shows its live state.

**Approach (fits the no-admin / non-invasive rules):**
- Public SystemConfiguration API, called directly (no `scutil` subprocess):
  - list services: `SCNetworkSetCopyCurrent` + `SCNetworkSetCopyServices`, keep VPN/PPP services
    (`SCNetworkInterfaceGetInterfaceType` = `kSCNetworkInterfaceTypePPP` / `IPSec` / `VPN`);
  - connect/disconnect: `SCNetworkConnectionCreateWithServiceID`, `SCNetworkConnectionStart`
    (with `userOptions: nil`, so macOS uses the saved configuration and keychain credentials),
    `SCNetworkConnectionStop`;
  - live status: `SCNetworkConnectionGetStatus` plus the connection callback, scheduled on the
    main run loop → key shows Off / Connecting / Connected / Disconnecting.
- DeckMini makes no network traffic itself; macOS's VPN does. No admin prompt (a standard user
  can already connect VPNs from the menu bar), no helper, no new entitlement, no TCC prompt
  expected — **verify** (see tests).
- Not used: NetworkExtension `NEVPNManager` (only manages VPN configs the app itself created and
  needs a provisioning profile), AppleScript/System Events (Automation permission), `scutil`
  (shell execution).

**Model / config (schema v3):**
- `Action.toggleVPN(serviceID: String, name: String)` — `serviceID` is the SystemConfiguration
  service UUID (stable across renames); `name` is the display name at the time of choosing.
- Validation: `serviceID` must be a UUID string; at runtime it must still exist and be a VPN-type
  service, otherwise the key shows "VPN not found".
- Migration v2 → v3 is a no-op (new action type only).

**Code layout:**
- `DeckCore`: action case, validation, `VPNBackend` protocol + `VPNController` state machine
  (idle → connecting → connected → disconnecting; errors with stable codes `E_VPN_*`), so it is
  unit-testable with a mock like the microphone controller.
- `DeckMac/Platform/SystemConfigurationVPNBackend.swift`: the SC calls above.
- Inspector: picker of VPNs found in System Settings; status line; note that credentials come
  from System Settings/keychain.
- Logging: `vpn_toggle` with `result`, `status_before/after`, `error_code`; never log server
  addresses or account names.
- Linux (later): NetworkManager over D-Bus (`ActivateConnection` / `DeactivateConnection`).

**Tests on the target computer:**
| ID | Test | Expected |
|----|------|----------|
| VPN-1 | Built-in VPN type (IKEv2 / L2TP / Cisco IPSec) | Connects and disconnects; key status follows; no admin or permission prompt. |
| VPN-2 | VPN that comes from an app (WireGuard, Tailscale, corporate client) | Record whether `SCNetworkConnectionStart` works for it. If not, show "Not supported for this VPN" and do not add any workaround that needs extra permissions. |
| VPN-3 | Password not saved in keychain | macOS shows its own prompt; DeckMini never sees or stores the password. |
| VPN-4 | Toggle from System Settings / menu bar while DeckMini runs | Key status updates within ~1 s. |
| VPN-5 | Sleep/wake, network change | Status stays accurate; no stuck "Connecting". |
| VPN-6 | `scripts/check-policy.sh` | Still passes; no entitlements beyond Enhanced Security. |

### F2. Chrome profiles for Open URL — implemented

**Goal:** a URL key can open in a specific Chrome profile; also an
"Open Chrome profile" key with no URL.

**Approach:**
- Chrome selects a profile with the launch option `--profile-directory=<dir>` (e.g. `Default`,
  `Profile 1`). Pass it through LaunchServices:
  `NSWorkspace.shared.open([url], withApplicationAt: chromeURL, configuration:)` with
  `configuration.arguments = ["--profile-directory=<dir>", "<validated URL>"]` and
  `configuration.createsNewApplicationInstance = true`. Chrome's single-instance handling forwards
  the request to the already-running Chrome, which opens the URL in that profile's window.
  (Same mechanism as `open -na "Google Chrome" --args …`, without a subprocess.) The URL is
  passed as an argument rather than an open-URL event, because the short-lived instance exits
  after handing over its command line. URLs are already restricted to http/https/mailto, so
  they can never be read as a `--switch`.
- Profile list: read-only parse of Chrome's own `~/Library/Application Support/Google/Chrome/Local
  State` (`profile.info_cache` → directory name + display name + avatar). No other Chrome files
  are read; nothing is written.

**Guardrails (keep "no arbitrary arguments" true):**
- Arguments are never free text. The only argument DeckMini ever passes is
  `--profile-directory=<dir>`, and only when:
  - the browser's bundle ID is on a fixed allowlist of Chromium browsers
    (`com.google.Chrome`, `com.google.Chrome.beta`, `com.google.Chrome.canary`,
    `com.brave.Browser`, `com.microsoft.edgemac`, `org.chromium.Chromium`), each with its known
    `Local State` location; and
  - `<dir>` matches `^(Default|Profile [0-9]{1,3}|Guest Profile)$` **and** is present in that
    browser's `Local State` at launch time.
- Otherwise fall back to opening the URL normally in that browser and log `E_PROFILE_MISSING`.

**Model / config (schema v3):**
- `AppRef` (the URL key's browser) gains `profileDirectory: String?`;
  `Action.openApplication` gains `profile: String?` for "open this profile" keys.
- Display names are read from `Local State` (cached 2 s), so renaming a profile in Chrome updates
  the editor and keys. Default key icon is the browser's icon; Appearance overrides still apply.
  (Profile avatars are not used.)
- Editor: URL keys show **Open with** then **Profile**; Open Application keys for an allowlisted
  browser show **Profile**. The inspector's **Try It** button runs a key's action from the editor.

**Chrome profile tests**

| ID | Test | Expected | Result |
|----|------|----------|------|
| CHR-1 | Profiles listed in the inspector | Matches Chrome's profile menu (names, order). | ✅ |
| CHR-2 | URL key with a profile, Chrome already running | Opens in that profile; no second Chrome left running. | ✅ |
| CHR-3 | Same, Chrome not running | Chrome starts in the right profile. | ✅ |
| CHR-4 | Profile deleted in Chrome | Opens normally in the browser; inspector shows "Missing profile"; log `E_PROFILE_MISSING`. | ✅ |
| CHR-4b | Open Application key with profile | Opens that profile's window. | ✅ |
| CHR-5 | Edited config with a forbidden argument / unknown browser | Rejected by validation; nothing launched. | ✅ |
| CHR-6 | `scripts/check-policy.sh` | Still passes. | ✅ |

Which profile opened was confirmed from which profile folder Chrome wrote to, not from
screenshots. Not tested: Brave, Edge, Chromium, Chrome Beta/Canary (same mechanism, different
data folder).

### F3. Waterfox profiles and the Browser Profile key — implemented, tested with Waterfox 6.7.10

**Editor:** a **Browser Profile** key type lists every installed supported browser's profiles in one
menu. It is stored as an Open Application action with a profile, so it needs no new action type.

**Waterfox launch:** `--profile <absolute folder>` plus `-new-tab <validated URL>` for a link, or
`--profiles-activate` without one (brings that profile's open window forward, else opens one),
through LaunchServices with `createsNewApplicationInstance`. These are the options the browser's own
profile switcher uses. If that profile is already open, the new process hands the request to it and
exits. `--profile` is used instead of `-P <name>` because `-P` cannot find profiles made in the
browser's own menu (BrowserWorks/waterfox issue 3988).

**Waterfox profile list (read-only), under `~/Library/Application Support/Waterfox`:**
- `profiles.ini`, up to 256 KB.
- `Profile Groups/<StoreID>.sqlite`, up to 64 MB, for profiles made in the browser. Only `path` and
  `name` are read, at most 100 rows. The macOS system SQLite library is used because the format is
  SQLite and the library ships with the OS; no package is added. It is opened read-only and in modes
  that create no helper files in the browser's folder.

**Guardrails:** fixed bundle-ID allowlist; the profile must match `Profiles/<one folder name>`, be in
the browser's list and exist on disk at launch time (the browser would otherwise create it).
Profiles stored elsewhere (`IsRelative=0`) are not offered.

**Safari:** no launch option, URL scheme or scripting command opens a chosen profile. Pressing its
menu items needs Accessibility permission, which the hard rules forbid. Safari's own
**Settings › Websites › Open Links With Profile** applies to links from other apps, so the editor
points to that for Open URL keys.

**Config:** `profileDirectory` may hold a Waterfox profile. The schema version stays at 4 on purpose:
the shape is unchanged, and an early private build (2026-12-12) deletes key images when it meets a newer version number.

| ID | Test | Expected | Result |
|----|------|----------|------|
| WFX-1 | Profiles listed, including one made in Waterfox's own menu | Matches Waterfox's list. | ✅ for `profiles.ini`; profiles made in Waterfox's menu ☐ (table layout matches the real database) |
| WFX-2 | Profile key, Waterfox not running | Starts in the right profile. | ✅ |
| WFX-3 | Profile key, that profile already open | Its window comes forward, no second one; no "already in use" message. | ✅ |
| WFX-4 | Profile key, a different profile open | Both run side by side. | ✅ |
| WFX-5 | URL key with a profile, open and closed | Link opens in that profile. | ✅ |
| WFX-6 | Key names a profile that no longer exists | Opens Waterfox normally; log `E_PROFILE_MISSING`; no empty profile folder created. | ✅ |

Which profile opened was confirmed from the process arguments and each profile's own history.

| ID | Test | Expected | Result |
|----|------|----------|------|
| SAF-1 | Open URL key for a site set in Open Links With Profile | Opens in the chosen Safari profile. | |

## Security and code review (2026-12-26)

Three independent passes covered the whole codebase; fixes have regression tests in `HardeningTests`,
`MicrophoneTests` and `HIDTests` where they could be tested without the UI. Decisions worth knowing:

- **Limits on files:** config 8 MB, 500 folders, labels and paths 4 KB, stored images 512 × 512 px,
  ZIP entries may not share data. Damaged files are refused, never fatal.
- **Key images** are deleted only if no `config*.json` next to the config mentions them, including
  set-aside unreadable files. If one can't be read, nothing is deleted.
- **Microphone volumes** are also saved in `mic-volumes.json` while muted, so quitting while muted
  doesn't lose the level. DeckMini never unmutes on its own.
- **Deck access stays exclusive**, so two programs can't draw on the keys. Devices
  that also act as a keyboard, keypad or mouse are never opened, whatever IDs they report.
- **Apps** open from the exact path chosen if it is still that app, else by bundle ID. Import warns
  about apps outside the Applications folders.
- **Not changed:** key presses are not rate-limited.

## Resource use in 1.0.1

- The device thread sleeps until input, queued output or shutdown wakes it. (1.0.1 did this inside HIDAPI.)
  The service lock protects the notification target until it is removed before close.
- Brightness changes send a feature report immediately. Drag end, editor close and shutdown
  flush the last changed value. Other adjustments coalesce after 250 ms. Config edits
  include pending brightness. A failed brightness save reverts the device to the saved value.
- Up to 64 rendered device RGB images are retained by appearance. Layout commits and
  reconnects clear the caches. Device images are still sent when a page changes.
- Helper 1.2 keeps its local installation marker. Hidden IDs and focus times use session
  storage and reset on browser restart or extension reload. Hide and show only
  query the window the helper page opened in. Run `node Tests/ChromeHelper/behavior.cjs` to test
  this behavior with mock APIs. No Node runtime is required by the app or extension.

## In-house HID layer (1.0.2)

- On macOS, `MacHIDTransport` talks to the deck through Apple's IOKit, written from Apple's headers with no
  HIDAPI code. HIDAPI was removed in 1.0.2; `scripts/check-policy.sh` checks that it stays out.
- Listing reads the device registry only. Each usage of a device is an entry, as before.
- Callbacks run on a private queue and only fill `InputReportQueue`. Writes and reads stay on the device
  thread. Interrupting the wait needs no access to another library's private fields.
- The session keeps itself alive until macOS confirms the cancellation, then closes the device and frees
  its buffer. A late callback can't touch freed memory, including after an unplug.
- Checked without a deck: the listing matches HIDAPI's, and 200 open/close cycles on a headphone-jack button
  pass with the address and thread sanitizers and no leaks. macOS doesn't allow a virtual test deck, so key
  input, images, unplugging and sleep need the real one: HARDWARE_TESTS.md sections 1 to 6.
- The user ran it on a real deck on 2026-12-30: keys, folders, tap, double tap, hold, replugging and sleep/wake
  worked. Many replug cycles in a row are not recorded yet.

## Enhanced Security (1.0.3)

Apple's Enhanced Security makes a bug harder to turn into an attack. It gives DeckMini no new access.

| Part | What it does | Where it applies |
|---|---|---|
| `hardened-process`, `enhanced-security-version-string` = 2 | Turns on the protections below | macOS versions that support them |
| `hardened-heap` | Keeps different kinds of memory apart | same |
| `dyld-ro` | Makes the system loader's data read-only | same |
| `platform-restrictions-string` = 2 | Stricter checks on loaded libraries and Mach messages | same |
| arm64e build | Signs code pointers, so overwritten ones crash the app | Apple silicon, macOS 26 and later |

- Checked on macOS 26 with the simulated deck. The user ran it on their laptop with a real deck on
  2027-01-02 and reported that it works.
- The app contains arm64, arm64e and x86_64 copies. `app_launch` in the log shows which one is running.
- Hardware memory tagging (`checked-allocations`) is off: it needs an M5 or later, and there is none to test on.
- The C and C++ compiler settings don't apply, because DeckMini is all Swift.
- `scripts/check-policy.sh` fails if a protection is missing or any other entitlement is added.

## Known gaps / next steps

- Deferred feature F1 (VPN toggle) — see above. F2 (Chrome profiles) is implemented. F3 still
  needs SAF-1 and the open part of WFX-1.

- Verify everything in `HARDWARE_TESTS.md`.
- Verify microphone controls on a physical headset.
- App icon updated 2026-12-12. Run `scripts/build-icon.sh` to render the rounded enclosure, tapered stand and six raised keys, regenerate the PNG and ICNS, and export the OBJ and materials to `dist/DeckMini-model.zip`. The model uses relative dimensions for illustration.
- Developer ID signing + notarization are not set up; the DMG is ad-hoc signed.
- Keyboard-only editing of drag-and-drop: covered by the inspector’s type picker, but a
  keyboard “move slot” command would be nicer.
