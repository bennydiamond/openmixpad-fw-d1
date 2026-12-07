# Work in progress: Home Assistant Bluetooth proxy (handoff)

> **For:** the next agent (or person) picking this up. **State on 2026-12-06:** design written, Phase 0 done on the
> device, nothing built. The design itself is owned by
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
2. **Upstream contributions:** permission to open an issue and a pull request on
   [yuzi-co/btproxy](https://github.com/yuzi-co/btproxy) for the kernel 4.4 fix (§4 below), and to propose the raw HCI
   scan (interval and window, passive on old kernels) and a run-time scan control. Opening them is outward-facing:
   **ask first**. The alternative is carrying them as patches in our build.
3. **Default scan window:** 9 % (12 reports/s measured) or 31 % (47/s) for presence and room tracking.

Decided already (do not ask again): proxy off by default; window configurable in percent; slots configurable 1 to 3;
reduce the scan while video plays; Home Assistant gets the on/off switch only (on the openmixpad device); the LCD shows
the proxy's state as a `BLE proxy:` line in the Quick Settings sheet (`_buildQuickSettingsSheet` in `main.dart`).

## 3. Next steps once the owner answers

Phase 1 of the design (§9):

1. btproxy in the repository: a git submodule pinned at a release tag (tested: v0.10.0, upstream commit
   `ca04371497aea7bc20222bbf06546cd31c67de2b`), Go modules vendored (`go mod vendor`; the build has no network),
   built by our container (`CGO_ENABLED=0 GOOS=linux GOARCH=arm64`, Go 1.27.4 like ours), the patch of §4 applied
   until upstream has it, `NOTICE` updated (MIT, dependencies MIT/BSD).
2. `mixpad_btd` in `src/go/mixpad` (design §4.3, §5, §6): state machine (enabled, `mode=sta` for 10 s, no
   `/tmp/ble_recovery_lock`, no `bluetoothd`), flags from the `bluetooth` namespace, the encryption key file, status
   from btproxy's `-status-file` and `-metrics`, D-Bus `org.mixpad.Bluetooth`, `/tmp/bt_owner`.
3. `wifi_failover.sh`: wait up to 3 s for `/tmp/bt_owner` to be empty before starting Improv
   (`services/tests/wifi_failover_test.sh` covers the supervisor with stubs).
4. `mixpad_configd` namespace `bluetooth`; web console Bluetooth page; openmixpad `switch`; Quick Settings line.
5. On the device, only when the owner asks for a deployment: a first adoption by Home Assistant (check that btproxy's
   ESPHome device merges into the MixPad's device page through the shared Wi-Fi MAC), Wi-Fi test 2 of
   `provisioning_and_hardening.md` §8 with the proxy on.

## 4. The kernel 4.4 fix for btproxy

On Linux before 4.6, a management command the kernel does not know (btproxy first sends Add Advertisement Patterns
Monitor, `0x0052`, a 5.10 command) makes `sendmsg` return 0, and the kernel still queues its Command Status (Unknown
Command). Go turns the 0-byte write into `io.ErrUnexpectedEOF`, btproxy gives up, and never reaches its existing
fallback ("this kernel has no advertisement monitors, scanning actively only"). Symptom in its log:
`level=WARN msg=scan err="write mgmt: unexpected EOF"` every 5 s, scanner `FAILED`.

Against `internal/ble/kernel/linux.go` at `ca04371` (put `"io"` in sorted order in the import block when applying):

```diff
@@ func (m *mgmtSocket) Command(op uint16, param []byte, timeout time.Duration) ([]
 	m.mu.Lock()
 	m.waiters[op] = append(m.waiters[op], mgmtWaiter{ch: ch, addr: deviceOf(op, param)})
 	_, err := m.f.Write(b)
+	if errors.Is(err, io.ErrUnexpectedEOF) {
+		// Linux before 4.6 returns 0 from sendmsg for a command it does not know, then sends its Command Status
+		// (Unknown Command) as usual: wait for that reply.
+		err = nil
+	}
 	if err != nil {
```

Build used for the trial (from a copy of the upstream source; it downloads modules, so it is not the final build):

```sh
docker run --rm -v "$PWD":/src -w /src -e CGO_ENABLED=0 -e GOOS=linux -e GOARCH=arm64 \
  -e GOFLAGS="-mod=mod -buildvcs=false" mixpad-build:local \
  go build -trimpath -ldflags "-s -w" -o /src/btproxy-mixpad ./cmd/btproxy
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
