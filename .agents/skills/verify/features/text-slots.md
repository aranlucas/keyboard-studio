# Text slots

The pad stores 16 short texts that one key can type. Each holds 28 characters.

## Sub-features

- Save a text
- Say so when a text is shortened

## How to get to it (user POV)

Open **Text & Passwords**, pick a slot, type, press **Save Selected Text**.

## Driving it with the pretend pad

Preconditions: Doctor passed.

1. Save a short text. `Text slot 1 saved and verified.`
2. Type a longer one. The page says at once that the rest was left out. After saving, the message has `shortened to` and the field shows what was kept.
3. A letter that would be cut in half is left out whole: the field ends in `a`, with no `�`.

```sh
studio <<'STEPS'
page text
type Hello
save
type This sentence is longer than the slot
save
draw text-shortened
type aaaaaaaaaaaaaaaaaaaaaaaaaaaé
save
STEPS
```

## Gotchas

- The pretend pad forgets texts on `refresh`.
- Passwords are not driven: the pretend pad has none. Unit tests cover their limit.
