# Home Assistant Voice Satellite Design

> **Status:** Implemented (2026-12-20; tracked in [`docs/TODO.md`](../TODO.md)).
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

When the wake word triggers (and **Voice-reactive screen** is enabled), the Flutter UI takes over the foreground across session states (`listening` → `thinking` → `speaking` → `idle`), driven by a ~25 Hz normalized RMS amplitude stream (`0.0..1.0`) from `mixpad_voiced` over D-Bus (`org.mixpad.Voice`) → `mixpad_uid` (merging partial `PropertiesChanged` deltas) → Flutter `ValueNotifier<double>` (avoiding root-page rebuilds) with a logarithmic perceptual boost curve (`log(1 + gated * 140) / log(141)`):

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
- **Wake word & sensitivity:** Bundled Apache-2.0 models (`okay_nabu`, `hey_jarvis`, `hey_mycroft` in `/oem/wakewords/`) + Web UI `.tflite` upload/delete (`/userdata/wakewords/`), model selector, and sensitivity/threshold (`0.0..1.0`)
- **Wyoming listening port & mDNS:** Configurable TCP port (default `10700`, range `1024..65535`, rejecting reserved/in-use ports `80`, `443`, `8080`, `6053`, etc.) advertised via `_wyoming._tcp` as `<hostname> Voice`. The port is open and advertised only while Voice Satellite is enabled; disabling it closes any connection and withdraws the advertisement
- **End-of-command silence timeout (VAD):** Duration (`0.5s..3.0s`) to keep listening after speech stops before finalizing the utterance, plus max listening timeout
- **Wake confirmation chime & media ducking:** Optional wake chime and listening-time background media volume ducking toggles

---

## 5. Phased Rollout

