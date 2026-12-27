# Orvibo MixPad D1: Provisioning & Hardening Guide
**Making a stock device ready for our own software: remote access that cannot be lost, Wi-Fi recovery, and a minimal system**

> **Read first:** `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)). It describes the
> device as it ships (the stock Orvibo system, what ran on it, what we removed and kept, and why). This
> guide is its follow-up: it describes all the work done to turn that system into the shape our software
> expects.

> **Document Version**: 2.0  
> **Target Hardware**: Orvibo MixPad D1 (`MixpadHostD`, Rockchip RK3326, RTL8723DS Wi-Fi/BT, Prolific PL7211 Dimmer MCU)  
> **Base OS**: Linux 4.4.194 (Buildroot glibc 2.29 / ARM64 aarch64)  
> **Status**: **100% Physically Validated on Hardware**

---

## 1. What this guide does

This guide takes a factory-stock Orvibo MixPad D1 and turns it into a robust, headless, cloud-independent
smart dimmer without hitting the known traps of the stock firmware (DUID IP hopping, `hostapd -EBUSY`
interface conflicts, read-only `/oem` partitions, or SquashFS `/root` immutability). It works on the
stock Buildroot system over SSH and never reflashes the root filesystem image, so a device that is
already installed in a wall does not have to be removed.

### Core Capabilities Installed:
1. **Deterministic Static DHCP**: Eliminates DHCPv6 DUID timestamp cycling; forces standard hardware MAC Client ID (`Option 61`) so router/firewall static leases (OPNsense Kea, pfSense, ISC-DHCP) never hop IPs.
2. **Resilient early-boot remote access** (`S50dropbear`): SSH on port 22 (ECDSA key, persistent host keys in `/oem/dropbear/`) starts right after `dhcpcd`, independent of `S98_lunch_init`, and a 5-second watchdog keeps it alive. The tiers, limits and the watchdog's rules are in [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md).
3. **Button failover**: 7 rapid presses or a 180-second Wi-Fi outage open the recovery SoftAP, captive portal and BLE provisioning, and a 30-second hold reboots (`mixpad_btn_daemon`, with a shell timer as a second path). How that works is in [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md); the button gestures are in [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md).
4. **Display**: the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`) renders straight to `/dev/dri/card0` (170×320 via GBM and Mali EGL) and gets its state through `mixpad_uid`. During failover `wifi_failover.sh` stops `mixpad_gui` and uses `mixpad_drm_view show` to display its built-in recovery image (`builtin:recovery`).
5. **CPU, thermal and memory**: all four cores stay online with the `interactive` governor (see [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md)). Removing the stock Orvibo daemons frees about 425 MB of RAM; the system runs in about 34 MB.
6. **Local dimmer control**: the Prolific PL7211 is driven over UART `/dev/ttyS5` at 115200 baud by `/oem/mixpad_dimmer`.

---

## 2. Storage layout

The partitions and what the stock system keeps on them are described in
`lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)) (section 1.1). The chips,
pinout, buses and device nodes (SoC, Wi-Fi/Bluetooth, the PL7211 dimmer and its reset line, the button,
the microphone privacy line, the debug console) are described in
[`docs/hardware/`](../hardware/), starting with
[`pinout_and_device_tree.md`](../hardware/pinout_and_device_tree.md).

---

## 3. Pre-requisites & host setup

### 3.1 The SSH key pair

The project uses one ECDSA key pair, kept in the repository root: `mixpad_d1_ecdsa` (private) and
`mixpad_d1_ecdsa.pub` (public). The scripts in `scripts/` use it by default (`SSH_IDENTITY_FILE` in
`scripts/local.env`), and the initial deploy will install its public key on a device. It is an
**ECDSA `nistp256`** key, the type the device's Dropbear accepts (see Step 4.2). The private key is also
printed in `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)) (appendix, Step 4),
so it can be recreated if the file is missing. Set its permissions before use:

```bash
chmod 600 mixpad_d1_ecdsa
```

The key is deliberately not secret: it exists so the first access to a device does not depend on
anything the user has to set up. To use a key of your own instead, generate one of the same type and
install its public key the same way:

```bash
ssh-keygen -t ecdsa -b 256 -f mixpad_d1_ecdsa -C "mixpad-d1-admin"
```

### 3.2 Target Network Credentials
Prepare your local Wi-Fi SSID and WPA2 passphrase:
- **SSID**: `YourNetworkSSID`
- **Passphrase**: `YourSecretPassword`

---

## 4. Step-by-step provisioning

Log in to the device via SSH (password: `mixpad`) or UART serial console (`1500000` baud):
```bash
ssh root@<DEVICE_IP>
```

---

### Step 4.1: Fix DHCP Client Identification (Eliminate IP Hopping)

Stock firmware generates an ephemeral DUID-LLT timestamp on every reboot in `/tmp/dhcpcd.duid`, causing DHCP servers like Kea or ISC to assign random dynamic IPs instead of your static reservation. The full root cause is in `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)) (section 1.4).

We persist a clean `/etc/dhcpcd.conf` via the persistent OverlayFS:

```bash
# 1. Remount OverlayFS read-write
mount -o rw,remount /overlay

# 2. Configure dhcpcd to use standard hardware MAC Client ID
cat << 'EOF' > /overlay/upper/etc/dhcpcd.conf
hostname
clientid
persistent
option rapid_commit
option domain_name_servers, domain_name, domain_search, host_name
option classless_static_routes
option ntp_servers
option interface_mtu
require dhcp_server_identifier
slaac private
EOF

# 3. Prevent S41dhcpcd from recreating volatile symlinks
mkdir -p /userdata/cfg
touch /userdata/cfg/dhcpcd.duid
ln -sf /userdata/cfg/dhcpcd.duid /overlay/upper/etc/dhcpcd.duid

# 4. Remount OverlayFS read-only to protect rootfs integrity
mount -o ro,remount /overlay
sync
```

**Pinning the DUID value explicitly.** The first device went one step further and seeded the persistent
DUID file with a fixed value (its own MAC) and disabled `duid` in the config (`#duid` instead of
leaving it implicit), which locks the DHCP Client ID across every reboot:

```bash
cat << 'EOF' > /userdata/cfg/dhcpcd.duid
00:01:00:01:32:7b:4d:23:00:11:22:12:34:56
EOF
chmod 644 /userdata/cfg/dhcpcd.duid
```

