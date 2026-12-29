# Boot-Loop Recovery and Factory Reset

**Status: design, not implemented (2026-11-30).** This document owns four things: how the device decides it
is in a boot loop and what it does then, when a boot counts as healthy, the crash reports, and the factory reset (what it erases,
and its three triggers: the web console, the recovery page, and the button held during boot). It builds on
mechanisms owned elsewhere and links to them instead of repeating them:

- process tiers, the hardware watchdog, the panic reboot and the 30-second hold:
  [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md);
- the recovery suite, Recovery Mode and the crash-loop rule of `user_services.sh`:
  [`software_updates.md`](software_updates.md);
- the button gestures (7 presses, 10 presses): [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md) and
  [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md);
- the partitions and the stock boot: `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)).

## 1. Why: the boot loop of 2026-11-29

A reboot requested from the web console was followed by two more reboots that nobody requested, each about
20 seconds into the boot. The third boot completed. The device keeps its logs in RAM, so the only record is
in pstore (`/sys/fs/pstore`, which survives a warm reset). Both `dmesg-ramoops-1` and the previous boot's
`console-ramoops-0` show the same kernel panic:

```text
[ 20.816] Unable to handle kernel NULL pointer dereference at virtual address 00000008
[ 20.816] CPU: 2 PID: 2471 Comm: ffmpeg
[ 20.816] PC is at drm_gem_handle_create+0x24/0x50
[ 20.816] LR is at rockchip_drm_fb_create_handle+0x34/0x44
          drm_mode_getfb <- drm_ioctl <- SyS_ioctl
[ 20.832] Kernel panic - not syncing: Fatal exception
          (CPU1 was running io.flutter.ui: the touch UI was starting)
```

**Cause.** The `ffmpeg` process is the web console's screen capture: `GET /api/screen/shot` runs
`ffmpeg -f kmsgrab`, which calls `DRM_IOCTL_MODE_GETFB` on the framebuffer that is on screen. Address
`0x8` is `obj->dev` in `drm_gem_handle_create`, so the framebuffer had **no GEM object**. Our reading,
which fits that trace: until the Flutter UI shows its first frame, the screen still shows the boot logo,
which the Rockchip 4.4 kernel displays from a framebuffer of its own with no GEM object behind it. A
capture made during that window crashes the kernel. `kernel.panic_on_oops=1` then reboots the device 10
seconds later, which is the intended behaviour. A browser tab on the console's *Screen* page polls the
capture every 1.5 to 3 seconds and keeps doing so while the device restarts, so the next boot can hit the
same window again. The third boot probably escaped by timing. Pressing the button did not help: the
gestures only start after this point in the boot.

**What it shows.**

1. The kernel bug needs its own fix, independent of this design (section 11): the screen capture must not
   run before the UI has drawn a frame. It only needs a request at the wrong time, from any client.
2. Nothing on the device counts reboots. The protections we have work *within* one boot: the crash-loop
   rule of `user_services.sh` (three quick failures of the UI or `mixpad_webd`), the interrupted-update
   marker, the watchdog and the panic reboot. A fault that kills the kernel, or that reboots before the
   third strike, repeats for ever. Here it happened to stop after two loops.
3. The only ways in were SSH during the first 20 seconds of a boot, or the `/oem/watchdog.off` escape
   hatch, which does not help against a panic.

## 2. What already exists, and the gap

| Mechanism | Covers | Does not cover |
| :--- | :--- | :--- |
| `S50dropbear` (SSH, adb, hardware watchdog kicks) from about 7 s | Remote access in every boot, a hung system (reset after 30 s) | A loop of reboots: every reset just starts the next boot |
| `kernel.panic=10`, `panic_on_oops=1` | A dead kernel reboots by itself | The same, and it causes the loop when the panic repeats |
| `user_services.sh` crash-loop rule | The UI or `mixpad_webd` dying 3 times within one boot → Recovery Mode | A crash that takes the whole system down, or any reboot |
| `/orb_data/.update_in_progress` | An update that was interrupted → Recovery Mode at the next boot | Anything not caused by an update |
| 30-second hold (`mixpad_btn_daemon`) | Rebooting a wedged system | Leaving a loop: it adds one more reboot |

The gap is a **count of failed boots that survives reboots** and a rule that acts on it before the part of
the boot that fails. Recovery Mode itself already exists and is reused unchanged: `mixpad_recovery_lcd` and
`mixpad_recovery_web` from `/orb_data/recovery`, with SSH, the package upload and the fetch from a URL.

## 3. Boot loop: definitions

**A boot attempt** starts when `system_init.sh` runs the boot guard (section 5), about 11 to 12 seconds
after the kernel starts (measured: `S50dropbear` at 6.7 s, the watchdog armed at 11.7 s,
`mixpad_btn_daemon` at 11.9 s). That is after SSH and the hardware watchdog are running, and
before any program of ours that drives the display or the network: early enough to catch the panic of
2026-11-29 (20.8 s), and late enough that remote access never depends on it.

**A boot attempt fails** when it ends **uncleanly**: a kernel panic, or a reset the kernel did not ask for
(the hardware watchdog after a hang). The guard tells this from what the kernel left in pstore, which is RAM
and survives a warm reset (section 3.1). A boot that ends with a clean reboot does not fail, whenever it
happens (section 3.4).

**A boot loop** is **5 consecutive failed boot attempts** with no healthy boot (section 4) between them.
The sixth boot enters Recovery Mode instead of starting the user services.

### 3.1 How the previous boot ended: read, not written

At each boot the guard first reads the RTC and pstore. Reading them costs nothing and writes nothing. The
rules apply in this order:

| What the guard finds | Previous boot ended by | Failed? |
| :--- | :--- | :--- |
| a readable `dmesg-ramoops-*` record (header `Panic` or `Oops`) | a kernel panic (as on 2026-11-29) | yes |
| the RTC shows a cold start (below) | a power cut | no |
| `console-ramoops-0` whose last kernel line is `reboot: Restarting system` | a clean reboot: requested from the web console or SSH, by the updater, by the 30-second hold | no |
| `console-ramoops-0` without that line | a reset the kernel did not see coming: the hardware watchdog after a hang | yes |
| nothing | a cold start whose RAM was fully lost | no |

**A cold start is read from the RTC, not from pstore.** Whether a power cut empties pstore depends on how
long it lasts, because the DRAM keeps its contents for a while without power (tried on 2026-11-30):

| Cut | pstore at the next boot |
| :--- | :--- |
| a flicker, under one second | every record intact, no visible bit errors |
| about 10 seconds | every record still there, with random bit errors in the text; one record's header damaged badly enough that pstore exposed it as `dmesg-ramoops-1.enc.z` |
| a long outage (minutes) | empty |

The console log of a cut boot has no restart line, so on pstore alone a flicker or a short cut would look like
a watchdog reset. The RTC tells them apart. It is in the RK809 PMIC and has no
backup supply: a power cut restarts it at **2017-08-04 09:00:00**, and it keeps counting through warm resets.
So the guard reads `/sys/class/rtc/rtc0/since_epoch` and the uptime, and decides **cold start** when the RTC
is within 10 seconds of `1501837200 + uptime` (the PMIC starts 2 to 3 seconds before the kernel). After a warm
reset the RTC either holds a real date (the kernel copies the time into it every 11 minutes while `ntpd` is
synchronised, and setting the time by hand writes it) or is ahead of that by at least the length of the
previous boot. Measured at about 2 seconds of uptime:

| Boot | RTC | RTC − (2017-08-04 09:00:00 + uptime) | Rule |
| :--- | :--- | ---: | :--- |
| after the flicker, the 10-second cut and the long outage | 2017-08-04 09:00:04 each time | about 2 s | cold |
| after a clean reboot | 2017-08-04 09:00:39 | about 37 s | warm |
| after the watchdog reset | 2026-11-30 18:06:39 | years | warm |

A panic record still wins over a cold start: a panic followed by a power cut, before the guard ran, is
still a panic. Records whose header pstore could not read (`*.enc.z`) are damaged, not evidence: the guard
deletes them without a report. After a cold start the console log is the decayed log of the cut boot: it is
not saved.

The PMIC's own power-on reason does not help: it reads `on=0x40, off=0x00` after every kind of boot.

The kernel prints `reboot: Restarting system` from `kernel_restart()`, the path every requested reboot takes,
as the last line of the console log (read on the device, 2026-11-30). A panic reboot goes through
`emergency_restart()` and does not print it, and the hardware watchdog gives the kernel no chance to
print anything. Checked on the device (2026-11-30): with the watchdog feeder of `S50dropbear` stopped
(`kill -STOP`), the SoC reset 30 to 40 seconds later, and the next boot found a console log whose last lines
were ordinary driver messages, no restart line, and no new dmesg record.

**One panic can leave two records.** The panic of 2026-11-29 left `dmesg-ramoops-0` (`Oops#1 Part1`) and
`dmesg-ramoops-1` (`Panic#2 Part1`): the kernel dumps once at the Oops and again at the panic it causes, and
the second holds the same lines and those logged up to the panic. The guard clears the records it saves at
every boot, so the records it finds together all come from the previous boot: they make one crash report and
count as one failed boot.