Tracked in [`docs/TODO.md`](../TODO.md):
- **Phase 1 — Audio pipeline & HA Wyoming link:**
  - `mixpad_wakeword` (C++ `tflite-micro` + `micro_frontend` running open-source Apache-2.0 `microWakeWord` `.tflite` models on 16 kHz S16_LE PCM from `mixpad_mic_stream`). It gets no audio during a voice session, so after a detection it feeds the model 2 s of silence at once: the model would otherwise still hold the phrase, and could report it again, when the audio comes back. Only a 0.3 s cooldown follows, so the wake word works again as soon as the device is idle.
  - `mixpad_voiced` (Go daemon): manages `mixpad_wakeword`, runs a **Wyoming Satellite TCP server** (configurable port, default `10700`, + mDNS `_wyoming._tcp`, keeping the active `assist_satellite` connection alive across `describe` polls and pausing `50 ms` between `run-pipeline` and `audio-start`), streams mic PCM to Home Assistant Assist until Home Assistant reports the end of speech (`voice-stopped`, `transcript`, `synthesize`, the reply's `audio-start`, or `error`) or the local silence timeout ends it, whichever comes first, so a reply playing into the microphone cannot keep the stream open (shown as `listening` over `speaking`), and plays TTS audio back through ALSA (`ALSASink` / `aplay`) paced in `40 ms` slices after a `120 ms` pre-buffer so `speaking` amplitude tracks real playback. When the reply has finished playing it sends `played`, so Home Assistant shows the satellite idle at once instead of when its own timer (about 2 s later) ends. That timer still runs, so a session started within those 2 s can briefly show as idle in Home Assistant (seen in 2026.10.4).
  - **Mic & speaker priority arbiter:** coordinates levels 1–5 (with `mixpad_uid` media pause/ducking and `ha.notify` critical preemption).
  - **Config & toggle:** `voice` namespace in `mixpad_configd`, dedicated Web UI **Satellite vocal** tab + header status pill, and `switch.<device>_voice_satellite` in `integrations/home_assistant`.
- **Phase 2 — Web UI settings & QoL:** Wake word model selector & sensitivity, silence/VAD timeout, voice master speaker volume, follow-night-mode option, and wake/done chime toggles.
- **Phase 3 — Voice-reactive foreground screens:** Amplitude IPC feed (~20–30 Hz RMS `0.0..1.0` + state `listening`/`thinking`/`speaking`/`idle`) and 4 selectable `CustomPainter` visualizers (`Soundwave`, `Pulse Orb`, `Horizon Ribbon`, `Minimal Pill`) inside `RepaintBoundary` + Web UI style dropdown.

---

## 6. PC Testing Harness & End-to-End Test Plan (All Phases)

Every phase can be developed and verified on a PC before deploying to hardware:

### 6.1 PC Test Harness Components
1. **Unit & Integration Suites (`./scripts/test.sh`):**
   - **Go (`mixpad/internal/voiced`, `configd`, `uid`, `webd`):** Wyoming protocol framing (`run-pipeline`, `audio-start`, `audio-chunk`, `audio-stop`, `synthesize`), arbiter priority preemption, config persistence, and Web UI API handlers.
   - **Python (`integrations/home_assistant/tests/`):** `switch.<device>_voice_satellite` state & toggle commands.
   - **Dart (`src/ui/mixpad_flutter_gui/test/`):** Phase 3 visualizer widget tests (`Soundwave`, `Pulse Orb`, `Horizon Ribbon`, `Minimal Pill`), state transitions, and night-mode suppression.
2. **Host-Built `mixpad_wakeword` + `mixpad_voiced`:**
   - Both `mixpad_wakeword` (C++) and `mixpad_voiced` (Go) support host (`linux/amd64`) test builds with pluggable audio I/O:
     - `--pcm-in <file.wav>` or `--sim-wake` (HTTP/control trigger) instead of `hw:0,1` ALSA capture.
     - `--tts-out <dir/>` to dump received TTS WAV/PCM instead of hardware speaker playback.
3. **Mock Wyoming Assist Peer + `ha-dev` (`./scripts/ha.sh`):**
   - A small Python/Go mock Wyoming client (`--mock-ha` via `./scripts/voice_test.sh`) connects to `mixpad_voiced:10700`, receives the streamed utterance WAV, and sends back a synthetic `synthesize` TTS WAV — allowing offline PC testing without cloud STT/TTS.
   - For full HA testing, `mixpad-ha-dev-1` (`http://localhost:8123`) connects its built-in **Wyoming Protocol** integration to `<host-ip>:10700` while `openmixpad` exposes `switch.<device>_voice_satellite`.
4. **Flutter UI Simulator (`./scripts/simulator.sh`):**
   - Renders the Phase 3 voice-reactive screens on PC driven by simulated or live `mixpad_voiced` amplitude/state IPC events.

### 6.2 Phase-by-Phase Test Plan

| Phase | Test | How to Run on PC | Expected Result |
| :--- | :--- | :--- | :--- |
| **1** | **Wake word detection** | Feed a `16 kHz` mono WAV containing `"okay nabu"` into host `mixpad_wakeword` | Outputs wake detection JSON/event within `< 500 ms` after wake phrase; silent/noise WAV produces 0 false triggers |
| **1** | **Wyoming stream + TTS round-trip** | Run host `mixpad_voiced` (`:10700`) with `--pcm-in sample_command.wav` and connect mock Wyoming peer (or `ha-dev` Wyoming integration) | `mixpad_voiced` sends `run-pipeline` + `audio-start` + `audio-chunk`s + `audio-stop`; receives `synthesize` TTS audio and writes valid WAV to `--tts-out` |
| **1** | **Priority arbiter (media duck/pause & critical notify)** | Start mock media playback in `mixpad_uid`, trigger voice session, then inject a `critical` `ha.notify` | Voice session pauses/ducks media and restores it after TTS; `critical` notification preempts TTS immediately |
| **1** | **HA + Web UI toggle** | Toggle **Voice Satellite** in Web UI and via `switch.<device>_voice_satellite` in `ha-dev` (`:8123`) | `voice.enabled` updates in `configd`, state syncs both ways, and disabling stops wake-word listener immediately |
| **2** | **Sensitivity & VAD silence timeout** | Feed low-volume wake WAV at threshold `0.3` vs `0.9`; feed command WAV with `1.0 s` vs `2.5 s` trailing silence | Higher threshold rejects quiet wake; `audio-stop` fires according to configured VAD silence timeout |
| **2** | **Voice master volume & wake chime** | Set `voice.volume = 40` and `voice.chime = true` via Web UI API | Wake chime plays before capture; TTS playback scales to 40% without altering music volume |
| **2** | **Follow night mode** | Enable `voice.follow_night_mode` and simulate night-mode dimmed LCD | Audio Assist session still completes, while foreground LCD takeover is suppressed |
| **3** | **Visualizer styles & amplitude feed** | Run `./scripts/simulator.sh` and drive `listening` → `thinking` → `speaking` → `idle` via mock amplitude (`0.0..1.0` at 25 Hz) | Each of `Soundwave`, `Pulse Orb`, `Horizon Ribbon`, and `Minimal Pill` animates smoothly with zero layout overflow on `170×320` |
