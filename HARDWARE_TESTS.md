# Hardware validation checklist

**Status: partly checked.**

DeckMini is in use on a real Stream Deck Mini, and results reported from it are noted inline. No item
has been fully run and signed off yet. Do not mark an item as passing until
it has been run on real hardware. Record results inline (date, macOS/Linux version, device model
and PID, firmware, result, notes). When every item in sections 1–4 passes on macOS, set
`StreamDeckMiniProtocol.verifiedOnHardware = true` in
`Sources/DeckHID/StreamDeckMiniProtocol.swift`.

All device constants live in that one file. If a test fails, fix the constant there, add or
update a unit test in `Tests/DeckHIDTests`, and re-run the item.

Legend: ☐ not run · ✅ pass · ❌ fail · ⚠️ pass with notes

## How to capture evidence

1. Run the app from a terminal so logs are mirrored:
   `DECKMINI_LOG_STDERR=1 dist/DeckMini.app/Contents/MacOS/DeckMini`
2. After each section, use **Help → Collect Logs…** and keep the zip with the results.
3. Useful macOS tools: `ioreg -p IOUSB -l -w0 | grep -i -A20 "Stream Deck"`,
   `hidutil list | grep -i 0x0fd9`, System Information → USB.

## 1. Device detection

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-DET-1 | Plug in the Mini, run `hidutil list` | Vendor `0x0fd9`, product one of `0x0063 / 0x0090 / 0x00b3 / 0x00b8`. Record the actual PID, usage page and usage. | ☐ |
| HW-DET-2 | Launch DeckMini with the deck connected | Toolbar shows the model name; log has `device_connect` with `product_id` and `firmware`. | ☐ |
| HW-DET-3 | Launch with no deck | “No device connected”, editor fully usable, no error dialogs, no CPU spin (< 1% idle). | ☐ |
| HW-DET-4 | Serial / firmware feature reports | `firmware` in log is a sensible version string (not empty or garbage). Confirms report IDs `0x03`/`0x04` and string offset 5. | ☐ (1.0.2 test build, 2026-12-30: firmware `3.03.002`, PID `0x0063`; serial not logged) |
| HW-DET-5 | Multiple HID interfaces | If enumeration lists more than one interface for the deck, confirm DeckMini opens the right one (keys and images work). | ☐ |
| HW-DET-6 | Elgato software installed and running | Document whether DeckMini can open the device while Stream Deck.app is running (exclusive access). | ☐ |

## 2. Button reports

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-BTN-1 | Put a distinct action on each of the six Home keys; press each | The matching action runs (0 top-left … 5 bottom-right). Confirms input report `[0x01, k0..k5]` and no key-index remapping. | ☐ |
| HW-BTN-2 | Hold one key, press another | Both reported; releasing one does not release the other. | ☐ |
| HW-BTN-3 | Rapid presses (≈10/s) | No missed presses; navigation does not skip. | ☐ |
| HW-BTN-4 | Latency | Key press → folder change visible on deck feels immediate (< 150 ms). | ☐ |
| HW-BTN-5 | Home layout | Home shows six action keys and no Back/Down keys. | ☐ |
| HW-BTN-6 | Navigation model | Folder → Page 2 → subfolder → Back restores Page 2; entering any folder starts on Page 1; Back from a top-level folder returns to Home. | ☐ |
| HW-BTN-7 | Tap, double tap, hold | On a key with all three: each runs only its own action, the hold after about half a second. Two slow taps count as two taps. Keys without extras still act on press. | ☐ (hold ✅ 2026-12-26, reported by the user) |
| HW-BTN-9 | Double-tap time | In Settings, a long time lets two slow taps count as a double tap; a short one makes single taps run sooner. Applies without a restart. | ☐ |
| HW-BTN-8 | Minimize / Show and Quit | On an app key and a link key: tap opens, double tap hides and shows, hold quits; an app with unsaved work asks first. Repeat with the app in full screen. | ☐ |
| HW-BTN-10 | One Waterfox profile | With two profiles open: double tap hides and shows, and hold quits, only the key's own profile. | ☐ |
| HW-BTN-11 | One Chrome profile | With DeckMini Helper in two profiles: double tap minimizes and restores only the key's own profile; tap brings it back; tabs are unchanged; hold closes only that profile's windows. | ☐ (Chromium 162 with the simulated deck: ✅ 2026-12-26) |

## 3. Key image rendering

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-IMG-1 | Image format | Keys display images. Confirms **80×80 24-bit BMP** (the project brief said JPEG; references say BMP). If blank/garbled, try the alternatives noted in `StreamDeckMiniProtocol.swift`. | ☐ |
| HW-IMG-2 | Orientation | Text is upright and not mirrored on all six keys. If wrong, adjust `imageRotationCCW` / `imageFlipHorizontal` / `imageFlipVertical`. | ☐ |
| HW-IMG-3 | Packet layout | No partial or shifted images. Confirms 1024-byte reports, 16-byte header, 0-based page index, 1-based key index, last-packet flag. | ☐ |
| HW-IMG-4 | Colours | Red mic-muted key is red (not blue). Confirms BGR byte order. | ☐ |
| HW-IMG-5 | Full refresh speed | Changing page redraws all six keys in < 300 ms without flicker artifacts. | ☐ |
| HW-IMG-7 | Custom icons | Imported image, app icon, symbol and custom colour keys look the same on the deck as in the editor, upright and not mirrored. | ☐ |
| HW-IMG-8 | Pressed icon | A key with a pressed icon changes while held and returns to its normal icon on release; the microphone key continues to follow mute state. | ☐ |
| HW-IMG-6 | Preview matches device | Editor preview and physical keys show the same content (with “Show this page on the deck” on). | ☐ |

