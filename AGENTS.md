# AGENTS.md — DeckMini conventions

Read `docs/PLAN.md` first. These rules apply to humans and coding agents alike.

## Hard rules (do not break, do not "temporarily" break)

- No network code in the app process: no URLSession, Network.framework, sockets, or HTTP
  libraries. Opening a URL is `NSWorkspace.open` (macOS) / GIO (Linux) only.
- No telemetry, analytics, crash upload, update checks, accounts or cloud sync.
- No plugins, dynamic code loading, scripting, shell or subprocess execution
  (`Process`, `posix_spawn`, `system`, AppleScript). Build scripts in `scripts/` are dev tools,
  not part of the app.
- No keyboard/mouse input simulation, no Accessibility API use.
- No admin prompts, privileged helpers, login items, kernel/system extensions, virtual audio devices.
- Never record audio. Microphone control uses device *properties* only.
- No entitlements in `Resources/DeckMini.entitlements` beyond Apple's Enhanced Security keys without a
  documented reason in docs/PLAN.md. Don't remove those keys or the arm64e build.
- Use OpenDeck (GPL) only as a behavioural reference. Do not copy its source.
- Run `scripts/check-policy.sh` before committing; it must pass.

## Hardware honesty

- All Stream Deck constants live in `Sources/DeckHID/StreamDeckMiniProtocol.swift`. Nowhere else.
- `verifiedOnHardware` stays `false` until HARDWARE_TESTS.md sections 1–4 pass on a real device.
- Never write "works with Stream Deck Mini" in docs, UI or commits without hardware evidence.
  Mark items ✅ in HARDWARE_TESTS.md only after running them.

## Code layout

- `DeckCore`: Foundation only, must build on Linux. No AppKit/CoreAudio/IOKit imports.
- `DeckHID`: protocol + transports. HID I/O happens only on `DeckDeviceService`'s thread.
- `DeckMac`: anything AppKit/SwiftUI/CoreAudio. `AppModel` is `@MainActor`.
- `DeckLinux` (future): GTK4 via SwiftGtk. No SwiftUI, no SwiftCrossUI, no web UI.
- Swift 6 language mode, strict concurrency. Don't silence it with `@preconcurrency` or
  `nonisolated(unsafe)` unless the value is genuinely immutable (document why).

## Config

- Schema changes: bump `DeckConfig.currentVersion`, add a raw-JSON migration in
  `ConfigMigrator.migrations[oldVersion]`, add a test that decodes an old document.
- Every edit goes through the `DeckConfig` editing methods, which keep the folder tree valid;
  `ConfigStore.save` validates again before writing.

## Logging

- Use `DeckLogger.log(level, category, event, fields)`; event names are `snake_case` and stable.
- Failures carry an `error_code` (`E_…`) that is stable across releases.
- URLs only via `LogValue.url(_:)` (keeps only scheme and host). Never log tokens, full
  paths under the home directory (use `LogRedactor.redactPath`), or config contents.

## Dependencies

- Add none without a one-paragraph justification in docs/PLAN.md. Prefer vendoring small,
  permissively licensed C code over fetched packages; never add packages that phone home.

## Tests

- `swift test` must pass. New behaviour needs unit tests; use `MockHIDTransport` and
  `MockMicBackend` patterns rather than real devices.

## Commits

- Small, focused commits with imperative subject lines. Mention unverified hardware assumptions
  in the body when touching the protocol.
