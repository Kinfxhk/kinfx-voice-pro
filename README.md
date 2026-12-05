# KinFx Voice Pro

**Native macOS Apple Silicon (`arm64`) Broadcast Vocal Processor & Standalone Studio Panel for OBS Studio (30–33+).**  
**專為 macOS Apple Silicon 與 OBS Studio 打造的原生廣播級 AI 人聲處理插件＋獨立控制面板（支援繁體中文 / English 即時切換）。**

---

## English Overview

`KinFx Voice Pro` is a zero-Qt-conflict native Cocoa (`NSPanel`) + C/ObjC++ `libobs` audio filter plugin built for creators, podcasters, and streamers on Apple Silicon Macs (including audio interfaces like **Audient iD14**).

### Key Features
- **Dual-Mode Interface (`Quick` / `Pro Rack`)**:
  - **Quick Mode**: 4 one-click scene presets, 3 essential sliders (Denoise, Target Loudness, Limiter Ceiling), and quick toggles (Single-mic Left-Only Ch1 fix & Broadcast Vocal Polish).
  - **Pro Rack**: Full 3-column hardware-style studio console with 6 DSP stages, **A/B instant compare**, and **3 persistent user memory slots**.
- **Bilingual Live Switching (`繁中 | EN`)**: Auto-detects macOS system language on first run and lets you toggle Chinese / English live in the panel.
- **Triple AI Denoise & De-Reverb Engine**:
  - `RNNoise`: Ultra-low-latency CPU speech denoising.
  - `Apple Neural Engine (AUSoundIsolation)`: macOS built-in hardware-accelerated voice isolation & room de-reverb (macOS 14+, `HighQualityVoice` on macOS 15+).
  - `Hybrid`: Apple Neural Engine cascaded into RNNoise for noisy rooms.
- **3-Band Broadcast Vocal EQ & Dynamic De-Esser**: `180 Hz` warmth, `350 Hz` boxiness/mud cut, `3.5 kHz` vocal presence, plus `5.5–8.5 kHz` sibilance control.
- **ITU-R BS.1770-4 Silence-Freeze Auto Gain (AGC)**: Smoothly boosts quiet speech and tames loud bursts without pumping background room noise during pauses.
- **3 ms Lookahead True-Peak Limiter**: Zero-overshoot brickwall ceiling (`-6.0` to `-0.1 dBTP`).
- **BGM Auto-Ducking Companion Filter**: One-click attach `KinFx BGM Auto-Ducking` to any desktop/music track so music smoothly ducks `-8 dB` while you speak.
- **30fps Broadcast Metering & 3s Rolling Waveform Scope**: Live Input/Output Peak, bidirectional Auto Gain meter, Limiter GR, AI VAD, LUFS readout, and raw-vs-processed waveform envelope.

### Requirements & Build
- macOS 14.0+ (Apple Silicon `arm64`, macOS 15+ recommended for Apple ANE High-Quality Voice mode)
- OBS Studio installed at `/Applications/OBS.app`
- Xcode Command Line Tools & Homebrew (`simde`)

```bash
git clone https://github.com/Kinfxhk/kinfx-voice-pro.git
cd kinfx-voice-pro
./scripts/setup_deps.sh
make test
make install
```

Restart OBS Studio (`⌘Q` and reopen), then open **Tools → KinFx Voice Pro — Studio Panel (控制面板)** or add **KinFx Voice Pro** to any audio source's Filters.

---

## 繁體中文說明

`KinFx Voice Pro` 係專為 macOS Apple Silicon（Mac Studio / MacBook Pro）與專業錄音介面（例如 **Audient iD14**）打造的原生 OBS Studio 廣播級人聲處理插件，採用純 C `libobs` 與原生 Cocoa/AppKit 獨立深色面板，完全避開 OBS 內建 Qt 版本衝突。

### 核心功能
- **新手「簡易模式」／高手「專業模式」雙介面**：
  - **簡易模式**：4 個錄音場景一鍵套用（YouTube 講解、深夜細聲錄片、激情直播防爆音、Podcast 暖厚人聲）＋ 核心 3 條滑桿 ＋ 一鍵修復 `Audient iD14` 單支咪只得左聲道問題。
  - **專業模式**：3 欄 6 模組 Studio Rack，支援 **A/B 即時盲聽對比** 及 **3 組自訂記憶檔位**。
- **即時繁體中文／English 雙語切換**：面板內置 `[繁中 | EN]` 按鈕，無須重開 OBS 即時切換並自動記憶。
- **三引擎 AI 降噪與去回音**：
  - `RNNoise`：超低延遲本地運算。
  - `Apple Neural Engine`：直接調用 macOS 內建 `AUSoundIsolation` 硬體神經網絡引擎，強力去除風扇聲與房間回音。
  - `雙引擎串聯`：Apple Neural + RNNoise 雙重淨化。
- **廣播人聲 3-Band EQ & 粵語動態去齒音（De-Esser）**：柔化高頻刺耳齒音並保留人聲厚度與穿透力。
- **ITU-R BS.1770 智能自動音量平衡（Silence-Freeze AGC）**：細聲講嘢自動拉高、大聲叫喊自動壓平，講停時鎖死增益唔會拉高底噪。
- **3ms 前瞻防爆音限制器（Lookahead Limiter）**＋ **BGM 音樂自動閃避（Auto-Ducking）**：一鍵套用落音樂軌，一講嘢背景音樂自動壓低 `-8 dB`。

### 安裝與編譯步驟
需要 macOS 14+（Apple Silicon）、已安裝 `/Applications/OBS.app` 及 Xcode Command Line Tools：

```bash
git clone https://github.com/Kinfxhk/kinfx-voice-pro.git
cd kinfx-voice-pro
./scripts/setup_deps.sh
make test
make install
```

安裝完成後，按 `⌘Q` 完全結束並重開 OBS Studio，即可於 **「工具 → KinFx Voice Pro — Studio Panel (控制面板)」** 開啟獨立面板，或於麥克風濾鏡加入 **KinFx Voice Pro**。

---

## License
GNU General Public License v2.0 or later (`GPL-2.0-or-later`).
