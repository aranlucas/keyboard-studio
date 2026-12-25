# Connection

The app must notice when the pad goes away, changes or may no longer be read, and never save to another pad than the one on screen.

## Sub-features

- Unplug, swap, lose and regain access
- Reload while each page is open

## How to get to it (user POV)

Pull the cable, plug in another pad, or turn off Input Monitoring. Then come back to the app.

## Driving it with the pretend pad

Preconditions: Doctor passed.

1. Swap the pad with a draft in the field. After `activate`, `usable=false`, and `save` is refused with the pad's name still empty. After `refresh` the draft is gone and the new pad is usable.

```sh
studio <<'STEPS'
page device
type Draft for A
pad B
activate
save
refresh
STEPS
```

2. Lose access, then get it back. `device=` asks for access, then for a refresh. Only `refresh` makes it usable again.

```sh
studio <<'STEPS'
page device
pad denied
activate
pad allowed
activate
refresh
pad unplugged
refresh
draw unplugged
STEPS
```

3. Reload and unplug with each page open. The app keeps running: four lines per page, and no `Fatal error`. Before the unplug, each line says `palettes=6` and shows two script names.

```sh
for page in lighting text scripts device backups hyperdeck; do printf 'page %s\nrefresh\npad unplugged\nrefresh\ndraw empty-%s\n' $page $page | studio; done
```

4. The pad refuses to give its name. It stays usable, and the page says that an extended feature failed.

```sh
printf 'page backups\npad rejects-name\nrefresh\ndraw partial-read\n' | studio
```

## Gotchas

- The pretend pad ignores its serial number until `activate` or `refresh`. The real one picks the pad by serial for every packet.
