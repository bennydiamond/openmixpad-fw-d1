# Boot-Loop Recovery and Factory Reset

**Status: design, not implemented (2026-11-30).** This document owns three things: how the device decides it
is in a boot loop and what it does then, when a boot counts as healthy, and the factory reset (what it erases,
and its three triggers: the web console, the recovery page, and the button held during boot). It builds on
mechanisms owned elsewhere and links to them instead of repeating them:

- process tiers, the hardware watchdog, the panic reboot and the 30-second hold:
  [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md);
- the recovery suite, Recovery Mode and the crash-loop rule of `user_services.sh`:
  [`software_updates.md`](software_updates.md);
- the button gestures (7 presses, 10 presses): [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md) and
  [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md);
- the partitions and the stock boot: [`lean_system_and_boot.md`](../reverse_engineering/lean_system_and_boot.md).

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
| `S50dropbear` (SSH, telnet, adb, hardware watchdog kicks) from about 7 s | Remote access in every boot, a hung system (reset after 30 s) | A loop of reboots: every reset just starts the next boot |
| `kernel.panic=10`, `panic_on_oops=1` | A dead kernel reboots by itself | The same, and it causes the loop when the panic repeats |
| `user_services.sh` crash-loop rule | The UI or `mixpad_webd` dying 3 times within one boot → Recovery Mode | A crash that takes the whole system down, or any reboot |
| `/orb_data/.update_in_progress` | An update that was interrupted → Recovery Mode at the next boot | Anything not caused by an update |
| 30-second hold (`mixpad_btn_daemon`) | Rebooting a wedged system | Leaving a loop: it adds one more reboot |

The gap is a **counter that survives reboots** and a rule that acts on it before the part of the boot that
fails. Recovery Mode itself already exists and is reused unchanged: `mixpad_recovery_lcd` and
`mixpad_recovery_web` from `/orb_data/recovery`, with SSH, the package upload and the fetch from a URL.

## 3. Boot loop: definitions

**A boot attempt** starts when `system_init.sh` runs the boot guard (section 5), about 11 to 12 seconds
after the kernel starts (measured: `S50dropbear` at 6.7 s, the watchdog armed at 11.7 s,
`mixpad_btn_daemon` at 11.9 s). That is after SSH, telnet and the hardware watchdog are running, and
before any program of ours that drives the display or the network: early enough to catch the panic of
2026-11-29 (20.8 s), and late enough that remote access never depends on it.

**A boot attempt fails** when the device restarts, for any reason, before that boot was declared healthy
(section 4). The guard does not need to know why. It still records the reason when it can tell
(section 3.2), for diagnosis.

**A boot loop** is **5 consecutive failed boot attempts**. The sixth boot enters Recovery Mode instead of
starting the user services.

### 3.1 The counter

| Item | Choice | Why |
| :--- | :--- | :--- |
| Where | `/orb_data/boot_guard` (a few lines of `key=value`) | `/orb_data` is ext4, mounted read-write before `S50`, holds the permanent recovery suite, and **a factory reset does not touch it**. `/userdata` may be what is broken, and is what a reset erases. `/tmp` does not survive. |
| When it increments | First thing in the boot guard, written to a temporary file, `fsync`, `rename`, then `fsync` on the directory | It must reach the flash before the part of the boot that can crash. A count that is still in the page cache is lost by the panic it is meant to count. |
| When it is cleared | When the boot is declared healthy (section 4); after a successful update; on "Try a normal start" in recovery; at the end of a factory reset | |
| Wear | Two small writes per boot | Negligible against the flash's life. |

The counter means "boots begun since the last healthy one". At each boot the guard reads `count`,
increments it, writes it, and uses `failed = count - 1` (the boots before this one that never became
healthy) to decide:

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

A recovery boot that stays up does **not** clear the counter: it sets it back to 5 after 5 minutes (section
4). The next reboot therefore stays in Recovery Mode, but the user restarting Recovery Mode a few times never
escalates to Safe Mode. Only recovery boots that themselves die young do.

An interrupted update (`/orb_data/.update_in_progress`) keeps its current priority. It enters Recovery Mode
whatever the counter says.

### 3.2 Recording why a boot ended

At each boot, before it increments the counter, the guard classifies how the previous boot ended, from what
the kernel left in pstore:

| What pstore holds | Previous boot ended by |
| :--- | :--- |
| a new `dmesg-ramoops-*` whose header says `Panic` or `Oops` | a kernel panic (as on 2026-11-29) |
| `console-ramoops-0`, and no new dmesg record | a warm reset without a panic: a reboot we asked for, the 30-second hold, or the hardware watchdog |
| nothing | a cold start: the power was cut |