On that device the Client ID became `01:00:11:22:12:34:56`, so static leases are always respected. Use
your own device's MAC; the value above is only an example.

---

### Step 4.2: Deploy Early-Boot Remote Access (`S50dropbear`) & Dropbear Keys

The device's Dropbear is version 2019.78, which supports **ECDSA (`nistp256`)** and **RSA** keys only: Ed25519 keys are rejected with `Pubkey auth attempt with unknown algo`. Create the persistent directories with `chmod 700 /oem/ssh_keys /oem/dropbear`, and note that a root password override in `/oem/shadow.custom` (`root:<MD5 crypt hash>:10933:0:99999:7:::`, mode `600`) keeps password login available as a fallback (the default is `mixpad`; change it).

SquashFS `/root` is read-only. We mount a 4 MB `tmpfs` over `/root` at early boot (`S50dropbear`) and store Dropbear host keys persistently in `/oem/dropbear`:

```bash
# 1. Remount /oem read-write
mount -o remount,rw /oem

# 2. Create persistent storage directories
mkdir -p /oem/dropbear
mkdir -p /oem/ssh_keys

# 3. Generate permanent Dropbear RSA and ECDSA host keys if not present
if [ ! -f /oem/dropbear/dropbear_rsa_host_key ]; then
    dropbearkey -t rsa -f /oem/dropbear/dropbear_rsa_host_key
fi
if [ ! -f /oem/dropbear/dropbear_ecdsa_host_key ]; then
    dropbearkey -t ecdsa -f /oem/dropbear/dropbear_ecdsa_host_key
fi

# 4. Install the workstation's ECDSA public key (the project key, mixpad_d1_ecdsa.pub)
cat << 'EOF' > /oem/ssh_keys/authorized_keys
ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBOw6jr3/yYePhb2xs4OV2toxoYTXRMmvv7zO29i0ShqMUinhJhnhAvalsx7aI8DYekKe5sR0f9GT5xaR1Ox6H6w= bennyboy@sandbox
EOF
chmod 600 /oem/ssh_keys/authorized_keys
```

Deploy [`services/S50dropbear`](../../services/S50dropbear) directly through the merged `/etc/init.d/S50dropbear` path so SSH comes up at `S50` (before `S98_lunch_init` / `/oem/orb_start.sh` ever runs):

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/S50dropbear root@<DEVICE_IP>:/etc/init.d/S50dropbear
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S50dropbear && sync && mount -o remount,ro /overlay"
```

Later versions of the script arrive with the `full` update packages ([`software_updates.md`](software_updates.md)).

---

### Step 4.3: Deploy Emergency Recovery Supervisor (`/oem/wifi_failover.sh`)

> [!IMPORTANT]
> **Kernel Mode Switching & Scan Cache Constraints (`nl80211`)**:
> 1. The Realtek RTL8723DS driver will fail with `-EBUSY` if `wlan0` is `UP` when `hostapd` launches. Additionally, bringing `wlan0` down flushes the kernel's `cfg80211` BSS scan table, and synchronous `iw dev wlan0 scan` can block indefinitely in `__skb_recv_datagram`.
> 2. Therefore, `wifi_failover.sh` pre-caches visible 2.4 GHz networks to `/tmp/wifi_scan_cache.txt` using non-blocking `iw dev wlan0 scan trigger` + `sleep 2` + `iw dev wlan0 scan dump` before bringing `wlan0` down, then launches `hostapd`, assigns `10.201.126.1/24`, starts `dnsmasq` (with wildcard Captive Portal DNS `address=/#/10.201.126.1` and DHCP Option 114), and spawns `/oem/mixpad_portal` and `/oem/mixpad_ble_improv`.
> 3. In Station Mode, `wifi_failover.sh` explicitly brings `hci0` `DOWN` (`hciconfig hci0 down`) so Bluetooth is completely off and undiscoverable during normal operation, while `mixpad_ble_improv` brings `hci0` `UP` and evicts any competing Bluetooth socket holders (`evict_competing_bt_processes()`) only while Recovery Mode is active.

Deploy [`services/wifi_failover.sh`](../../services/wifi_failover.sh) to `/oem/wifi_failover.sh`:
```bash
scp -i mixpad_d1_ecdsa services/wifi_failover.sh root@<DEVICE_IP>:/oem/wifi_failover.sh
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod +x /oem/wifi_failover.sh"
```

---

### Step 4.4: Deploy Button Logic Overlay (`/etc/power-key.sh`) & Input Reader (`/oem/btn_listener.sh`)

[`services/power-key.sh`](../../services/power-key.sh) is overlaid directly onto `/etc/power-key.sh` via `/overlay` (no bind-mount needed) and handles:
- **7 clicks within 2s** $\rightarrow$ Triggers `/oem/wifi_failover.sh ap`.
- **30-second hold** $\rightarrow$ A timer forked at the press logs to `/dev/kmsg`, runs `sync` in the background for at most 3 seconds, then `reboot -f`. `btn_listener.sh` sets its own OOM score to -1000, and the timer inherits it.

