## Conventions

- **Scripts:** before adding a script, use the first that works: a flag of a tool the repo already uses, its config, a maintained plugin, a one-line SwiftPM command, or a test in the existing runner for anything that asserts. A custom script is only for behavior specific to this repo. Its first comment names the native option it couldn't use and why, it has a test, and the PR quotes that comment.
- **Libraries:** prefer a maintained, typed library, starting with the ones already installed, over hand-written general-purpose code. Write custom code for domain logic and glue. A PR says why it adds a dependency, or why a library that covers the hand-written code didn't fit. Use Foundation for JSON and file access, and SwiftUI for native controls.

## Tests

- Before adding a test, identify the specific behavior, a credible mistake it should catch, and an independently justified expected result.
- Prefer small, fast tests whose failures identify the broken behavior; use integration/E2E tests for interactions isolated tests cannot establish.
- Protect contracts, not internal structure. Do not reproduce implementation logic in assertions or mocks.
- Keep temporary development scaffolding out of maintained checks. Never delete or weaken a failing test just to make the suite pass.

## Verification

- On macOS with Xcode selected, run `make ci` from a checkout with at least two commits (`lint` compares against `HEAD^1`); about 30 seconds.
- On Linux with Swift 6, run `swift test -j 2` then `swift run -c release protocol-check`. This skips the macOS app, its tests, live HID tools and the Makefile's static checks.
- Neither exercises real HID hardware or the interactive app.
