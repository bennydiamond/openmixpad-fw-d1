# Secure Communication & Endpoint Hardening

This document explains why the MixPad D1 requires encrypted and authenticated communication on the LAN, and specifies the security controls implemented across `mixpad_webd`, `mixpad_uid`, `mixpad_configd`, physical recovery scripts, and the Home Assistant (`openmixpad`) integration.

---

## 1. Why Secure Communication Is Required

Even though the MixPad D1 operates on a local network, two realities make unencrypted or unauthenticated endpoints unacceptable:

1. **Home Assistant Entity Exposure**:
   - The MixPad displays Home Assistant `sensor` and `binary_sensor` entities (such as door/window/garage states, occupancy/motion, alarm states, or power/energy telemetry) on its LCD and Web UI.
   - Without an **entity allowlist**, pairing a single wall switch would expose the entire Home Assistant instance's sensor catalog to an embedded device.
   - Without **transport encryption** and **endpoint authentication**, any rogue device on the LAN could sniff entity updates, spoof a MixPad to receive Home Assistant state, or hijack the device's WebSocket/REST API to toggle lights and alter configuration.
2. **Credential Protection**:
   - Web UI passwords and Home Assistant association tokens (`ha_token`) must never traverse the LAN in cleartext (which plain HTTP + HTTP Basic Auth would do).

---

## 2. Network Surface & Port Isolation

| Service | Address | Exposure | Purpose & Controls |
| :--- | :--- | :--- | :--- |
| `mixpad_webd` | `:443` | LAN (HTTPS/WSS) | Primary Web UI, REST API, SSE, and WebSocket RPC using a persistent self-signed ECDSA P-256 cert (`/userdata/cfg/tls.{crt,key}`). |
| `mixpad_webd` | `:80` | LAN (Station mode) | Temporary redirect (`307`, so that browsers do not cache it: Recovery Mode answers on this port, see `mixpad_recovery_web` below) to `https://<host>/`. Yielded to `mixpad_portal` in AP mode, where `mixpad_webd` runs on `:443` alone, with no password (the setup hotspot is open: [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md), 6.3 and 6.8). |
| `mixpad_webd` | `127.0.0.1:8080` | **Loopback only** | Local HTTP for `mixpad_updater` `/healthz`, `user_services.sh`, `mixpad_uid`, and `pw_recovery.sh`. Not reachable from the LAN. |
| `mixpad_uid` | `127.0.0.1:9090` | **Loopback only** | Local JSON-lines TCP fallback for `mixpad_flutter_gui` and `device.control` (alongside `/tmp/mixpad_ui.sock`). Not reachable from the LAN. |
| `mixpad_portal` | `:80` | AP mode only (`10.201.126.1`) | Captive portal for initial Wi-Fi provisioning / recovery hotspot. |
| `mixpad_recovery_web` | `:8080` / `:80` | Recovery mode only | Minimal C updater recovery server when `/orb_data/recovery/` is active after a failed OTA update. Plain HTTP on purpose: it is the last resort (no TLS library, no certificate from `/userdata`), it runs only while someone is at the device, and its factory reset asks for a confirmation. `:8080` is always bound; `:80` only when free. |

*(Dropbear SSH on `:22` is an administrative service separate from the application endpoints. There is no telnet.)*

---

## 3. Transport Encryption & Certificate Pinning (TOFU)

- **Device (`mixpad_webd`)**: On startup, `EnsureTLSCert` loads `/userdata/cfg/tls.crt` and `/userdata/cfg/tls.key` (`0600`), or generates a 10-year ECDSA P-256 self-signed certificate on first boot.
- **Home Assistant (`openmixpad`)**:
  - During initial setup (`config_flow.py`), `async_fetch_cert_sha256` performs a Trust-On-First-Use (TOFU) TLS handshake on `:443` and records the leaf certificate's SHA-256 digest in `entry.data["cert_sha256"]`. If TLS fails, the setup stops: it never falls back to HTTP, which would send the password in clear.
  - When no password was entered and the device has none (`password_set` in `GET /api/auth/status`), a second step offers to set one (`POST /api/auth/password`), and warns that without it anyone on the network can use the web console and the API. Left empty, the device stays open: that is the user's choice.
  - Every subsequent `https://` and `wss://` connection verifies the server certificate against `aiohttp.Fingerprint(bytes.fromhex(cert_sha256))`, preventing both passive LAN sniffing and active MITM certificate substitution.
  - Reconnecting a device from Home Assistant (**Reconfigure** on one that is not connected, or the sign-in repair) fetches the certificate again. If it is not the pinned one, the user must confirm before any credential is sent; the new one is then pinned.