[`services/btn_listener.sh`](../../services/btn_listener.sh) tails `/dev/input/event3` (`KEY_F2`) concurrently without exclusive locking (`EVIOCGRAB`), ignoring auto-repeat pulses (`value 2`) and invoking `/etc/power-key.sh`:

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/power-key.sh root@<DEVICE_IP>:/etc/power-key.sh
scp -i mixpad_d1_ecdsa services/btn_listener.sh root@<DEVICE_IP>:/oem/btn_listener.sh
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/power-key.sh /oem/btn_listener.sh && sync && mount -o remount,ro /overlay"
```

---

### Step 4.5: Deploy Streamlined `S98_lunch_init`, `/oem/system_init.sh` & `/oem/user_services.sh`

Instead of running Orvibo's stock `S98_lunch_init` (`hardware_init`, `userdata_config_init`, `export_system_gpio`, and `/oem/orb_start.sh`), we overlay [`services/S98_lunch_init`](../../services/S98_lunch_init) directly onto `/etc/init.d/S98_lunch_init`:
1. **`/etc/init.d/S98_lunch_init`**: Makes a kernel panic or oops reboot the device after 10 seconds (`kernel.panic=10`, `kernel.panic_on_oops=1`; see [`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md), "When the system hangs", which also covers the hardware watchdog that `S50dropbear` arms), enables the DRM LCD connector (`card0-DSI-1`), initializes 30 MB ZRAM swap, configures the audio codec gains (RK809) (`/oem/acodec-gain.sh`), applies VM writeback sysctls, validates `/oem/system_init.sh` (`-s`, `-x`, `/bin/sh -n`, `grep -q run_system_init`), and invokes `/oem/system_init.sh start` — falling back directly to `/orb_data/recovery/` (`mixpad_recovery_lcd` + `mixpad_recovery_web`) if `/oem/system_init.sh` is missing, corrupt, or exits non-zero.
2. **[`/oem/system_init.sh`](../../services/system_init.sh)**: Verifies `S50dropbear` remote access, initializes the 5-tier cgroup/OOM hierarchy via [`/oem/proc_limits.sh`](../../services/proc_limits.sh), selects the `interactive` governor (all four cores stay online), exports `GPIO 104` (PL7211 reset), starts Tier 1 `btn_listener.sh` and Tier 2 `wifi_failover.sh` early, and finally delegates to `/oem/user_services.sh start`.
3. **[`/oem/user_services.sh`](../../services/user_services.sh)**: Launches the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`) and the userland daemons (`mixpad_dimmer_coordinator`, `mixpad_buttond`, `mixpad_energyd`, `mixpad_uid`, `mixpad_webd`) at `nice 0`. The touch UI is Tier 4 for OOM purposes (`OOM +200`) but is **not** CPU-throttled: only background helpers started through `proc_limits.sh run` (such as `/oem/mixpad_drm_view daemon`, launched by `wifi_failover.sh`) go into the $\le 50\%$ CPU cgroup with a 64 MB memory cap, `nice +10` and `OOM +400`.

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/S98_lunch_init root@<DEVICE_IP>:/etc/init.d/S98_lunch_init
scp -i mixpad_d1_ecdsa services/proc_limits.sh services/system_init.sh services/user_services.sh root@<DEVICE_IP>:/oem/
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S98_lunch_init /oem/proc_limits.sh /oem/system_init.sh /oem/user_services.sh && sync && mount -o remount,ro /overlay"
```

---

### Step 4.6: Deploy Recovery Daemons, Screen Assets & Dimmer CLI

Copy the cross-compiled userland programs into `/oem/`. **Programs live in `/oem/`; `/userdata/` is for the device's own data (settings, caches), not for anything we install.**
```bash
scp -i mixpad_d1_ecdsa \
    src/daemons/mixpad_portal/mixpad_portal \
    src/daemons/mixpad_ble_improv/mixpad_ble_improv \
    src/daemons/mixpad_btn_daemon/mixpad_btn_daemon \
    src/drivers/mixpad_drm_view/mixpad_drm_view \
    build/arm64/mixpad_dimmer \
    root@<DEVICE_IP>:/oem/

ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /oem/mixpad_portal /oem/mixpad_ble_improv /oem/mixpad_btn_daemon /oem/mixpad_drm_view /oem/mixpad_dimmer && sync && mount -o remount,ro /oem"
```

**The "Wi-Fi connected" sound.** After a successful provisioning, `mixpad_portal` and `mixpad_ble_improv` play
`/userdata/audio/provisioning_success.wav`. Install the default chime, which is part of the repository
(`assets/sounds/provisioning_success.wav`, synthesised by `make_provisioning_success.py` next to it, so it carries no
third-party licence), but do not overwrite a file that is already there: it may be the owner's own.

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mkdir -p /userdata/audio && [ -e /userdata/audio/provisioning_success.wav ] || echo 'no custom sound yet'"
scp -i mixpad_d1_ecdsa assets/sounds/provisioning_success.wav root@<DEVICE_IP>:/userdata/audio/provisioning_success.wav   # only if it printed the line above
```

To use your own sound, replace that file with any WAV that `aplay -D default` can play (16-bit, 48 kHz stereo
needs no conversion). It lives in `/userdata` on purpose: it is the owner's data, so updates never touch it. Without
the file, provisioning is silent. See [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md)
section 4.4.

---

### Step 4.7: Clean Up Stock Orvibo Bloatware & Logs (`/oem`, `/userdata` & `/orb_data`)

> [!WARNING]
> This step **cannot be undone from the device**: it deletes `/oem/orb_start.sh` and the stock applications, so the rollback in `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)) no longer works afterwards. What is removed and kept, and why, is cataloged in section 4 of that document. Take a backup first if you may want the stock software back.

Stock `/oem` (103 MB) ships at **95% capacity** (only 5.4 MB free), `/userdata` (183 MB) accumulates over **137 MB** of Orvibo `zlog` and SQLite telemetry logs, and `/orb_data` (42 MB) holds **26 MB** of factory demo MP3 songs.

We remove the obsolete Orvibo applications, gateway binaries, cloud scripts, stock AISpeech/duilite voice assets (~10.8 MB — replaced by `mixpad_voiced` + `mixpad_wakeword`), logs, and demo music while **retaining only the TLS libraries and CA bundle** (`libssl.so.1.1`, `libcrypto.so.1.1`, `cacert.pem`) on `/oem`:
- `/oem` usage drops from **95% $\rightarrow$ 19%** (`18M` used / `78M` free)
- `/userdata` usage drops from **79% $\rightarrow$ 2%** (`2.3M` used / `177M` free)
- `/orb_data` usage drops from **65% $\rightarrow$ 3%** (`810K` used / `39M` free)

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /oem && \
  rm -rf /oem/app /oem/ember-host /oem/thirdparty /oem/dimmer_demo /oem/mixpad_dimmer_cli \
         /oem/orb_start.sh /oem/orb_start.sh.bak /oem/third_start.sh /oem/bt_server_init.sh /oem/wifi_monitor.sh \
         /oem/zlog_convert.sh /oem/zlog_convert_monitor.sh /oem/data_collection.sh \
         /oem/upload_log.sh /oem/upload_log_new.sh /oem/snapshot.sh /oem/factory_start.sh \
         /oem/file_convert.sh /oem/mixpad_gui_start.sh /oem/orb_crontab.sh /oem/orb_disk_monitor.sh \
         /oem/set_turn_boot_logo /oem/system_get_music /oem/osversion /oem/version /oem/version.json /oem/.ash_history && \
  find /oem/lib -mindepth 1 ! -name 'libssl.so.1.1' ! -name 'libcrypto.so.1.1' -exec rm -rf {} + && \
  find /oem/config -mindepth 1 -maxdepth 1 ! -name 'cacert.pem' -exec rm -rf {} + && \
  rm -rf /userdata/log /userdata/orvibo-host /userdata/orvibo-vifamily /userdata/orvibo-gui \
         /userdata/orvibo-matterApp /userdata/orvibo-monitor /userdata/config/blackboard.ini \
         /userdata/config/blackboard.ini_bak /userdata/config/blackboard_tmp.ini \
         /userdata/config/control_stat_database.json /userdata/config/control_stat_database_n.json \
         /userdata/config/session_info.json /userdata/config/start_uping_info.ini \
         /userdata/physical_model /userdata/hardware \
         /userdata/crontab /userdata/data_collect /userdata/data_collection /userdata/res \
         /userdata/system /userdata/system_update_tmp /userdata/tmp_update_pack \
         /userdata/update_rst.txt /userdata/factoryResult.json /userdata/factoryPcbaResult.json \
         /userdata/.monitorAppReboot.flag /userdata/.monitorSysReboot.flag \
         /userdata/app_oem_update.bin /userdata/takeover.log && \
  rm -rf /orb_data/local_music && \
  sync && mount -o remount,ro /oem"