## 4. Brightness

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-BRI-1 | Move brightness slider 0 → 100 | Visible brightness change. Confirms feature report `05 55 AA D1 01 <pct>`. | ☐ |
| HW-BRI-2 | Reconnect | Saved brightness is re-applied after unplug/replug and after relaunch. | ☐ |
| HW-BRI-3 | Reset on connect | Feature report `0B 63` clears old images without side effects. | ☐ |

## 5. Reconnect

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-RECON-1 | Unplug while running | “No device connected” within ~1 s; `device_disconnect` logged; app keeps running. | ☐ (1.0.2 test build, 2026-12-30: logged, app kept running) |
| HW-RECON-2 | Replug | Reconnects within ~2 s; all keys redrawn with the current folder/page. | ☐ (1.0.2 test build, 2026-12-30: reconnected; a second 0.3 s drop came from a loose USB adapter) |
| HW-RECON-3 | Unplug while a key is held | No stuck key; app sees a release. | ☐ |
| HW-RECON-4 | 20× unplug/replug cycles | No crash, no leaked handles (check `lsof -p <pid> | grep -i hid`), memory stable. | ☐ |
| HW-RECON-5 | USB hub vs direct port | Works on both. | ☐ |

## 6. Sleep / wake

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-SLEEP-1 | Mac sleep 1 min → wake | Deck reconnects (or never disconnected) and redraws; keys work. | ☐ (1.0.2 test build, 2026-12-30: works, reported by the user) |
| HW-SLEEP-2 | Mac sleep overnight | Same as above. | ☐ |
| HW-SLEEP-3 | Display sleep only | Deck keeps working. Document whether the deck dims/blanks itself. | ☐ |
| HW-SLEEP-4 | Fast user switching / screen lock | Document behaviour; no crash. | ☐ |

## 7. macOS permissions

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-PERM-1 | First launch from `/Applications` with the deck attached | Record **every** prompt shown. Goal: none. In particular, note whether macOS asks for **Input Monitoring** for the deck's HID interface. | ☐ |
| HW-PERM-2 | If Input Monitoring is requested | Document why (the deck's usage page/usage), whether denying it breaks key reports, and add the explanation to README. Do not add any other permission. | ☐ |
| HW-PERM-3 | Microphone permission | Mic mute toggle works and **no** microphone permission prompt appears. | ☐ |
| HW-PERM-4 | Accessibility | No Accessibility prompt ever appears. | ☐ |
| HW-PERM-5 | Gatekeeper | Ad-hoc signed DMG build: confirm the first-open steps in README › Install (System Settings › Privacy & Security → Open Anyway). | ☐ |
| HW-PERM-6 | App Sandbox feasibility | Build a sandboxed variant with `com.apple.security.device.usb`; record whether DeckMini can open the deck. Update the decision in docs/PLAN.md. | ☐ |

## 8. Microphone (Bluetooth headset)

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-MIC-1 | Bluetooth headset as default input; check inspector | Shows supported + method (`mute_property` or `volume`). Record which. | ☐ |
| HW-MIC-2 | Toggle mute from the deck | Input level in System Settings › Sound drops to zero; key turns red. | ☐ |
| HW-MIC-3 | Unmute | Exact previous input volume restored. | ☐ |
| HW-MIC-4 | Remove headset while muted | Default switches to another mic; that mic is shown as live (not auto-muted). | ☐ |
| HW-MIC-5 | Re-insert headset | Headset shows muted; toggling restores the saved volume. | ☐ |
| HW-MIC-7 | Mute, quit DeckMini, reopen, unmute | Mic stays muted until toggled; previous input volume restored. | ☐ |
| HW-MIC-8 | Change input level in System Settings while DeckMini runs and the mic is **not** muted | Inspector and menu bar follow within a moment. While muted by volume, the slider snaps back to zero. | ☐ |
| HW-MIC-6 | Device with no controls | “Unsupported device” shown with explanation; no crash. | ☐ |
| HW-MIC-9 | Laptop built-in mic as default input; check inspector and the `mic_probe` log line | Record method, `mute_control` and `volume_channels`. | ☐ |
| HW-MIC-10 | Mute, then join a call in Chrome (Chrome's mic = the default input) and speak | The other side hears nothing; key stays red. With `mute_property` Chrome also shows the mic as muted. | ☐ |
| HW-MIC-11 | Already in a Chrome call: mute, speak, unmute, speak | Silent while muted, heard after; previous input volume restored. | ☐ |
| HW-MIC-12 | AirPods as Mac input, Chrome set to the laptop mic; choose **All microphones**, mute | Chrome call is silent; unmute restores both. | ☐ |
| HW-MIC-13 | Choose the laptop mic, close the lid (external display) | Key shows No Mic; works again when the lid opens. | ☐ |

## 9. Linux (later phase)

| ID | Test | Expected | Result |
|----|------|----------|--------|
| HW-LNX-1 | Without udev rule | `/dev/hidraw*` for the deck is root-only; DeckMini logs `E_HID_OPEN` and shows a clear message. | ☐ |
| HW-LNX-2 | Install `packaging/linux/70-deckmini.rules`, reload udev, replug | Device opens as a normal user (uaccess); no sudo needed. | ☐ |
| HW-LNX-3 | Detection / buttons / images / brightness / reconnect | Repeat sections 1–5 on Linux. | ☐ |
| HW-LNX-4 | Mic mute via PulseAudio/PipeWire default source | Toggle works; state restored. | ☐ |
| HW-LNX-5 | Suspend / resume | Same as section 6. | ☐ |
