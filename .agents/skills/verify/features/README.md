# Features to verify

| File | Covers |
| --- | --- |
| [device-name.md](device-name.md) | Rename the pad; a name that does not fit |
| [text-slots.md](text-slots.md) | Save a one-key text; a text that does not fit |
| [scripts.md](scripts.md) | Name a script; an unreadable name in the other slot |
| [connection.md](connection.md) | Unplug, swap and lose access; reload with a page open |
| [backups.md](backups.md) | Export the current and the starting configuration |

## Baseline preconditions

Launch, Helpers and Doctor from [SKILL.md](../SKILL.md) ran in this shell, and Doctor passed. The files can run in any order: each `studio` call has a pad of its own.

## Proof rules

- A save counts when the message says so and `name on pad=` or the picture agrees.
- A refusal counts when the pad is unchanged and what was typed is still in the field.