```

---

## 5. Design decisions and their reasoning

### 5.1 Remote access first

`/oem/third_start.sh` is invoked during boot by `S98_lunch_init` / `/oem/orb_start.sh`. We design it following the **Remote Access First** architectural principle: before any app or service runs, SSH, credentials, and thermal safety are locked in place.

> [!IMPORTANT]
> **SquashFS `/root` Handling**:
> The root home directory `/root` is part of the read-only SquashFS `/rom` and is not writable. Mounting a bind mount over `/root/.ssh` fails because the target directory cannot be created on SquashFS. The clean solution is mounting a small 4MB tmpfs over `/root` at boot, and copying `/oem/ssh_keys/authorized_keys` into `/root/.ssh/authorized_keys`.

The early-boot overlay `S50dropbear` goes further than the first manual conversion did: it starts at boot
step `S50`, right after `dhcpcd` and before `S98_lunch_init`, so remote access does not depend on anything
that can fail later, and a 5-second watchdog respawns SSH and the USB `adbd` if they die. The
watchdog's rules, and the five-tier priority and out-of-memory hierarchy that protects it, are in
[`process_priorities_and_resource_limits.md`](process_priorities_and_resource_limits.md).

#### 5.1.1 Changing the SSH password, keys only, or no SSH

**System & Time > SSH Access** in the web console changes the root password and the authorized keys, and chooses who can log in: password or key, keys
only (Dropbear's `-s`), or nobody (`off`). It needs a Web UI password, asked for at each change, even on the setup hotspot and
during a password recovery. *Keys only* is refused when `/oem/ssh_keys/authorized_keys` has no key that this Dropbear supports.

- The mode is one word (`on`, `keys` or `off`) in `/userdata/cfg/ssh_access`; no file means `on`. `S50dropbear`
  reads it at boot, and its keepalive loop reads it every 5 seconds, so a change applies without a restart. It ends the open SSH
  sessions. A new password does not end them.
- The password goes to `/oem/shadow.custom` as SHA-512 crypt, with a last line `# sha256 <checksum of the rest>`, and the file is
  mounted again over `/etc/shadow`. If you edit that file by hand, remove the checksum line.
- The keys go to `/oem/ssh_keys/authorized_keys` and to its copy in `/root/.ssh`, so they work at the next login. A new line must be
  a complete ECDSA or RSA public key.
- **Damaged settings go back to the defaults: SSH on, passwords accepted, password `mixpad`** (owner's decision: damage must not
  lock the owner out). `S50dropbear` checks both files at boot and at each change of the mode: the mode file must be exactly one of the words; the
  password file must have one complete `root` line with a valid hash, and match its checksum when it has one; and *keys only* needs
  a key that looks complete. If any check fails, all the defaults apply, also when SSH was off. The files are not changed, the
  reason is logged and written to `/run/ssh_settings_damaged`, and the web console shows a warning until the settings are saved again.
- The console reads back what it writes, and checks that a new password matches its hash before it replaces the old one. Nothing from
  the files reaches Dropbear's command line.
- `off` also applies in Recovery and Safe Mode. The ways back are the web console, a factory reset (it erases the file but keeps the
  password and the keys), and USB `adb` on the opened device. With SSH off, `scripts/status.sh`, `logs.sh` and `deploy.sh` cannot
  reach the device; updates from the web console work as usual.
- API: `GET /api/system/ssh`, and `POST` with `console_password` and any of `mode`, `password` and `authorized_keys` (the whole list). In the answer, `applied` says
  whether the server really does what `mode` says.

### 5.2 Thermal and CPU cores

