## Scripts: native first

Before adding a script file (`scripts/`, `bin/`, `tools/`, root `*.sh|*.py|*.mjs`) or a package script that runs one, take the first rung that works:

1. A flag or subcommand of a tool the repo already uses (`<tool> --help`).
2. Declarative config for that tool (`Package.swift`).
3. A maintained plugin for that tool.
4. A one-line SwiftPM command that calls a native command.
5. A test in the existing runner (Swift Testing via swift test), for anything that asserts.
6. A custom script, only for behavior specific to this repo. Its first comment names the native rung it couldn't use and why. It has a test in the existing runner, and the PR that adds it quotes that comment.

## Code: libraries first

Before hand-writing general-purpose code, use a well-maintained library: actively released, widely adopted, typed, and a fit for this stack. Reach for one already in the dependencies first. Write custom code for domain logic and for the glue no library covers. A PR that adds a dependency says why it was picked; a PR that hand-writes something a library covers names the library and why it didn't fit.

- JSON serialization → Foundation's Codable, JSONEncoder, and JSONDecoder.
- File access and metadata → Foundation's FileManager and URL.
- Native controls and settings views → SwiftUI.

## Tests: behavior first

- Before adding a test, identify the specific behavior, a credible mistake it should catch, and an independently justified expected result.
- Prefer small, fast, reliable tests whose failures identify the broken behavior. Use integration/E2E tests for interactions isolated tests cannot establish.
- Do not reproduce implementation logic in assertions or mocks.
- Protect observable contracts so tests survive behavior-preserving refactors.
- Distinguish temporary development scaffolding from checks worth maintaining.
- Never delete or weaken a failing test just to make the suite pass.

## Local verification

- On macOS with Xcode selected, run `make ci` from a checkout with at least two commits (`lint` compares against `HEAD^1`). A fresh run took about 30 seconds here. It scans tracked files for secrets, checks whitespace and the package graph, runs Clang analysis and Swift tests, builds release products and runs protocol assertions.
- On Linux with Swift 6, run `swift test -j 2` then `swift run -c release protocol-check` for offline core tests and protocol assertions. Linux timing is unmeasured here. This skips the macOS app, its tests, live HID tools and the Makefile's static checks.
- Neither set exercises real HID hardware or the interactive app.
