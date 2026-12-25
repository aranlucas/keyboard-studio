---
name: verify
description: Verify Keyboard Studio by using its real macOS pages offscreen with a pretend SayoDevice pad. Type names and texts, save, reload, unplug, export a backup, look at the pages, and run the offline protocol checks. Use after changing the app's pages, the app model, device reads and saves, or the protocol code. Skip for docs, artwork and CI-only changes.
---

# Verify Keyboard Studio

The app talks to a real keyboard on someone's Mac. Don't do any of these unless the user says yes to that exact step:

- `swift run KeyboardStudio` or open the packaged app: it takes focus, registers global F13/F16 hot keys, reads the pad and may ask for Input Monitoring
- `swift run sayo-probe`: it opens the real pad, and its options can write to it
- change anything in System Settings

Everything below is safe: a pretend pad, no window on screen, no hot keys, no permission prompt.

Run everything from the repository root in one zsh or bash shell. You need macOS 14 or later with Xcode, Swift 6 and `jq`.

## Launch

This builds a copy of your working tree, without ignored files and without any `.env*`, with a temporary home folder. The checkout and its `.build` stay untouched, and runs can go side by side. There is no server and no port.

```sh
REPO=$PWD; RUN=$(mktemp -d) && : > "$RUN/.verify-run" && RUN=$(cd "$RUN" && pwd -P) || RUN=; EVIDENCE=${VERIFY_EVIDENCE:-$(mktemp -d)}; COPY=$RUN/app CHECKED=
printf 'RUN=%q EVIDENCE=%q\n' "$RUN" "$EVIDENCE"
iso() { env -i PATH="$PATH" HOME="${RUN:?}/home" CFFIXED_USER_HOME="$RUN/home" TMPDIR="$RUN/tmp" "$@" < /dev/null; }
files() { (cd "$REPO" && comm -23 <(git -c core.quotePath=false ls-files -co --exclude-standard | sort -u) <(git -c core.quotePath=false ls-files -d | sort -u) | grep -vE '(^|/)\.env'); }
sums() { files | (cd "$REPO" && tr '\n' '\0' | xargs -0 shasum 2> /dev/null); }
built() { find "$BIN/KeyboardStudioTests.xctest" "$BIN/protocol-check" -type f -perm -100 -exec shasum {} +; }
launch() {
  [ -n "$RUN" ] && mkdir -p "$RUN/home" "$RUN/tmp" "$COPY" "$EVIDENCE" || return 1
  SUMS=$(sums); files | tar -C "$REPO" -cf "$RUN/copy.tar" -T - && tar -xf "$RUN/copy.tar" -C "$COPY" || return 1
  iso swift build --package-path "$COPY" --build-tests > "$EVIDENCE/build.log" 2>&1 && iso swift build --package-path "$COPY" --product protocol-check >> "$EVIDENCE/build.log" 2>&1 || return 1
  BIN=$(iso swift build --package-path "$COPY" --show-bin-path) && BUILT=$(built)
}
launch; echo "launch $?"
```

If it is not `launch 0`, read `build.log` in `$EVIDENCE`, clean up and stop.

## Helpers

```sh
drive() { rm -f "$EVIDENCE/last.log"; cat > "$RUN/steps" && iso STUDIO_STEPS="$RUN/steps" STUDIO_OUT="$EVIDENCE" swift test --package-path "$COPY" --skip-build --filter studioByHand > "$EVIDENCE/last.log" 2>&1; local answer=$?; grep -E 'device=|✘|Fatal' "$EVIDENCE/last.log"; [ $answer = 0 ] && grep -q '✔ Test studioByHand' "$EVIDENCE/last.log" || { echo "FAILED: the app stopped or a step did"; return 1; }; }
studio() { [ -n "$CHECKED" ] || { cat > /dev/null; echo "STOP: Doctor has not passed" >&2; return 1; }; drive | tee -a "$EVIDENCE/steps.log"; }
protocol() { [ -n "$CHECKED" ] || { echo "STOP: Doctor has not passed" >&2; return 1; }; iso "$BIN/protocol-check"; }
```

