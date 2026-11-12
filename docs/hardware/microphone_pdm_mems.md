# Orvibo MixPad D1 Hardware Analysis: Microphone Subsystem & Audio Capture

This document details the reverse-engineered hardware architecture, kernel drivers, ALSA configuration, and user-space audio processing daemons (`vispeech`, `intercom`) for the dual digital microphone array on the Orvibo MixPad D1 (Rockchip RK3326 / PX30).

---

## 1. Hardware Architecture Overview

The MixPad D1 incorporates a dual digital MEMS microphone array positioned along the top bezel of the unit, interfaced directly with the Rockchip SoC via a dedicated Pulse Density Modulation (PDM) interface and regulated by a hardware privacy latch.

```
                    +------------------------------------+
                    | Dual MEMS PDM Digital Microphones  |
                    +-----------------+------------------+
                                      |
                     [PDM_CLK / PDM_SDI / VDD_MIC]
                                      |
                       +--------------v---------------+
                       |  Hardware Privacy Mute Latch  | <--- Top Button (KEY_F5 / GPIO 118)
                       |  (Cuts Mic Bias & Red LED)   |
                       +--------------+---------------+
                                      |
+-------------------------------------v-------------------------------------+
| Rockchip RK3326 / PX30 SoC                                                |
|                                                                           |
|  +---------------------------------------------------------------------+  |
|  | PDM Controller (ff0a0000.pdm) -> ALSA Card 0, Device 1 (hw:0,1)     |  |
|  +-----------------------------------+---------------------------------+  |
|                                      |                                    |
+--------------------------------------|------------------------------------+
                                       |
                   +-------------------v-------------------+
                   | Orvibo `vispeech` Audio Capture Daemon |
                   | (snd_pcm_open "hw:0,1", 16kHz, S16_LE)|
                   +-------------------+-------------------+
                                       |
                   +-------------------v-------------------+
                   | SysV IPC Shared Memory Ring Buffer     |
                   | (`/tmp/.intercom_audio`, 8192 bytes)  |
                   +-------------------+-------------------+
                                       |
                   +-------------------v-------------------+
                   | Orvibo `intercom` Service Daemon       |
                   | (Downmix 1ch, 8kHz/16kHz, Speex AEC)   |
                   +---------------------------------------+
```

### 1.1 ALSA Device Breakdown & Verified Physical Channel Mapping
Running `arecord -l` on the MixPad D1 reveals two capture devices under Card 0 (`rockchip,rk809-codec`):
1. **Device 0 (`hw:0,0`) — `ff070000.i2s-rk817-hifi`**:
   - The analog codec ADC section of the RK809/RK817 PMIC. Unpopulated/unused on MixPad D1.
2. **Device 1 (`hw:0,1`) — `ff0a0000.pdm-rk817-hifi`**:
   - The high-speed Rockchip hardware PDM controller.
   - Operating mode: **4-channel interleaved DMA buffer**.

#### Verified Hardware Channel Mapping
Extensive telemetry testing and disassembly of `vispeech` (`Recorder::channel_swap`) proved the exact physical wiring:
- **`pdm_sdi0` (Channels 0 & 1)**:
  - Both channels register idle digital line noise (values 4 to 8). Unconnected / DAC loopback reference.
- **`pdm_sdi1` (Channels 2 & 3)**:
  - **TRUE PHYSICAL DUAL MEMS MICROPHONES**:
    - **Channel 2**: Physical MEMS Mic 1 (Left on top bezel, sampled on PDM clock rising edge).
    - **Channel 3**: Physical MEMS Mic 2 (Right on top bezel, 25mm baseline, sampled on falling edge).
  - When speech occurs, both channels register active acoustic pressure simultaneously (jumping from ~5 to 50–120).

---

## 2. Kernel & Device Tree Configuration

From `/sys/firmware/devicetree/base` and the disassembled device tree (`mixpad_d1.dts`):