The stock firmware solved the thermal problem of the sealed wall box by taking two of the four cores
offline (see `lean_system_and_boot.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)), sections 2.1 and
2.2). We kept that choice at first, then reversed it:

- **Superseded (2026-11-09) — all four cores now stay online**: `/oem/system_init.sh` no longer offlines cores 2 and 3. With two cores the Flutter touch UI could not hold its frame rate: during a slider drag its UI, raster and Mali driver threads queued behind the daemons and Wi-Fi kernel threads (40 fps on two cores vs 54 fps on four, CPU quota removed in both cases). The `interactive` governor is still selected, so idle behavior (408 MHz) is unchanged, and thermal protection is left to the kernel `soc-thermal` zone (`power_allocator`, passive trips at 70 °C and 85 °C, critical at 115 °C).
- **Warning — this departs from the OEM's thermal choice and is only bench-validated**: the SoC measured about 52 °C after repeated 4-core drag tests on an open bench. It has **not** been measured sealed in a wall box under sustained load (e.g. a future WebRTC/Wyoming audio workload). Check `/sys/class/thermal/thermal_zone0/temp` after installation; if it approaches the 70 °C passive trip in normal use, restore the two `echo 0 > /sys/devices/system/cpu/cpuN/online` lines in `system_init.sh`.

Beyond the kernel's trip points, active thermal control is done by `mixpad_thermald`; its reasoning is in
[`thermal_watchdog_and_governor.md`](thermal_watchdog_and_governor.md).

---

## 6. What we added

| Target Path on Device | Repo Source Path | Purpose |
| :--- | :--- | :--- |
| **`/etc/init.d/S01logging`** *(via `/overlay`)* | [`services/S01logging`](../../services/S01logging) | BusyBox `syslogd` + `klogd` init script sourcing `/tmp/syslogd.env` and `/tmp/hostname` written by `mixpad_configd`. Fixes stock unquoted `SYSLOGD_ARGS` bug and cleans up the early pre-overlay (`S01`) `syslogd` via `killall syslogd klogd` when `mixpad_configd` restarts logging at `S98` (after `S21mountall.sh` mounts `/overlay`). Installed by provisioning only, not by updates: see 7.1. |
| **`/etc/dbus-1/system.d/org.mixpad.conf`** *(via `/overlay`)* | [`services/dbus/org.mixpad.conf`](../../services/dbus/org.mixpad.conf) | Authorizes `org.mixpad.Config`, `org.mixpad.Dimmer`, `org.mixpad.DimmerCoordinator`, and `org.mixpad.Button` ownership, daemon-to-daemon calls/signals, and local consumer access. Install through the merged `/etc` path and reload D-Bus policy. |
| **`/etc/dhcpcd.conf`** *(via `/overlay`)* | Generated in Step 4.1 | Forces `clientid` (hardware MAC Option 61) instead of ephemeral `duid` to prevent DHCP lease hopping. |
| **`/etc/dhcpcd.duid`** *(via `/overlay`)* | Symlink $\rightarrow$ `/userdata/cfg/dhcpcd.duid` | Prevents `S41dhcpcd` from symlinking `/etc/dhcpcd.duid` to volatile `/tmp/dhcpcd.duid`. |
| **`/etc/init.d/S50dropbear`** *(via `/overlay`)* | [`services/S50dropbear`](../../services/S50dropbear) | Early-boot remote access (`S50`): mounts `/oem/shadow.custom`, `/root` tmpfs + `authorized_keys`, `/oem/dropbear` host keys, starts Dropbear SSH (`22`), and launches the **5s Tier-0 Keepalive Watchdog** for `dropbear` and USB `adbd` (no process started per tick but `sleep`; `proc_limits.sh protect` only after a respawn or once a minute). Updated by the `full` package through `/oem/init.d/S50dropbear`. |
| **`/etc/init.d/S98_lunch_init`** *(via `/overlay`)* | [`services/S98_lunch_init`](../../services/S98_lunch_init) | Replaces Orvibo's `S98_lunch_init` and `orb_start.sh`: sets the panic-reboot sysctls (the hardware watchdog is armed by `S50dropbear`'s loop instead), enables DRM LCD (`card0-DSI-1`), configures 30 MB `zram0` swap, runs `/oem/acodec-gain.sh`, sets VM writeback sysctls, validates `/oem/system_init.sh` (`-s`, `-x`, `/bin/sh -n`, `run_system_init`), and calls `/oem/system_init.sh start` (falling back to `/orb_data/recovery/` if missing or invalid). |
| **`/etc/power-key.sh`** *(via `/overlay`)* | [`services/power-key.sh`](../../services/power-key.sh) | Physical button handler: 7 rapid presses ($\le 2\text{s}$ gap) $\rightarrow$ triggers `/oem/wifi_failover.sh ap`; 30s continuous hold $\rightarrow$ background `sync` (3 s at most), then `reboot -f`. |
| **`/oem/shadow.custom`** | Generated on device | Sets persistent `root` password hash to `mixpad` (`$1$82736451$D4SKnuSj45URRHZiL9UYp.`). Change it in the web console (5.1.1). |
| **`/userdata/cfg/ssh_access`** | Written by the web console | How SSH may be used (5.1.1). |
| **`/oem/dropbear/*`** & **`/oem/ssh_keys/authorized_keys`** | Generated / copied from host | Persistent RSA/ECDSA SSH host keys and admin workstation ECDSA public key. |
| **`/oem/proc_limits.sh`** | [`services/proc_limits.sh`](../../services/proc_limits.sh) | Mounts `/dev/cgroup/cpu/userland` ($\le 50\%$ CPU cap, used only for helpers started via `proc_limits.sh run`; the Flutter UI `mixpad_gui` is explicitly kept out of it) and enforces the 5-tier `nice` & `oom_score_adj` hierarchy. |
| **`/oem/system_init.sh`** | [`services/system_init.sh`](../../services/system_init.sh) | Core system orchestrator: verifies `S50dropbear`, initializes `proc_limits.sh`, selects the `interactive` governor (all four cores stay online), exports `GPIO 104` (PL7211 reset), starts Tier 2 `mixpad_configd`, Tier 1 `mixpad_dimmerd`, Tier 1 `btn_listener.sh` and Tier 2 `wifi_failover.sh`, and calls `/oem/user_services.sh start`. |
| **`/oem/user_services.sh`** | [`services/user_services.sh`](../../services/user_services.sh) | Launches `mixpad_dimmer_coordinator` before `mixpad_buttond`, plus `mixpad_uid`, `mixpad_energyd`, `mixpad_webd`, and the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`). |
| **`/oem/btn_listener.sh`** | [`services/btn_listener.sh`](../../services/btn_listener.sh) | Non-exclusive `evtest` reader on `/dev/input/event3` (`KEY_F2`, `code 60`) invoking `/etc/power-key.sh`. |
| **`/oem/wifi_failover.sh`** | [`services/wifi_failover.sh`](../../services/wifi_failover.sh) | Continuous station monitor, SSID scan cache manager, and SoftAP (`<hostname>-Recovery` @ `10.201.126.1`) + Captive Portal + BLE Improv coordinator with 3-minute idle auto-revert. |
| **`/oem/mixpad_configd`** | [`src/go/mixpad/cmd/mixpad_configd/`](../../src/go/mixpad/cmd/mixpad_configd) | Central configuration manager (`org.mixpad.Config` on D-Bus): owns versioned JSON namespace files in `/userdata/cfg/`, with owner/schema metadata, `.bak` fallback, self-healing on `Load()`, and live hostname / `rsyslog` (`S01logging`) management. |
| **`/oem/mixpad_dimmerd`** | [`src/go/mixpad/cmd/mixpad_dimmerd/`](../../src/go/mixpad/cmd/mixpad_dimmerd) | Stateless Prolific PL7211 hardware dimmer daemon (`org.mixpad.Dimmer` on D-Bus) with zero-flicker adoption, brownout self-healing, smooth fading, and staggered 10s power/alarm telemetry. |
| **`/oem/mixpad_dimmer_coordinator`** | [`src/go/mixpad/cmd/mixpad_dimmer_coordinator/`](../../src/go/mixpad/cmd/mixpad_dimmer_coordinator) | Stateless shared control policy (`org.mixpad.DimmerCoordinator`): consumes button gestures, forwards commands, mirrors dimmer state, and exposes the consumer API. |
| **`/oem/mixpad_buttond`** | [`src/go/mixpad/cmd/mixpad_buttond/`](../../src/go/mixpad/cmd/mixpad_buttond) | Stateless userland gesture classifier (`org.mixpad.Button` on D-Bus): publishes click/hold gestures only; coordinator decides what they mean. |
| **`/oem/mixpad_dimmer`** | [`src/go/mixpad/cmd/mixpad_dimmer/`](../../src/go/mixpad/cmd/mixpad_dimmer) | Unified CLI tool controlling the dimmer via D-Bus or direct UART (`--direct`). |
| **`/userdata/cfg/*.json`** & **`*.json.bak`** | Managed by `mixpad_configd` | Versioned persistent settings (`dimmer.json`, `dimmer_coordinator.json`, `button.json`, `display.json`, `network.json`, `mqtt.json`, `syslog.json`); config access is serialized using stable `.lock` sidecars. |
| **`/oem/mixpad_drm_view`** | [`src/drivers/mixpad_drm_view/`](../../src/drivers/mixpad_drm_view) | DRM dumb-buffer raw frame renderer (`/dev/dri/card0`, 704B stride) used by `wifi_failover.sh` (recovery, connecting and connected images) and `pw_recovery.sh` (password recovery image) in `show` mode. The five still images are built into it from [`assets/screens/`](../../assets/screens) (`builtin:home_assistant`, the default, `builtin:recovery`, `builtin:connecting`, `builtin:connected` and `builtin:pw_recovery`), so there are no image files to install; it is a component of the update package. |
| **`/oem/mixpad_portal`** | [`src/daemons/mixpad_portal/`](../../src/daemons/mixpad_portal) | Port 80 HTTP Captive Portal daemon with RSSI-sorted 2.4 GHz SSID scan dropdown. |
| **`/oem/mixpad_ble_improv`** | [`src/daemons/mixpad_ble_improv/`](../../src/daemons/mixpad_ble_improv) | WebBluetooth / Home Assistant Improv Wi-Fi GATT daemon with competing BT process eviction. |
| **`/oem/mixpad_btn_daemon`** | [`src/daemons/mixpad_btn_daemon/`](../../src/daemons/mixpad_btn_daemon) | The 30-second hold failsafe: a real-time, memory-locked, OOM -1000 program that reads the button and reboots the device itself. Started by `system_init.sh`. See [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md) (button layers) and the process document ("The 30-second button hold"). |

---

## 7. Ordered sequence for an automated provisioning script

To ensure a fresh device can never lose remote access mid-provisioning even if power is interrupted, an automated provisioning script must execute in this exact 8-step order:

1. **Build Host Binaries**: Build native drivers with `make -C src`; cross-compile `mixpad_configd`, `mixpad_dimmerd`, `mixpad_buttond`, `mixpad_dimmer_coordinator`, and the CLI with `make -C src go`.
2. **Remount Writable Partitions (`rw`)**: Unmount any active `/etc/power-key.sh` or `/etc/hosts` bind mounts, then run `mount -o remount,rw /oem && mount -o remount,rw /overlay`.
3. **Stage Persistent Auth & Host Keys on `/oem` First**:
   - Create `/oem/shadow.custom` (root password `mixpad`).
   - Generate `/oem/dropbear/dropbear_{rsa,ecdsa}_host_key` if absent.
   - Install `/oem/ssh_keys/authorized_keys` (`chmod 600`).
4. **Apply Early-Boot, Logging, DHCP & D-Bus Overlays (`/etc/...` via `/overlay`)**:
   - Write `/etc/dhcpcd.conf` (`clientid`) and symlink `/etc/dhcpcd.duid -> /userdata/cfg/dhcpcd.duid`.
   - Copy `services/S01logging` to `/etc/init.d/S01logging` (`chmod 755`). *(Note: at boot, `S01` runs before `S21mountall.sh` mounts `/overlay`, so the stock SquashFS `/rom/etc/init.d/S01logging` starts a temporary `syslogd`; once `mixpad_configd` starts at `S98`, `/overlay` is mounted and `mixpad_configd` invokes `/etc/init.d/S01logging restart`, which cleans up the early `S01` `syslogd` and relaunches `syslogd` with `/tmp/hostname` and `/tmp/syslogd.env`.)*
   - Copy `services/S50dropbear` directly to `/etc/init.d/S50dropbear` (`chmod 755`) and run `/etc/init.d/S50dropbear restart` immediately so SSH (Port 22) and the 5s keepalive watchdog are active before touching anything else.
   - Copy `services/dbus/org.mixpad.conf` to `/etc/dbus-1/system.d/org.mixpad.conf` through the merged path and remove stock `/etc/dbus-1/system.d/com.orvibo.mixpadc.conf`, then reload with `dbus-send --system --type=method_call --dest=org.freedesktop.DBus / org.freedesktop.DBus.ReloadConfig`. Needed once: later `full` update packages ship the policy in `/oem/dbus/` and `system_init.sh` copies it at boot ([`software_updates.md`](software_updates.md)).
5. **Stop Stock Daemons & Purge Stock Orvibo Bloatware First (Disk Space Requirement)**:
   - Stock `/oem` ships at ~90% full (~11 MB free), while our full stack needs ~67 MB on `/oem` and ~43 MB on `/userdata`. After Step 4 has locked in `S50dropbear` remote access, stop the stock Orvibo daemons (leaving `dropbear`, `adbd`, `wpa_supplicant`, `dhcpcd`, `dbus-daemon` untouched) and execute the cleanup commands across `/oem`, `/userdata`, and `/orb_data` (Step 4.7).
6. **Bootstrap `/orb_data/recovery/` & Install One-Time `/oem` Scripts + Chime**:
   - Run `deploy/bootstrap.sh` to install `mixpad_updater`, `mixpad_recovery_web`, and `mixpad_recovery_lcd` into `/orb_data/recovery/`.
   - Copy the six one-time `/oem/*.sh` scripts not carried by update packages: `proc_limits.sh`, `btn_listener.sh`, `power-key.sh`, `thermal_supervisor.sh`, `apply_network.sh`, and `pw_recovery.sh` (`chmod 755`).
   - Copy `assets/sounds/provisioning_success.wav` to `/userdata/audio/provisioning_success.wav` if not already present.
7. **Apply the `full` Update Package**:
   - Run `/orb_data/recovery/mixpad_updater apply --package /tmp/mixpad-update.tar.gz --no-services --no-reboot` to atomically install all 41 package components and write `/userdata/update-manifest.json`.
8. **Apply `power-key.sh` & `S98_lunch_init` Overlays, Lock Partitions (`ro`), and Reboot**:
   - Copy `services/power-key.sh` to `/etc/power-key.sh` and `services/S98_lunch_init` to `/etc/init.d/S98_lunch_init` (`chmod 755`) **only after** `/oem/system_init.sh` and `/oem/user_services.sh` are already in place on `/oem`.
   - Run `sync && mount -o remount,ro /overlay && mount -o remount,ro /oem && reboot`.

### 7.1 `S01logging`: changed from stock, and carried only by provisioning

`services/S01logging` replaces the stock `/rom/etc/init.d/S01logging` (installed through the overlay, step 4 above). Stock is not good enough, and, unlike nearly everything else we install, **nothing but this procedure puts our version on a device.**

What differs from stock, and what goes wrong without it:

| Difference | Why it is needed |
| :--- | :--- |
| Reads `/tmp/syslogd.env` (the `SYSLOGD_ARGS` that `mixpad_configd` builds from the web console's rsyslog tab). | Without it the remote server, the maximum severity, the local size and the rotation can be saved but are never applied: stock only ever starts `syslogd` with its own fixed arguments. |
| `SYSLOGD_ARGS="-n -s 5120 -b 2 -l 7"`, quoted. | Stock has `SYSLOGD_ARGS=-n -s 5120 -b 2`, which the shell runs as a command called `-s` (`sh: -s: not found`) and leaves `SYSLOGD_ARGS` empty, so stock starts `syslogd` with **no arguments**: it daemonizes, and rotates at BusyBox's default 200 KB. |
| `killall syslogd klogd` in `stop`. | Because stock's `syslogd` daemonizes, the pidfile `start-stop-daemon` writes names the wrong process; stopping by pidfile leaves the old `syslogd` running and a restart gives two (and the temporary one started at `S01`, before the overlay is mounted, would never be cleaned up). |
| `sleep 0.2` between stop and start on `restart`. | A small delay so the new `syslogd` does not start while the old one is still releasing its socket. |
| `hostname "$(cat /tmp/hostname)"` on every run. | Redundant now: `mixpad_configd` sets the hostname itself (from the device name) before it restarts logging. Harmless; it may be dropped. |
| No `cat /etc/os-release` on `start`. | Cosmetic: stock prints the OS banner at boot. |

**The gap.** The script lives in the overlay (`/overlay/upper/etc/init.d`), and the update packages (`deploy/package.json`), `scripts/deploy.sh` and `deploy/dev-push.sh` write only to `/oem` and `/userdata`. So an update package or a dev deploy never replaces it, and a change to `services/S01logging` reaches a device only when this procedure is run again, or when the file is copied by hand through the overlay (`skills/mixpad-os/SKILL.md`, rule 5). A device with the stock script still boots and logs, but loses the web console's rsyslog settings and ends up with two `syslogd` processes after a restart; a device with an *older* copy of ours keeps working with whatever that copy did.

**What the initial deploy script must do** (it is where this file is meant to be installed): copy `services/S01logging` to `/etc/init.d/S01logging` through the merged path with `chmod 755` (step 4), and, since it is the one overlay file an update cannot repair, check afterwards that the installed file is identical to the repository's (`cmp`), that exactly one `syslogd` is running after `/etc/init.d/S01logging restart`, and that its arguments are the ones in `/tmp/syslogd.env`.

---

## 8. Verification & acceptance testing runbook

Execute this verification sequence on the provisioned unit:

```mermaid
flowchart TD
    A["Boot into Station Mode (my-wifi-iot)"] --> B["Verify SSH & Static IP (192.168.1.231) & hci0 DOWN"]
    B --> C["Press Button 7 Times Rapidly"]
    C --> D["Verify SoftAP (hostname-Recovery @ 10.201.126.1) & BLE (hostname)"]
    D --> E["Provision via Captive Portal (http://10.201.126.1/) or BLE Improv"]
    E --> F["Verify Chime Plays, Screen Reverts to HA Standby, & hci0 DOWN"]
    F --> G["Press & Hold Button for 30 Seconds"]
    G --> H["Device Reboots (reboot -f)"]
    H --> I["Verify Clean Recovery to 192.168.1.231 (Static Lease Preserved)"]
```

### Test 1: Remote Access & Thermal Check (Station Mode)
Connect via SSH:
```bash
ssh -i mixpad_d1_ecdsa root@192.168.1.231
```
Check cores, memory, and confirm Bluetooth is off in normal Station Mode:
```bash
cat /sys/devices/system/cpu/online   # Returns: 0-3
cat /sys/class/thermal/thermal_zone0/temp   # ~45000-52000 on the bench; first passive trip is 70000
free -m                              # Free RAM should be ~380 MB
hciconfig hci0                       # Shows: DOWN
```

### Test 2: Physical Button SoftAP & BLE Improv Failover (7 Rapid Presses)
1. Rapidly click the physical button **7 times**.
2. LCD switches to the **Wi-Fi Failover Active** screen (`3 MIN IDLE` badge).
3. **Option A — Wi-Fi Captive Portal**:
   - Connect to open SSID **`<hostname>-Recovery`** (acquires `10.201.126.50`–`150`).
   - Captive portal (`http://10.201.126.1/`) opens automatically and populates the dropdown with all nearby 2.4 GHz SSIDs (click **↻ Rescan** to refresh).
   - Select your SSID, enter the passphrase, and submit.
4. **Option B — Improv Wi-Fi via BLE**:
   - Open Chrome (`https://www.improv-wifi.com`) or the **Home Assistant Companion App**.
   - Select the device (its hostname by default), enter Wi-Fi credentials, and submit.
5. Verify the MixPad plays the confirmation chime, connects to your primary Wi-Fi (`192.168.1.231`), shuts `hci0` `DOWN`, and returns the LCD to the Home Assistant standby screen.

### Test 3: Hardware Reboot (30-Second Hold)
1. While connected or in failover, press and hold the physical button continuously for **30 seconds**.
2. Device reboots immediately (`reboot -f`).
3. Observe router/firewall DHCP leases: device re-acquires its assigned static IP reservation (`192.168.1.231`) without lease hopping.

### Test 4: Physical AC Dimmer Control (`/oem/mixpad_dimmer`)
Test the Prolific PL7211 mixed-signal AC dimmer MCU directly over `/dev/ttyS5` @ 115200 8N1 using the statically compiled native ARM64 driver:

```bash
# 1. Pulse hardware reset line (GPIO 104)
/oem/mixpad_dimmer reset

# 2. Push 2048-byte DSP microcode blob into PL7211 RAM (0x2800..0x2FFF)
/oem/mixpad_dimmer push-dsp

# 3. Verify DSP execution core and microcode version (Year: 0x24, Month: 0x03, Day: 0x05, Checkflag: 0x2A)
/oem/mixpad_dimmer verify-dsp

# 4. Run 7-step hardware initialization (magic handshake 0x3814=0x55, relay pulse, DSP mode 0x380D=0xD3)
/oem/mixpad_dimmer init

# 5. Inspect real-time hardware status and live AC line voltage
/oem/mixpad_dimmer status
# Expected output:
#   DSP Microcode Version: 2024-03-05 (Checkflag: 0x2A)
#   DSP Core Engine      : RUNNING (0x80 - Enabled)
#   Physical Power Relay : DE-ENERGIZED / OPEN (Light OFF - 0x16)
#   Active Conduction    : 0 / 1024 steps (0.0% conduction)
#   AC Line Voltage      : ~120 V RMS
#   Hardware Alarm       : OK (No power or thermal faults)

# 6. Test Binary On/Off Switch Mode
/oem/mixpad_dimmer mode switch
/oem/mixpad_dimmer on     # Relay CLOSED (0x56) & 1024/1024 steps (100% full sine wave) -> Bulb ON
/oem/mixpad_dimmer off    # Relay OPEN (0x16) & 0/1024 steps -> Bulb OFF

# 7. Test Continuous Phase-Cut Dimming Mode
/oem/mixpad_dimmer mode dimmer
/oem/mixpad_dimmer brightness 20    # Sets ~257/1024 conduction steps (smooth low dimming)
/oem/mixpad_dimmer brightness 80    # Sets ~586/1024 conduction steps
/oem/mixpad_dimmer brightness 100   # Sets 1024/1024 conduction steps (100% full sine wave)
/oem/mixpad_dimmer brightness 1     # Sets ~152/1024 conduction steps (safe low-end floor)
/oem/mixpad_dimmer off              # Relay OPEN (0x16) & 0/1024 steps -> Bulb OFF
```

### Test 5: Hardware Privacy Latch & RED LED Query
1. Press and hold the physical button for 5 seconds until the RED LED illuminates.
2. Query the hardware latch status from the console:
   ```bash
   cat /sys/kernel/debug/gpio | grep 118
   # Expected: gpio-118 (button@2           ) in  hi  (Mic power rail physically cut)
   ```
3. Depress and hold again for 5 seconds until the RED LED extinguishes:
   ```bash
   cat /sys/kernel/debug/gpio | grep 118
   # Expected: gpio-118 (button@2           ) in  lo  (Mic power restored)
   ```

---

## 9. Automated one-shot provisioning (`mixpad-provisioner`)

> The entire initial takeover + one-shot conversion (Steps 4.1–4.7, recovery suite bootstrap, and
> `full` update package installation) is automated by the companion standalone repository
> [**`mixpad-provisioner`**](https://github.com/bennydiamond/mixpad-provisioner) (`scripts/init.sh`, `scripts/build.sh`, `scripts/run.sh`), which includes
> `openmixpad-fw-d1` as a git submodule. Once a device is provisioned, `mixpad-provisioner` is no longer
> needed and ongoing updates use `scripts/deploy.sh` from `openmixpad-fw-d1` directly.

To provision a fresh MixPad D1 from your workstation in one pass:

```bash
# 1. Build all ARM64 binaries (glibc 2.29 target)
make -C src CC=aarch64-linux-gnu-gcc

# 2. Remount /overlay and /oem RW on target
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay && mount -o remount,rw /oem"

# 3. Copy overlaid init/button scripts, /oem supervisors, and C/Go daemons
scp -i mixpad_d1_ecdsa services/S01logging services/S50dropbear services/S98_lunch_init root@<DEVICE_IP>:/etc/init.d/
scp -i mixpad_d1_ecdsa services/power-key.sh root@<DEVICE_IP>:/etc/power-key.sh
scp -i mixpad_d1_ecdsa services/proc_limits.sh services/btn_listener.sh services/wifi_failover.sh services/system_init.sh services/user_services.sh build/arm64/mixpad_configd build/arm64/mixpad_dimmerd build/arm64/mixpad_dimmer_coordinator build/arm64/mixpad_buttond build/arm64/mixpad_dimmer root@<DEVICE_IP>:/oem/
scp -i mixpad_d1_ecdsa \
    src/daemons/mixpad_portal/mixpad_portal \
    src/daemons/mixpad_ble_improv/mixpad_ble_improv \
    src/daemons/mixpad_btn_daemon/mixpad_btn_daemon \
    src/drivers/mixpad_drm_view/mixpad_drm_view \
    root@<DEVICE_IP>:/oem/

# 4. Set permissions, sync, and lock /overlay & /oem RO
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S01logging /etc/init.d/S50dropbear /etc/init.d/S98_lunch_init /etc/power-key.sh /oem/*.sh /oem/mixpad_* && sync && mount -o remount,ro /overlay && mount -o remount,ro /oem"
```
