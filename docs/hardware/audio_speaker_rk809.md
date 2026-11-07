# MixPad D1 Hardware Deep Dive: Speaker & Audio Output Subsystem

## 1. Hardware Architecture & Signal Path

The MixPad D1 integrates an internal speaker driven directly by the Rockchip **RK809 / RK817 PMIC** audio subsystem. Unlike larger devices requiring a standalone external I2S power amplifier IC (such as a Maxim or TI Class-D amplifier), the RK809 PMIC contains an on-die stereo digital-to-analog converter (DAC) coupled with a built-in differential Class-D speaker power amplifier.

| Specification | Hardware Implementation |
| :--- | :--- |
| **Audio Subsystem** | **Rockchip RK809 / RK817 Audio Codec** (embedded in RK809 PMIC) |
| **Control Bus** | I2C-0 (`0xff180000`) @ slave address `0x20` |
| **Audio Data Interface** | **I2S1 2-Channel** (`ff070000.i2s-rk817-hifi`, 48 kHz stereo) |
| **Speaker Driver** | Integrated differential Class-D PA (`SPKOUTP` / `SPKOUTN`) |
| **Speaker Count** | 1 (`speaker_num=1` in hardware profile) |
| **Hardware Device** | **`hw:0,0`** (`rockchip,rk809-codec`) |
| **Primary Sample Rate** | **48000 Hz** (native I2S hardware rate) |
| **Bit Depth** | Signed 16-bit Little Endian (`S16_LE`) |

```mermaid
flowchart LR
    subgraph SoC ["Rockchip RK3326 SoC"]
        I2S1["I2S1 Controller (ff070000.i2s)<br/>48 kHz Stereo S16_LE"]
        I2C0["I2C0 Controller (ff180000.i2c)"]
    end

    subgraph PMIC ["Rockchip RK809 PMIC (0x20 on I2C0)"]
        DAC["Stereo Hi-Fi Audio DAC"]
        PA["Integrated Class-D<br/>Differential Speaker Amp"]
        I2S1 --> DAC
        I2C0 -->|Register Config| DAC
        DAC --> PA
    end

    subgraph Output ["Acoustic Output"]
        SPK["Internal Dynamic Speaker Enclosure"]
        PA -->|SPKOUTP / SPKOUTN| SPK
    end
```

---

## 2. ALSA Architecture & Routing Configuration

The Linux audio stack exposes the speaker through standard ALSA kernel drivers and an optimized `/etc/asound.conf` pipeline.

### 2.1 Hardware vs Virtual PCM Devices
* **`hw:0,0`**: Direct hardware I2S endpoint to the RK809 DAC. Requires exact hardware parameters (48000 Hz, stereo, 16-bit).
* **`default`**: Virtual ALSA plugin route defined in `/etc/asound.conf`:
  $$\text{Application} \longrightarrow \text{plug\_ply (format/rate converter)} \longrightarrow \text{softvol\_system} \longrightarrow \text{dmixer} \longrightarrow \text{hw:0,0}$$
  * Automatically resamples any source audio (e.g. 16kHz, 22kHz, 44.1kHz) to 48kHz.
  * Allows multiple processes to share playback simultaneously via `dmix`.

### 2.2 ALSA Mixer Controls (`amixer`)

The RK809 codec driver surfaces the following critical mixer switches:

| Mixer Control | Type | Values / Range | Purpose |
| :--- | :--- | :--- | :--- |
| **`'Playback Path'`** | Enum | `OFF`, `RCV`, **`SPK`**, `HP`, **`SPK_HP`**, `RING_SPK` | Physical output routing. Must be set to `SPK` or `SPK_HP` to unmute the speaker amplifier. |
| **`'System'`** | Integer | `0` – `99` (0 to 100%, -40dB to -0.4dB) | System sound / notification volume. |
| **`'Media'`** | Integer | `0` – `99` (0 to 100%, -40dB to -0.4dB) | Multimedia playback volume. |
| **`'Voice'`** | Integer | `0` – `99` (0 to 100%, -40dB to -0.4dB) | Voice prompt / TTS volume. |

---

## 3. Playback Verification & CLI Commands

### 3.1 Unmute and Route to Speaker
```bash
# Enable speaker playback path
amixer sset 'Playback Path' 'SPK_HP'

# Set system volume to 80%
amixer sset 'System' 80%
```

### 3.2 Play Sound Files
```bash
# Play standard WAV file via default ALSA pipeline
aplay -D default /tmp/mixpad_chime.wav

# Play directly to hardware
aplay -D hw:0,0 /tmp/test_chime.wav

# Play MP3 directly using ffplay (headless audio mode)
ffplay -nodisp -autoexit /oem/config/tts/alarm_cuckoo.mp3
```

### 3.3 Generating Custom Chimes On-Device
Generate a clean 3-tone arpeggio (C5 $\rightarrow$ E5 $\rightarrow$ G5) using the built-in `ffmpeg`:
```bash
ffmpeg -y \
  -f lavfi -i "sine=frequency=523.25:duration=0.25" \
  -f lavfi -i "sine=frequency=659.25:duration=0.25" \
  -f lavfi -i "sine=frequency=783.99:duration=0.50" \
  -filter_complex "[0:a][1:a][2:a]concat=n=3:v=0:a=1[out]" \
  -map "[out]" -ar 48000 -ac 2 /tmp/mixpad_chime.wav
```