The guard deletes each dmesg record once it is saved (section 3.3), so any record it finds is new.

### 3.2 The streak file: written only after a failure

There is **no write to the flash on a normal boot**. The guard keeps state only while something is wrong:

| Item | Choice | Why |
| :--- | :--- | :--- |
| Where | `/orb_data/boot_guard` (a few lines of `key=value`: `failed`, the kind of the last failure, the date the streak began) | `/orb_data` is ext4, mounted read-write before `S50`, holds the permanent recovery suite, and **a factory reset does not touch it**. `/userdata` may be what is broken, and is what a reset erases. `/tmp` does not survive. |
| Created | By the first failed boot found (section 3.1), with `failed=1` | The evidence is in pstore, which survives the warm reset, so nothing has to reach the flash *before* the crash. The guard writes it in the next boot. |
| Incremented | By every further failed boot | Written to a temporary file, `fsync`, `rename`, `fsync` on the directory, so a crash during the boot that follows cannot lose it |
| Left unchanged | By a clean reboot or a cold start | Neither proves the software sound or broken (sections 3.4 and 3.5) |
| Deleted | When a boot is declared healthy (section 4): the loop is resolved. Also after a successful update, and at the end of a factory reset | No file means no streak |
| Set to 4 | By *Try a normal start* in recovery (section 6) | One more failure returns to Recovery Mode |
| Wear | Nothing on a healthy device. A few hundred bytes plus one crash report (section 3.3) per failed boot | Flash is written only when there is something to record |

At each boot the guard reads `failed` (0 when the file is absent), adds the previous boot if it failed,
and decides:

| `failed` | Decision | What starts |
| :--- | :--- | :--- |
| 0 to 4 | **Normal boot** | Everything, as today |
| 5 to 7 | **Recovery Mode (boot loop)** | `system_init.sh` priorities 0 to 2 as today (configuration, dimmer, button failsafes, Wi-Fi supervisor, thermal), then the recovery suite in place of `user_services.sh start` |
| 8 or more | **Safe Mode** | Only what the boot needs to be reached and repaired: `S50` (not ours to skip), `mixpad_btn_daemon` (30-second hold) and the recovery suite. `mixpad_configd`, `mixpad_dimmerd`, `btn_listener.sh`, `wifi_failover.sh` and `thermal_supervisor.sh` are not started |

Safe Mode exists because Recovery Mode still starts the system daemons of priorities 1 and 2: if one of
them is what crashes the kernel, Recovery Mode would loop too, and three failed recovery boots escalate.
In Safe Mode the kernel's own thermal trips still protect the SoC (passive at 70 °C and 85 °C), and the
PL7211 keeps whatever output it had, because a warm reboot does not reset it. The light cannot be changed
until the device leaves Safe Mode.