It appends one line per boot to `/orb_data/boot_history` (the last 20 lines are kept): the boot number,
the classification, the counter and the decision. When the previous boot panicked, it copies that
`dmesg-ramoops-*` file to `/orb_data/crash/last_panic.txt` (about 100 KB; the previous copy becomes
`prev_panic.txt`), then deletes the pstore file so the next panic gets the slot. The recovery page and
`scripts/status.sh` show both, which would have answered the question of 2026-11-29 without SSH.

**Power cuts.** A wall dimmer loses power with its circuit, and a storm can do that several times within a
few minutes. Five cuts in a row, each within the first minute and a half of a boot, would send a healthy
device to Recovery Mode. To avoid that, a **cold start resets the counter to 1** instead of incrementing it:
a boot cut short by a power cut proves nothing about the software. A real boot loop keeps building the
count, because panics and watchdog resets are warm resets. This depends on the RAM losing the pstore
contents when the power is cut, which has to be checked on the device (section 10). Until then, a cold
start counts like any other failed boot, which is the conservative choice.

## 4. When a boot is healthy

A boot is declared healthy by whichever of these two comes first:

1. **Fast path, about 60 seconds of full health.** The watchdog loop of `user_services.sh` already counts how
   long the UI and `mixpad_webd` have been well (`gui_ok_streak`, `webd_ok_streak`, in 5-second ticks).
   When both reach 60 seconds for the first time in this boot, it also checks that `mixpad_configd` and
   `mixpad_dimmerd` are running, then clears the counter. On a normal boot that happens about 75 to 85
   seconds after the kernel starts. It means: every service started, the UI drew and kept drawing, the
   web console answered `/api/health` on loopback, and nothing restarted for a full minute.
2. **Backstop, 5 minutes up.** A boot that has stayed up 5 minutes in normal mode is not a boot loop, even if
   the fast path never completed. That happens, for example, when the Wi-Fi recovery hotspot or the
   password recovery took over the screen and port 80, which pauses the watchdog's checks. Whatever fails
   after that is handled within the boot by the watchdog and the crash-loop rule, which end in Recovery
   Mode, not in a reboot.

Neither path depends on the network: the health probe is on loopback, and a device without Wi-Fi still
becomes healthy.

In **Recovery Mode or Safe Mode** the counter is never cleared automatically. The 5-minute backstop sets it
to 5 instead (section 3.1). In Recovery Mode after an interrupted update, the marker decides, as today.

Why not the first minute alone: the panic that caused this design came at 20 seconds, and UI crashes
usually happen within seconds of a start. Sixty seconds of every service being well catches both with a
wide margin, and keeps the window in which a power cut can count as a failure short.

## 5. Where the guard sits in the boot

