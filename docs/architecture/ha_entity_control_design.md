# Home Assistant Entity Control & Capability Architecture

This document defines the architecture for controlling external Home Assistant entities (`media_player`, `light`, `switch`, `cover`, `climate`, `fan`, `button`, `lock`, `scene`, `script`, `input_*`, etc.) from the MixPad D1 touch UI, starting with remote `media_player` entities in a unified structure shared with the device's own `local_media` player.

---

## 1. Command Dispatch: Integration Relay vs. Direct HA REST API

Today, the MixPad is read-only for Home Assistant entities except for camera stream requests (`ha_request_stream`). Every control action from the MixPad can take one of two paths:

### Option A: Relay through the `openmixpad` Integration (Recommended)

```text
Flutter UI ──(Unix/TCP)──▶ mixpad_uid ──(D-Bus signal)──▶ mixpad_webd ──(WSS /api/ws)──▶ openmixpad (HA) ──▶ hass.services.async_call()
```

- **How it works:** Mirrors the existing `CameraStreamRequested` → `ha_request_stream` path:
  1. The UI sends a control command to `mixpad_uid` (e.g., `{"cmd":"ha_action","entity_id":"media_player.tv","service":"media_next_track","data":{}}`).
  2. `mixpad_uid` emits a D-Bus signal on `org.mixpad.UI` (`HAActionRequested`).
  3. `mixpad_webd` pushes `{"type":"ha_action","data":{...}}` over the active `/api/ws` WebSocket to `openmixpad`.
  4. `openmixpad` verifies `entity_id` is in the user's configured allowlist (`exposed_entities`) and dispatches `hass.services.async_call(domain, service, target={"entity_id": entity_id}, service_data=data)`.
- **What it requires:** No new credentials, no new network endpoints, and no TLS certificate changes. It reuses the existing cert-pinned, `ha_token`-authenticated `WSS /api/ws` connection.
- **Implications:**
  - **Least-privilege security:** The MixPad never possesses a Home Assistant Long-Lived Access Token. Even if flash on a wall switch is compromised, it can only invoke services on entities the administrator explicitly allowlisted in Home Assistant.
  - **Upgrade isolation:** If Home Assistant changes how an entity domain or service is controlled, the relay absorbs the change inside the `openmixpad` integration itself—avoiding having to build and ship a firmware update package to the MixPad D1 (which would likely still require an integration update anyway).
  - **Network resilience:** Works regardless of whether Home Assistant is behind a reverse proxy, Docker bridge NAT, or self-signed HTTPS, because Home Assistant initiates the outbound connection to the MixPad.
  - **Low latency:** Single persistent LAN WebSocket frame (~5–20 ms) directly into Home Assistant's asyncio event loop.
  - **Disconnect behavior:** If Home Assistant's WebSocket is offline, `mixpad_webd` fails fast (`ha not connected`) without blocking.

### Option B: Direct HA REST API Calls from `mixpad_webd`

```text
Flutter UI ──▶ mixpad_uid ──▶ mixpad_webd ──(HTTPS POST /api/services/<domain>/<service>)──▶ Home Assistant Core
```

- **What it would require:**
  1. **Authentication Token:** A Home Assistant **Long-Lived Access Token (LLAT)** (or OAuth2 token) stored on the MixPad (e.g. `/userdata/cfg/ha_link.json`). Home Assistant integrations cannot silently mint arbitrary LLATs without user auth interaction, so the user would have to manually create and paste a token (or approve an OAuth flow).
  2. **Reachable Endpoint URL:** A full base URL (`http(s)://<host>:<port><base_path>`). Currently `ha.hello` provides `ha_port` + `ha_ssl` and `mixpad_webd` infers the peer IP, which breaks behind reverse proxies, split-DNS hostnames, or Docker NAT.
  3. **TLS Trust:** If Home Assistant uses HTTPS with a private/self-signed certificate, the MixPad must pin or trust Home Assistant's CA/certificate for outbound requests.
- **Implications:**
  - **Broad credential blast radius:** An HA Long-Lived Access Token grants full API access to the entire Home Assistant instance (all entities, locks, alarms, scripts, and configuration), bypassing the allowlist threat model in [`secure_communication.md`](secure_communication.md).
  - **Duplicated validation & connection overhead:** `mixpad_webd` would have to manage outbound HTTP/TLS connection pooling, token expiry/revocation, and service validation separately from `openmixpad`.

### Decision

Use **Option A (Integration Relay over `/api/ws`)** for all actionable HA entity control. To give the UI immediate feedback on failures (e.g., offline player or rejected service), include a `req_id` and return an optional `ha.action_result` (`{"cmd":"ha.action_result","req_id":"...","ok":true|false,"error":"..."}`) over `/api/ws`.

---

## 2. Capabilities Without Bitfields

Home Assistant represents entity capabilities as integer `IntFlag` bitmasks (`supported_features` on `State.attributes`, such as `MediaPlayerEntityFeature`, `LightEntityFeature`, `CoverEntityFeature`, `ClimateEntityFeature`, `FanEntityFeature`).

**We should not propagate integer bitfields into Go or Dart.** Bitmasks are opaque, tie Go and Dart code to Home Assistant's Python enum bit positions, and duplicate magic numbers across three languages.

Instead, translate `supported_features` **at the Home Assistant boundary** in [`widget_sync.py`](../../integrations/home_assistant/custom_components/openmixpad/widget_sync.py):

- `widget_sync.py` already runs in Home Assistant's Python environment with direct access to Home Assistant's entity feature enums (`MediaPlayerEntityFeature`, `LightEntityFeature`, etc.).
- Before sending an entity update in `ha_entities` / `ha_entity_states`, `widget_sync.py` resolves `supported_features` into a normalized list of named capability strings under `capabilities` (e.g. `["play", "pause", "volume_step"]`, or `["brightness", "color_temp", "rgb"]`).
- Both **Go** and **Dart** only ever inspect named capabilities (`caps.contains(...)`), never bitmasks.
- Local device entities (such as `local_media`) declare their static capability set using the exact same model, so local and remote widgets share one unified UI structure.

---

## 3. Generalizing to All Actionable HA Entities

All interactive entity domains (`media_player`, `light`, `switch`, `cover`, `climate`, `fan`, `button`, `lock`, `scene`, `script`, `input_*`) share one generic command pipeline:

1. **`widget_sync.py`** emits normalized `capabilities` strings per entity domain.
2. **Flutter UI** sends `ha_action` (`entity_id`, `domain`, `service`, `data`, `req_id`) via `UiIpcService` → `mixpad_uid` → `mixpad_webd` → `openmixpad`.
3. **`openmixpad`** enforces `entity_id in exposed_entities` and a per-domain safe service allowlist before calling `hass.services.async_call`, returning `ha.action_result` (`req_id`, `ok`, `error`) without storing Home Assistant credentials on the wall switch.

---

## 4. Per-Entity Implementation Plans

Entity-specific capability mappings, UI layouts, edge cases, and verification plans live under [`implementation_plans/`](implementation_plans/):

| Entity Domain | Implementation Plan | Status |
| :--- | :--- | :--- |
| `media_player` | [`remote_media_player_control.md`](implementation_plans/remote_media_player_control.md) | Planned |
