# Settings Backup and Restore

**Status: design, not implemented (2026-11-30).** This document owns the backup and restore of a device's
settings: what can be saved, the archive format, how a backup is made and downloaded, and how a restore is
chosen, staged and applied, from the web console and from the recovery page. Both pages make backups and
restore them. It builds on mechanisms owned
elsewhere and links to them:

- the boot guard, the factory reset and the slot at boot where both run:
  [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md);
- the recovery suite and its two-slot self-update: [`software_updates.md`](software_updates.md);
- the settings namespaces of `mixpad_configd`: [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md);
- the web console's strings: [`localisation_design.md`](localisation_design.md).

## 1. Why

- **Restore this device later**: save everything, and put it back after a factory reset, a reflash or a
  failed experiment.
- **Set up a replacement**: a broken unit's backup (made from its recovery page if its normal software no
  longer runs) restored on the unit that replaces it, which then needs only a few steps by hand
  (section 3.1).
- **Copy one part**: the screen pages and widgets of one MixPad to another, or only the light's curve and
  fades, without touching the rest.
- **Keep a safe point** before an experiment, an update or a test campaign (the acceptance tests of the
  factory reset erase the device's settings: section 9).

Today the only way is `scp` of `/userdata/cfg` over SSH, all or nothing, and a copy made while the daemons
run can catch a debounced write in flight.

## 2. Principles

1. **One owner for what an item is.** The table of items (section 3) and the archive format live in the
   recovery suite, `mixpad_updater backup|restore` (C), next to the factory reset. The web console and the
   recovery page only show it and choose from it. The same program writes the archive, reads it and
   applies it, in normal operation and in Recovery Mode.
2. **A restore is applied at boot, before the daemons start**, in the same slot as the factory reset. No
   daemon holds a setting in memory and writes it back over the restored file, the Wi-Fi and Bluetooth
   files are read by programs that start before ours, and the restore works the same when the device is in
   Recovery Mode. The cost is one restart.
3. **The archive only carries data.** What a file is and where it goes comes from the item table, never
   from a path in the archive: an archive cannot write anywhere else, whatever it holds.
4. **Settings, not software.** Programs, the UI install, the recovery suite, the update record, crash
   reports and logs are never in a backup. A restore never changes software.
5. **Forgiving across versions.** `mixpad_configd` already loads a settings file key by key on top of its
   defaults, drops a key it does not know and keeps each valid key even when the whole file does not
   validate. A file from an older or newer release therefore loads cleanly; a restore copies files and lets
   their owners read them as they read their own.

## 3. The items

Each item is a set of files. Paths are on the device; `cfg/` is `/userdata/cfg/`.

| Id | Shown as | Files | Notes |
| :--- | :--- | :--- | :--- |
| `ui` | Screen pages and widgets | `cfg/ui.json` | The LCD layout, main page and colour presets. Widgets name Home Assistant entities: on another installation they show as unavailable until the entities exist |
| `display` | Display | `cfg/display.json` | Brightness, automatic brightness, night mode, return to the main page, the brightness slider on a button press |
| `light` | Light (dimmer) | `cfg/dimmer.json`, `cfg/dimmer_coordinator.json` | Name, icon, mode, curve, step limits, fades, power-on behaviour, default level, the last state and level, whether the button drives the light |
| `button` | Button timing | `cfg/button.json` | Click, hold and repeat timings |
| `wifi` | Wi-Fi and IP settings | `cfg/wpa_supplicant.conf`, `cfg/network.json` | **Secret**: the Wi-Fi password. Static IP or DHCP |
| `system` | Name, time and language | `cfg/system.json`, `cfg/locale.json` | Device name, time zone, NTP, languages. **Secret**: the web console's password hash; a restore sets that password back |
| `homeassistant` | Home Assistant link | `cfg/ha_link.json`, `cfg/homeassistant.json`, `cfg/btproxy.key` | **Secret and identity**: the token Home Assistant gave this device, and the Bluetooth proxy's API encryption key (restored on another unit while this one runs, Home Assistant would reach the wrong proxy with a valid key). Update intervals |
| `certificate` | HTTPS certificate | `cfg/tls.crt`, `cfg/tls.key` | **Secret and identity**: the private key. Home Assistant pins this certificate, so keeping it keeps the link working after a reset |
| `mqtt` | MQTT | `cfg/mqtt.json` | Broker, user name, topic prefix |
| `logging` | Logging | `cfg/syslog.json` | Remote syslog, local log size |
| `energy` | Energy totals | `cfg/energy.json` | Counters of `mixpad_energyd`. A restore moves the totals back (or forward): Home Assistant's long-term statistics see a step |
| `volume` | Volume | `cfg/media.json` | Volume and mute |
| `bluetooth` | Bluetooth pairings | `/userdata/lib/bluetooth/**` | **Identity**: BlueZ files under the adapter's address. Useful only on the same device |
| `ble_proxy` | Bluetooth proxy | `cfg/bluetooth.json` | The proxy's settings: on or off, connection slots, scanning, advertisement filter (`ha_bluetooth_proxy_design.md` §5) |
| `ble_proxy_pairings` | Bluetooth proxy pairings | `/userdata/lib/btproxy/**` | **Identity**: btproxy's bonds, in a file named after the adapter's address. Useful only on the same device |

**Never in a backup**, on purpose: `dhcpcd.duid` (the device's DHCP identity: restored on another unit it
would take this unit's reserved address; a factory reset keeps it anyway), sound files (`/userdata/audio/`:
installed by provisioning, not settings), `hosts` (stock content),
`.wpa_supplicant.conf.bak` and the stock files of `/userdata`, `*.bak` and `*.lock` files,
`/userdata/mixpad_ui/` (a cache the UI rebuilds), the update record, crash reports, SSH keys and anything
in `/oem` or `/orb_data`.

**Secret** items hold something that gives access: anyone with the archive has it. **Identity** items
(`homeassistant`, `certificate`, `bluetooth`, `ble_proxy_pairings`) belong to one device: restored on a second device while the
first still runs, both claim the same Home Assistant link and certificate. The web pages mark both kinds
(section 5).

A new settings file joins an item, or becomes one, in the same change that adds it; a test checks that
every file `mixpad_configd`'s namespace table names belongs to exactly one item (section 8).

### 3.1 Restoring onto another unit

A full backup restored on a different unit (a replacement for a broken one) brings back nearly everything:
the screen pages, the light, Wi-Fi, the name, the console password, the Home Assistant link and
certificate. It is not a perfect clone, and is not meant to be: replacing a unit is rare, and what is left
takes a few minutes by hand.

| What does not follow | What to do |
| :--- | :--- |
| The device's identity in Home Assistant: `device_id` is `mixpad_d1_<Wi-Fi MAC>` | Home Assistant sees a new device. Remove the old one and add the new one (the integration enrols it again); rename its entities if automations or dashboards use the old entity ids |
| The default name and hostname (`OpenMixPad-<last 3 bytes of the MAC>`), used while no name is set | Set a device name before the backup, or after the restore |
| The DHCP identity and the MAC addresses | The router gives another address: update its reservation |
| Bluetooth pairings, the Bluetooth proxy's included | Re-pair: the paired devices know the old adapter's address |
| SSH host keys, root keys and password (in `/oem`, from provisioning) | Nothing: the replacement keeps its own; SSH clients warn about a new host key |
| The software | Install the same release on the replacement before the restore |

## 4. The archive

A gzip'd tar file, named `mixpad-backup-<device name>-<YYYYMMDD-HHMM>.tar.gz`, small (a few KB of settings, plus the
Bluetooth pairings when chosen):

