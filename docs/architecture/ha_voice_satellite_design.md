# Home Assistant Voice Satellite Design

> **Status:** Design / Planned (tracked in [`docs/TODO.md`](../TODO.md)).
> **Related docs:** [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), [`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md), [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md), [`ha_notifications_design.md`](ha_notifications_design.md).

---

## 1. Goals & Constraints

1. **Clean-room open-source wake word:** Never reuse Orvibo stock proprietary wake-word binaries or models (licensing/redistribution risk). Use an open-source lightweight wake-word engine (e.g., `microWakeWord` or `openWakeWord` TFLite/ONNX) suitable for ARM64 RK3326 CPU budgets.
2. **Home Assistant Assist / Wyoming integration:** Stream captured PCM audio to Home Assistant's Assist pipeline (via Wyoming protocol / `wyoming-satellite`) and play back TTS / response audio through the MixPad speaker.
3. **Future-ready mic & speaker arbitration:** Mic is always listening for the wake word when enabled, within a shared priority model that leaves room for future **Two-Way Camera Intercom** and **Whole-House Audio Intercom**.
4. **Optional voice-reactive LCD takeover:** Configurable foreground animated screens driven by live voice amplitude, built within [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md) (no blur, `Opacity` widget, or heavy shader layers — lightweight `CustomPainter` inside `RepaintBoundary`).

---

## 2. Audio Arbitration & Priority System (Mic & Speaker)

Both microphone and speaker access use an explicit priority arbiter so future intercom features slot in cleanly without re-architecting:

| Priority | Source | Mic | Speaker | Behaviour |
| :--- | :--- | :--- | :--- | :--- |
| **1 (Highest)** | Critical HA notifications / safety alerts | — | Preempts | Plays at notification volume (overrides night mode) |
| **2 (Placeholder)** | **Two-Way Camera Intercom / Whole-House Intercom** *(future)* | Exclusive | Exclusive | Preempts active Voice Satellite & local media |
| **3** | **Active Voice Satellite session** (listening / thinking / speaking) | Exclusive | Exclusive (at Voice Master Volume) | Pauses/ducks background media; restores after TTS finishes |
| **4** | Normal HA notification chimes / TTS / Local Media / Multi-room audio | — | Shared/ducked | Ducks/pauses when (1)–(3) are active |
| **5 (Lowest)** | Passive Wake-Word Listener | Always-on (when Voice Satellite enabled) | — | Yields mic immediately to (2) or (3) |

---

## 3. Voice-Reactive Foreground Screens

When the wake word triggers (and **Voice-reactive screen** is enabled), the Flutter UI can take over the foreground across session states (`listening` → `thinking` → `speaking` → `idle`), driven by a ~20–30 Hz normalized RMS amplitude stream (`0.0..1.0`) from the audio service:

1. **`Soundwave` (Waveform Bars):** Symmetric vertical equalizer bars centered on screen, smoothly scaling in height with live mic/TTS amplitude and tinted by state color.
2. **`Pulse Orb` (Concentric Ring):** Breathing circular orb/ring that expands/contracts with voice energy and pulses steadily during `thinking`.
3. **`Horizon Ribbon` (Sine Wave):** Animated multi-frequency sine-wave ribbon across the center/lower third with status text above.
4. **`Minimal Pill`:** Compact top/edge status pill showing state + mini level bar without covering the underlying dashboard widgets.

**Night Mode rule:** When **Follow night mode** is enabled and the LCD is dimmed/off for night mode, the voice-reactive screen takeover is suppressed (audio interaction still works, or only a dim minimal indicator is shown).

---

## 4. Controls & Configurable Parameters

### 4.1 Home Assistant & Web UI Toggle
- **Master Enable/Disable (`Voice Satellite`):** Exposed both in the **Web UI** and as a `switch` entity on the MixPad device page in **Home Assistant** (disabling stops the always-listening mic capture immediately).

### 4.2 Web UI Extended Settings
- **Voice-reactive screen:** Toggle (`on` / `off`)
- **Visualizer style:** Dropdown (`Soundwave`, `Pulse Orb`, `Horizon Ribbon`, `Minimal Pill`)
- **Follow night mode (LCD takeover):** Toggle (`on` / `off`)
- **Voice satellite master volume:** Slider (`0..100%`) applied to TTS/response playback while in Voice Satellite mode (independent of background music volume)
- **Wake word & sensitivity:** Model selector + sensitivity/threshold (`0.0..1.0`)
- **End-of-command silence timeout (VAD):** Duration (`0.5s..3.0s`) to keep listening after speech stops before finalizing the utterance, plus max listening timeout
- **Wake confirmation chime & mic gain:** Optional start/stop chime toggles and mic input gain / noise suppression tuning

---

## 5. Phased Rollout

Tracked in [`docs/TODO.md`](../TODO.md):
- **Phase 1 — Audio pipeline & HA Wyoming link:** Mic capture, open-source wake-word engine, Wyoming audio stream + TTS playback, mic/speaker priority arbiter (with intercom placeholder), and HA + Web UI enable/disable toggle.
- **Phase 2 — Web UI settings & QoL:** Wake word sensitivity, silence/VAD timeout, voice master speaker volume, follow-night-mode option, and wake chime toggle.
- **Phase 3 — Voice-reactive foreground screens:** Amplitude IPC feed + 4 selectable `CustomPainter` visualizers (`Soundwave`, `Pulse Orb`, `Horizon Ribbon`, `Minimal Pill`) and Web UI style dropdown.