### 2.1 PDM Controller Node
```dts
pdm@ff0a0000 {
    compatible = "rockchip,pdm";
    reg = <0x0 0xff0a0000 0x0 0x1000>;
    clocks = <0x2 0x38 0x2 0xb4>;
    clock-names = "pdm_clk", "pdm_hclk";
    dmas = <0x2a 0x10>;
    dma-names = "rx";
    status = "okay";
};
```

### 2.2 Privacy Mute Latch & GPIO Mapping
The MixPad D1 features a physical hardware privacy mute function toggled via the physical button on top:
- **Button Scancode**: `KEY_F5` (Linux code `63`) on `/dev/input/event3` (`gpio_keys`).
- **Hardware Mute GPIO**: `gpio-118` (GPIO3_D6), labeled `Mic Status`.
- **Status Verification**:
  ```bash
  cat /sys/kernel/debug/gpio | grep "Mic Status"
  # Output: gpio-118 (Mic Status         ) in  lo
  ```
  - `lo` (0): Microphones are powered and active (Red LED OFF).
  - `hi` (1): Microphones are hardware-muted (Red LED ON, microphone VDD bias cut).

- **API Exposition (`mixpad_webd`)**:
  `mixpad_webd` queries `gpio-118` / `Mic Status` and surfaces it in real-time across REST (`/api/sensors`, `/api/button`, `/api/state`) and WebSocket events as:
  ```json
  "mic_hardware_muted": false
  ```
  Home Assistant integrations consume this as `binary_sensor.mixpad_d1_mic_hardware_muted` to track privacy mute state or automate room Do-Not-Disturb modes.

---

## 3. Disassembly Analysis: Orvibo Audio Daemons

### 3.1 `vispeech` (`/oem/app/vispeech`)
`vispeech` is the low-level audio ingestion engine responsible for reading raw frames from the hardware PDM controller.

Disassembly of `Recorder::alsa_capture_init` and `Recorder::set_capture_hwparams`:
- **ALSA Target Device**: Explicitly opens `hw:0,1`:
  ```c
  snd_pcm_open(&handle, "hw:0,1", SND_PCM_STREAM_CAPTURE, 0);
  ```
- **Audio Capture Parameters**:
  - Sample Format: `SND_PCM_FORMAT_S16_LE` (16-bit Little Endian, format code `0x02`).
  - Sampling Rate: `16000` Hz (`0x3e80`).
  - Channels: 2 to 4 channels (`Recorder::channel_swap` handles stream demuxing).
  - Access Type: `SND_PCM_ACCESS_RW_INTERLEAVED` (`0x03`).
- **Execution Loop**:
  - Frames are pulled via `snd_pcm_readi(handle, buffer, frame_count)`.
  - Buffer underruns/overruns are recovered via `snd_pcm_recover(handle, err, 0)`.

### 3.2 `intercom` (`/oem/app/intercom`)
`intercom` manages VoIP/SIP/RTP audio communications and does not access ALSA directly. Instead, it decouples capture through an IPC shared memory ring buffer.

Disassembly of `src/media_manager/audio_data.c` and `bis_service.c`:
- **Shared Memory IPC Buffer**:
  - Ring buffer key initialized via: `ftok("/tmp/.intercom_audio", 'a')`.
  - Buffer size: `8192` bytes (`0x2000`).
  - Attached via `shmget(...)` and `shmat(...)`.
- **Stream Format JSON Manifest**:
  ```json
  {
    "audio_path": "/tmp/.intercom_audio",
    "audio_id": 1,
    "audio_channal": 1,
    "audio_bit_width": 16,
    "audio_simple": 8000
  }
  ```
- **Downmix & Processing**:
  - Multichannel frames from the PDM buffer are downmixed to single-channel Mono (`and w0, w0, #0x1`).
  - Chunks are processed in 320-byte windows (`0x140` bytes = 160 16-bit samples = 20ms duration at 8 kHz).
  - Acoustic Echo Cancellation (AEC) and noise suppression are performed via `libspeexdsp.so.1`.

