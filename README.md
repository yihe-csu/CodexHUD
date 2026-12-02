<div align="center">

<img src="docs/logo.png" alt="CodexHUD Logo" width="108" />

# CodexHUD

**A lightweight, zero-injection Windows title-bar HUD for OpenAI Codex.**  
Live `5h` / `Weekly` quota tracking, **Ultra Violet Stardust Live Run Mode** with clickable Cumulative Climb ↔ QRS ECG waveforms, auto-peek Settlement Receipts, time-pacing markers, live ExchangeRate-API currency conversion, 6-language localization, and automatic Windows theme sync — natively docked to your Codex window.

**English** | [简体中文](README_ZH.md)

![Version](https://img.shields.io/badge/Version-v1.1.1-6366F1?style=flat-square)
![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0078D6?style=flat-square&logo=windows)
![.NET](https://img.shields.io/badge/.NET-C%23%20%2B%20WPF-512BD4?style=flat-square&logo=dotnet)
![Live Run HUD](https://img.shields.io/badge/Live%20Run-8%20Skins%20%2B%20ECG-8B5CF6?style=flat-square)
![i18n](https://img.shields.io/badge/Locales-6%20Languages%20%26%20Live%20FX-0EA5E9?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-64748B?style=flat-square)

<br />

[Core Capabilities](#core-capabilities) · [Visual Walkthrough](#visual-ui-walkthrough) · [Architecture](#architecture) · [Build & Quick Start](#build--quick-start) · [Configuration](#configuration) · [FAQ](#faq--troubleshooting) · [Privacy](#zero-injection-boundary--privacy)

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/overview-light.png" alt="CodexHUD Light Theme Overview" width="360" /><br />
      <sub><b>White-Jade Light</b> · Frosted translucent glass & live account ledger</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/overview-dark.png" alt="CodexHUD Dark Theme Overview" width="360" /><br />
      <sub><b>Obsidian Dark</b> · Auto-syncs with Windows Dark Mode</sub>
    </td>
  </tr>
</table>

</div>

---

## Core Capabilities

During intensive coding sessions with **OpenAI Codex**, `5h` rolling quotas, `Weekly` limits, and live turn burn rates are easy to lose sight of until you hit a limit. **CodexHUD** docks a native WPF glass pill directly onto the Codex title bar — **without modifying the Codex installation, without CDP ports, and without DOM injection**.

| Capability | What It Does |
| :--- | :--- |
| **Zero-Injection Native Docking** | Attaches to the Codex title bar via native Win32 window ownership (`GWL_HWNDPARENT` + `WS_EX_NOACTIVATE`). Never patches Codex binaries and never steals keyboard focus. |
| **Official Local Codex RPC + Ledger** | Calls documented local Codex app-server account read methods for live `5h` & `Weekly` quotas and reconciles local numeric token logs into an accurate account composition & API-equivalent estimate. |
| **8 Live Run Mode Skins (6 Classic + 2 Reactive)** | Switch `0ms` live across **Ultra Stardust**, **Aurora Borealis**, **Liquid Glass**, **Cyber Oscilloscope**, **Solar Flare**, **Deep Ocean Pulse**, plus two data-driven reactive skins: **Adaptive Heat** (auto-warms Aurora → Ultra → Solar as turn spend rises) and **Warp Velocity** (stretches & accelerates star streaks `3.2x` on real token spikes). |
| **Default Panel Quota Pressure Glow** | Optional ambient feedback on the idle pill based on `5h` remaining quota: pristine glass (`>50%`), subtle warm amber glow (`20%–50%`), and refined crimson rim (`≤20%`). |
| **Clickable 20fps Dual Waveform** | Click the live waveform anytime to switch between **Cumulative Climb** and **QRS ECG Pulse** with instant corner mode feedback. |
| **Auto-Peek Settlement Receipt** | Multi-step turns (`≥ 2` steps) pop a translucent `5s` settlement receipt (`BackEase` spring bounce) with frozen waveform replay, peak step tokens, cache savings, and a **`0.2x` hover slow-mo countdown bar**. |
| **Live FX & 6-Language Localization** | Instant switching across `zh-CN`, `zh-TW`, `en-US`, `en-EU`, `ja-JP`, and `ko-KR`, with independent currency selection powered by cached live **ExchangeRate-API** rates (with offline fallback & custom overrides). |

---

## Visual UI Walkthrough

### 1. Compact Title-Bar Pill (Light & Dark)

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/pill-light.png" alt="Compact Title-Bar Pill - Light Theme" width="340" /><br />
      <sub><b>White-Jade Light Pill</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/pill-dark.png" alt="Compact Title-Bar Pill - Dark Theme" width="340" /><br />
      <sub><b>Obsidian Dark Pill</b></sub>
    </td>
  </tr>
</table>

### 2. Live Run Mode — Ultra Violet Stardust & Dual Waveform

While a Codex turn is actively running, the pill morphs into the violet stardust running HUD with a live stopwatch, smooth count-up metrics, and a clickable waveform:

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/work-running-climb.png" alt="Live Run Mode - Cumulative Climb" width="350" /><br />
      <sub><b>Ultra Stardust · Cumulative Climb</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/work-running-ecg.png" alt="Live Run Mode - QRS ECG Pulse" width="350" /><br />
      <sub><b>Ultra Stardust · QRS ECG Pulse</b></sub>
    </td>
  </tr>
</table>

When a turn finishes, the pill transitions into **Settlement Mode** (`15s` countdown, slows to `0.2x` on hover) with an auto-peek **Run Settlement Receipt**:

<p align="center">
  <img src="docs/work-settled-pill.png" alt="Settlement Pill with Countdown Bar" width="360" /><br />
  <sub><b>Settlement Pill</b>: frozen turn waveform, elapsed time, spend, tokens, and 15s return progress bar</sub>
</p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/work-settled-climb.png" alt="Run Settlement Receipt - Cumulative Climb" width="320" /><br />
      <sub><b>Settlement Receipt · Cumulative Climb</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/work-settled-ecg.png" alt="Run Settlement Receipt - QRS ECG Replay" width="320" /><br />
      <sub><b>Settlement Receipt · Frozen QRS ECG Replay</b></sub>
    </td>
  </tr>
</table>

### 3. Interactive Hover Popover Card

Hovering over the pill opens a spring-animated WPF `Popup` (`BackEase` overshoot) showing `5h` / `Weekly` pacing bars, bidirectional radial-scaling Donut ↔ Legend breakdown, 7-day sparkline, and API-equivalent estimate vs. cache savings:

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/card-light.png" alt="Expanded Popover Card - Light Theme" width="340" /><br />
      <sub><b>Light Popover Card</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/card-dark.png" alt="Expanded Popover Card - Dark Theme" width="340" /><br />
      <sub><b>Dark Popover Card</b></sub>
    </td>
  </tr>
</table>

### 4. Right-Click Menu, Independent Currency & 6-Locale i18n

<p align="center">
  <img src="docs/context-menu-i18n.png" alt="Fluent Right-Click Context Menu" width="440" /><br />
  <sub><b>Fluent Context Menu</b>: Display Mode, independent Currency selector, 6 Languages, Theme, Live Run Mode, Quota Alerts & Startup</sub>
</p>

---

## Architecture

```mermaid
flowchart LR
    A["CodexHUD.Host\n(C# .NET Host + Job Object)"] -->|"Local Codex app-server RPC\n& numeric log ledger"| B["CodexHUD.Core\n(Quotas · Pricing · Live FX)"]
    B -->|"Normalized state JSON"| C["ui/GravityShell.ps1\n(WPF HUD · Win32 Docking)"]
    C -->|"20fps Ultra Stardust,\nECG & Spring Popovers"| D["Codex Title Bar"]
```

- **`src/CodexHUD.Core`**: Codex RPC client, local numeric token ledger reader & archive reconciliation, OpenAI API pricing catalog (`Pricing/openai-api-prices.json`), ExchangeRate-API live FX with offline fallback, and state adapter.
- **`src/CodexHUD.Host`**: Self-contained .NET host process with Windows Job Object lifetime management (`ProcessLifetimeJob.cs`).
- **`ui/`**: WPF UI shell (`GravityShell.ps1`, `Views/MainWindow.xaml`, `Native/WindowInterop.cs`, and `Modules/*`), adapted from [GravityHUD](https://github.com/yihe-csu/GravityHUD) under the MIT License (see [NOTICE.md](NOTICE.md)).
- **`vendor/GravityHUD/`**: Retained upstream reference snapshot for reproducible import via `scripts/Import-GravityShell.ps1` (marked `linguist-vendored` in `.gitattributes`; not executed at runtime).

---

## Build & Quick Start

### Requirements
- **OS**: Windows 10 / Windows 11 (x64, built-in PowerShell 5.1 + WPF)
- **Build**: [.NET SDK](https://dotnet.microsoft.com/download) (only required when building from source; self-contained runtime packages need no .NET install)
- **Target App**: OpenAI Codex desktop / CLI installation

### Build & Run from Source
1. **Build, test, and publish `app/CodexHUD.exe`**:
   ```powershell
   .\Build.ps1
   ```
2. **Launch silently** (no console window):
   Double-click **`start_overlay.vbs`**, or run:
   ```powershell
   .\Manage-Hud.ps1 -Action Start
   ```
3. **Optional — Install Auto-Start & Watchdog** (current-user Scheduled Task, no admin required):
   ```powershell
   .\Manage-Hud.ps1 -Action Install
   ```
4. **Stop or Uninstall**:
   Double-click **`stop_overlay.vbs`**, or run `.\Manage-Hud.ps1 -Action Stop` / `.\Manage-Hud.ps1 -Action Uninstall`.

### Packaging
- Source archive: `.\scripts\Package.ps1`
- Self-contained Windows x64 runtime archive (after `Build.ps1`): `.\scripts\Package.ps1 -IncludeRuntime`

---

## Configuration

Copy `overlay-config.example.json` to `overlay-config.json` (git-ignored) to customize defaults:

```json
{
  "offsetRight": 148,
  "offsetTop": -6,
  "theme": "auto",
  "tokenView": "total",
  "lang": "zh-CN",
  "notifications": true,
  "workMode": true,
  "workTheme": "ultra",
  "quotaPressure": true,
  "ecgMode": "cumulative",
  "currencyCode": "auto",
  "rateOverrides": {}
}
```

- **`currencyCode`**: `"auto"` follows the selected language, or pin any supported currency (`USD`, `CNY`, `TWD`, `EUR`, `JPY`, `KRW`) independently of UI language.
- **`rateOverrides`**: Optionally pin custom per-USD rates (e.g. `{"CNY": 7.20}`) to override live ExchangeRate-API rates.

---

## FAQ & Troubleshooting

<details>
<summary><b>Does CodexHUD modify my Codex installation or read chat prompts?</b></summary>

No. CodexHUD never patches Codex binaries, never opens CDP ports, and never injects DOM/JS. It only calls documented local Codex app-server account read methods and reads numeric token usage fields locally.
</details>

<details>
<summary><b>How are API-equivalent estimates and exchange rates calculated?</b></summary>

Token counts are priced using `src/CodexHUD.Core/Pricing/openai-api-prices.json` (cached input, uncached input, and output separately). Foreign currencies use cached daily rates from ExchangeRate-API with an automatic offline fallback and optional `rateOverrides` in `overlay-config.json`.
</details>

<details>
<summary><b>How do I completely uninstall CodexHUD?</b></summary>

Run `.\Manage-Hud.ps1 -Action Uninstall` (stops the process and removes the current-user Scheduled Task), then delete the `CodexHUD` folder. Zero registry or Codex installation leftovers.
</details>

---

## Changelog

<details open>
<summary><b>v1.1.1 — Concurrent Multi-Session Active Run Fix (Current)</b></summary>

- **Fix Premature Settlement During Concurrent Sessions**: `BuildRun()` now prioritizes actively running, non-stale turns (`ended == null` within a 30-minute activity window) over shorter side turns that started later and already completed, preventing CodexHUD from jumping to `✓ Settled` while your main long-running task is still executing.
- **Regression Coverage**: Added unit tests verifying active-turn prioritization and stale unclosed-session filtering (`CodexHUD.Tests` all passing).

</details>

<details>
<summary><b>v1.1.0 — 8 Live Run Skins, Quota Pressure Glow & Accounting Precision Overhaul</b></summary>

- **8 Switchable Run Mode Skins** (`Right-Click → Run Mode Skin`, `0ms` live switching, 6-language i18n, saved as `workTheme`):
  - **2 Reactive Skins**: **Adaptive Heat** (`<$0.15` Aurora → `$0.15–$0.70` Ultra → `≥$0.70` Solar Flare) and **Warp Velocity** (star streaks elongate and accelerate `3.2x` on every token burst).
  - **6 Classic Skins**: **Ultra Stardust**, **Aurora Borealis**, **Liquid Glass**, **Cyber Oscilloscope**, **Solar Flare**, and **Deep Ocean Pulse**.
- **Default Panel — Quota Pressure Glow** (`quotaPressure`): subtle amber (`20%–50%`) and crimson (`≤20%`) idle-pill border & shadow cues driven by `5h` remaining quota.
- **UI Layout Fix**: Switched `MainPill` from fixed `Width="360"` to adaptive `MinWidth="360"` so the far-right `5h` quota is never clipped during high-volume Chinese/CJK runs.
- **Accounting & Pricing Accuracy Overhaul**:
  - Monotonic-epoch baseline clustering (`SplitMonotonicSegments` + `IsCompatibleSingleStream`) prevents interleaved cross-baseline token inflation, forked-branch merging, hidden counter-reset miscounts, and truncated zero-delta repeats.
  - Unified `MatchesRun` filtering with `root_turn_id` backfill & metadata-preserving deduplication so Run Tokens and Run Spend stay 100% aligned and late prior-turn child subagents never leak into new runs.
  - Full `thread_settings_applied` parsing (`thread_id` filtering, mid-turn deferral to next turn, omitted-tier clearing), explicit `Speed unknown · estimated at Standard` UI disclosure, and automatic `2027-03-01 PST` Ultrafast `3x → 6x` transition.
</details>

<details>
<summary><b>v1.0.0 — Initial Public Release</b></summary>

- Native Win32 title-bar docking (`GWL_HWNDPARENT` + `WS_EX_NOACTIVATE`) for OpenAI Codex with C# `.NET` core (`CodexHUD.Core` + `CodexHUD.Host`) and WPF shell adapted from GravityHUD.
- Local Codex app-server RPC for `5h` & `Weekly` quotas, numeric token ledger reconciliation, OpenAI API pricing catalog, cached live ExchangeRate-API currency conversion, Ultra Stardust run mode, dual ECG/Climb waveform, settlement receipt, and 6-language localization.
</details>

---

## Zero-Injection Boundary & Privacy

- **Zero Patching & Zero Injection**: Never modifies Codex binaries or UI DOM; attaches purely via Win32 window ownership.
- **Local-First & Private**: `.gitignore` excludes `overlay-config.json`, `local-state/`, `provider-cache.json`, `token-ledger.json`, `panel-state.json`, `auth.json`, and all build outputs so personal usage data is never committed.
- **Attribution**: Adapted from [GravityHUD](https://github.com/yihe-csu/GravityHUD) (MIT); full provenance and licenses are preserved in [NOTICE.md](NOTICE.md), [LICENSE](LICENSE), and `vendor/GravityHUD/`.

## Disclaimer

CodexHUD is an independent open-source community tool and is **not an OpenAI product, nor affiliated with or endorsed by OpenAI**. All API-equivalent cost figures are informational estimates and do not represent official billing.

## License

Released under the [MIT License](./LICENSE).