```text
backup.json                      the manifest, first in the archive
items/ui/ui.json
items/wifi/wpa_supplicant.conf
items/wifi/network.json
items/bluetooth/00:11:22:12:34:57/...
...
```

`backup.json`:

```json
{
  "format": 1,
  "created": 1796061999,
  "date_known": true,
  "device_name": "OpenMixPad-123456",
  "device_id": "c3d9b8674f4b94f6",
  "release": "2026.11.30",
  "recovery_suite": "2026.11.30-185641+g...",
  "items": {
    "ui":   { "files": [ { "name": "ui.json", "size": 4354, "sha256": "..." } ] },
    "wifi": { "files": [ ... ] }
  }
}
```

- `device_id` is the board's serial number (`androidboot.serialno` on the kernel command line). The pages
  compare it with the device they restore onto (section 5).
- `format` is the archive's version. A restore refuses a `format` it does not know, and ignores an item id
  it does not know (shown greyed, *not known to this version*).
- File names inside an item are relative to the item's place: `items/<id>/<name>`. The restore maps
  `<name>` to a path with the item table, and accepts only names the table allows for that item (the
  fixed files, or entries below the item's directory for `bluetooth`).
- Only regular files and directories are written; a link, a device node, `..`, an absolute name or a name
  the table does not allow makes the whole archive invalid.
- Every file's size and SHA-256 are checked against the manifest before anything is written.
- Limits: 16 MB unpacked, 512 files.

The archive is **not encrypted** (owner's decision, 2026-11-30). The pages say so where a secret item is
ticked: the file is to be kept like a password.

## 5. In the web pages

### 5.1 Web console: System & Time, *Backup and Restore* card

Above the factory reset.

**Make a backup.**

1. The card lists the items with a tick box each, all ticked by default, with **Select all** and
   **Select none**. Each line says what it holds and marks *contains a secret* or *this device's identity*.
   An item with no file on this device (no pairings, no certificate yet) is listed greyed.
2. **Download backup** sends the ticked items. `mixpad_webd` first flushes the pending settings
   (`mixpad_configd` Flush and `mixpad_energyd` Sync, as before a reboot, without the reboot), so the
   files are current, then runs `mixpad_updater backup --create --items <ids> --out /tmp/mixpad-backup/<name>`.
3. The browser downloads the archive from `/tmp`. The file is deleted as soon as it has been sent, or after
   ten minutes, and there is only one at a time: `/tmp` is RAM.

**Restore.**

1. **Choose a backup file** uploads it into `/tmp/mixpad-restore/` (16 MB at most), and `mixpad_webd` runs
   `mixpad_updater restore --inspect <file> --json`, which checks the whole archive (section 4) and lists
   what it holds.
2. The card shows where it comes from (device name, date, release) and the items it holds, ticked, with
   **Select all** and **Select none**. Items the archive does not hold are not listed.
3. **From another device** (`device_id` differs): the identity items (`homeassistant`, `certificate`,
   `bluetooth`) start unticked, with a warning: restoring them is right for the replacement of a broken
   unit, and wrong while the other one still runs (both would claim the same Home Assistant link). Section
   3.1 lists what to do by hand after such a restore.
4. An option, unticked: **Erase the settings that are not restored** (a factory reset first, in the same
   restart). Without it, what is not restored stays as it is. With it, and without `wifi` among the restored
   items, the page warns that the device will open its setup hotspot.
5. **Restore and restart** asks for confirmation (*"Replace these settings and restart the device? This
   cannot be undone."*), then sends `POST /api/restore` with the ids and the option. `mixpad_webd` runs
   `mixpad_updater restore --request --archive <file> --items <ids> [--reset-first]`, which moves the
   archive to `/userdata/.restore/backup.tar.gz`, writes the request (section 6), and the device restarts
   through the usual path. The page waits and reloads, as after a reboot.

### 5.2 Recovery page

A **Backup and restore** card with the same two halves and the same steps: the backup's list with
Select all / Select none and **Download backup**; the restore's upload, list, warnings, option and
confirmation. `mixpad_recovery_web` runs the same `mixpad_updater` commands.

A device in Recovery Mode is often the one whose settings most need saving: before a factory reset, or
when it is broken and its replacement is to take its place. No daemon holds settings in memory there, so
the backup needs no flush; the files are as the last normal boot left them.

### 5.3 API

The same in `mixpad_webd` and `mixpad_recovery_web`.

Both pages serve all of them:

| Endpoint | Does |
| :--- | :--- |
| `GET /api/backup/items` | The items this device can back up: id, files present, size (`mixpad_updater backup --list --json`) |
| `POST /api/backup` `{"items": [...]}` | Makes the archive in `/tmp`; answers its name and size |
| `GET /api/backup/<name>` | Downloads it (attachment), then deletes it |
| `POST /api/restore/inspect` (the file as the body) | Checks the archive and answers its manifest, the items it holds, and whether it comes from this device |
| `POST /api/restore` `{"items": [...], "reset_first": bool}` | Stages the restore and restarts the device (`202`) |

As for the factory reset, `POST /api/backup` and `POST /api/restore` accept only `application/json`, so a
page on another site cannot trigger them through a browser on the LAN; the upload alone changes nothing.
In the web console every endpoint is behind the console's password when one is set. The recovery page has
none (as for packages and the factory reset): anyone on the LAN who can reach it can restore settings,
including a web password, exactly as they can already install software there.

The labels of the items are in each page, keyed by id, so the console translates them through its tables;
an id a page does not know is shown as itself.

## 6. Applying a restore at boot

The request is two things:

- the staged archive, `/userdata/.restore/backup.tar.gz` (not `/orb_data`, whose free space is kept for
  the recovery suite and the crash reports; a factory reset leaves this directory alone);
- the marker `/orb_data/.restore` (`archive=`, `items=ui,light,...`, `reset_first=0|1`, `source=web|recovery`),
  written with `fsync` after the archive, so a marker always names a complete archive.

At the next boot, `boot begin` sees the marker and answers that maintenance is pending (exit 5, as for a
factory reset; `reset_first=1` writes the factory reset's own marker too). `system_init.sh` then, before
`mixpad_configd`:

1. shows **RESTORING – do not cut the power** (`mixpad_recovery_lcd --state RESTORING`);
2. runs the factory reset if one is pending (section 7.3 of the boot-loop document), without its reboot;
3. runs `mixpad_updater restore --run`:
   1. checks the archive again (section 4) and that every chosen item is in it;
   2. writes each file of each chosen item: temporary file, `fsync`, `rename`, in the item's own place;
      for `bluetooth`, the item's directory is emptied first, so it ends as in the archive;
      the `.bak` of a restored settings file is removed, so an older copy can never take over;
   3. `sync`, deletes the marker, then the staged archive;
4. restarts the device, so that `wpa_supplicant` and BlueZ, which started before the guard, read the
   restored files, and every daemon starts on them.

A power cut before step 3.3 leaves the marker and a complete archive: the next boot runs the restore again
from the start, and every step can be repeated. If the archive is invalid or a file cannot be written,
the marker and the archive are deleted and the device starts in Recovery Mode with the error, as for a
failed factory reset: a restore that cannot complete must not become a cycle of restarts.

Clean restarts are not counted by the boot guard, and a restore that leaves settings a daemon then
crashes on is caught by the guard like any other boot loop.

## 7. Alternatives considered

| Alternative | Why not |
| :--- | :--- |
| Restore live, through `mixpad_configd`'s `Set` on D-Bus | Only covers configd's namespaces: not Wi-Fi, energy, Bluetooth or the certificate, and not Recovery Mode, where configd may be the problem. Two paths to keep equal |
| Backup and restore in Go, in `mixpad_webd` | The recovery page could not use it, and the item table would exist twice (Go for the console, C for recovery) |
| Copy `/userdata/cfg` whole | No choice of parts; carries `dhcpcd.duid` and stock files to another device |
| A restore without a restart | `wpa_supplicant`, BlueZ and every daemon would have to reload their files one by one; a restart is about 80 seconds and is always right |
| Stage the archive in `/orb_data` | Its free space is kept for the recovery suite and the crash reports ([`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md), section 10); `/userdata` has room and survives the reboot |
| Encrypt every archive with a passphrase | Not wanted (owner's decision): the archive is kept like a password. It would also need a key derivation and an authenticated cipher in the C recovery suite |

## 8. Implementation plan

Each step is one commit with its tests, and updates the owning documents.

1. **`mixpad_updater backup --list|--create` and `restore --inspect|--request|--run`** (done,
   `src/recovery/backup.c`): the item table, a small tar writer (ustar) on zlib, the reader from
   `pkg_stream.c` (its JSON cursor and tar reader are exported for this, `pkg_json_*` and `pkg_tar_*`), the
   checks of section 4. `--create` prints the archive's path, suggested name and size as JSON;
   `--reset-first` records the factory reset through the guard (`boot_guard_request_reset`). Tests on a fixture root: a round trip of every item; a partial restore leaves the other
   files untouched; `--reset-first`; archives with `..`, an absolute name, a link, a name outside the
   item, a wrong checksum, an unknown format, an unknown item; a power cut between files; every file of
   `mixpad_configd`'s namespace table is brought back by a full restore (the test reads the file names from
   the Go table, `configd/daemon.go`). `src/recovery/tests/backup_test.c`, `scripts/test.sh c`.
2. **Boot** (done): `boot begin` reports a pending restore (exit 5 and a `pending=reset|restore|reset,restore`
   line); `system_init.sh` (`run_pending_and_reboot`) runs the reset under `ERASING`, then the restore under
   `RESTORING`, then restarts, or starts Recovery Mode with the error of the step that failed. Shell tests
   with stub binaries, as for the factory reset.
3. **Web console** (done): the endpoints (`webd/backup.go`, with the flush before `--create` through the
   device's `CommitSettings`), the *Backup and Restore* card in System & Time, French strings. The restore's
   confirmation is the browser's own dialog, as for deleting a crash report. Go tests with a stub updater
   (`webd/backup_test.go`).
4. **Recovery page** (done): the *Backup and restore* card and the five endpoints in
   `mixpad_recovery_web`, which run the same `mixpad_updater` commands. The end-to-end test of the recovery
   page (`src/recovery/tests/recovery_web_test.sh`) grows a backup, its single download, an inspect, a
   staged restore then applied with `restore --run`, and an archive from another device with
   *erase first*.
5. **On the device** (done, except a restore onto a second unit: the plan and results are in
   [`settings_backup_and_restore_test_plan.md`](settings_backup_and_restore_test_plan.md)), with the owner's agreement: back up everything, factory reset, restore everything,
   and compare `/userdata/cfg` and the light's behaviour with before; then a partial restore; then a
   backup made from the recovery page. A restore onto another unit needs a second one: restore a backup of this one
   there with every item, and check the steps of section 3.1.

The recovery suite updates itself through a full package, as for the boot guard: steps 1 and 2 reach a
device with it.

## 9. Use for the acceptance tests of the factory reset

Step 8 of the boot-loop plan erases the device's settings several times. With this in place:

1. Before: **Download backup** with everything ticked (the archive holds the Wi-Fi password, the Home
   Assistant token and the certificate key: keep it off shared storage).
2. Run the tests: forced boot loops, the three factory-reset triggers, a power cut during `ERASING`.
3. After: **Restore** from the recovery page or the console, everything ticked, with *Erase the settings
   that are not restored*. The device comes back with its settings, its link to Home Assistant (same
   token, same certificate) and its pairings.

## 10. Decisions (owner, 2026-11-30)

1. **Backup from the recovery page too** (section 5.2), so a broken device can still be saved, and its replacement set up from it.
2. **No encryption** (section 4).
3. **Defaults**: every item ticked for a backup, the network identity included; every item in the archive
   ticked for a restore, except the identity items when the archive comes from another device.
4. **Restoring onto another unit is close, not a clone** (section 3.1): the device identity, the DHCP
   identity and the MAC addresses stay the unit's own, and the few steps left are done by hand. Replacing
   a unit is rare.
5. **Sound files are not part of a backup**; the volume is (`volume`).
