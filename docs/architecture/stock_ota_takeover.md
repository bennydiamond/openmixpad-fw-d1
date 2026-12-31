# Stock OTA takeover: regaining SSH on a factory-stock device over the air

**How a laptop softAP serves our own OTA package to an unconverted Orvibo MixPad D1 so it installs
Dropbear, and why the tool is built the way it is.**

> **Status**: **field-verified end to end** against a real stock MixPad D1 (2026-12-25). Known-network
> impersonation put the device on our AP, it declined the kernel channel (`506`), took the app-channel
> offer, downloaded the package, and ran our `do_upgrade_oem` live as root with no reboot. Dropbear
> came up on port 22, **ECDSA public-key auth (`mixpad_d1_ecdsa`) and password auth (`mixpad`) both
> work**, and **SSH survives reboots** automatically via the overlaid `S50dropbear` respawn loop. The
> three issues found and resolved during the field test are recorded in section 7.

This is the **step zero** that comes before [`provisioning_and_hardening.md`](provisioning_and_hardening.md).
That guide starts from an SSH shell on the device (`ssh root@<DEVICE_IP>`, password `mixpad`). This
document is how you get that shell on a device that still runs stock Orvibo software and has no SSH,
without a serial console or opening the enclosure: you make the stock updater install a package of
ours. Once SSH is in, the hardening guide takes over.

