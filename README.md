<div align="center">

# KinFx Voice Pro

**Native macOS Apple Silicon (`arm64`) Broadcast Vocal Processor & Standalone Studio Panel for OBS Studio**  
**專為 macOS Apple Silicon 與 OBS Studio 打造的原生廣播級 AI 人聲處理插件＋獨立控制面板（繁體中文 / English）**

[![Build & Test (macOS Apple Silicon)](https://github.com/Kinfxhk/kinfx-voice-pro/actions/workflows/build.yml/badge.svg)](https://github.com/Kinfxhk/kinfx-voice-pro/actions/workflows/build.yml)
![Platform](https://img.shields.io/badge/macOS-14.0%2B%20Apple%20Silicon-0A84FF)
![OBS](https://img.shields.io/badge/OBS%20Studio-30%20--%2033%2B-302E31)
![License](https://img.shields.io/badge/License-GPL--2.0--or--later-green)

[English](#-english-documentation) · [繁體中文說明](#-繁體中文說明) · [Parameter Guide](#-complete-settings--parameter-reference) · [Presets](#-built-in-scene-presets) · [Build & Install](#-installation--build)

</div>

---

## 📸 Live Studio Screenshots / 實機面板截圖

### Pro Rack Mode (English & 繁體中文)

| English (`Pro Rack`) | 繁體中文（`專業模式`） |
| :---: | :---: |
| ![KinFx Voice Pro Rack English](docs/screenshots/pro-rack-en.png) | ![KinFx Voice Pro 專業模式 繁體中文](docs/screenshots/pro-rack-zh.png) |

### Quick Mode — Beginner-Friendly 3-Step Workflow (`簡易模式`)

| English (`Quick Mode`) | 繁體中文（`簡易模式`） |
| :---: | :---: |
| ![KinFx Voice Pro Quick Mode English](docs/screenshots/quick-mode-en.png) | ![KinFx Voice Pro 簡易模式 繁體中文](docs/screenshots/quick-mode-zh.png) |

---

## 🌐 English Documentation

**KinFx Voice Pro** is a zero-Qt-conflict native Cocoa (`NSPanel`) + C/ObjC++ `libobs` audio filter plugin engineered for creators, podcasters, and live streamers on Apple Silicon Macs (including USB audio interfaces such as the **Audient iD14**).

### Why KinFx Voice Pro?
- **Zero Qt ABI Crashes**: OBS 33.x ships its own Qt 6.11 runtime. KinFx Voice Pro stays 100% pure C `libobs` + native macOS AppKit, loading in **~0.24 ms** with zero external Homebrew runtime dependencies.
- **Two Modes, One Engine**:
  - **Quick Mode**: 4 one-click scene presets, 3 essential sliders (AI Denoise, Target Loudness, Limiter Ceiling), and 2 quick toggles (Fix single-mic left-only input + Broadcast Vocal Polish).
  - **Pro Rack**: All 6 DSP stages exposed side-by-side in a 3-column studio console, with **A/B instant blind comparison**, **3 persistent user memory slots**, and **1-click BGM Auto-Ducking**.
- **Bilingual Live Toggle (`繁中 | EN`)**: Auto-detects macOS system language on first run and switches all UI labels, presets, meters, and scope legends live without restarting OBS.
- **Apple Silicon Native Acceleration**:
  - **Apple Neural Engine (`AUSoundIsolation`)**: Direct `AudioToolbox` hardware-accelerated voice isolation & room de-reverb (`HighQualityVoice` on macOS 15+, automatic fallback on macOS 14).
  - **SIMD / Accelerate**: Lock-free 30fps telemetry, ITU-R BS.1770-4 K-Weighting loudness measurement, and 3 ms lookahead true-peak limiting.

---

## 🇭🇰 繁體中文說明

**KinFx Voice Pro** 係專為 macOS Apple Silicon（Mac Studio / MacBook Pro）與專業錄音介面（例如 **Audient iD14**）打造的原生 OBS Studio 廣播級人聲處理插件。

### 核心亮點
- **完全避開 Qt 衝突**：純 C `libobs` + 原生 Cocoa 深色浮動視窗，載入僅約 **0.24 ms**，唔會因 OBS 更新 Qt 版本而閃退。
- **新手「簡易模式」＋ 高手「專業模式」雙分層**：
  - **簡易模式**：4 大場景一鍵套用，只留最核心 3 條滑桿，加埋一鍵修復 **Audient iD14 單支咪只得左聲道** 問題。
  - **專業模式**：三欄 6 模組完整曝光，支援 **A/B 即時盲聽對比**、**3 組自訂記憶檔位**、同埋 **一鍵連結 BGM 自動閃避**。
- **繁體中文／English 即時切換**：頂部工具列直接切換語言並自動儲存偏好。
- **發揮 Mac Studio 內建效能**：支援 macOS 原生 **Apple Neural Engine（`AUSoundIsolation`）** 強效去回音與人聲分離，可單獨使用或同低延遲 **RNNoise** 雙引擎串聯。

---

## 🎛 Complete Settings & Parameter Reference

### Top Toolbar & Live Metering (`頂部控制列與實時錶頭`)

| Control | Function / 功能說明 |
| :--- | :--- |
| **Target / 處理目標** | Select which OBS mic/audio source instance to edit / 選擇要控制嘅麥克風實例 |
| **+ Attach to Source / 加到音訊來源** | One-click attach `KinFx Voice Pro` filter to any OBS audio source / 一鍵將濾鏡加到現有音訊來源 |
| **Quick \| Pro Rack / 簡易 \| 專業模式** | Switch between beginner 3-step view and 6-module studio console / 切換簡易或專業工作站 |
| **A \| B** | Instant blind A/B comparison between two parameter snapshots of the selected filter (resets when you switch filters) / 即時切換同一濾鏡嘅兩組設定作對比（轉濾鏡後重設） |
| **Pin / 置頂** | Keep floating panel above OBS and other windows / 保持視窗置頂 |
| **Bypass** | Hardware-style clean bypass for instant raw vs processed comparison / 一鍵旁路比較原聲 |
| **User Slot 1–3 + Save/Load** | Persist custom parameter presets to `~/Library/Application Support/KinFxVoicePro/user_presets.json` |
| **繁中 \| EN** | Live bilingual UI switcher (saved in `ui_prefs.json`) / 即時切換繁中或英文介面 |
| **30fps Meter Strip + 3s Scope** | Displays `IN PEAK`, `OUT PEAK`, bidirectional `AUTO GAIN`, `LIMITER GR`, `AI VOICE VAD · DE-ESS`, `LUFS · Engine · SampleRate`, and a 3-second raw (gray) vs processed (teal) waveform envelope with target/ceiling dashed guides |

---

### DSP Signal Chain (`6 階段訊號處理流程`)

```
Audio In ─▶ [1. Routing & HPF] ─▶ [2. AI Denoise & Gate] ─▶ [3. 3-Band EQ & De-Esser] ─▶ [4. BS.1770 AGC] ─▶ [5. 3ms Limiter] ─▶ Audio Out
                                          │                                                       │
                                          └─(Voice Activity)──▶ [Companion Filter: KinFx BGM Auto-Ducking on Music Track]
```

#### 1. Input Routing & High-Pass Filter (`輸入路由與高通濾波`)
- **Route / 聲道**:
  - `Stereo (Original)`: Keep original L/R channels.
  - `Ch1 -> Dual Mono (iD14)`: Mirrors Channel 1 to both L and R — fixes single XLR mic plugged into Audient iD14 Input 1 playing only on the left ear.
  - `Ch2 -> Dual Mono`: Mirrors Channel 2 to both L and R.
  - `L+R Mono Sum`: Sums L+R equally into dual mono.
- **Input Pre-Gain Trim** (`-12.0` to `+18.0 dB`): Adjusts gain before AI denoising & dynamics.
- **High-Pass Filter (HPF)** (`Off` / `0–150 Hz`): Removes desk bumps, AC rumble, and sub-bass plosives (recommended: `80 Hz`).

#### 2. Broadcast Vocal EQ — 3-Band (`廣播人聲 3 段 EQ`)
- **Low Warmth (`180 Hz`)** (`-6.0` to `+9.0 dB`): Adds chest warmth and vocal body.
- **Boxiness / Mud Cut (`350 Hz`)** (`-9.0` to `+6.0 dB`): Cuts nasal/boxy room resonance (`-2.0 dB` default cleans up small untreated rooms).
- **Vocal Presence (`3.5 kHz`)** (`-6.0` to `+9.0 dB`): Boosts speech intelligibility and crispness without harshness.

#### 3. AI Denoise & Smooth Noise Gate (`AI 降噪與語音降噪門`)
- **AI Engine / 降噪引擎**:
  - `RNNoise (Low-Latency CPU)`: Ultra-fast neural noise suppressor for fans, keyboards, and hiss.
  - `Apple Neural Engine (De-Reverb)`: Uses macOS `AUSoundIsolation` on the Apple Neural Engine — dramatically reduces room echo/reverb and background chatter.
  - `Hybrid Dual-Engine`: Cascades Apple Neural Engine into RNNoise for maximum cleanup in challenging environments.
- **Denoise Mix (Wet/Dry)** (`0%–100%`): Blends clean dry voice back in (`75%–90%` preserves natural timbre).
- **Smooth Noise Gate** (`-70` to `-25 dBFS`): Soft-knee downward expansion during silence (`-54 dBFS` default).

#### 4. Dynamic De-Esser & BGM Auto-Ducking (`動態去齒音與背景音樂閃避`)
- **Dynamic De-Esser** (`0%–100%`): Targets `5.5–8.5 kHz` sibilance spikes (`s` / `sh` / `ch` / Cantonese `c/s/z`) only when sibilant energy exceeds vocal body, keeping voice airy without lisping.
- **+ Attach BGM Ducking to Track**: One-click adds the companion `KinFx BGM Auto-Ducking` filter to any Desktop Audio / Music track in OBS. Whenever you speak, BGM smoothly ducks by `-8 dB` (customizable `-1` to `-20 dB`, attack/release adjustable in OBS filter properties). A mic that is muted or at zero volume in OBS does not trigger ducking.

#### 5. BS.1770 Silence-Freeze Auto Gain (`BS.1770 智能自動音量平衡`)
- Measures true **ITU-R BS.1770-4** K-weighted loudness (`LUFS`).
- **Target Loudness** (`-24.0` to `-10.0 LUFS`): Automatically boosts quiet speaking and pulls down loud passages toward your target (`-16.0 LUFS` for YouTube, `-14.5 LUFS` for streaming/late-night).
- **Max Auto Boost** (`0` to `+24 dB`) & **Max Auto Cut** (`0` to `-18 dB`): Caps maximum gain swing.
- **Silence Freeze Gate** (`-65` to `-30 dBFS`): Freezes AGC gain when you pause speaking so room noise never pumps up between sentences.
- **Speed**: `Smooth (Slow)` / `Broadcast (Standard)` / `Responsive (Fast)`.

#### 6. Lookahead True-Peak Limiter (`前瞻峰值防爆限制器`)
- **3 ms Lookahead Buffer**: Prevents transient overshoots before they happen — guaranteed zero clipping even during sudden shouts or laughter.
- **Ceiling** (`-6.0` to `-0.1 dBTP`, default `-1.0 dBTP`) & **Release Time** (`20–300 ms`).

---

## 🎯 Built-in Scene Presets

| Preset / 場景預設 | AI Engine | Denoise | Target LUFS | Boost / Cut | Ceiling | Best For / 適用場景 |
| :--- | :--- | :---: | :---: | :---: | :---: | :--- |
| **YouTube Vocal (Audient iD14)** | ANE (RNNoise fallback) | 85% | `-16.0 LUFS` | `+14 / -12 dB` | `-1.0 dBTP` | YouTube commentary, tutorials, studio desk mics |
| **Quiet Late-Night (+20dB Dual AI)** | Hybrid (ANE + RNN) | 90% | `-14.5 LUFS` | `+20 / -12 dB` | `-1.0 dBTP` | Whispering/low voice late at night without background hiss |
| **Live Stream Anti-Peak** | RNNoise | 80% | `-15.0 LUFS` | `+10 / -16 dB` | `-1.5 dBTP` | Gaming & reactive live streams with fast loudness control |
| **Studio Podcast Warm Vocal** | ANE (RNNoise fallback) | 78% | `-16.0 LUFS` | `+14 / -12 dB` | `-1.0 dBTP` | Treated rooms, warm chesty presence (`+3.5 dB` @ 180 Hz) |
| **Clean Bypass** | Off | 0% | Off | `0 dB` | Off | Unprocessed raw passthrough; your current tuning is kept underneath |

Scene presets keep your current **Route** and **Input Pre-Gain Trim** settings. / 套用場景預設時會保留現有嘅聲道路由同輸入增益。

---

## 🚀 Installation & Build

### Option A: Download Prebuilt Artifact (CI)
Download the latest `KinFxVoicePro-macOS-arm64.zip` artifact from [**GitHub Actions**](https://github.com/Kinfxhk/kinfx-voice-pro/actions), unzip `KinFxVoicePro.plugin` into:
```bash
~/Library/Application Support/obs-studio/plugins/KinFxVoicePro.plugin
```
If macOS Gatekeeper flags a downloaded unsigned bundle, remove quarantine once:
```bash
xattr -dr com.apple.quarantine ~/Library/Application\ Support/obs-studio/plugins/KinFxVoicePro.plugin
```

### Option B: Build from Source (Recommended)
**Requirements:** macOS 14.0+ (Apple Silicon `arm64`), OBS Studio installed at `/Applications/OBS.app`, Xcode Command Line Tools, and Homebrew (`simde`).

```bash
git clone https://github.com/Kinfxhk/kinfx-voice-pro.git
cd kinfx-voice-pro
./scripts/setup_deps.sh   # Fetches sparse OBS 33.0.3 headers & RNNoise + checks simde
make test                 # Runs DSP, Silence-Freeze AGC, Apple ANE & Ducking unit tests
make install              # Builds & ad-hoc signs KinFxVoicePro.plugin into OBS plugins folder
```

Quit OBS completely (`⌘Q`) and reopen it, then open:
- **Tools → KinFx Voice Pro — Studio Panel (控制面板)**
- Or right-click your Mic source → **Filters** → **`+`** → **KinFx Voice Pro**

> **Audient iD14 Sample Rate Tip:** macOS often defaults the iD14 to `44.1 kHz` while OBS defaults to `48 kHz`. KinFx Voice Pro automatically handles `44.1 kHz` / `48 kHz` / `96 kHz` dynamically, and you can enable **`Ch1 -> Dual Mono (iD14)`** in one click if your mic is only on Input 1.

---

## 🛠 Recent Fixes / 近期修正 (2027-01-03)

- **Presets** keep input routing and pre-gain, and **Clean Bypass** no longer discards your tuning. / 預設保留聲道路由同輸入增益，原生直出唔會清走現有設定。
- **Quick Mode** only changes the control you use, so Pro Rack tuning survives. The denoise slider shows 0% when denoise is off. / 簡易模式只改動你調校嗰一項，降噪關閉時滑桿顯示 0%。
- **A/B comparison** resets when you switch to another filter. / 轉去另一個濾鏡時會重設 A/B 對比。
- **BGM ducking** ignores a mic that is muted or at zero volume. / 咪高峰靜音或音量歸零時唔會觸發 BGM 閃避。
- **Voice detection** follows the most active channel, which helps one-sided mics on stereo and surround layouts. / 語音偵測改跟最活躍嘅聲道，單邊咪喺立體聲同環繞聲設定下更可靠。
- **+ Attach to Source** now selects the newly added filter. / 加入濾鏡後會自動揀中新加嗰個。

---

## 📄 License

GNU General Public License v2.0 or later (`GPL-2.0-or-later`). Links against OBS `libobs` (`GPLv2+`) and embeds RNNoise (`BSD-3-Clause`).