```mermaid
flowchart TD
    A["S50dropbear (~7 s): SSH, telnet, adb, hardware watchdog"] --> B["S98_lunch_init: panic sysctls, LCD on, zram"]
    B --> C["system_init.sh priority 0: check remote access"]
    C --> D["priority 1: proc_limits init, governor, GPIO 104"]
    D --> G1["BOOT GUARD (~11 s)<br/>1. classify previous end, save panic<br/>2. count++ and fsync<br/>3. button held? boot gate screen"]
    G1 -->|"factory reset requested<br/>(marker or button)"| R["Erase (screen: ERASING), clear counter, reboot"]
    G1 -->|"failed ≥ 8"| S["Safe Mode: btn daemon + recovery suite only"]
    G1 -->|"failed 0–7"| E["priority 1–2 daemons as today<br/>configd, dimmerd, buttons, Wi-Fi, thermal"]
    E -->|"failed 5–7, or button: recovery"| RM["Recovery Mode (existing)"]
    E -->|"failed 0–4"| U["user_services.sh start"]
    U --> H["watchdog: 60 s healthy → counter = 0"]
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
| Reason | The reason line above, and the last lines of `/orb_data/boot_history` |
| Diagnostics | **New.** `GET /api/diagnostics` returns the boot history, `last_panic.txt`, `last_update_error.log` and the installed versions as one text file (a *Download diagnostics* button) |
| Upload / fetch a package | Unchanged. A successful install clears the counter: the updater's health gate is a healthy boot |
| *Reboot* | Unchanged, now labelled **Restart in recovery**: the counter is still high, so the device comes back here |
| *Try a normal start* | **New.** `POST /api/boot/retry`: sets the counter to 4 and reboots. One failed boot brings the device straight back here |
| *Factory reset* | **New**, see section 8.2 |

SSH and telnet work as in every boot, since `S50` does not depend on the guard. From a shell,
`/orb_data/recovery/mixpad_updater boot status` shows the counter and the history, and `boot reset` clears
it.

**Automatic retry (recommended).** If nobody uses Recovery Mode for 30 minutes (no SSH session, no request
to the recovery page), the device makes one normal attempt by itself, as *Try a normal start* would. A
transient cause (a client polling the screen capture, a router that was down) then heals without anyone
touching the device, and a persistent one costs one boot every 30 minutes, back in Recovery Mode each time.
This is the owner's call: without it, a boot loop always waits for a person.

## 7. The factory reset

### 7.1 What it means here

A factory reset returns the device to **the state of a freshly converted device running the software that is
installed now**. It erases the owner's configuration and pairings. It does not:

- **roll back the software.** No factory image exists: the stock Orvibo software was removed during
  conversion, updates keep no payload backups, and `/oem` has about 27 MB free. To restore the software,
  install a package (from Recovery Mode if needed). The reset can report files that differ from the
  update manifest (`mixpad_updater verify-installed`) on the recovery page.
- **touch remote access.** SSH keys, host keys and the root password survive (`/oem/ssh_keys`,
  `/oem/dropbear`, `/oem/shadow.custom`). Remote access always comes first in this project, and the reset is
  most often needed when something else has failed.
- **use the Rockchip `misc` and `recovery` partitions** (`rkflash0p3`, `rkflash0p5`). Section 9 explains why.

### 7.2 What it erases and keeps

From the files on a real device (2026-11-30):

| Path | Action | Note |
| :--- | :--- | :--- |
| `/userdata/cfg/*.json`, `*.json.bak`, `*.json.lock` (`button`, `dimmer`, `dimmer_coordinator`, `display`, `energy`, `ha_link`, `homeassistant`, `locale`, `media`, `mqtt`, `network`, `syslog`, `system`, `ui`, and any added later) | **Erase** | Settings, tiles and widgets, Home Assistant link and token, MQTT, web password, device name, time zone, energy totals. `mixpad_configd` recreates defaults (it already self-heals a missing file) |
| `/userdata/cfg/tls.crt`, `tls.key` | **Erase** | `mixpad_webd` generates a new certificate. Home Assistant has to add the device again anyway, since its token is gone, and pins the new certificate then |
| `/userdata/cfg/wpa_supplicant.conf` (and `.lock`) | **Erase**, unless *keep Wi-Fi* | Stock `S36load_wifi_modules` copies the empty template `/etc/wpa_supplicant.conf` when the file is missing or empty (read on the device), so Wi-Fi starts with no network. `wifi_failover.sh` opens the recovery hotspot and BLE Improv after its 180-second outage rule |
| `/userdata/cfg/hosts` | **Rewrite** with `localhost` only | `/etc/hosts` links to it. It holds the device name and any host the owner added |
| `/userdata/lib/bluetooth/*` | **Erase** | BlueZ pairings (`/var/lib/bluetooth` links here) |
| `/userdata/mixpad_ui/` | **Erase** | UI state |
| `/userdata/cfg/dhcpcd.duid` | Keep | The DHCP identity: the device gets its reserved address back |
| `/userdata/cfg/.wpa_supplicant.conf.bak`, `wifi_chip`, `bt_pcba_test`, `bin/`, `recovery/`, `config/speech/` | Keep | Stock files the base system needs or recreates (`lean_system_and_boot.md`, 4.2) |
| `/userdata/flutter_gui/`, `/userdata/update-manifest.json` | Keep | Installed software and its record |
| `/userdata/audio/` | Keep | The owner's sound files. Provisioning installs the default chime, not updates, so erasing it would leave provisioning silent |
| Anything else in `/userdata` (for example a tool the owner copied there) | Keep | The reset only removes what our software writes |
| `/oem/watchdog.off` | **Erase** | The reset leaves the safety defaults on |
| `/orb_data/recovery*` | Keep | The recovery suite is permanent |
| `/orb_data/boot_guard` | Clear | |
| `/orb_data/boot_history`, `/orb_data/crash/` | Keep | Diagnostics, not owner data |
| `/overlay` (`/etc` overrides), `/oem` programs | Keep | Installed by provisioning and updates |

The configuration files are erased with a **rule plus an allowlist** (everything in `/userdata/cfg` except
`dhcpcd.duid`, `.wpa_supplicant.conf.bak`, and `wpa_supplicant.conf` when Wi-Fi is kept), so a namespace
added later is reset without updating the list. The other directories are named explicitly. One table
owns the list: the code of `mixpad_updater factory-reset` and this section must agree, and a test checks
the code against a fixture tree.

### 7.3 How it runs (any trigger)

All three triggers end in the **same procedure**, run at boot by the guard before `mixpad_configd` starts, so no
daemon holds a configuration file open or writes it back from memory afterwards:

1. **The request is written first**: `/orb_data/.factory_reset` (`keep_wifi=0|1`, `source=web|recovery|button`),
   with `fsync`. The web console and the recovery page write it and reboot. The button gate writes it and
   continues in the same boot.
2. The guard sees the marker. `mixpad_recovery_lcd` shows **ERASING – do not cut the power**.
3. Erase as in 7.2 (`/oem` is remounted read-write only to remove `watchdog.off`, then back to read-only).
   `sync`.
4. Clear the counter, append `factory reset (source)` to the history, delete the marker, `sync`.
5. Reboot. The next boot is an ordinary first boot. A reboot rather than continuing makes sure that
   `wpa_supplicant`, which started before the guard with the old network, starts again with the new file.

If the power is cut during steps 2 to 4, the marker is still there and the next boot runs the reset again
from the start. Every step can be repeated safely. The erase never touches what step 1 wrote.

### 7.4 After the reset

- The screen shows the default home page, with no Home Assistant link.
- The web console has no password, until one is set in **System & Time**.
- With *keep Wi-Fi*, the device returns at the same address. Without it, it opens the
  `MixPad-D1-Recovery` hotspot and BLE Improv (`wifi_recovery_and_provisioning.md`), like a new device.
- Home Assistant shows the device as unavailable. Remove it there and add it again.
- SSH works as before, with the same keys.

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
  marker format, answers `202`, then reboots through its existing graceful path without saving the
  configuration first (it is about to be erased).
- The page then waits as it does after a reboot. With Wi-Fi kept, it reloads to a fresh console. Without
  it, it says how to reach the hotspot.
- Its strings go in the central tables (`localisation_design.md`).

Keep Wi-Fi is checked by default: someone using the web console is on that Wi-Fi, and unchecking it cuts
them off until they provision the device again.

### 8.2 Recovery page

The same dialog and the same endpoint, `POST /api/system/factory-reset` in `mixpad_recovery_web`, which
writes the marker by running the same `mixpad_updater` subcommand and reboots. The recovery page has never
required authentication (it already accepts packages and reboots from the LAN), so this adds nothing to
what an attacker on the LAN can already do.

### 8.3 The button held during boot

**Where.** In the boot guard (section 5), right after the counter is written and before `mixpad_configd`,
the 30-second hold daemon and the button listener start. That is about 12 seconds after the kernel starts.
SSH, telnet and the hardware watchdog are already running. Nothing that reads the button is running yet,
so the gate owns the button alone. It cannot trigger the 30-second reboot, the 7-press hotspot or the
10-press password recovery by mistake.

**Cost on a normal boot.** One `EVIOCGKEY` read of `/dev/input/event3`. If `KEY_F2` is up, the gate returns at
once and the boot continues. The guard never waits for a press.

**The gate**, when the button is down at that moment (`mixpad_recovery_lcd --boot-gate`, which owns the
screen and turns the backlight on):

| Time since the screen appeared | Screen | Release now → |
| :--- | :--- | :--- |
| 0 to 5 s | **Release now to start in Recovery Mode.** Keep holding to erase this device. | Recovery Mode (this boot, counter untouched) |
| 5 to 15 s | **Factory reset in 10… 9… Release to cancel.** (red, progress bar) | Cancel: normal boot |
| after 15 s | **Release the button to erase this device.** | Factory reset (section 7.3) |
| still held 30 s after that | **Button stuck? Factory reset cancelled.** | Normal boot |

- **Release confirms the reset**, rather than the end of the countdown. A button that is jammed or wedged
  against the wall plate never releases, so it never erases the device.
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
switch it back."* Whether it toggles once per hold or every 5 seconds is not known (section 10).

## 9. Alternatives considered

| Alternative | Why not |
| :--- | :--- |
| A boot counter in U-Boot (`bootcount`, `bootlimit`) | The bootloader is Orvibo's build. We do not rebuild or reflash it: an error there needs Maskrom tools and an opened device. It would also count only resets, without knowing which ones were healthy. |
| Writing `boot-recovery` / `--wipe_data` to the `misc` partition, so U-Boot boots the Rockchip `recovery` partition | That recovery image is Orvibo's (`/userdata/recovery/last_log` dates from 2017). We do not know what it erases or restores, it has no SSH and no web page, and a wrong write to `misc` can leave the device booting into it for ever. |
| The counter in `/userdata` or `/tmp` | `/tmp` does not survive a reboot. `/userdata` is what a reset erases and may be what is broken. |
| Stopping the hardware watchdog kicks when the system is "unhealthy", or kicking it from the UI | Forbidden by `process_priorities_and_resource_limits.md`: it turns a sick UI into reboots, which is a boot loop. |
| The guard in `S50dropbear` or `S98_lunch_init` | Only provisioning installs them, so an update could never fix or change the guard. |
| A shell script for the button gate (`evtest` and `sleep`) | Timing and a stuck-button check are fragile in shell. The gate needs the screen anyway, which `mixpad_recovery_lcd` already draws. |
| Factory reset done live by `mixpad_webd` | The daemons hold their configuration in memory and would write it back. Running at boot, before them, with a marker that survives power loss, is simpler and safe. |
| Resetting the root password and SSH keys too | It would lose remote access, the property this project protects first. |

## 10. Open questions and hardware checks

1. **Does a power cut clear pstore?** Cut the power for 5 seconds and check that `/sys/fs/pstore` is empty
   at the next boot. If it is, the cold-start rule of 3.1 can be enabled. Also try a short flicker (under one
   second), since DRAM can keep its contents briefly.
2. **The privacy latch during a long hold**: hold 20 seconds and watch the red LED. Does it toggle once or
   every 5 seconds? The gate's text depends on the answer.
3. **A hold from power-on**: hold the button, restore power, keep holding. Check that U-Boot boots normally
   and the gate sees the button at about 12 seconds.
4. **The boot-logo framebuffer**: confirm the reading in section 1 by checking whether `GETFB` on the logo
   framebuffer panics. This test crashes the device. Run it only on purpose, with SSH ready, and it reboots
   10 seconds later.
5. **Owner decisions**: thresholds (5 and 8), the automatic retry after 30 minutes (section 6), and whether
   the button reset keeps Wi-Fi. The recommendation is to erase it: the button is for when nothing else
   works, and the hotspot re-provisions the device.

## 11. Implementation plan

Each step is one commit, with its tests, and updates the owning documents (`software_updates.md` for the
recovery suite, `web_api_and_ha_integration.md` for the endpoints).

0. **Fix the panic first (independent of the rest). Done on branch `fix/screen-capture-boot-panic`.**
   `mixpad_webd` drops the `kmsgrab` capture (`503`) until the touch UI reports that its first frame is
   on the LCD (`ui_ready` to `mixpad_uid`, published as `org.mixpad.UI.UIReady`). The kernel's
   `Freeing drm_logo memory` line, which marks the logo being replaced, is absent before the crash in both
   saved panics and present at 20.0 s in the boot that survived; it is not used as the signal because the
   kernel log wraps (on the device it was gone two hours after boot). The API document has the details. A
   possible later change is a capture made by the UI itself (it already renders offscreen for the widget
   preview), which would never ask the kernel for the framebuffer.
1. **`mixpad_updater boot begin|healthy|status|reset|retry`**: counter file, pstore classification, history,
   panic copy, decision as an exit code. Unit tests on a fixture tree (fake pstore files, a counter, the
   thresholds).
2. **`system_init.sh`**: call `boot begin` after priority 1, and act on the decision (normal, recovery, safe).
   Fall back to normal if the binary is missing. `user_services.sh` watchdog: `boot healthy` on the fast
   path. A 5-minute backstop launched by `system_init.sh`. Shell tests with stub binaries.
3. **`mixpad_updater factory-reset --request|--run [--keep-wifi]`**: the marker, and the erase of 7.2 run by
   the guard. A test against a fixture `/userdata` that checks exactly what is erased and kept.
4. **`mixpad_recovery_lcd --boot-gate`** and the `ERASING` screen. Tests with a virtual button
   (`/dev/uinput`), as for `mixpad_btn_daemon`.
5. **Recovery page**: reason, diagnostics, *Try a normal start*, *Factory reset*.
6. **Web console**: the System & Time card, the dialog, the endpoint.
7. **`scripts/status.sh`**: show the counter, the last 5 history lines and whether a panic is saved. Add
   `scripts/logs.sh crash` to print `last_panic.txt`.
8. **Acceptance on the device**, with the owner's agreement: induce a loop (a test switch that makes
   `system_init.sh` reboot at 20 s) and check that the sixth boot is in Recovery Mode and *Try a normal start*
   works; run the three reset triggers; cut the power during `ERASING`; check the checks of section 10.

The recovery suite updates itself through its two slots (`software_updates.md`), so steps 1, 3 and 4 reach
devices through an ordinary full package. A device whose suite predates them boots normally: the guard is
absent, and `system_init.sh` skips it.