The standalone operational tool (which includes `openmixpad-fw-d1` as a git submodule and also automates
the full one-shot provisioning in `scripts/init.sh`, `scripts/build.sh`, and `scripts/run.sh`) lives
in the companion [**`mixpad-provisioner`**](https://github.com/bennydiamond/mixpad-provisioner) repository. This document owns the *why* behind the stock
OTA takeover mechanism.

## 1. Why this is possible at all

Every property this exploits is already documented in
`homeai_ota_process.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)) (the owner of the stock OTA
pipeline). Nothing here is a new vulnerability discovery; it is the natural consequence of that
pipeline's design, used on a device we own.

| Property we rely on | Where it is established |
| :--- | :--- |
| **No code signing anywhere.** Integrity is MD5 only, and the MD5 the device checks comes from a JSON response we serve. So any package we build, with any MD5 we declare, passes. | `homeai_ota_process.md` §7 ("No package code signing"), §2 (download MD5 from `data.md5`) |
| **A plaintext, no-TLS path exists.** If `lgs.orvibo.com/getHost` (HTTPS) fails, the host buffer stays `""`, the IPv4 helper treats `""` as numeric, and the updater falls back to plaintext `http://homemate.orvibo.com/getAppUpgradeInfo`. | `homeai_ota_process.md` §2 ("Protocol selection"), §7 ("Transport") |
| **The app channel runs our shell as root, live, no reboot.** `orb_start_upgrade app` untars our `.tar.gz` to `/tmp/upgrade` and runs `/tmp/upgrade/do_upgrade_oem /tmp/upgrade` as root in normal Linux. We ship our own `do_upgrade_oem`, so it does whatever we want and needs none of Orvibo's `upgrade.list` manifest. | `homeai_ota_process.md` §4 (steps 1 and 7), §1 (app flow) |
| **"No new version" is a known, benign reply.** The server returns `{"code":506,...,"data":null}` when nothing is newer. We use it to decline the channel we don't want. | `homeai_ota_process.md` §2 ("Response JSON") |
| **`/oem` is a writable partition the app update may touch**, and the stock boot runs `/oem/orb_start.sh`; the SquashFS rootfs and `/root` are read-only. | `provisioning_and_hardening.md` §4.2 and §5.1; `lean_system_and_boot.md` (partition layout) |

## 2. Why the app channel, and why we *decline* the kernel channel

The updater queries **system first, then app** (`homeai_ota_process.md` §2, "Two HomeAI Update
Channels"). The two channels are not equally safe to hijack:

- **System / `HomeAI_OS_Kernel`** flashes `recovery`, then `parameter` (GPT), `uboot`, `boot`,
  `rootfs` and `oem` through the Rockchip `RKFW`/`updateEngine` path, with a reboot into Recovery
  (`homeai_ota_process.md` §3, §5). A mistake here can brick the device or leave `misc` armed
  (§3 Step B "Failure-path quirk"). We have no reason to touch any partition just to add an SSH key.
- **App / `HomeAI_OS`** updates `/oem` files live, as root, with no reboot and no Recovery
  (`homeai_ota_process.md` §4). This is all we need.

So the OTA API answers the **system** query with `506` ("no new version") and offers the package
**only** on the **app** query. The device falls through to the app channel exactly as it would when
only an app update is published. This keeps the whole operation inside normal Linux, reversible, and
far from the flash path.

One branch to avoid inside the app channel: if `/tmp/upgrade/oem_update.img` is present,
`orb_start_upgrade` hands off to `updateEngine --misc=update --reboot` (the full-image path used on
256 MB models) instead of running `do_upgrade_oem` (`homeai_ota_process.md` §4, step 1). The MixPad
D1 is a 512 MB model and our package simply does not contain that file, so the plain
`do_upgrade_oem` path is taken.

## 3. Why these components, built this way

The tool is two Docker services plus a device-side payload. Each shape is a direct consequence of the
mechanism above.

### 3.1 `softap` — hostapd + dnsmasq (`softap/` in `mixpad-provisioner`)

A stock device with no SSH is only reachable over Wi-Fi. In the `softap` method we make the laptop the
network the device joins, so we control DNS and routing (the `external-dns` method, which leaves the
device on your own network and only redirects DNS, is covered at the end of this section):

- **hostapd** turns the laptop's Wi-Fi into the AP the device associates with. It needs exclusive,
  low-level control of the radio (`nl80211`), which is why the container runs with `--network host`,
  `NET_ADMIN`/`NET_RAW`, and `/dev/rfkill`, and why the host's NetworkManager/wpa_supplicant must
  release the interface first (documented in the README's "Host prep"). This is the same
  `hostapd`/`nl80211` constraint the device itself hits in AP mode, described in
  [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md) and
  `provisioning_and_hardening.md` §4.3.
- **dnsmasq** hands out DHCP on the AP and points `lgs.orvibo.com`, `homemate.orvibo.com` and
  `download.orvibo.com` at the laptop. Pointing `lgs` at us with **no HTTPS listener** is what makes
  its `getHost` call fail and triggers the plaintext `homemate` fallback (§1). We do not forge a
  certificate; we rely on the documented fallback.

Both run in the host network namespace so they bind the real Wi-Fi interface and `:53`/`:67`/`:80`
directly. hostapd is started first and assigns the gateway IP before dnsmasq binds to the interface,
because dnsmasq needs the address present to bind it.

**Two ways the device ends up on this AP.** A device that is already in service on a real network —
just never converted — auto-rejoins a known SSID, so setting `AP_SSID`/`AP_PASSPHRASE` to match the
device's **real, already-trusted** network makes it reconnect to us on its own, with no app interaction.
A device that has **never** had Wi-Fi configured (factory-reset or first-boot) has no network to rejoin,
so it must be put onto a Wi-Fi network once before the takeover. The stock Wi-Fi setup — whether through
Orvibo's app pairing or through Matter (Apple Home) — **needs working Internet and reaches Orvibo's
cloud mid-setup**, and fails on an offline AP; this was confirmed on real hardware (`external-dns`, and
the `WIFI_SPOOF_MODE=0` decoy path, in `mixpad-provisioner`'s field notes). The practical sequence is to
onboard the device onto a temporary Internet-connected network first, then bring it to the takeover: tear
that network down and raise a `softap` with the same credentials so the device rejoins us, or leave the
device on your own Wi-Fi and use the DNS method below.

**The DNS method, without a laptop AP.** The laptop does not have to be the network the device joins.
If the device stays on your own Wi-Fi and the three Orvibo hostnames are redirected to the laptop at the
network's DNS server instead (`external-dns`, field-verified with Pi-hole; or the laptop's own
`dnsmasq` in the untested `dns` mode), the same plaintext fallback and app-channel handoff happen without
`hostapd` or an AP-capable adapter. This relies on the stock firmware honouring the DHCP-offered DNS
server, which the field test confirmed; `mixpad-provisioner`'s README owns the per-method steps.

This impersonation has a cost the decoy-name case doesn't: every other device in the house that also
remembers that SSID/password will try to join the same visible AP, not just the target. `ALLOWED_MACS`
(`softap/entrypoint.sh`) addresses this with hostapd's `macaddr_acl=1` + `accept_mac_file`, which
rejects association from anything but the listed MACs before DHCP runs at all — so only the target
device's traffic ever reaches dnsmasq or the API. The remaining risk, that the device prefers the real
AP over the impersonated one (stronger signal, or simply reachable), is not handled in software: the
README's guidance is to make the real AP unreachable for the duration — block the device by MAC in a
controller (UniFi and similar) when the real network is managed, which denies only that device, or
power the real AP off when it isn't — rather than add RF-level denial (deauth/jamming) to the tool,
which would affect devices beyond the one target and is out of scope here.

### 3.2 `api` — a small Python server, not nginx (`api/server.py` in `mixpad-provisioner`)

The project's own update server, which static files with nginx because its updater fetches a
fixed descriptor URL. The stock updater is different: it `GET`s `getAppUpgradeInfo` with a query
string and expects a **computed** JSON reply that differs by `source` (§2). That needs logic, so it is
a ~200-line stdlib Python server (no third-party dependencies) that:

- answers `source=HomeAI_OS_Kernel` with `506`, and `source=HomeAI_OS` with an update descriptor
  whose `url` points at our package and whose `md5`/`size` are **computed from the package file at
  request time** — so the MD5 the device verifies (§2) always matches without any manual bookkeeping;
- echoes the requested `source` back (the device drops a descriptor whose `source` does not match what
  it asked for, §2);
- offers a version (`9.9.9.999` by default, `OFFER_VERSION`) chosen to beat any real build under the
  device's own `a*1e7 + b*1e5 + c*1e3 + d` version encoding (§2, `VersionStringToVersionCode`).
  `data.version` carries the pre-computed integer (`90909999`), matching the format the device's own
  request sends its current version in (`versionCode=<int>`); `data.versionName` carries the dotted
  string, for display only. Sending the dotted string in `data.version` (an earlier bug here) made the
  device's own newer-than check fail silently — it reported "already latest version" and never
  downloaded, despite the server answering `code:0`;
- serves the package itself with HTTP `Range` support, because the device downloads with resumable
  libcurl (§2, "Download, Verification, and Handoff").

It sets `status=1` (not `2`, which the device rejects as unpublished, §2) and a configurable
`remindType` (default `1` = suggest, so nothing installs without a deliberate tap on the panel).

### 3.3 The payload — our own `do_upgrade_oem` (`payload/do_upgrade_oem.in` in `mixpad-provisioner`)

The package is a gzip tar with one top-level executable, `do_upgrade_oem`, which the device runs as
root (§1). It replaces Orvibo's installer entirely and does the minimum to regain access, mirroring
what `provisioning_and_hardening.md` §4.2 does by hand over SSH:

1. Remounts `/oem` read-write and writes persistent Dropbear host keys to `/oem/dropbear`, our admin
   `authorized_keys` (the repo key [`mixpad_d1_ecdsa.pub`](../../mixpad_d1_ecdsa.pub)) to
   `/oem/ssh_keys`, and a `root` password fallback (`mixpad`) to `/oem/shadow.custom` — the exact
   files and MD5-crypt hash from the hardening guide §4.2.
2. Installs an early-boot `S50dropbear` through the overlay's **merged `/etc` path**
   (`/etc/init.d/S50dropbear`, never `/overlay/upper/...`, per `SKILL.md` rule 5), a compact version
   of [`services/S50dropbear`](../../services/S50dropbear): it mounts a `mode=700` tmpfs over the
   read-only SquashFS `/root` (the SquashFS-`/root` problem explained in
   `provisioning_and_hardening.md` §5.1; `mode=700` is required so Dropbear accepts `authorized_keys`),
   installs `authorized_keys` there, starts Dropbear on port 22, and runs a lightweight 5-second
   respawn loop so Dropbear comes back after stock `/oem/orb_start.sh` kills it later in boot (§7).
   Overlaying `S50dropbear` (an existing filename in `/rom/etc/init.d/`) rather than adding a new name
   like `S99dropbear` is required because `/etc/init.d/rcS` expands `/etc/init.d/S??*` once before
   `S21mountall.sh` mounts `/overlay`.
3. Starts Dropbear immediately so you do not have to wait for a reboot, logs to
   `/userdata/takeover.log`, and exits `0` so `orb_start_upgrade` reports a clean install.

It is deliberately **reversible**: it removes nothing. Undo by deleting `/oem/dropbear`,
`/oem/ssh_keys`, `/oem/shadow.custom` and the overlay `/etc/init.d/S50dropbear`. It is **BusyBox
`ash`-safe** (`SKILL.md` rule 6) because it runs on the stock device.

## 4. What this is not

- **Not a converted-device updater.** Once the device is converted, updates go through
  [`software_updates.md`](software_updates.md) and the C recovery suite. This tool is only the first break-in; do not point a
  converted device at it.
- **Not a partition flasher.** It never writes `recovery`, `rootfs`, `uboot`, `boot` or the GPT. If
  you need to reflash those, that is the kernel channel and the Rockchip path in
  `homeai_ota_process.md` §3 — out of scope here.
- **Not a way onto someone else's device.** It only serves a device the operator already controls the
  network for — one that joins the laptop's own AP, or one on a network where the operator can redirect
  DNS. It is a tool for the owner of the hardware.

## 5. Readiness: is a package ready to deploy?

**Yes — the payload and the builder are ready; the archive is produced on demand and is intentionally
not committed.**

- The device-side installer (`payload/do_upgrade_oem.in`)
  and the builder (`scripts/build.sh`) are in `mixpad-provisioner`.
- Running `./build-package.sh` produces `packages/HomeAI_OS_takeover_OTA.tar.gz`. That archive is
  git-ignored because it is a build artifact whose
  checksum the server recomputes anyway — there is nothing to gain from committing it, and it carries
  a baked-in admin key.
- The OTA API has been verified on the host: the kernel channel returns `506`, the app channel returns
  `code:0` with `md5`/`size` matching the real package, `Range` requests return `206`, and the full
  download is byte-identical to the built archive.

So "ready to go" means: `./build-package.sh && docker compose up -d --build`. The full flow — including
ECDSA key auth and reboot persistence — is field-verified against real hardware (section 7).

## 6. Procedure: re-enabling SSH on a stock device

Full operational detail is in `mixpad-provisioner`'s `README.md`. In
summary:

1. **Build the package** and bring the stack up on the laptop:
   ```bash
   cd stock-takeover
   ./build-package.sh
   cp .env.example .env          # set AP_IFACE (and SSID/passphrase for WPA2)
   docker compose up -d --build
   ```
   First release the Wi-Fi interface from the host (`nmcli device set wlan0 managed no`) and free
   port 53 (README "Host prep").
2. **Get the device onto a network the laptop controls.** A device already in service rejoins a known
   SSID on its own once the `softap` reuses its credentials. A factory-reset / first-boot device must be
   onboarded onto a Wi-Fi network once first — through Orvibo's app or Matter (Apple Home), both of which
   need working Internet (section 3.1) — then brought to the takeover by tearing that network down and
   raising the matching `softap`, or by leaving it on your own Wi-Fi and using the `external-dns` method.
3. **Trigger an update check** from the panel's settings (or let the stock auto-check thread run,
   `homeai_ota_process.md` §2). The device queries our spoofed endpoints, downloads the package, and
   runs `do_upgrade_oem`. The panel shows Orvibo's real upgrade animation (cosmetic).
4. **SSH in.** Find the device's leased IP in `docker compose logs softap`:
   ```bash
   ssh -i ../mixpad_d1_ecdsa root@<device-ip>      # key auth, or password: mixpad
   ```
   Check `/userdata/takeover.log` on the device if it does not come up.
5. **Convert it** following [`provisioning_and_hardening.md`](provisioning_and_hardening.md) from
   Step 4.1 onward. From here the device is an ordinary SSH target.

### Acceptance

The takeover succeeded when: the panel reported the update as installed (no reboot), SSH on port 22
gives a root shell with the repo key (`ssh -i ../mixpad_d1_ecdsa root@<device-ip>`) or password
`mixpad`, `/userdata/takeover.log` ends with the "done" line, and SSH comes back on its own after a
reboot (note that stock `dhcpcd` uses an ephemeral DUID and may take a new DHCP lease IP on reboot;
check `docker compose logs softap` or `dnsmasq.leases`). All criteria are field-verified (section 7).

---

## 7. Field test (2026-12-25): what worked, what didn't

First run against real hardware: a factory-stock MixPad D1 already in service on a home network
(so **known-network impersonation**, section 3.1 — the AP broadcast the device's real SSID and
WPA2 passphrase, the device's MAC was the only entry in `ALLOWED_MACS`, and the device was blocked
from the real AP at the controller so it had nothing else to join). The laptop ran the AP on its
onboard Wi-Fi with Ethernet as `UPLINK_IFACE`, so the operator stayed online throughout.

### What worked (the break-in)

End to end, exactly as designed: the device authenticated to the impersonated AP, took a DHCP lease,
resolved `lgs`/`homemate` to us, queried the **kernel** channel and got `506`, queried the **app**
channel and got our descriptor, downloaded the package over HTTP, and ran `do_upgrade_oem` **live as
root with no reboot**. Dropbear came up on port 22 and a **root shell** was reached with the password
fallback (`mixpad`). `/userdata/takeover.log` ended with the "done" line. The install itself is proven.

### Three issues the run exposed (all resolved and verified)

1. **`data.version` must be the integer versionCode, not the dotted string — fixed.** The first app-
   channel answer sent `"version":"9.9.9.999"`. The device compared that against its own version (which
   it sends as the pre-computed integer `versionCode=40106882`), the dotted string lost the comparison,
   and the panel reported "already the latest version" and never downloaded — even though the server had
   answered `code:0`. The server now sends `data.version` as the integer `90909999` (`_version_code()`
   in `api/server.py` in `mixpad-provisioner`) and `data.versionName` as the dotted string for
   display. After this change the same device downloaded and installed. This is the field-confirmed
   correction to the `data.version` note in section 3.2.

2. **SSH did not survive a reboot — root cause found and fixed.** On the initial run, `S50dropbear`
   *did* persist in `/overlay` and *did* run at boot (proved on the second run by `mount` showing `/root`
   tmpfs and `/etc/shadow` bind-mounted before `S50usbdevice`/`adb`). Two stock boot behaviours caused
   Dropbear to be missing after reboot:
   - Stock `S98_lunch_init` sources `/oem/orb_start.sh` synchronously, and `/oem/orb_start.sh` lines
     385–386 explicitly run `killall -9 sshd` and `killall -9 dropbear`.
   - Moving the init script to a brand-new filename like `/etc/init.d/S99dropbear` does **not** run at
     boot, because `/etc/init.d/rcS` expands `for i in /etc/init.d/S??*` **once**, before
     `S21mountall.sh` mounts `/overlay` — so `rcS` only ever executes filenames that already exist in
     SquashFS `/rom/etc/init.d/`.

   The fix in `payload/do_upgrade_oem.in` (`mixpad-provisioner`) keeps the overlay at
   `/etc/init.d/S50dropbear` (which exists in `/rom/etc/init.d/`), commits it with `sync` +
   `mount -o remount,ro /overlay`, and starts a lightweight 5-second background respawn loop (mirroring
   [`services/S50dropbear`](../../services/S50dropbear) without the hardware watchdog, which stock
   `orb_start.sh` still owns). When `orb_start.sh` kills Dropbear during boot, the loop restarts it
   within 5 seconds. Verified across a real reboot: `S50dropbear` (respawn loop) and `dropbear` came
   back up on their own and accepted root SSH.

3. **Public-key auth was refused — root cause found and fixed.** Even on the first (pre-reboot)
   connection, key auth with `mixpad_d1_ecdsa` failed (`Permission denied`) although
   `/oem/ssh_keys/authorized_keys` matched byte-for-byte. Inspection on the device showed `/root` was
   `drwxrwxrwt` (`1777`, world-writable) because the initial `do_upgrade_oem` mounted the tmpfs with
   `-o size=4m` instead of `-o mode=700,size=4M` (as [`services/S50dropbear`](../../services/S50dropbear)
   does). Dropbear refuses `authorized_keys` when the user's home directory is group- or world-writable.
   Adding `mode=700` to the tmpfs mount (plus `chmod 700 /root` for an already-mounted tmpfs) fixed it
   immediately; `ssh -i ../mixpad_d1_ecdsa -o BatchMode=yes root@<device-ip>` now succeeds both live
   and after a reboot.
