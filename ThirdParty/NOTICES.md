# Third-party notices

DeckMini contains no third-party code. It uses only its own code and Apple's system frameworks.

## Reference projects (no code copied)

- **Altair** (MIT) — behavioural reference for muting the default CoreAudio input device via the
  hardware mute property with an input-volume fallback. DeckMini's implementation was written
  independently; no Altair source is included.
- **python-elgato-streamdeck** (MIT) and the **elgato-streamdeck** Rust crate (MPL-2.0) — read as
  factual references for Stream Deck Mini USB IDs and report layouts. No source is included.
- **OpenDeck** (GPL-3.0) — behavioural reference only. No
  OpenDeck code is included in DeckMini.
- **HIDAPI** (BSD-style license) — used in versions up to 1.0.1 to talk to the deck. Replaced in 1.0.2
  by code written from Apple's IOKit headers; no HIDAPI source is included.
