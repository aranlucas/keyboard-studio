---
name: verify
description: Check a Keyboard Studio change by drawing the real macOS pages offscreen against a pretend SayoDevice pad and running the offline protocol checks. Use after changing the app's pages, the app model, device reads and saves, or the protocol code. Skip for docs, artwork and CI-only changes.
---

# Verify Keyboard Studio

The app talks to a real keyboard on someone's Mac. Don't do any of these unless the user says yes to that exact step:

- `swift run KeyboardStudio` or open the packaged app: it takes focus, registers global F13/F16 hot keys, reads the pad and may ask for Input Monitoring
- `swift run sayo-probe`: it opens the real pad, and its options can write to it
- change anything in System Settings

Everything below is safe: a pretend pad, no window on screen, no hot keys, no permission prompt.

## Launch

Needs macOS 14 or later with Xcode and Swift 6. Run from the repo root.

```sh
OUT=$(mktemp -d)
swift build --build-tests
```

## Drive

```sh
STUDIO_PREVIEWS="$OUT" swift test --filter drawPages
```

`Tests/KeyboardStudioTests/PagePreviews.swift` reads the pretend pad, renames it, breaks a read, then unplugs it. It writes one PNG per step and prints both status messages. Expect:

- `lighting` to `device-renamed`: `Connected · firmware 0x0001 · 2 buttons`
- `backups-partial-read`: still connected, and the page says an extended feature failed
- `device-unplugged`: `Disconnected`

Open the PNGs for the pages you changed, plus `device-renamed.png`: the name field must read `Desk pad`, which was saved and read back.
Look for clipped text, empty controls, and buttons that are enabled when the pad is gone.

To reach another state, edit the test: change the model or the pad (`SwappableHID` in `DeviceRefreshTests.swift`), then draw the page. Try to break it:

- swap the serial number to `"B"`, call `refreshDevicePresence()`, then save: the save must be refused. The pretend pad ignores the serial until that call; the real one picks the pad by serial.
- set the pad's access to `.denied`
- an empty name, a name over 15 characters (it is cut to 15), and text that is not ASCII

Never draw `ContentView` or call `model.start()`. Both start the hot keys and read the user's Codex activity.

Then check the bytes sent to the pad:

```sh
swift run protocol-check
```

It ends with `PASS`. `make ci` is the full check.

## Clean up

Nothing stays running. Remove the images: `rm -rf "${OUT:?}"`.

## Report

Give the printed messages, what the PNGs showed, and the `protocol-check` result.
Say that these were not checked, because they need the user's go-ahead or a pad: the sidebar, the Keyboard, Codex Deck and Codex Activity pages, the menu bar item, hot keys, real reads and writes, and the permission flow.
