# Implementation Plan: Remote `light` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `light` entities. It reuses the generic `ha_action` / `ha.action_result` relay introduced by [`remote_media_player_control.md`](remote_media_player_control.md) and aligns its touch controls with the device's own local dimmer (`VerticalDimmerSlider` and `SwitchModeButton`).

---

## 1. `light` Capability Set

Home Assistant derives lighting capabilities primarily from `supported_color_modes` (rather than legacy bitmasks) plus `LightEntityFeature` (`supported_features`). `widget_sync.py` translates both into normalized `capabilities` strings on every synced `light.*` entity:

| HA Source (`supported_color_modes` / `LightEntityFeature`) | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| Any color mode present (or `onoff`) | `on_off` | Card tap/long-press toggle, Popup power button |
| Mode in `{brightness, color_temp, hs, xy, rgb, rgbw, rgbww}` | `brightness` | 3u inline `VerticalDimmerSlider`, Popup Brightness page |
| Mode `color_temp` present | `color_temp` | Popup Color Temp page (Kelvin `+/-` / warm-to-cool slider) |
| Any of `{hs, xy, rgb, rgbw, rgbww}` present | `color` | Popup Color page (curated 12-swatch grid + saturation/hue step) |
| `LightEntityFeature.EFFECT` | `effect` | Popup Effects page (bounded `effect_list` picker) |
| `LightEntityFeature.TRANSITION` | `transition` | Optional smooth transition hint (no extra UI widget) |

*(Legacy `white` mode is normalized to `color_temp` or a "White" swatch on the Color page when paired with RGB modes; `FLASH` is intentionally omitted to avoid accidental strobing from a wall panel.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Allowlist & default icons (`const.py`, `mdi.py`):**
   - Add `"light"` to both `SUPPORTED_EXPOSED_DOMAINS` (Step 1 read-only) and `SUPPORTED_CONTROLLABLE_DOMAINS` (Step 2 actionable) in `const.py`.
   - Add fallback icon mapping in `mdi.py` (`mdi:lightbulb` when `on`, `mdi:lightbulb-outline` when `off`).
2. **Capability & attribute serialization (`widget_sync.py`):**
   - Emit sorted `capabilities: list[str]` from `supported_color_modes` and `LightEntityFeature`.
   - Selectively forward bounded control metadata that `_clean_attributes` otherwise strips:
     - `brightness` (0–255 scalar, already kept).
     - `color_temp_kelvin`, `min_color_temp_kelvin`, `max_color_temp_kelvin` (scalars, normalized from mireds if an older integration only supplies `min_mireds`/`max_mireds`).
     - `rgb_color` as a 3-int `[r, g, b]` list when reported.
     - `effect` (scalar) and `effect_list` (capped at 32 string entries, each ≤ 40 chars) only when `effect` capability is present.
3. **Service allowlist (`__init__.py`):**
   - Allow `domain == "light"` with `service` in `{"turn_on", "turn_off", "toggle"}`.
   - Allowlist `data` keys: `brightness_pct` (`0..100`), `brightness` (`0..255`), `color_temp_kelvin` (clamped to entity min/max when known), `rgb_color` (3 ints `0..255`), `effect` (validated against `effect_list`), and `transition` (`0..10`).

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** Reuses the generic `ha_action` → `HAActionRequested` → `/api/ws` → `ha.action_result` pipeline without domain-specific changes.
- **Colour catalogue & config validation (`internal/colourcat/colourcat.go`, `internal/configd/`):**
  - Register `"light"` in `colourcat` (`States: on, off`, `Reading: brightness`, `NoTint: true`) so users can customize per-state or brightness-band accents in the Web Console.
  - Ensure `validateUIPage` accepts `light.*` under both `sensor` (read-only) and `ha_control` (interactive) slot types.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Routing & model (`lib/models/layout_config.dart`, `lib/widgets/tile_slot_view.dart`):**
   - Add `SlotConfig.isRemoteLight => entityId.startsWith('light.')` (distinct from `isDeviceLight`, which owns the device's own PL7211 dimmer).
   - Route `slot.isRemoteLight` to `RemoteLightCard` in `TileSlotPage._buildCard`.
2. **`RemoteLightCard` (`lib/widgets/light_widget.dart`):**
   - Respect [`flutter_ui_performance_guidelines.md`](../flutter_ui_performance_guidelines.md): use `cardBackdrop`, no `BoxShadow` blur, no `Opacity` widget, `RepaintBoundary` around sliders, and `GestureDetector(onTap: ...)` for swipe rejection.
   - **Color reflection:** When the light is `on` and reports `rgb_color` (or warm/cool `color_temp_kelvin`), tint the icon/active indicator with the live light color (falling back to slot accent or amber `#FF9500`).
   - **On/Off-only lights (`capabilities == {'on_off'}`):**
     - `1u` / `2u` / `3u`: Tap toggles (`light.toggle`) cleanly with `SwitchModeButton`-style active state; no popup needed.
   - **Dimmable / multi-capability lights:**
     - `1u` / `2u`: Shows icon, name, and brightness percentage (`75%` or `Off`). Short tap toggles power (`light.toggle`); long-press (or tapping a small control affordance on `2u`) opens `RemoteLightDetailsPopup`.
     - `3u`: Inline `VerticalDimmerSlider` + top power button mirroring the local dimmer page (`lib/main.dart`). Dragging previews locally via `ValueNotifier` (no root `setState`), throttles `light.turn_on(brightness_pct: ...)` to 200 ms + trailing final send on release, and suppresses incoming state echoes for 2 s after release. A small settings/color chip opens `RemoteLightDetailsPopup` when `color_temp`, `color`, or `effect` is supported.
3. **`RemoteLightDetailsPopup` (`lib/widgets/light_widget.dart`):**
   - Snapshot `capabilities` in `initState`; auto-close after 12 s of inactivity (restarted on touch/drag), swipe up or close button to dismiss.
   - Pages built dynamically from capabilities:
     - **Brightness page** (if `brightness`): Power toggle header + `VerticalDimmerSlider` (`1..100%`, dragging while `off` previews target and turns `on` at that level on release, matching local dimmer behavior).
     - **Color Temp page** (if `color_temp`): Current Kelvin readout + vertical warm-to-cool gradient bar (2-stop linear gradient, cached shader) or `+/-` buttons + 3 quick presets (Warm, Neutral, Daylight) clamped to `[min_color_temp_kelvin, max_color_temp_kelvin]`.
     - **Color page** (if `color`): 3×4 grid of high-contrast preset color swatches (plus White) using solid `BoxDecoration` circles—no expensive `SweepGradient` wheel—sending `rgb_color`.
     - **Effects page** (if `effect` and `effect_list` non-empty): Compact paginated list of effects (up to 5 per page, swipe or next/prev buttons, highlighting active `effect`).
4. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add strings for light popup labels (`light.brightness`, `light.color_temp`, `light.color`, `light.effects`, `light.warm`, `light.neutral`, `light.cool`).

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `supported_color_modes` + `LightEntityFeature` → `capabilities`, mired-to-Kelvin normalization, `effect_list` capping, `light` allowlist enforcement, and `turn_on`/`turn_off`/`toggle` parameter validation.
- **Go (`scripts/test.sh go`):** Unit tests confirming `colourcat.Lookup("light")` and `validateUIPage` accept `light.*` slots.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/light_widget_test.dart` covering on/off-only vs. dimmable vs. CCT vs. RGB+Effect capability matrices, 3u slider drag throttling + echo suppression, swipe rejection on toggle taps, and dynamic popup page counts.
