# Backups

Export writes the pad's configuration to a JSON file that only its owner can read. The starting configuration is the first complete read since launch.

## Sub-features

- Export what is on screen
- Export the starting configuration after a change
- No export after an incomplete read or without a pad

## How to get to it (user POV)

Open **Backup & Restore** and press **Export Backup…** or **Export starting configuration…**.

## Driving it with the pretend pad

Preconditions: Doctor passed.

1. Rename the pad and export both. The current backup has the new name, the starting one has none. Neither has passwords, and both files are `-rw-------`.

```sh
studio <<'STEPS'
page device
type Desk pad
save
export
export starting
page backups
draw backups
STEPS
jq -c '[.deviceName, .serialNumber, has("passwords"), (.strings | length)]' "$EVIDENCE/backup.json" "$EVIDENCE/backup-starting.json"
ls -l "$EVIDENCE"/backup*.json | cut -c1-10
```

2. Without a complete read there is nothing to export. The message says `Backup unavailable`, then asks to connect the keyboard, and the count is 0.

```sh
[ -n "$CHECKED" ] && find "$EVIDENCE" -name 'backup*.json' -delete
printf 'page backups\npad rejects-name\nrefresh\nexport\npad unplugged\nrefresh\nexport\n' | studio
find "$EVIDENCE" -name 'backup*.json' | wc -l
```

## Gotchas

- The save and open panels are not driven, and neither is import.