Recovery and Safe Mode never delete the file. A restart of Recovery Mode is a clean reboot, which leaves the
count as it is, so the device comes back to Recovery Mode and does not escalate. A recovery boot that stays
up 5 minutes sets a count above 5 back to 5 (section 4), so that only recovery boots that die young reach
Safe Mode.

An interrupted update (`/orb_data/.update_in_progress`) keeps its current priority. It enters Recovery Mode
whatever the count says.

### 3.3 Crash reports

Every failed boot leaves a **crash report** in `/orb_data/crash/`, whether or not it is part of a loop. A
single panic followed by a healthy boot is still worth reading later.

| Item | Choice |
| :--- | :--- |
| Content | For a panic: the `dmesg-ramoops-*` record and the previous boot's `console-ramoops-0`. For a watchdog reset: the console log, the only evidence |
| Files | `<id>.txt.gz`: a short header (kind, date found, uptime at the end, kernel and software versions) followed by the records, gzip'd and never changed again. `<id>.meta`: `key=value`, the only part that changes (`resolved=<date>, after N failed boots` when the streak ends) |
| Id | A sequence number and the date found, in UTC (`0007-20261130-051214`, or `0007-nodate` when the clock was not set). The crash itself happened during the previous boot, at the uptime the header gives. At 12 s the clock comes from the RTC: it is right after a warm reset once `ntpd` has synchronised for 11 minutes or the time was set, and wrong (2017) otherwise. A date before 2020 is shown as *date unknown* |
| Size (measured, 2026-11-30) | dmesg record 95 to 105 KB raw (128 KB slot), about 25 KB gzip'd. Console log 385 KB raw (512 KB slot), about 50 KB gzip'd. **About 75 KB per report** |
| Kept | The **10** newest. Saving the eleventh deletes the oldest. At most about 1 MB |
| Order of writes | Report, `fsync`; streak file, `fsync`; then delete the pstore record. A power cut in between saves the same record again at the next boot: the header carries a checksum of the record, and the guard skips a record whose checksum matches the newest report, so it is neither duplicated nor counted twice |
| Factory reset | Keeps them: diagnostics, not owner data |

The two old Oops records that pstore holds today (never cleared) become the first two reports when the guard
is installed.

**Reading and deleting them.** Both the web console and the recovery page list the reports (date, kind,
resolved or not, size), offer each as a download, and delete one or all after a confirmation dialog
(*"Delete this crash report? It cannot be recovered."*). The API is the same in `mixpad_webd` and
`mixpad_recovery_web`:

| Endpoint | Does |
| :--- | :--- |
| `GET /api/crash-reports` | The list, newest first, with the current streak (`failed`, since when) |
| `GET /api/crash-reports/<id>` | The report as `<id>.txt.gz` |
| `DELETE /api/crash-reports/<id>`, `DELETE /api/crash-reports` | Delete one, or all |

The list comes from `mixpad_updater crash list --json`, and a download is the file read as it is.
Deleting goes through `/orb_data/recovery/mixpad_updater crash delete <id>|--all`, so one program owns
every write to `/orb_data`. An id is checked (`0-9`, `a-z`, `-`) before it reaches a path. In the web console the list is a **Crash reports** card on the System & Time tab, above the
factory reset; it is empty and collapsed on a device that never crashed. Deleting a report does not touch
the streak file.

### 3.4 Accepted limitation: clean reboots are not counted

A loop of **clean** reboots (section 3.1) is not detected as a boot loop: they neither count nor end a
streak. The alternative is to count every boot that began and clear the count when it becomes healthy,
which writes the flash twice on every boot of the device's life. To keep flash wear to what is needed, the
guard writes only when pstore shows a failure, and accepts this gap.

It is acceptable because these devices rarely reboot, and almost never by themselves. A wall dimmer reboots
for a software update, after a power outage, or when someone asks for it. The only programs of ours that
reboot without a person asking are the updater, which reboots once per install and has its own
interrupted-update marker, and the 30-second hold, which needs a person. A fault that would make one of them
reboot in a loop is not expected, and is handled within the boot by the existing crash-loop rule of
`user_services.sh`, which ends in Recovery Mode, not in a reboot.

The faults this design is for, a kernel panic or a hang, always end uncleanly and are always counted.

### 3.5 Power cuts

A wall dimmer loses power with its circuit, and a storm can do that several times within a few minutes. A
cold start (section 3.1) neither counts nor ends a streak: a boot cut short by a power cut proves nothing
about the software. A real boot loop keeps building the count, because panics and watchdog resets are warm
resets, which leave the RTC running. If the RTC rule ever misreads a cut as a warm reset, that boot counts as
one failure, which is the conservative outcome: a single failure never reaches Recovery Mode.

## 4. When a boot is healthy

A boot is declared healthy by whichever of these two comes first:

1. **Fast path, about 60 seconds of full health.** The watchdog loop of `user_services.sh` already counts how
   long the UI and `mixpad_webd` have been well (`gui_ok_streak`, `webd_ok_streak`, in 5-second ticks).
   When both reach 60 seconds for the first time in this boot, it also checks that `mixpad_configd` and
   `mixpad_dimmerd` are running, then runs `mixpad_updater boot healthy`. That deletes the streak file if
   there is one, and marks the newest report resolved; on a device with no streak it writes nothing. On a normal boot that happens about 75 to 85
   seconds after the kernel starts. It means: every service started, the UI drew and kept drawing, the
   web console answered `/api/health` on loopback, and nothing restarted for a full minute.
2. **Backstop, 5 minutes up.** A boot that has stayed up 5 minutes in normal mode is not a boot loop, even if
   the fast path never completed. That happens, for example, when the Wi-Fi recovery hotspot or the
   password recovery took over the screen and port 80, which pauses the watchdog's checks. Whatever fails
   after that is handled within the boot by the watchdog and the crash-loop rule, which end in Recovery
   Mode, not in a reboot.

