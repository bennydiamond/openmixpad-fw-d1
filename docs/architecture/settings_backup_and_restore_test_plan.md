# Settings Backup and Restore: Test Plan on the Device

This document owns the acceptance tests of the settings backup and restore on a real device (step 5 of
[`settings_backup_and_restore.md`](settings_backup_and_restore.md)), and their results. The unit and
end-to-end tests that run without a device are listed in that design's section 8.

## 1. Setup

- A device converted and running a full package built from the branch under test (it updates the recovery
  suite, the boot scripts and the web console together).
- Before anything: a copy of `/userdata/cfg` and `/userdata/lib/bluetooth` taken over SSH
  (`tar czf - -C / userdata/cfg userdata/lib/bluetooth`), kept off the device, to put back by hand if a
  test leaves the device in a bad state.
- The pages are driven with headless Chromium over the DevTools protocol (`tests/e2e_i18n/cdp.py`): each
  check is a screenshot read by a person, plus the state read from the device over SSH. Dialogs
  (`confirm`) are answered by the script.

## 2. The pages

| Id | Where | Check |
| :--- | :--- | :--- |
| U1 | Web console, System & Time, 1280 px wide | The *Backup and Restore* card sits between Crash Reports and Factory Reset; 13 items in a grid, each with its label and description; *secret* and *this device* tags on the right items; items with no file greyed and unticked |
| U2 | Same | *Select None* unticks every enabled item and hides the secrets warning; *Select All* ticks them and shows it |
| U3 | Web console at 390 px (a phone) | The card fits: no horizontal scroll, the grid becomes one column, buttons wrap |
| U4 | Web console in French | Every text of the card, of the restore part and of the toasts is French |
| U5 | Web console, restore part | After choosing a backup file: the origin line, the items of the archive ticked, *Erase the settings that are not restored* unticked; ticking it without Wi-Fi shows the hotspot warning |
| U6 | Same, with a backup from another device | The warning about another device; the Home Assistant link, certificate and Bluetooth items unticked |
| U7 | Same, with a file that is not a backup | An error toast with the reason; no item list |
| U8 | Recovery page (Recovery Mode), 1280 px and 390 px | The *Backup and restore* card between Crash reports and the reboot card, with the same items, tags, buttons and warnings as U1, U2, U5 and U6 |
| U9 | The LCD during a restore | *SETTINGS RESTORE* (and *FACTORY RESET* first when the settings are erased first), then the normal start. Watched by a person: the screen cannot be captured while the restore runs, because the web console is not running yet |

## 3. Behaviour

| Id | Test | Pass when |
| :--- | :--- | :--- |
| B1 | Full backup from the web console | The archive downloads once (a second request is `404`, nothing left in `/tmp/mixpad-backup`); it lists every item the device holds; every file in it equals the device's file |
| B2 | Partial restore, same device: change the light's name and the display brightness, then restore only *Light (dimmer)* | After the restart the light's name is back, the brightness keeps its new value; the request and the staged archive are gone; the previous boot ended with a clean restart a few seconds after the guard |
| B3 | Full restore after erasing: change several settings (display, light name, MQTT), then restore everything with *Erase the settings that are not restored* | After the restart every file of `/userdata/cfg` that the backup holds is byte for byte the backed-up one; Wi-Fi reconnects; Home Assistant sees the device again with no action (same token and certificate); `dhcpcd.duid` unchanged |
| B4 | Backup from the recovery page | The archive downloads; `restore --inspect` lists the same items as B1 |
| B5 | Restore from the recovery page | As B2, started from Recovery Mode; the device restarts into normal mode |
| B6 | A restore the device refuses | A file that is not a backup, and a backup whose `device_id` was edited (only the warning, then cancelled): nothing staged, nothing changed |
| B7 | Settings after the tests | `/userdata/cfg` equals the copy of section 1, except files the daemons rewrite on their own (energy totals, the light's last level) |

## 4. Results

### 2026-11-30, release `2026.11.30-bootguard` (commit `c0e2fda`), on the owner's device

Installed as a full package (`scripts/deploy.sh full`); settings copied off the device first. The page
checks ran with `ui_check.py` (headless Chromium, the script kept with the session's notes), 23 checks on
the console, 19 on the recovery page, each run in English and the console also in French.

| Id | Result | Notes |
| :--- | :--- | :--- |
| U1 | Pass | Placed between Crash Reports and Factory Reset; 13 items, all present on this device and ticked; tags on Wi-Fi, name/time/language (*secret*), Home Assistant link and certificate (both), Bluetooth (*this device*) |
| U2 | Pass | Select None leaves 0 ticked and hides the secrets warning; Select All ticks 13 |
| U3 | Pass | One column at 390 px, no horizontal scroll |
| U4 | Pass | Every text of the card, the restore part and the toasts in French; only the browser's own *Choose file* button stays English, as for the update upload |
| U5 | Pass after a fix | The *Erase the settings that are not restored* line was in the dialog's larger font; it now uses the item list's |
| U6 | Pass | Warning shown; Home Assistant link, certificate and Bluetooth unticked, the rest ticked |
| U7 | Pass | *not a MixPad backup (backup.json must come first)*; no item list |
| U8 | Pass | Same checks on the recovery page at 1280 px and 390 px |
| U9 | Not watched | Nobody was at the device; the previous boot's console log shows each maintenance boot restarting 15 s after power-on, as expected |
| B1 | Pass | 36 files in 13 items, each equal to the device's file (one, `locale.json`, changed afterwards by the French run itself); a second download is `404`; `/tmp/mixpad-backup` empty |
| B2 | Pass | Light name back (*Test B2* → *Lumière*), brightness kept at 55 |
| B3 | Pass | Light name, brightness and MQTT prefix changed, then everything restored after erasing: the 17 settings files and the 19 Bluetooth files byte for byte the backed-up ones; `dhcpcd.duid` unchanged; Wi-Fi back at the same address; Home Assistant associated and connected with no action |
| B4 | Pass | The backup made in Recovery Mode holds the state of that moment (light named *Test B5*) |
| B5 | Pass | Light restored from the recovery page; the device restarted into normal mode |
| B6 | Pass | Covered by U6 and U7 on both pages: nothing staged |
| B7 | Pass, one finding | Differences from the copy of section 1: the `.bak` and `.lock` files (removed by the restore and the reset, recreated by their owners), `energy.json` (counting), and `hosts`: the factory reset of B3 rewrote it to its stock lines, and no item holds it, so an owner's line (`192.168.0.22 host-pc`) was lost; put back by hand from the copy |

**Open:** whether the lines an owner adds to `hosts` belong in a backup item (the factory reset removes them on
purpose, [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md) section 7.2).