---

## 4. Home Assistant Association Token & Entity Allowlist

- **Association Bearer Token (`ha_link.ha_token`)**:
  - When Home Assistant calls `ha.associate` over the pinned TLS connection, `mixpad_webd` generates a random 256-bit `ha_token`, persists it in `ha_link.json`, and returns it once in the RPC result.
  - Home Assistant stores `ha_token` in `entry.data` and sends `Authorization: Bearer <ha_token>` on `/api/ws`, `/api/ha/dissociate` and the firmware update calls (`/api/update/*`). Changing the web password therefore does not disconnect it.
  - Home Assistant keeps the web password in `entry.data` too. It uses it while it has no token, and tries it once when the device refuses the token (`401`); if the device no longer has an association, `ha.associate` then returns a new token. It does not repeat a refused password, because the device blocks an address after several failed logins: it asks the user to sign in again.
  - When the user reconnects the device, the saved token is dropped only if the device reports no association (empty `ha_instance_id` in `GET /api/info`). Otherwise it is kept, because the device returns it only once.
  - Unauthenticated `ha.*` WebSocket commands (`ha.hello`, `ha.entities`, `ha.entity_states`, `ha.stream`) and remote `POST /api/ha/dissociate` requests are rejected (`401`).
  - On dissociation (`haClear`), `mixpad_webd` wipes `ha_token`, clears the cached HA entity catalog, and strips all HA-entity widgets from `ui.main_page` and `ui.pages`.
- **Entity Allowlist (`exposed_entities`)**:
  - By default, **zero** Home Assistant entities are exposed (`[]`).
  - Users select specific entities (the domains listed in `web_api_and_ha_integration.md`, 4.1 step 4) when they add the device, or later via **Reconfigure** or **Configure** in Home Assistant; `WidgetEntitySync` pushes only allowlisted entities and subscribes only to allowlisted `wanted` widget IDs.
  - **Location never leaves Home Assistant**: the integration strips `latitude`, `longitude`, `altitude`, `vertical_accuracy`, `course` and `speed` from every entity it sends, so a `person` or `device_tracker` reaches the device as a zone name only.
- **Pictures the device fetches (`person`, `device_tracker`, `media_player`)**: the device makes outbound HTTP requests to an address a Home Assistant message gave it, so it is restricted: only the host the associated Home Assistant's connection comes from (a relative path is joined to it; an absolute URL must name that host, and anything else is refused), no redirect to another host, at most 4 MiB, JPEG or PNG only, an eight-second timeout. The pictures are written to `/tmp/mixpad_pictures/` (a RAM disk, never flash) and the UI only loads files from that directory. A media player's picture address carries an access token in its query string, so the device logs it without the query. HTTPS is verified normally: a Home Assistant behind a certificate the device does not trust gets no pictures (the card shows an icon).
  - Widgets referencing an entity removed from the allowlist stay instantiated and clearly indicate **Not in HA allowlist** / **Unlisted** on both the Web UI Editor and the LCD.
- **Entities that hold a secret (a `text` or `input_text` in `password` mode)**: whether to expose one is the administrator's decision, and the device does not protect the value. The reasoning:
  - Home Assistant's `password` mode is only a hint for its own input forms (they show dots while someone types). Home Assistant itself keeps and serves the value as plain text: the state is readable in the API and the history like any other. (This was read in the Home Assistant core source, which has no redaction for it in the state, history, logbook or API code; Home Assistant's own documentation page for the text integration says nothing about `mode`, passwords or any warning, so no such warning is claimed here. The frontend was not read.) The mode is therefore not a security boundary, and the integration, which cannot know what an administrator wants hidden, sends the real value like any other state.
  - On the LCD the Sensor widget shows such a value as `••••••` with `Hold to reveal`; a long press shows the real value for 10 seconds (a second more per 8 characters, up to 30, so a long one has time to scroll), counting down on the card, and then hides it again. This is a convenience, not security: anyone standing at the panel can long-press it.
  - **The web console shows it in clear text.** The Web UI Editor lists every exposed entity with its state in the entity drop-down, and the header badge of a widget shows it too, and the entity feed reaches every signed-in browser. The masking exists on the LCD only.
  - So: expose only what may be read on the panel and in the console by anyone who can use them (a guest Wi-Fi password to show visitors is a fair use). Do not expose a secret that must stay secret; keep it out of **Entities to expose**, where the default of exposing nothing protects it.

