# Script names

The pad holds two small programs, each with a name. **Save Scripts** writes both names, also the one that nobody edited.

## Sub-features

- Rename a script
- A name on the pad that is not readable text stays as it is

## How to get to it (user POV)

Open **Scripts**, type a name and press **Save Scripts to Device**.

## Driving it with the pretend pad

Preconditions: Doctor passed.

1. Name the first script. Expect `Script names and bytecode saved and verified.`, and after `refresh` the name is still in `scripts=`.

```sh
studio <<'STEPS'
page scripts
type Copy line
save
refresh
draw scripts
STEPS
```

2. An older version cut the second name in the middle of a letter. Rename only the first one. Expect the same message, and after `refresh` both names: the new one and the 31 letters with `\u{FFFD}` at the end.

```sh
studio <<'STEPS'
page scripts
pad cut-script-name
refresh
type Paste line
save
refresh
STEPS
```

## Gotchas

- Swift prints an unreadable byte as `\u{FFFD}` or as a question mark in a diamond.
