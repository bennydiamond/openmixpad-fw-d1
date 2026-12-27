# Security audit, 2026-12-27

Scope: firmware `openmixpad-fw-d1` at `6e285874`, integration `openmixpad-ha` at `4df584c`.
Threat model: a home network, with or without VLANs, shared with PCs and cloud devices that may be infected. An
attacker can connect to any port and spoof ARP; one in radio range can also interrupt Wi-Fi.
The owner is assumed to understand network security and to control who can touch the device, so anything that needs
physical interaction with it is rated Low.
Requirement: once a password is set, only the paired Home Assistant or someone with the password gets any data.

**Verdict: not met against an attacker on the same network.** The HTTPS API enforces the password, but some other ways
into the device go around it. The project publishes what it knows here, fixed or not, so that you can decide for yourself.

**The owner's position:** the device is meant for a home network whose devices you trust, and is fine as it is there. The
findings marked as accepted rest on that. If you cannot trust every device on the network:

- set a password on the web console, and change the default SSH root password, or turn SSH off (*System & Time*, *SSH Access*);
- update to firmware 2026.12.6 and `openmixpad-ha` 0.6.2 or later;
- leave voice off (SEC-2), and do not expose sensitive cameras (SEC-6);
- keep the device on a separate network that only Home Assistant can reach.

A trusted network does not cover what works from radio range: the setup hotspot (SEC-3) and Bluetooth setup, which open
when Wi-Fi is lost or when someone asks for them at the device.

The findings describe the audited commits; each one then says what changed since. The fixes were made the same day.

Evidence labels: **device** = seen on a real device; **test** = reproduced with a throwaway test on a copy of the
code; **code** = read in the source, not executed.

| ID | Risk | Finding | Evidence | Status |
| :--- | :--- | :--- | :--- | :--- |
| SEC-1 | High (was Critical) | Root shell on telnet without a password (removed in code); default SSH root password | code; ports open on device | Telnet fixed; SSH password accepted for now |
| SEC-2 | Critical when voice is on | Voice satellite has no authentication or encryption | test | Accepted by the owner for now; replacement to explore |
| SEC-3 | Low (was High) | Wi-Fi loss opens a hotspot with no Wi-Fi password and no console password | code, test | Accepted by the owner |
| SEC-4 | Medium | Recovery Mode serves secrets and installs packages without a password | code | Accepted by the owner for now; replacement to explore |
| SEC-5 | High | Pairing can be downgraded to HTTP and leaks the console password | test | Downgrade fixed in code; first-use trust accepted for now, replacement to explore |
| SEC-6 | High | Camera, picture and media traffic from Home Assistant is usually plain HTTP | code | Accepted by the owner for now; replacement to explore |
| SEC-7 | Medium | No password by default, and Home Assistant sends entities anyway | device | Fixed in code for new pairings |
| SEC-8 | Medium | Sessions survive setting or changing the password, and logout | test | Fixed in code |
| SEC-9 | Medium | `ha_token` and the password hash are sent in the state; password removable without the current one | device, test | Fixed in code |
| SEC-10 | Medium | `/api/info` is public | device | Fixed in code |
| SEC-11 | Medium | Update packages are not signed | code | Accepted by design |
| SEC-12 | Low | Password recovery unlocks the console for the whole LAN | code | Accepted by the owner |
| SEC-13 | Low | Smaller items | code | Fixed in code or accepted; other device requests still unlimited |
| SEC-14 | High during setup | Buffer overflow in Bluetooth setup | code | Fixed in code |
| SEC-15 | Medium | Password guesses sent together get around the limit | test | Fixed in code |

"Fixed in code" means tested in the repository and released: in firmware 2026.12.4 (SEC-15: 2026.12.5), and in
`openmixpad-ha` 0.6.0 (the notification buttons of SEC-13: 0.6.2). The firmware fixes were also checked on one test device.
A device that runs an older version still has these problems.

## Findings

### SEC-1: root shell without a password (High, was Critical)
At the audited commit, `services/S50dropbear` serves `/bin/sh` as root on port 23 with no login, and restarts it if it
dies. SSH on port 22 also accepts passwords, and the default root password is documented. Either gives any LAN host the TLS key, `ha_token`,
the Bluetooth proxy key, the Wi-Fi password, the microphone and every entity, and allows a permanent implant.
Port 23 was open on the password-protected device; the shell itself was not opened during the audit.