---

## 5. Web UI Password Authentication & Physical Recovery

- **Password Storage**: Stored as a salted **PBKDF2-HMAC-SHA256** hash (`100,000` iterations, `pbkdf2_sha256$...`) in `system.web_password_hash` (`/userdata/cfg/system.json`, `0600`). Neither the hash nor `ha_token` leaves the device: configuration, state, events and command replies expose only `web_password_set: true|false`. The generic configuration API refuses to write either, and a reset of the system settings keeps the password.
- **Sessions & Brute-Force Protection**:
  - Password-only login (`POST /api/auth/login`) issues an HMAC-SHA256-signed `mixpad_session` cookie (`HttpOnly; Secure; SameSite=Lax`, 7-day TTL). Setting, changing or removing the password, and the logout of a logged-in browser, end every session and close the live WebSocket and SSE connections, except those of the associated Home Assistant (it has its own token) and of the device itself. A login that checked no password (AP mode, physical recovery) gets no cookie.
  - Failed attempts on `/api/auth/login`, `/api/auth/password` (`current_password`), and HTTP Basic Auth trigger per-IP exponential cooldowns (`1s` $\rightarrow$ `30s` max), returning `429 Too Many Requests` with `Retry-After`.
- **Recovery Paths**:
  - **AP Mode**: Authentication is bypassed while Wi-Fi Failsafe AP (`/tmp/wifi_recovery_ap.pid`) is active so the user can configure or reset the password in **System & Time**.
  - **10-Press Physical Button Recovery**: Pressing the wall button **10 times** rapidly (`services/power-key.sh`, settled separately from the 7-press Wi-Fi AP trigger) runs `/oem/pw_recovery.sh start`, displays its built-in image (`mixpad_drm_view show builtin:pw_recovery`) on the LCD, and unlocks `mixpad_webd` via loopback `POST /api/auth/recovery` for **3 minutes**. Saving a new password (or letting the 3-minute timer expire) re-locks the Web UI and resumes the normal Flutter LCD UI.

---

## 6. Known Limitations & Provisioning Tradeoffs (Accepted for Now)

While normal Station-mode LAN traffic is encrypted and authenticated, both Wi-Fi provisioning paths currently transmit Wi-Fi credentials in cleartext over the air. Because provisioning only occurs briefly during initial setup or explicit physical recovery, **this tradeoff is accepted for now**.

- **SoftAP Captive Portal (`wifi_failover.sh` + `mixpad_portal`)**:
  - **Current Risk**: `hostapd` starts an **open** Wi-Fi AP (`<hostname>-Recovery`, no WPA2) and `mixpad_portal` serves plain HTTP on `:80`, allowing anyone within Wi-Fi range to sniff the `POST /api/connect` SSID and passphrase.
  - **Why `:443` Is Not Used**: Android/iOS captive-portal probes (`/generate_204`, `/hotspot-detect.html`, DHCP Option 114) rely on plain HTTP, and restricted OS captive-portal mini-browsers reject self-signed TLS certificates, breaking auto-popup.
  - **Suitable Future Fix**: Secure `hostapd` with **WPA2-PSK (AES-CCMP)** using a per-device or per-session passphrase and display the passphrase and a `WIFI:T:WPA;S:...;P:...;;` **QR code** on the MixPad LCD when AP mode starts. This encrypts all 802.11 traffic (including `:80` HTTP) while preserving seamless Android/iOS captive-portal auto-load.
- **Input checks**: the portal, Improv and the web console refuse a network name or password with control characters (a line break would add settings to `wpa_supplicant.conf`), and Improv refuses fields longer than Wi-Fi allows (`src/daemons/mixpad_wifi_credentials.h`; `ConnectWiFi` in Go).
- **BLE Improv Provisioning (`mixpad_ble_improv`)**:
  - **Current Risk**: The Improv RPC characteristic accepts unencrypted GATT writes without BLE pairing or application-layer encryption, so Wi-Fi credentials sent over BLE can be captured with a BLE sniffer.
  - **Protocol Limitation**: The Improv BLE specification does not include payload encryption, and standard Improv clients (Web Bluetooth / mobile SDKs) connect without authenticated pairing. There is seemingly **no way to prevent Wi-Fi credential sniffing over Improv BLE** while remaining compatible with the standard Improv ecosystem.