Neither path depends on the network: the health probe is on loopback, and a device without Wi-Fi still
becomes healthy.

In **Recovery Mode or Safe Mode** the streak is never ended automatically. The 5-minute backstop sets a
count above 5 back to 5 instead (section 3.2). In Recovery Mode after an interrupted update, the marker decides, as today.

Why not the first minute alone: the panic that caused this design came at 20 seconds, and UI crashes
usually happen within seconds of a start. Sixty seconds of every service being well catches both with a
wide margin.

## 5. Where the guard sits in the boot

```mermaid
flowchart TD
    A["S50dropbear (~7 s): SSH, adb, hardware watchdog"] --> B["S98_lunch_init: panic sysctls, LCD on, zram"]
    B --> C["system_init.sh priority 0: check remote access"]
    C --> D["priority 1: proc_limits init, governor, GPIO 104"]
    D --> G1["BOOT GUARD (~11 s)<br/>1. read pstore: how did the last boot end?<br/>2. only if it failed: save a crash report, failed++<br/>3. button held? boot gate screen"]
    G1 -->|"factory reset requested<br/>(marker or button)"| R["Erase (screen: ERASING), end the streak, reboot"]
    G1 -->|"failed ≥ 8"| S["Safe Mode: btn daemon + recovery suite only"]
    G1 -->|"failed 0–7"| E["priority 1–2 daemons as today<br/>configd, dimmerd, buttons, Wi-Fi, thermal"]
    E -->|"failed 5–7, or button: recovery"| RM["Recovery Mode (existing)"]
    E -->|"failed 0–4"| U["user_services.sh start"]
    U --> H["watchdog: 60 s healthy → streak file deleted"]
```

The guard runs after priority 1 because `proc_limits.sh init` and the governor are harmless and give the
rest of the boot its CPU tiers, and before `mixpad_configd` because a factory reset must erase the
configuration before the daemon that owns it opens it.

It is called from `/oem/system_init.sh`, which an update package can replace. The overlay scripts
(`S50dropbear`, `S98_lunch_init`) are not changed: only provisioning installs them (see
`provisioning_and_hardening.md`, 7.1), so logic placed there could never be fixed by an update.

**If the guard is missing or broken** (an old recovery suite, a bad binary), `system_init.sh` logs it and
boots normally. Falling back to normal keeps a fault in the guard itself from preventing every boot.

## 6. Recovery Mode from a boot loop

Recovery Mode is entered through the existing `user_services.sh recovery "<reason>"`, with a reason such as
*"Boot loop: the last 5 starts did not reach a healthy state (last: kernel panic in ffmpeg)."* The LCD and
the web page are the existing ones; the page changes as follows.

| Recovery page | Change |
| :--- | :--- |
| Reason | The reason line above, with the streak (`failed`, since when) |
| Crash reports | **New.** The list, download and delete of section 3.3 |
| Diagnostics | **New.** `GET /api/diagnostics` returns the streak, the newest crash report, `last_update_error.log` and the installed versions as one text file (a *Download diagnostics* button) |
| Upload / fetch a package | Unchanged. A successful install ends the streak: the updater's health gate is a healthy boot |
| *Reboot* | Unchanged, now labelled **Restart in recovery**: a clean reboot leaves the count as it is, so the device comes back here |
| *Try a normal start* | **New.** `POST /api/boot/retry`: sets the count to 4 and reboots. One failed boot brings the device straight back here |
| *Factory reset* | **New**, see section 8.2 |

SSH works as in every boot, since `S50` does not depend on the guard. From a shell,
`/orb_data/recovery/mixpad_updater boot status` shows the streak and the reports, and `boot reset` ends
the streak.

