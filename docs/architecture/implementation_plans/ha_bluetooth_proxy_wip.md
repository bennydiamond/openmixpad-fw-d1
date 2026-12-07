# Work in progress: Home Assistant Bluetooth proxy (handoff)

> **For:** the next agent (or person) picking this up. **State on 2026-12-06:** design written, Phase 0 done on the
> device, the btproxy fork and its submodule set up (§4), Phase 1 built, dev-deployed and run once on the test device (design §12.1). The design itself is owned by
> [`ha_bluetooth_proxy_design.md`](../ha_bluetooth_proxy_design.md); this file holds only what is needed to resume:
> the open questions, the next steps, and how Phase 0 was done (the patch and the scripts lived in a temporary folder
> that is gone). Delete this file when Phase 1 starts and its content is no longer needed.

## 1. Where things stand

- **Branch:** `feat/ble-proxy-design`, documentation only.
- **Read first:** the design (§3 has the measurements, §10 the owner's decisions, §11 the open questions), then
  [`wifi_recovery_and_provisioning.md`](../wifi_recovery_and_provisioning.md) §6.3 (the Bluetooth rule: Improv in the
  hotspot modes, other uses only in `sta`).
- **Done in this branch:** the design document; the skill map lists it and the voice satellite and notifications
  designs; the README's documentation table; `docs/TODO.md` (phases, Phase 0 ticked); the hardware document's UART
  rate (1.5 Mbaud, measured); `web_api_and_ha_integration.md` §5 now points to the design instead of repeating it.
- **The device** was left as found: `hci0` down, no btproxy or `bluetoothd`, `/tmp` cleaned, mode `sta`.

## 2. Waiting for the owner (do not decide these alone)

From the design's §11:

1. **Confirm btproxy** (ESPHome native API, adopted by Home Assistant's ESPHome integration) instead of our own
   `/api/ws` transport. The owner had first chosen our own transport, then asked to evaluate btproxy to maintain less
   software; the design now assumes btproxy.
2. **When to offer the kernel 4.4 fix branch** (§4 below) to [yuzi-co/btproxy](https://github.com/yuzi-co/btproxy)
   (decided: later). Opening the pull request is outward-facing: **ask first**.
3. **Default scan window:** 9 % (12 reports/s measured) or 31 % (47/s) for presence and room tracking.

Decided already (do not ask again): **fork btproxy** and change it as this system needs; the fork is its own
repository, [`bennydiamond/btproxy-mixpad`](https://github.com/bennydiamond/btproxy-mixpad), a fork of upstream (submodule `src/go/btproxy`, URL `../btproxy-mixpad.git`), with the kernel 4.4 fix alone on its own branch for upstream later, and our
implementation on a `mixpad` branch that this repository's submodule follows (design §4.2, §4.4); proxy off by
default; window configurable in percent; slots configurable 1 to 3;
reduce the scan while video plays; Home Assistant gets the on/off switch only (on the openmixpad device); the LCD shows
the proxy's state as a `BLE proxy:` line in the Quick Settings sheet (`_buildQuickSettingsSheet` in `main.dart`).

## 3. Next steps once the owner answers

Phase 1 of the design (§9):

1. The fork (design §4.2). **Done:** `fix/kernel-4.4-unknown-mgmt-command` from upstream `master` at
   `ca04371497aea7bc20222bbf06546cd31c67de2b` (v0.10.0 and a README change) with only the fix of §4 and a test;
   `mixpad` from the same commit with that branch merged, the Go modules vendored and `MIXPAD.md`; the submodule
   `src/go/btproxy` following `mixpad`; the fork's `Makefile.mixpad` called by `src/Makefile` (`btproxy`, part of
   `go`), `scripts/build.sh btproxy` and `scripts/test.sh go`; `build/arm64/btproxy` tracked (design §4.4).
   `-ha-controls=false` hides the Scanning switch and the restart buttons (fork commit `9fbc83b`).
   **Done too:** the `deploy/package.json` entry, with `mixpad_btd`; `NOTICE` (MIT, modified, dependencies BSD and
   MIT, `build/arm64/btproxy` outside the project's licence).
2. `mixpad_btd` (design §4.3, §5, §6). **Built:** `cmd/mixpad_btd` and `internal/btd` (state machine, flags,
   key, status file, D-Bus `org.mixpad.Bluetooth`, `/tmp/bt_owner`, tests with a fake device and btproxy); the
   `bluetooth` namespace in `mixpad_configd`; its start (Tier 4, `proc_limits.sh supervise`) and stop in
   `user_services.sh`; the D-Bus policy; both programs in `deploy/package.json`, the build and the updater's stop
   list. The settings backup items (**done**: `ble_proxy`, `ble_proxy_pairings`, the key in `homeassistant`; the factory
   reset empties `/userdata/lib/btproxy`). First run on the test device done (design §12.1); `dev-push.sh` deploys
   `mixpad_btd`, `btproxy` and `dbus_policy`; the `full` package ships the D-Bus policy in `/oem/dbus`, and
   `system_init.sh` copies it to `/etc` at boot (`sync_dbus_policy`). **To do:** the owner's device tests (design §12.2).
3. `wifi_failover.sh`. **Done:** the hotspot mode is published before the hotspot starts (`enter_hotspot`), and
   `bring_up_hotspot` waits up to 3 s for `/tmp/bt_owner` before `bluetoothd` and Improv (`wait_bluetooth_released`);
   covered by `services/tests/wifi_failover_test.sh`. `mixpad_btd` publishes `RadioOwner` on D-Bus.
4. **Done:** the `mixpad_configd` namespace `bluetooth`; the web console's Bluetooth tab and pill (status from
   `GET /api/bluetooth`, settings through `/api/config/bluetooth`, the key from `GET /api/bluetooth/key`, refused on
   the hotspot; French texts). The openmixpad `switch` (**done**: integration branch `feat/bluetooth-proxy-switch`, not yet on its `main`).
   The Quick Settings line (**done**, design §8.3).
5. On the device, only when the owner asks for a deployment: a first adoption by Home Assistant (check that btproxy's
   ESPHome device merges into the MixPad's device page through the shared Wi-Fi MAC), Wi-Fi test 2 of
   `provisioning_and_hardening.md` §8 with the proxy on.

## 4. The kernel 4.4 fix for btproxy

Done: commit `7931003` on the fork's `fix/kernel-4.4-unknown-mgmt-command` branch, with the test
`TestMgmtUnknownCommandOnOldKernel` (it fails without the fix), merged into `mixpad`. The commit message explains the
bug. Upstream's checks (`CONTRIBUTING.md`) passed in `mixpad-build` except `go test -race`, which needs cgo and a
native C compiler that the container does not have; the same tests passed without `-race`.

To run the fork's checks in our container from a checkout of the fork (it downloads modules unless `-mod=vendor`):

```sh
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e GOFLAGS="-mod=vendor -buildvcs=false" \
  -v "$PWD":/src -w /src mixpad-build:local sh -c 'gofmt -l . ; go vet ./... && go test ./...'
```

## 5. How Phase 0 was run (to repeat a measurement)

The device's address and key come from `scripts/local.env` (never hard-code them in a document). btproxy ran from RAM,
on loopback only, without mDNS (so Home Assistant never discovered it), bonds in `/tmp`:

```sh
# on the device
/tmp/btproxy -listen 127.0.0.1:6053 -mdns=false -update-check=false -bond-dir /tmp/btproxy.d \
  -name mixpad-btproxy-test -status-file /tmp/btproxy.d/status.json
# on the host: tunnel, then an aioesphomeapi client in a throwaway venv
ssh -i <key> -f -N -L 16053:127.0.0.1:6053 <device>
```

The probe (Python, `aioesphomeapi`): connect, print device info and feature flags, subscribe to scanner state and to
`subscribe_bluetooth_le_raw_advertisements`, count advertisements per address for N seconds, print rate, device
count, median and 90th percentile of the gap between two reports of a device. About 40 lines; rewrite it from that
description.

Raw HCI scan test (BusyBox `sh` on the device, btproxy stopped): set LE Scan Parameters
(`hcitool -i hci0 cmd 0x08 0x000b <type 00|01> <interval LE16> <window LE16> 00 00`, units of 0.625 ms), enable with the
duplicate filter off (`0x08 0x000c 01 00`), read `events:` from `hciconfig hci0` before and after 20 s, disable
(`0x08 0x000c 00 00`), then `hciconfig hci0 down`.

Wi-Fi throughput: 8 MB pushed and pulled through SSH, timed on the host
(`ssh <device> 'cat > /dev/null' < 8m.bin`, and `ssh <device> 'head -c 8388608 /dev/urandom' > /dev/null`), alternating
idle and scanning rounds, plus `ping -c 15 -i 0.2` to the router from the device.

## 6. Pitfalls met

- **The host firewall blocks the device from connecting to the host** (a TCP connect times out after 127 s, which first
  looked like a slow download). Measure through SSH from the host instead.
- **`pkill -f <pattern>` can match the shell running it** when the pattern is in its own command line; use a bracket
  pattern (`pkill -f '[b]leprobe'`).
- **zsh does not split a variable into words**: `S="ssh -i key host"; $S cmd` fails. Use a small wrapper script.
- The first `scripts/lint.sh` run in the session failed unnoticed: read the exit code, not only the tail.
- `scripts/lint.sh` fails on `src/go/mixpad/internal/uid/wifi_setup.go` (gofmt alignment of a struct's comments),
  already in HEAD since commit `2cac207`, unrelated to this work. `scripts/lint.sh --fix` formats it; make it its own
  commit.
- `build/arm64/*` show as modified in the working tree from an earlier rebuild: never include them in these commits.
