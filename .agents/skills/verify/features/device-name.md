# Device name

The Device page changes the name that macOS shows for the pad. The pad holds 15 characters; an emoji counts as two.

## Sub-features

- Rename and read back
- Refuse a name that does not fit

## How to get to it (user POV)

Open Device in the sidebar, type in **Device name**, press **Save Name**.

## Driving it with the pretend pad

Preconditions: Doctor passed.

1. Rename, then reload from the pad. The field and `name on pad=` both say `Desk pad`.
2. Type 16 characters and save. The message starts with `Device name was not saved`, the field keeps the text, and the pad still says `Desk pad`.
3. Type exactly 15 and save. It is saved in full.

```sh
studio <<'STEPS'
page device
type Desk pad
save
refresh
type Living room pad!
save
draw name-refused
type Living room pad
save
refresh
draw name-saved
STEPS
```

4. Eight emoji take 16 places and are refused. Seven fit, and so do accents and other scripts.

```sh
studio <<'STEPS'
page device
type 😀😀😀😀😀😀😀😀
save
type 😀😀😀😀😀😀😀
save
type Größe キーボード
save
refresh
STEPS
```

## Gotchas

- **Save Name** is disabled for an empty name. The `save` step does not go through the button, so check that in a picture.