**No automatic retry (owner's decision, 2026-11-30).** The device stays in Recovery Mode until a person
acts: *Try a normal start*, a package, a factory reset, or SSH. Entering Recovery Mode means five boots in a
row failed, which is worth a person's attention; retrying on a timer would hide it and, with a persistent
fault, keep crashing the kernel.

## 7. The factory reset

### 7.1 What it means here

A factory reset returns the device to **the state of a freshly converted device running the software that is
installed now**. It erases the owner's configuration and pairings. It does not:

- **roll back the software.** No factory image exists: the stock Orvibo software was removed during
  conversion, updates keep no payload backups, and `/oem` has about 27 MB free. To restore the software,
  install a package (from Recovery Mode if needed). A package kept on the device for this is considered,
  not designed (section 10). The reset can report files that differ from the
  update manifest (`mixpad_updater verify-installed`) on the recovery page.
- **take remote access away.** SSH keys, host keys and the root password survive (`/oem/ssh_keys`,
  `/oem/dropbear`, `/oem/shadow.custom`). Remote access always comes first in this project, and the reset is
  most often needed when something else has failed.
- **use the Rockchip `misc` and `recovery` partitions** (`rkflash0p3`, `rkflash0p5`). Section 9 explains why.

### 7.2 What it erases and keeps

From the files on a real device (2026-11-30):

| Path | Action | Note |
| :--- | :--- | :--- |
| `/userdata/cfg/*.json`, `*.json.bak`, `*.json.lock` (`button`, `dimmer`, `dimmer_coordinator`, `display`, `energy`, `ha_link`, `homeassistant`, `locale`, `media`, `mqtt`, `network`, `syslog`, `system`, `ui`, and any added later) | **Erase** | Settings, tiles and widgets, Home Assistant link and token, MQTT, web password, device name, time zone, energy totals. `mixpad_configd` recreates defaults (it already self-heals a missing file) |
| `/userdata/cfg/tls.crt`, `tls.key` | **Erase** | `mixpad_webd` generates a new certificate. Home Assistant no longer connects, because it pinned the old one: **Reconfigure** there pins the new certificate and gets a new token ([`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), 4.5) |
| `/userdata/cfg/wpa_supplicant.conf` (and `.lock`) | **Erase**, unless *keep Wi-Fi* | Stock `S36load_wifi_modules` copies the empty template `/etc/wpa_supplicant.conf` when the file is missing or empty (read on the device), so Wi-Fi starts with no network. `wifi_failover.sh` opens the recovery hotspot and BLE Improv after its 180-second outage rule |
| `/userdata/cfg/hosts` | **Rewrite** as stock: `127.0.0.1 localhost` and `127.0.1.1` with the stock host name from `/etc/hostname` (`rk3326_64`) | `/etc/hosts` links to it. Nothing of ours writes it; any host the owner added goes. `mixpad_configd` sets the device's host name at run time, independently |
| `/userdata/lib/bluetooth/*` | **Erase** the contents | BlueZ pairings (`/var/lib/bluetooth` links here, so the directory stays) |
| `/userdata/lib/btproxy/*` | **Erase** the contents | The Bluetooth proxy's bonds (`ha_bluetooth_proxy_design.md` §5) |
| `/userdata/mixpad_ui/*` | **Erase** the contents | UI state (`flutter_engine/`) |
| `/userdata/cfg/dhcpcd.duid` | Keep | The DHCP identity: the device gets its reserved address back |
| `/userdata/cfg/.wpa_supplicant.conf.bak`, `wifi_chip`, `bt_pcba_test`, `bin/`, `recovery/`, `config/speech/` | Keep | Stock files the base system needs or recreates (`lean_system_and_boot.md`, 4.2) |
| `/userdata/flutter_gui/`, `/userdata/update-manifest.json` | Keep | Installed software and its record |
| `/userdata/audio/` | Keep | The owner's sound files. Provisioning installs the default chime, not updates, so erasing it would leave provisioning silent |
| Anything else in `/userdata` (for example a tool the owner copied there) | Keep | The reset only removes what our software writes |
| `/oem/watchdog.off` | **Erase** | The reset leaves the safety defaults on |
| `/orb_data/recovery*` | Keep | The recovery suite is permanent |
| `/orb_data/boot_guard` | Delete | The reset ends any streak |
| `/orb_data/crash/` | Keep | Diagnostics, not owner data. They can be deleted from either web page |
| `/overlay` (`/etc` overrides), `/oem` programs | Keep | Installed by provisioning and updates |

The configuration files are erased with a **rule plus an allowlist** (everything in `/userdata/cfg` except
`dhcpcd.duid`, `.wpa_supplicant.conf.bak`, and `wpa_supplicant.conf` when Wi-Fi is kept), so a namespace
added later is reset without updating the list. The other directories are named explicitly. One table
owns the list: the code of `mixpad_updater factory-reset` and this section must agree, and a test checks
the code against a fixture tree. The erase never follows a symbolic link: a link is removed, what it points
to is kept.

### 7.3 How it runs (any trigger)

All three triggers end in the **same procedure**, run at boot by the guard before `mixpad_configd` starts, so no
daemon holds a configuration file open or writes it back from memory afterwards:

1. **The request is written first**: `/orb_data/.factory_reset` (`keep_wifi=0|1`, `source=web|recovery|button`),
   with `fsync`. The button always writes `keep_wifi=0` (owner's decision): it is the last resort, and the
   hotspot provisions the device again. The web console and the recovery page write it and reboot. The button gate writes it and
   continues in the same boot.
2. The guard sees the marker. `mixpad_recovery_lcd` shows **ERASING – do not cut the power**.
3. Erase as in 7.2 (`/oem` is remounted read-write only to remove `watchdog.off`, then back to read-only).
   `sync`.
4. Delete the streak file, log `factory reset (source)` to syslog, delete the marker, `sync`.
5. Reboot. The next boot is an ordinary first boot. A reboot rather than continuing makes sure that
   `wpa_supplicant`, which started before the guard with the old network, starts again with the new file.

If the power is cut during steps 2 to 4, the marker is still there and the next boot runs the reset again
from the start. Every step can be repeated safely. The erase never touches what step 1 wrote.

**If the erase fails** (a file that cannot be removed), the marker is deleted all the same and the device
starts in Recovery Mode with the error, instead of rebooting: a reset that cannot complete must not turn
into a cycle of reboots, which the guard would not count (section 3.4). The recovery page offers the reset
again.

In code: `mixpad_updater factory-reset --request --source web|recovery|button [--keep-wifi]` writes the
marker; `boot begin` exits 5 when it is present (`pending=reset`); `system_init.sh` (`run_pending_and_reboot`)
then runs `mixpad_updater factory-reset --run`, which refuses to run without the marker, and reboots. A
settings restore requested for the same boot runs right after the reset, before that one reboot
([`settings_backup_and_restore.md`](settings_backup_and_restore.md), section 6).

### 7.4 After the reset

- The screen shows the default home page, with no Home Assistant link.
- The web console has no password, until one is set in **System & Time**.
- With *keep Wi-Fi*, the device returns at the same address. Without it, it opens the
  `OpenMixPad-XXXXXX-Recovery` hotspot (the reset clears the device name) and BLE Improv
  (`wifi_recovery_and_provisioning.md`), like a new device.
- Home Assistant shows the device as unavailable. Use **Reconfigure** there ([`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), 4.5): the entities and their history stay.
- SSH works with the same password and keys. If the owner had limited it to keys or turned it off, it is fully on again
  (`provisioning_and_hardening.md`, 5.1.1).

## 8. Triggers

### 8.1 Web console: System & Time

A **Factory reset** card at the bottom of the System & Time tab, styled as a danger zone, below the reboot
button. Its button opens a confirmation dialog:

> **Erase this MixPad?**
> All settings, tiles and widgets, the Home Assistant link, MQTT, the web password and Bluetooth pairings
> will be erased. The installed software, the SSH keys and the device's network address reservation are
> kept. The device restarts twice (about two minutes).
>
> ☑ Keep the Wi-Fi connection *(uncheck: the device opens its setup hotspot, as when new)*
>
> [Cancel] [**Erase and restart**]

- `POST /api/system/factory-reset` `{"keep_wifi": true}`, under the same authentication as every other
  write (when a password is set). `mixpad_webd` runs
  `/orb_data/recovery/mixpad_updater factory-reset --request --source web [--keep-wifi]`, which owns the
  marker format, answers `202`, then reboots through its existing graceful path (`POST /api/system/reboot`'s:
  it flushes the settings, which the reset erases at the next boot anyway). If the request cannot be
  recorded, it answers `503` and does not reboot. Like the recovery page, it accepts only
  `application/json` (section 8.2), and refuses during an update (`409`).
- The page then waits as it does after a reboot. With Wi-Fi kept, it reloads to a fresh console. Without
  it, it says how to reach the hotspot.
- Its strings go in the central tables (`localisation_design.md`).

Keep Wi-Fi is checked by default: someone using the web console is on that Wi-Fi, and unchecking it cuts
them off until they provision the device again.

### 8.2 Recovery page

The same dialog and the same endpoint, `POST /api/system/factory-reset` in `mixpad_recovery_web`, which
writes the marker by running the same `mixpad_updater` subcommand and reboots. The recovery page has never
required authentication (it already accepts packages and reboots from the LAN), so this adds nothing to
what an attacker on the LAN can already do. It does stop a page on another website from triggering it
through a browser on the LAN: `POST /api/system/factory-reset` and `POST /api/boot/retry` accept only
`application/json`, which a cross-site page cannot send without a CORS preflight that this server never
answers, and `DELETE` always needs one.

The page also shows the reason Recovery Mode started (`last_update_error.log`, which
`user_services.sh recovery` writes), the streak, the crash reports (download, delete one or all after a
confirmation), *Download diagnostics* (`GET /api/diagnostics`: the guard's status, the last reason, the
installed release and the newest crash report uncompressed), *Try a normal start* when there is a streak
(`POST /api/boot/retry`, after a confirmation), and *Restart in Recovery Mode* in place of *Reboot* during
a boot loop.

### 8.3 The button held during boot

**Where.** In the boot guard (section 5), right after pstore is read and before `mixpad_configd`,
the 30-second hold daemon and the button listener start. That is about 12 seconds after the kernel starts.
SSH and the hardware watchdog are already running. Nothing that reads the button is running yet,
so the gate owns the button alone. It cannot trigger the 30-second reboot, the 7-press hotspot or the
10-press password recovery by mistake.

**Cost on a normal boot.** One `EVIOCGKEY` read of `/dev/input/event3`. If `KEY_F2` is up, the gate returns at
once and the boot continues. The guard never waits for a press.

**The gate**, when the button is down at that moment (`mixpad_recovery_lcd --boot-gate`, which owns the
screen and turns the backlight on):

| Time since the screen appeared | Screen | Release now → |
| :--- | :--- | :--- |
| 0 to 5 s | **Release now to start in Recovery Mode.** Keep holding to erase this device. | Recovery Mode (this boot, streak untouched) |
| 5 to 15 s | **Factory reset in 10… 9… Release to cancel.** (red, progress bar) | Cancel: normal boot |
| after 15 s | **Release the button to erase this device.** | Factory reset (section 7.3) |
| still held 30 s after that | **Button stuck? Factory reset cancelled.** | Normal boot |

- **The gate polls the key state** (`EVIOCGKEY`, every 30 ms) instead of reading events, so a lost
  event cannot confirm anything; a state it cannot read counts as still held, which can only end in
  "stuck, cancelled". If the screen cannot be opened, the gate does nothing: a release must never act
  on screens the owner could not see. After the release, the result is shown for one second.
- **Release confirms the reset**, rather than the end of the countdown. A button that is jammed or wedged
  against the wall plate never releases, so it never erases the device.
- **Last-resort blank state:** unlike the web and recovery dialogs, the boot-time button reset never
  passes `--keep-wifi` (`keep_wifi=0` always). As the last-resort recovery path, it must always return
  the device to a completely blank factory state (Wi-Fi credentials included, so it comes up in the setup
  hotspot / BLE Improv).
- The first phase gives a way into Recovery Mode on demand, without waiting for five failed boots: the
  owner who pressed the button "like crazy" on 2026-11-29 would have had a deliberate way in.
- How to use it: hold the button while the device starts and keep holding until the screen asks. "Starts"
  means after a power cut, or after a reboot from the 30-second hold. A hold of 30 seconds, then still
  holding through the reboot, reaches the gate with no power cut. On 2026-11-29 the button was held during
  boot and the device still booted normally, so U-Boot does not treat it as a recovery key. This should be
  checked again once on purpose (section 10).

**The privacy latch.** Holding the button for 5 seconds toggles the microphone privacy latch and its red LED
in hardware. No software can prevent that (`lean_system_and_boot.md`, 5.2). Any hold long enough for the
gate toggles it. The gate's last screens say *"The red light may have changed: hold 5 s after start-up to
switch it back."* It toggles once per hold, at 5 seconds, and not again until the button is released
(checked on the device, 2026-11-30).

## 9. Alternatives considered

| Alternative | Why not |
| :--- | :--- |
| A boot counter in U-Boot (`bootcount`, `bootlimit`) | The bootloader is Orvibo's build. We do not rebuild or reflash it: an error there needs Maskrom tools and an opened device. It would also count only resets, without knowing which ones were healthy. |
| Writing `boot-recovery` / `--wipe_data` to the `misc` partition, so U-Boot boots the Rockchip `recovery` partition | That recovery image is Orvibo's (`/userdata/recovery/last_log` dates from 2017). We do not know what it erases or restores, it has no SSH and no web page, and a wrong write to `misc` can leave the device booting into it for ever. |
| The counter in `/userdata` or `/tmp` | `/tmp` does not survive a reboot. `/userdata` is what a reset erases and may be what is broken. |
| Counting every boot (increment at the start, clear when healthy) | It also catches loops of clean reboots, but writes the flash twice on every boot of the device's life. Rejected to limit flash wear: section 3.4. |
| A counter in RAM through pstore's `pmsg` (survives a warm reset, no flash) | `pmsg` is disabled on this kernel (`pmsg_size=0`, no `/dev/pmsg0`). Enabling it means changing the device tree in the boot partition, which is not worth the risk. |
| Stopping the hardware watchdog kicks when the system is "unhealthy", or kicking it from the UI | Forbidden by `process_priorities_and_resource_limits.md`: it turns a sick UI into reboots, which is a boot loop. |
| The guard in `S50dropbear` or `S98_lunch_init` | Only provisioning installs them, so an update could never fix or change the guard. |
| A shell script for the button gate (`evtest` and `sleep`) | Timing and a stuck-button check are fragile in shell. The gate needs the screen anyway, which `mixpad_recovery_lcd` already draws. |
| Factory reset done live by `mixpad_webd` | The daemons hold their configuration in memory and would write it back. Running at boot, before them, with a marker that survives power loss, is simpler and safe. |
| Resetting the root password and SSH keys too | It would lose remote access, the property this project protects first. |

## 10. Open questions and hardware checks

1. **Power cuts.** Checked 2026-11-30 with a flicker, a cut of about 10 seconds and a long outage: only the
   long outage empties pstore, and the RTC restarted at its 2017 value every time, even after the flicker.
   That is the cold-start signal of section 3.1.
2. **The privacy latch during a long hold**: checked 2026-11-30, it toggles once per hold (section 8.3).
3. **A hold from power-on**: hold the button, restore power, keep holding. Check that U-Boot boots normally
   and the gate sees the button at about 12 seconds.
4. **The boot-logo framebuffer**: confirm the reading in section 1 by checking whether `GETFB` on the logo
   framebuffer panics. This test crashes the device. Run it only on purpose, with SSH ready, and it reboots
   10 seconds later.
5. **A watchdog reset leaves no restart line.** Checked 2026-11-30 (section 3.1).
6. **Decided by the owner (2026-11-30)**: Recovery Mode after 5 failed boots, Safe Mode after 8; no automatic
   retry (section 6); the button reset erases Wi-Fi (section 7.3); 10 crash reports kept (section 3.3);
   clean reboots are not counted (section 3.4).
7. **Considered, not designed: a recovery package on the device.** A copy of a full update package in
   `/orb_data` would let Recovery Mode reinstall the software with no computer and no network. It fits today,
   barely:

   | `/orb_data` (`rkflash0p10`, ext4, 1 KB blocks), measured 2026-11-30 | Size |
   | :--- | ---: |
   | Partition | 44 MB |
   | Free (root also gets the 1.6 MB reserved blocks) | 39.1 MB (40.8 MB for root) |
   | Recovery suite, two slots (a third, `recovery.next`, during a self-update) | about 0.3 MB (0.5 MB) |
   | Crash reports, at most | about 1 MB |
   | Full package `mixpad-update.tar.gz` | 29.7 MB |
   | Left with the package and the reports stored (root) | about 10 MB |

   Constraints: only one copy fits, so replacing it means deleting the old one first; the package can grow
   by about 25 % before it no longer fits with 3 MB kept free for ext4, the updater and its markers; and
   `software_updates.md` currently keeps no payload on `/orb_data`.
   - **Update (2026-12-20):** With Voice Satellite and newer daemons added, `build/update/full/mixpad-update.tar.gz`
     grew to `35.8 MiB` (`37,587,136` bytes) against `38M` available (`~39.6M` root) on `/orb_data`, leaving
     only `~2.3 MiB` after crash/recovery budgets — below the `3 MB` safety margin.
   - **Possible alternative (`/userdata/golden/`):** Store the golden package on `/userdata` (`rkflash0p13`,
     `183M` total, `136M` free) and have factory reset preserve `/userdata/golden/` while wiping the rest of
     `/userdata`.
   To decide first: which version to keep.
   The installed version repairs damaged files but not a buggy release (the panic of 2026-11-29 passed the
   60-second health check); the previous one allows a rollback, with older software reading newer settings,
   and must never downgrade the recovery suite.

## 11. Implementation plan

Each step is one commit, with its tests, and updates the owning documents (`software_updates.md` for the
recovery suite, `web_api_and_ha_integration.md` for the endpoints).

0. **Fix the panic first (independent of the rest). Done: commit `8413806`.**
   `mixpad_webd` drops the `kmsgrab` capture (`503`) until the touch UI reports that its first frame is
   on the LCD (`ui_ready` to `mixpad_uid`, published as `org.mixpad.UI.UIReady`). The kernel's
   `Freeing drm_logo memory` line, which marks the logo being replaced, is absent before the crash in both
   saved panics and present at 20.0 s in the boot that survived; it is not used as the signal because the
   kernel log wraps (on the device it was gone two hours after boot). The API document has the details. A
   possible later change is a capture made by the UI itself (it already renders offscreen for the widget
   preview), which would never ask the kernel for the framebuffer.
1. **`mixpad_updater boot begin|healthy|status|reset|retry` and `crash list|delete`** (done,
   `src/recovery/boot_guard.c`): pstore and RTC classification, the streak file, the crash reports and
   their limit of 10. `boot begin` decides once per boot (the decision is kept in `/tmp/mixpad_boot_guard`),
   prints `mode=` and `reason=` lines, and exits 0 (normal), 3 (Recovery Mode) or 4 (Safe Mode).
   `crash list --json` gives the web pages the list and the streak. Unit tests on a fixture root
   (`src/recovery/tests`, `scripts/test.sh c`), including that a clean or cold boot writes nothing.
2. **`system_init.sh`** (done): `boot begin` after priority 1 (`boot_guard_begin`), and the decision acted on
   by `start_priority_3`: normal, Recovery Mode with the guard's reason, or Safe Mode (only
   `mixpad_btn_daemon`, then Recovery Mode). A missing guard, or an old suite that answers `boot` with its
   usage, gives a normal boot. The 5-minute backstop (`boot_guard_backstop`) runs `boot healthy` in every
   mode. `user_services.sh` watchdog: `report_healthy_once` on the fast path. Shell tests with stub
   binaries in `services/tests` (`scripts/test.sh shell`).
3. **`mixpad_updater factory-reset --request|--run [--keep-wifi]`** (done): the marker, and the erase of
   7.2 run at boot, before `mixpad_configd`. Tests against a fixture `/userdata` copied from the device's
   layout check exactly what is erased and kept, links out of `/userdata/cfg`, a reset repeated after a
   power cut, and a failed reset that ends in Recovery Mode.
4. **`mixpad_recovery_lcd --boot-gate`** and the `ERASING` screen (done). The timing is a pure function
   (`src/recovery/boot_gate.c`), tested at every boundary; the screens were checked rendered headless
   (`--gate-preview MS --dump-ppm FILE`). `system_init.sh` runs the gate before `boot begin`: exit 10 runs
   `boot begin --recovery-requested`, exit 11 writes the reset request with `--source button`. The real
   button is tested on the device in step 8.
5. **Recovery page** (done): reason, crash reports, diagnostics, *Try a normal start*, *Factory reset*
   (section 8.2). Tested end to end: the real `mixpad_recovery_web` and `mixpad_updater`, built for the
   container, on a fixture root, driven with `curl` (`src/recovery/tests/recovery_web_test.sh`).
6. **Web console** (done): the System & Time cards (crash reports, factory reset), the dialog, the
   endpoints (`webd/crash_reports.go`, the same API as the recovery page minus diagnostics and retry, which
   only make sense in Recovery Mode). The crash reports card is hidden while there is no report and no
   streak. Go tests with a stub updater; French strings in `web.fr.json`.
7. **`scripts/status.sh`** (done): a *Boot guard* section from `mixpad_updater boot status` (this boot's
   mode, the streak, the reports); a streak counts as a problem (`!!`). `scripts/logs.sh crash` prints the
   newest report, whole unless `-n` is given, `-g` filters it. Both say so when the recovery suite
   predates the guard.
8. **Acceptance on the device**, with the owner's agreement: induce a loop (a test switch that makes
   `system_init.sh` reboot at 20 s) and check that the sixth boot is in Recovery Mode and *Try a normal start*
   works; run the three reset triggers; cut the power during `ERASING`; check the checks of section 10.
   Before it, a full settings backup, and a restore after
   ([`settings_backup_and_restore.md`](settings_backup_and_restore.md), section 9).

### 11.1 Acceptance on the device: results (2026-11-30)

On the owner's device, release `2026.11.30-bootguard` installed as a full package, the settings backed up
first ([`settings_backup_and_restore.md`](settings_backup_and_restore.md), section 9). The loops were driven
from a computer over SSH, so nothing was installed on the device for the test: at each boot whose guard mode
was the one to fail, at about 20 seconds, a `sysrq` crash or the watchdog's feeder stopped (`kill -STOP`),
with a limit on the number of failures. `/etc` is read-only on a provisioned device, which rules out a boot
hook there.

| Test | Result |
| :--- | :--- |
| Panic loop | Pass. Five boots crashed at 20 s, counted 1 to 5 (about 30 s a cycle); the sixth came up in Recovery Mode with the reason, the streak and five crash reports on the recovery page, *Restart in Recovery Mode* in place of *Reboot* |
| *Try a normal start* | Pass. Count set to 4; one more failure brought the device straight back to Recovery Mode at 5 |
| Safe Mode | Pass. Failing the recovery boots counted 6 and 7 in Recovery Mode, then 8: Safe Mode, with only `mixpad_btn_daemon`, the recovery suite and SSH running (no configd, dimmerd, UI, webd, Wi-Fi supervisor, button listener or thermal supervisor) |
| Leaving Safe Mode | Pass. *Try a normal start* from its recovery page; that boot declared healthy at about 100 s; streak file deleted, every report marked resolved |
| Watchdog loop | Pass. Five watchdog resets about 60 s apart, told from a clean reboot by the console log alone, then Recovery Mode |
| Crash report limit | Pass. 14 reports made, the 10 newest kept |
| Factory reset, web console (*Keep Wi-Fi*) | Pass. Erased and kept as in section 7.2; back on Wi-Fi at the same address; Home Assistant link gone; maintenance boot restarted at 14.7 s. A restore of the backup then brought everything back, Home Assistant reconnecting by itself |
| Factory reset, recovery page (*Keep Wi-Fi*) | Pass, the same, ending in normal mode |
| Button gate: release within 5 s | Pass. Recovery Mode, *"Recovery Mode was requested with the button"* |
| Button gate: release during the countdown | Pass. Released with 4 s left: normal start, nothing requested |
| Button gate: release after the countdown | Pass. Factory reset with the Wi-Fi erased; the device set up again through the `MixPad-D1-Recovery` hotspot, then its settings restored from the backup |
| Privacy latch during a long hold | Toggles once at 5 s, not again until the button is released |
| Hold from power-on, power cut during `ERASING` | Not run. The erase takes well under a second, too short to cut by hand; its repeat after a power cut is covered by the unit tests |

Found and fixed during the run: the crash summary named the last process of the dump instead of the one
that failed (`mixpad_webd`, `swapper/3` for a crash in `sh`); the watchdog reason had nested brackets; and,
from before this work, the RTC was written in local time (`hwclock -w` without `-u`), so every boot ran five
hours off until NTP corrected it, and Recovery Mode, which has no NTP, all the time.

The recovery suite updates itself through its two slots (`software_updates.md`), so steps 1, 3 and 4 reach
devices through an ordinary full package. A device whose suite predates them boots normally: the guard is
absent, and `system_init.sh` skips it.