Each `studio` call starts the pages with a fresh pretend pad and takes one step per line:

- `page device`, `text`, `lighting`, `scripts`, `backups` or `hyperdeck`
- `type …` replaces the page's first text field, `save` does what the page's Save button does
- `refresh` reloads the pad, `activate` is what happens when the app comes to the front
- `pad unplugged`, `denied`, `allowed`, `rejects-name`, `cut-script-name`, `answers`, or a new serial number such as `pad B`
- `export`, `export starting`, and `draw NAME` for a PNG in `$EVIDENCE`

After each step it prints the messages, the text field, whether saving is possible, the name that is on the pad, and the palettes and script names that the app has. Any `FAILED:` or `Fatal error` line is a finding.

## Doctor

```sh
checks() {
  iso swift --version > /dev/null 2>&1 && jq --version > /dev/null && echo "tools work" &&
    [ -n "$SUMS" ] && [ "$SUMS" = "$(sums)" ] && [ -n "$BUILT" ] && [ "$BUILT" = "$(built)" ] && echo "build is current" &&
    page=$(echo "page device" | drive) && echo "$page" | grep -F 'device=Connected · firmware 0x0001 · 2 buttons' && echo "pages work with the pretend pad"
}
doctor() { CHECKED=; checks > "$EVIDENCE/doctor.txt" 2>&1 && CHECKED=1; cat "$EVIDENCE/doctor.txt"; [ -n "$CHECKED" ] || { echo "STOP: Doctor failed"; return 1; }; }
doctor
```

Expect `pages work with the pretend pad` as the last line. The checks stop at the first that fails, and `studio` and `protocol` refuse to run until all have passed.

## Drive

[features/README.md](features/README.md) lists each feature. Run the files your change touches, or all of them for a change to shared code. For protocol code also run `protocol`; it ends with `PASS`.

## Evidence

Pictures, backups and `steps.log` go in `$EVIDENCE`, outside the repository. Open every picture: look for clipped text, empty controls, and buttons that are enabled when the pad is gone.

## Clean up

Run this after every Launch, also a failed one. In a new shell, first paste the `RUN=` line that Launch printed.

```sh
ours() { [ -n "$RUN" ] && { pgrep -f "^($RUN/|[^ ]*(swift[a-z-]*|clang|ld) .*$RUN/)"; lsof -a -u "$(id -u)" -d cwd -Fpn 2> /dev/null | awk -v run="$RUN/" -v me=$$ '/^p/ { p = substr($0, 2) } /^n/ && index(substr($0, 2) "/", run) == 1 && p != me { print p }'; } | sort -u; }
[ -d "${RUN:?}" ] && { ours | xargs kill 2> /dev/null; for i in $(seq 20); do [ -z "$(ours)" ] && break; sleep 0.5; done; ours | xargs kill -9 2> /dev/null; sleep 0.2; }
if [ -z "$(ours)" ]; then [ -f "${RUN:?}/.verify-run" ] && rm -rf "$RUN" && echo "all processes stopped"; else echo "STILL RUNNING:"; ours; fi; CHECKED=
ls "$EVIDENCE"; echo "evidence: $EVIDENCE"; git --no-optional-locks status --short
```

Expect `all processes stopped`. If something is `STILL RUNNING`, run the block again. It finds processes by the run's own unique folder, so it also works after a crash or after Ctrl-C. Keep `$EVIDENCE`. The checkout must show only your own changes.

## Report

Give the printed lines, what the pictures showed and the evidence path. Say that these were not checked, because they need the user's go-ahead or a pad: clicks on buttons and pickers, the sidebar, the Keyboard, Codex Deck and Codex Activity pages, the menu bar item, hot keys, real reads and writes, and the permission flow.