Telnet, resolved (port 23 confirmed closed after a restart on both test devices): `S50dropbear` no longer starts it and
closes one left by an earlier version. The `full` update package now carries the script, and `system_init.sh` installs it at the first boot after the update. On any other
device, port 23 stays open, and the risk Critical, until it has that update and has restarted.

SSH, open: High while the root password is the documented default, Low once the owner has changed it. Fix: run Dropbear
with `-s` (keys only) when `authorized_keys` is not empty, and remove the default password of `shadow.custom` from the
provisioning documents.

**Accepted for now by the owner (2026-12-27):** SSH keeps accepting a password by default. Change the default one: the web console now
does it (*System & Time*, *SSH Access*), warns while it is the default, and can limit SSH to keys or turn it off. Released in
firmware 2026.12.6. If these settings are damaged on the flash, SSH goes back to the default password, by the owner's decision.

### SEC-2: voice satellite (Critical when enabled)
`internal/voiced/server.go` listens on all interfaces at 10700 and accepts any client. In the test, a second client sent
`run-pipeline`: Home Assistant's connection was closed and the attacker received all the microphone audio of the next
utterance. Audio is only sent after a wake word (10 s at most). The traffic is plain TCP, so it can also be sniffed. An
attacker can also play audio on the speaker. The Wyoming protocol has no authentication.

**Accepted by the owner for now (2026-12-27):** a known limitation of the Wyoming protocol, which by its own documentation
has no authentication or encryption, by design, and is meant for a trusted network. The risk is unchanged: while voice is
on, any device on the LAN can take over the session, receive the utterance that follows a wake word, or play audio.
Turning voice off closes the port. The requirement at the top of this document is therefore not met while voice is on.

To explore (`docs/TODO.md`): replace Wyoming with voice over the ESPHome native API, which can be encrypted. Two smaller
measures were considered and not taken: accepting only the address of the paired Home Assistant, which stops
ordinary malware but not sniffing or ARP spoofing; and carrying voice over the pinned WebSocket.

### SEC-3: open setup hotspot (Low, was High; accepted)
`wifi_failover.sh` opens a hotspot without a Wi-Fi password after 180 s without Wi-Fi or without a ping reply from the
gateway. `isAPModeActive()` then turns console authentication off. Someone in radio range who jams Wi-Fi for three minutes, or
is there during a router outage, can read cached entities, install a package, or download a backup holding the home
Wi-Fi password, `ha_token` and TLS key. `/api/bluetooth/key` is refused on the hotspot, but the backup contains the same
key. After a full-screen hotspot, the bypass also stays on for a short time on the home LAN,
until the supervisor confirms the network.

**Accepted by the owner (2026-12-27):** a known limitation. Someone who opens the hotspot must expect that it is
unprotected while it is up. Note that the button is not the only trigger: the hotspot also opens by itself after 180 s
without Wi-Fi. A router outage does that, and an infected laptop on the LAN could in principle provoke it by blocking the
gateway's replies (not tested).

If this is ever revisited: keep the password required on the hotspot when one is set. This reverses the owner's decision of 2026-11-30; the
10-press recovery already covers a forgotten password. Use WPA2 with a passphrase shown on the LCD. When a network is
configured, consider opening the hotspot only from the button.

### SEC-4: Recovery Mode (Medium)
`mixpad_recovery_web` listens on all interfaces over HTTP with no authentication. It creates and serves backups with
secrets, and installs any package. It is not limited to someone at the device, as `secure_communication.md` says:
`user_services.sh` enters it after three failed health checks of `mixpad_webd`. A LAN attacker may be able to cause that
by exhausting its connections or CPU (login hashing is costly and, before SEC-15 was fixed, had no concurrency limit). That trigger was not tested.
Entering it with the button is physical, and Low; the rating is for the health-check path, and for a device that ends in
Recovery Mode by itself after a failure and waits there, open to the LAN.

Fix: require a code shown on the LCD for everything except the status page; never export secrets there; cap connections
in `mixpad_webd`.

**Accepted by the owner for now (2026-12-27):** the risk is unchanged. The code on the LCD is an exploratory item in
`docs/TODO.md`, as one service shared with SEC-5.

### SEC-5: pairing (High, during pairing only)
`async_fetch_cert_sha256` returns an empty fingerprint on any TLS error, and the integration then uses plain HTTP and
WebSocket for good. In the test, a fake device that answered TLS with garbage received the console password in clear.
Without the downgrade, the first certificate is still trusted blindly, and the password is sent to it.