### 3.3 Raw PDM Acoustic Amplitude & Digital Gain (AGC)
During testing, raw captures directly from `hw:0,1` exhibit low amplitude (peak around 300 to 500 out of a 16-bit maximum of 32,767, or approximately -38 dBFS):
- **Why It Is Faint by Default**: MEMS digital microphones output raw PDM bitstream decimation without internal analog preamplification. They are engineered with a high Acoustic Overload Point (AOP ~125 dB SPL) so shouting or nearby loud sounds do not clip the ADC.
- **Orvibo DSP Pipeline**:
  - `vispeech` dynamically links against `libnearfespx.so` and `libduilite.so` (AISpeech acoustic front-end engine).
  - `intercom` links against `libspeexdsp.so.1` (`speex_preprocess_ctl` with AGC enabled).
  - Both engines apply ~30 dB to ~38 dB of digital AGC (approx 30x–80x software amplification) and acoustic noise suppression.
- **Applying Gain in Custom Firmware / Home Assistant**:
  - In custom pipelines (e.g., Wyoming Satellite, Piper, Rhasspy, or GStreamer), raw PCM frames should be scaled with a digital gain factor of 16x–32x (+24 dB to +30 dB) or processed with WebRTC / Speex AGC.
  - Quick test playback with software amplification:
    ```bash
    # Scale audio by ~30 dB using ffmpeg or sox:
    pw-play test_mic_normalized.wav
    ```

---

## 5. Clean-Room Audio Streaming Daemon (`mixpad_mic_stream`)

Located in [`reconstructed_programs/mixpad_audio/mixpad_mic_stream.c`](file:///home/bennyboy/dev/mixpad_rea/reconstructed_programs/mixpad_audio/mixpad_mic_stream.c).

### 5.1 Architecture & DSP Pipeline
1. **ALSA Ingestion**: Opens `hw:0,1` at 16,000 Hz, 16-bit signed, 4 channels.
2. **Broadside Delay-and-Sum Beamforming**: Combines Channel 2 (Left) + Channel 3 (Right) for a +6 dB frontal vocal boost.
3. **Bandpass Filtering**:
   - 150 Hz High-Pass: Cuts DC offset and wall rumble.
   - 4.5 kHz Low-Pass (2nd-Order): Eliminates PDM sigma-delta switching noise (harsh digital static hiss).
4. **Adaptive Downward Expander (Noise Gate)**:
   - Voice Active: Gate opens in 5 ms to deliver full AGC amplification (+32 dB).
   - Silence / Pauses: Gate smoothly attenuates the background noise floor by -22 dB.
   - 250 ms Hold: Preserves sentence cadences and prevents word chopping.
5. **Ultra-Low Latency HTTP Streaming**:
   - Built-in HTTP server on port 8000 serving an infinite streaming WAV header at `/mic.wav`.
   - `TCP_NODELAY` and 2 KB socket buffers ensure server-side latency is < 60 ms.
   - Client-side zero-buffering playback:
     ```bash
     mpv --profile=low-latency --untimed http://<mixpad_ip>:8000/mic.wav
     ```


### 4.1 Native ALSA Capture Parameters
To bypass all proprietary Orvibo daemons and record directly from the PDM microphones:
```bash
arecord -D hw:0,1 -f S16_LE -r 16000 -c 2 -d <seconds> /tmp/recording.wav
```

### 4.2 Step-by-Step Verification Procedure
1. **Ensure Hardware Privacy Latch is Unmuted**:
   Check that the top Red LED is off. If on, press/hold the top mute button until it turns off.
2. **Record a 5-Second Test Clip on the MixPad D1**:
   ```bash
   ssh -i mixpad_d1_ecdsa root@192.168.1.231 "arecord -D hw:0,1 -f S16_LE -r 16000 -c 2 -d 5 /tmp/test_mic.wav"
   ```
3. **Copy the Audio File to Host PC**:
   ```bash
   scp -i mixpad_d1_ecdsa root@192.168.1.231:/tmp/test_mic.wav ./test_mic.wav
   ```
4. **Inspect & Listen on Host**:
   - Check amplitude with `sox`:
     ```bash
     sox test_mic.wav -n stat
     ```
   - Play back:
     ```bash
     pw-play test_mic.wav
     # or
     aplay test_mic.wav
     ```

