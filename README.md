# Keyboard Studio

[![CI](https://img.shields.io/github/actions/workflow/status/aranlucas/keyboard-studio/ci.yml?branch=main&label=CI)](https://github.com/aranlucas/keyboard-studio/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Keyboard Studio is a native macOS configurator and Codex status deck for the SayoDevice O2L V2. It edits button layers, macros, lighting and gestures, and shows Codex status on the pad and in the menu bar.

<p><img src="Assets/KeyboardStudio-AppIcon-1024.png" width="160" alt="Keyboard Studio app icon" /></p>

It is hardware-specific, not a general-purpose keyboard remapper.

Device scripts are stored on the keyboard. Keyboard Studio does not execute shell scripts from the device. Input Monitoring is used only to connect to and configure the SayoDevice; the app registers dedicated F13/F16 hot keys rather than inspecting arbitrary keystrokes.

![Translucent keycaps and a knurled rotary knob on a dark workbench.](docs/images/cover.jpg)

## Requirements

- macOS 14 or later.
- Swift 6.
- A connected SayoDevice O2L V2 for device features.
- macOS Input Monitoring permission when the HID bridge asks for it.

## Build and run

```bash
swift build
swift test
swift run KeyboardStudio
```

These invocations inspect the device or check the model without writing configuration:

```bash
swift run sayo-probe
swift run protocol-check
```

`sayo-probe --install-codex-deck` writes and commits button mappings; its
`--set-static-lighting-v2` and `--set-lighting-v2-raw` options change volatile
lighting. These are explicit hardware actions, not offline checks.

`scripts/package_app.sh` writes an ad-hoc-signed `dist/Keyboard Studio.app` for local use. It is not notarized.

## Save, backup and recovery

Edits stay staged until you use the relevant page's Save button.

- **Backup & Restore → Export starting configuration** saves the first complete,
  validated read per keyboard serial number since launch, without password slots.
  Saves and refreshes leave it intact. Export before quitting to keep a copy.
  After a partial read, refresh successfully before saving any changes.
- **Export Backup** captures staged values. Password slots are excluded unless
  loaded and explicitly included. Keep backups containing secrets private.
- Import requires a connected keyboard and validates its identity and
  capabilities. Import only stages values; review each page before saving.
- After an incomplete save, volatile settings may have changed. Refresh and
  review the device before retrying; there is no promised firmware rollback.
  If the flash acknowledgement failed, persistence is uncertain too.
- To grant device access, click **Open Input Monitoring**, enable Keyboard Studio
  in System Settings, then quit and reopen the app. Closing the window leaves
  the menu-bar process running; use Quit or the packaged app's Restart control.
  See [permission identity recovery](work/keyboard-two/report/reverse-engineering.md#permission-identity-and-recovery)
  for a stale grant after rebuilding.

Firmware update, bootloader/recovery, device lock and factory reset are guarded
maintenance capabilities, not implemented raw commands. They require verified
model-specific semantics or firmware, a recoverable backup and explicit user
confirmation before they can be enabled.

## Validation

On a Mac with Xcode selected, run `make -k ci`. On Linux with Swift 6, run `swift test -j 2` and `swift run -c release protocol-check`. Live HID discovery and flash writes require a physical keyboard. To enable the Git hooks, install hk 2.15 or later and run `hk install`.

The [hardware protocol notes](work/keyboard-two/report/reverse-engineering.md) record firmware quirks and why opaque bytes are preserved.

## License

See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