Fix: fail when TLS fails (keep HTTP behind a test-only switch). Show the certificate fingerprint, or a code derived from
it, on the LCD and have the user confirm it in Home Assistant before the password is sent.

**Downgrade fixed in code** (`openmixpad-ha`): when TLS fails, pairing stops and nothing is sent. A device already paired
over plain HTTP stays so until it is removed and added again. The first certificate is still trusted blindly.

**Accepted by the owner for now (2026-12-27):** confirming it with a code on the LCD is an exploratory item in
`docs/TODO.md`. The code must be bound to the certificate, or a device in the middle can simply relay it.

### SEC-6: pictures, camera streams and media (High with cameras)
The device fetches these from Home Assistant's own address, which is `http://` unless Home Assistant serves TLS itself.
Snapshots, HLS video and the tokens in their addresses then cross the LAN in clear, and a captured address can be reused
while its token is valid. Serving HTTPS from Home Assistant does not solve it today: the device connects by IP address,
which certificates rarely name, and its default CA list is empty, so pictures would probably stop working (code; not tested). Behind a reverse
proxy, the device still goes to Home Assistant's own port over HTTP.

**Accepted by the owner for now (2026-12-27):** a known limitation; the risk is unchanged. The requirement at the top of
this document is therefore not met for pictures, camera video and media. Until it is solved, do not expose sensitive cameras.

To explore (`docs/TODO.md`): relay this traffic through the integration over a pinned connection, or have the integration
give the device Home Assistant's certificate to pin.

### SEC-7: no password by default (Medium)
On the test device without a password, state, configuration, logs and the Home Assistant entities were all readable
anonymously. The integration never checks `password_set` before sending the catalogue. Medium because an informed
owner sets a password; nothing reminds one who forgets.

Fix: have the integration refuse to push entities, or raise a repair issue, while no password is set; ask for one in
the first-run flow.

**Fixed in code for new pairings** (`openmixpad-ha`): when the device has no password, the setup in Home Assistant offers
to set one and warns that the API is otherwise open to the whole network. The user may still decline. A device that is
already paired, or whose password is removed later, gets no warning.

### SEC-8: sessions (Medium)
A cookie obtained before a password existed still worked after it was set, after it was changed and after logout, for up
to 7 days or until `mixpad_webd` restarts. Open WebSocket and SSE connections are not closed either. Malware that
connects early therefore keeps its access. A login during the 3-minute recovery window gives the same 7-day cookie.

Fix: put a session generation in the token, raise it on every password change and logout, close open connections then,
and issue no cookie when no password was checked.

**Fixed in code:** a password change, or the logout of a logged-in browser, ends every session and closes the WebSocket
and SSE connections, except the associated Home Assistant's. Password recovery and the hotspot give no cookie.

### SEC-9: secrets in the state (Medium)
`/api/config` removes `ha_token` and `web_password_hash`; `/api/state`, the WebSocket and SSE `state` and `config`
frames, and `config.set` replies do not. The presence of both fields was confirmed on the device. Any console session
can therefore take the permanent `ha_token`. `PUT /api/config/system` with an empty `web_password_hash` removes the
password without the current one.

Fix: remove secrets in one place, where the device layer hands configuration to clients, and refuse those two keys on
the generic configuration API. Replace `ha_token` on existing devices after the fix.

**Fixed in code:** the state, events and command replies pass through the filter of `/api/config`; both keys are refused on
the configuration API, and a reset of the system settings keeps the password. Pair Home Assistant again to replace a
token that may have been read.

### SEC-10: public `/api/info` (Medium)
It returns the Home Assistant instance id and name, Wi-Fi name, MAC, IP, device name and version to anyone.
Fix: return only `password_set` and the API version anonymously. The integration already sends the password when it reads this.
`/healthz` and `/api/locale` are also public, with little in them.

**Fixed in code:** `/api/info` needs the password when one is set.

### SEC-11: unsigned updates (Medium)
Packages are checked against a SHA-256 published beside them, which detects corruption and not tampering. A compromised
GitHub account or release would reach every device as root. The device also accepts `http://` update addresses.
Fix: sign the manifest in CI with a key kept out of the repository, verify it in `mixpad_updater` and the integration,
and require a physical confirmation for unsigned developer packages.

**Accepted by design (2026-12-27):** signing is not planned, so that anyone can build and install their own packages.

### SEC-12: password recovery (Low)
Ten button presses open the console to every LAN host for 3 minutes, backups included. Low because someone must press the
button; malware already on the LAN could still use the window when the owner does it.
Fix: show a one-time code on the LCD and accept only a password reset with it.

**Accepted by the owner (2026-12-27):** it needs physical interaction with the device.

### SEC-13: smaller items (Low)
- Remote syslog is plain UDP (off by default). **Accepted by the owner.**
- BLE Improv receives the Wi-Fi password without encryption, a limit of that standard. **Accepted by the owner.**
- The integration did not rate-limit `ha_action`: a hijacked device could repeat, as fast as it liked, the actions it is
  allowed to do on the entities chosen as controllable. **Fixed in code** (`openmixpad-ha`, `action_limiter.py`):
  0.2 s between actions on an entity, and a maximum per action in a rolling 30 s. The notification
  buttons, which can start automations, have the same limits. Open: the camera stream, catalogue and icon requests have
  no limit yet (`TODO.md` of `openmixpad-ha`).

**Fixed in code:**
- Wi-Fi result messages were inserted unescaped in `index.html`.
- `mixpad_portal`, BLE Improv and the web console wrote line breaks in the Wi-Fi name or password to
  `wpa_supplicant.conf`, so the sender could add settings to a file read as root. They are now refused.
- The stock `dnsmasq`, which ran as root and listened on port 53 of every interface, is stopped at boot; it was found on
  both devices after the audit and did not answer queries from the LAN.

### SEC-14: buffer overflow in Bluetooth setup (High while setup is active)
Found while fixing SEC-13. `mixpad_ble_improv`, which runs as root, copied the Wi-Fi name and password into 65-byte stack
buffers using the length sent by the client (up to 255). Improv asks for no pairing, so anyone in Bluetooth range could
write past them while setup is active: a crash, and possibly code execution (not attempted).

**Fixed in code:** the lengths are checked, with tests (`src/daemons/tests/wifi_credentials_test.c`).

### SEC-15: parallel password guesses (Medium)
`mixpad_webd` looked for a block, then checked the password, and only then counted the failure. In a test, 20 wrong
passwords sent together were all checked, at the login, the password change and basic auth, where one should be. A burst
could be repeated after each block (30 s at most), and kept every core busy. btproxy's settings page, which the device
does not open to the network, had a smaller version of the same gap.

**Fixed in code:** the block, the check and the count are one step, for one password at a time, with tests in both.

## Can a hijacked device attack Home Assistant?

It is well contained. The device never holds a Home Assistant credential: `ha_token` only opens the device's own API.
The integration itself enforces the lists of exposed and controllable entities, the services allowed per domain and
their parameters. A hijacked device can still:

- read every exposed entity, and view exposed cameras;
- operate every *controllable* entity with nobody touching the screen, including locks, alarms and scripts;
- forge `openmixpad_notification_action` events (at a limited rate), so automations should not trust them for sensitive actions.

While voice uses Wyoming (SEC-2) or the SSH password is the default one, do not make locks, alarms or garage doors controllable.

## What holds up

- With a password set, all 18 protected paths tried and the WebSocket upgrade returned 401 (device).
- After pairing over TLS, Home Assistant pins the certificate, which stops sniffing and impersonation unless the key is stolen.
- The Bluetooth proxy requires its encryption key and has no plaintext fallback (code; its port was closed on the
  protected device).
- Ports 8080 and 9090 are not reachable from the LAN in normal mode (device).
- The password is stored with PBKDF2, and failed logins are slowed per address.

## Suggested order

1. Limit the other requests of the device (SEC-13).
2. The automated controls below.

SEC-2, SEC-4, SEC-5 (first certificate) and SEC-6 are accepted for now; their replacements are exploratory.

Automated controls to add: a test that calls every registered route anonymously and compares with an explicit public
list; a test that no response or frame contains a secret key; a port check in `scripts/status.sh`; `govulncheck` and
secret scanning in CI.

## Not covered

Kernel, Wi-Fi/Bluetooth firmware and vendor libraries; dependency CVE scan (`govulncheck` is not installed); fuzzing of
the C parsers; load tests against a device; packet capture. No login was tried and nothing was changed on the devices.
