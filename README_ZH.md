<div align="center">

<img src="docs/logo.png" alt="CodexHUD Logo" width="108" />

# CodexHUD

**专为 OpenAI Codex 打造的轻量、零侵入 Windows 标题栏悬浮 HUD。**  
实时追踪 `5h` / `周` 额度与时间配速刻度、**Ultra 紫光星尘实时运行态**（可点击切换累计爬升 / QRS 心电脉冲）、多步任务自动弹出结算小票、实时 ExchangeRate-API 汇率换算、6 语言本地化与 Windows 深浅色主题自动同步——原生吸附于 Codex 标题栏。

[English](README.md) | **简体中文**

![Version](https://img.shields.io/badge/Version-v1.1.1-6366F1?style=flat-square)
![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0078D6?style=flat-square&logo=windows)
![.NET](https://img.shields.io/badge/.NET-C%23%20%2B%20WPF-512BD4?style=flat-square&logo=dotnet)
![Live Run HUD](https://img.shields.io/badge/Live%20Run-8%20Skins%20%2B%20ECG-8B5CF6?style=flat-square)
![i18n](https://img.shields.io/badge/Locales-6%20Languages%20%26%20Live%20FX-0EA5E9?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-64748B?style=flat-square)

<br />

[核心能力](#核心能力速览) · [界面与交互预览](#界面与交互预览) · [技术架构](#技术架构) · [构建与上手](#构建与快速上手) · [自定义配置](#自定义配置) · [常见问题](#常见问题与排错) · [隐私与边界](#零侵入边界与隐私安全)

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/overview-light.png" alt="CodexHUD 浅色主题总览" width="360" /><br />
      <sub><b>玉白浅色主题</b> · 磨砂玻璃质感与实时账号用量账本</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/overview-dark.png" alt="CodexHUD 深色主题总览" width="360" /><br />
      <sub><b>曜石深色主题</b> · 自动跟随 Windows 系统深浅色</sub>
    </td>
  </tr>
</table>

</div>

---

## 核心能力速览

在高强度使用 **OpenAI Codex** 编程时，`5h` 滚动限额、每周配额与单轮 Token 消耗往往难以直观感知。**CodexHUD** 将一枚原生 WPF 玻璃胶囊吸附在 Codex 标题栏上——**不改包、不开 CDP、不注入前端 DOM、不抢键盘焦点**，抬眼即览全局状态。

| 核心能力 | 功能说明 |
| :--- | :--- |
| **零侵入原生标题栏吸附** | 通过原生 Win32 窗口归属（`GWL_HWNDPARENT` + `WS_EX_NOACTIVATE`）贴合 Codex 标题栏，绝不篡改 Codex 安装包，绝不抢占输入焦点。 |
| **官方本地 Codex RPC + 数值账本** | 调用官方公开的本地 Codex app-server 只读接口获取实时 `5h` / `周` 额度，并结合本地数值日志核对账号构成、缓存命中率与 API 等效费用估算。 |
| **8 款工作模式皮肤（6 经典 + 2 动态）** | 右键 `0ms` 实时切换：**Ultra 紫光星尘**、**北极极光**、**极简液态玻璃**、**赛博示波器**、**熔岩超频**、**深海声呐**，以及两套数据驱动动态主题：**成本温度自适应**（按本轮花费自动从极光 → Ultra 紫 → 熔岩升温）与**曲速引擎**（Token 爆发时星尘拉长成曲速光轨并 3.2x 加速）。 |
| **默认面板 · 额度气压计** | 默认待机态专属氛围反馈（可开关）：5h 剩余 `>50%` 保持纯净玉白/曜石，`20%–50%` 泛起暖琥珀微光描边，`≤20%` 切换绯红预警光晕，余光即可感知余量。 |
| **20fps 可点击双波形引擎** | 点击波形框随时在 **累计爬升曲线（Climb）** 与 **QRS 心电脉冲（ECG）** 间切换，左上角短暂浮现模式提示角标。 |
| **自动弹出结算小票** | 多步任务（`≥ 2` 步）完成后自动弹出半透明结算小票（`5s` 预览 + `BackEase` 微反弹），展示冻结波形、峰值消耗与缓存省钱，悬停时 15s 倒计时条切为 **`0.2x` 慢放**。 |
| **实时汇率 + 独立币种 & 6 语言** | 支持简体中文、繁體中文、English (US/EU)、日本語、한국어 实时切换；货币可独立于界面语言自由指定，接入 **ExchangeRate-API** 每日缓存汇率（带离线兜底与手动覆盖）。 |

---

## 界面与交互预览

### 1. 紧凑标题栏胶囊（浅色 & 深色）

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/pill-light.png" alt="浅色紧凑胶囊" width="340" /><br />
      <sub><b>玉白浅色胶囊</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/pill-dark.png" alt="深色紧凑胶囊" width="340" /><br />
      <sub><b>曜石深色胶囊</b></sub>
    </td>
  </tr>
</table>

### 2. 实时工作模式 — Ultra 紫光星尘 & 双波形 + 结算小票

任务运行期间，胶囊切换为 Ultra 紫光星尘运行态，点击波形区即可在 **累计爬升** 与 **QRS 心电脉冲** 间无缝切换：

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/work-running-climb.png" alt="Ultra 紫光运行态 - 累计爬升" width="350" /><br />
      <sub><b>Ultra 紫光 · 累计爬升曲线</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/work-running-ecg.png" alt="Ultra 紫光运行态 - QRS 心电脉冲" width="350" /><br />
      <sub><b>Ultra 紫光 · QRS 心电脉冲</b></sub>
    </td>
  </tr>
</table>

单轮任务结束后，胶囊进入 `15s` **结算态**（悬停减速至 `0.2x`），并自动弹出 **本轮结算小票**：

<p align="center">
  <img src="docs/work-settled-pill.png" alt="结算态胶囊与倒计时条" width="360" /><br />
  <sub><b>结算态胶囊</b>：冻结波形、本轮耗时、估算花费、Token 总量与 15s 回归进度条</sub>
</p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/work-settled-climb.png" alt="结算小票 - 累计爬升" width="320" /><br />
      <sub><b>结算小票 · 累计爬升</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/work-settled-ecg.png" alt="结算小票 - 心电脉冲回放" width="320" /><br />
      <sub><b>结算小票 · 冻结心电回放</b></sub>
    </td>
  </tr>
</table>

### 3. 微反弹交互总览卡片

鼠标悬停胶囊以 `BackEase` 微反弹动效展开磨砂总览卡，展示 `5h` / `周` 配速刻度、圆环 ↔ 图例双向径向缩放联动、7 日柱状图与缓存省钱估算：

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/card-light.png" alt="浅色交互总览卡" width="340" /><br />
      <sub><b>浅色总览卡片</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/card-dark.png" alt="深色交互总览卡" width="340" /><br />
      <sub><b>深色总览卡片</b></sub>
    </td>
  </tr>
</table>

### 4. Fluent 右键菜单、独立币种与 6 语言切换

<p align="center">
  <img src="docs/context-menu-i18n.png" alt="Fluent 右键菜单" width="440" /><br />
  <sub><b>Fluent 现代右键菜单</b>：显示口径、独立币种选择、6 国语言、深浅主题、实时工作模式、额度提醒与开机自启</sub>
</p>

---

## 技术架构

```mermaid
flowchart LR
    A["CodexHUD.Host\n(C# .NET 宿主 + Job Object)"] -->|"本地 Codex app-server RPC\n与数值日志核对"| B["CodexHUD.Core\n(配额 · 单价 · 实时汇率)"]
    B -->|"标准化状态 JSON"| C["ui/GravityShell.ps1\n(WPF HUD · Win32 吸附)"]
    C -->|"20fps 紫光星尘、\n双波形与微反弹弹窗"| D["Codex 标题栏"]
```

- **`src/CodexHUD.Core`**：Codex RPC 客户端、本地数值 Token 日志解析与归档核对、OpenAI API 公开单价目录（`Pricing/openai-api-prices.json`）、ExchangeRate-API 实时汇率与离线兜底、状态适配器。
- **`src/CodexHUD.Host`**：自包含 .NET 宿主进程，通过 Windows Job Object（`ProcessLifetimeJob.cs`）管理子进程生命周期。
- **`ui/`**：WPF 视觉与交互层（`GravityShell.ps1`、`Views/MainWindow.xaml`、`Native/WindowInterop.cs` 与 `Modules/*`），基于 MIT 协议适配自 [GravityHUD](https://github.com/yihe-csu/GravityHUD)（详见 [NOTICE.md](NOTICE.md)）。
- **`vendor/GravityHUD/`**：用于 `scripts/Import-GravityShell.ps1` 可复现导入的上游溯源快照（已在 `.gitattributes` 标记 `linguist-vendored`，运行时不执行）。

---

## 构建与快速上手

### 环境要求
- **系统**：Windows 10 / Windows 11（x64，自带 PowerShell 5.1 + WPF）
- **源码构建**：[.NET SDK](https://dotnet.microsoft.com/download)（使用已打包的自包含运行包时无需安装 .NET）
- **宿主应用**：OpenAI Codex 客户端 / CLI

### 从源码构建并运行
1. **运行单元测试并发布自包含 `app/CodexHUD.exe`**：
   ```powershell
   .\Build.ps1
   ```
2. **静默启动**（无黑框）：
   直接双击 **`start_overlay.vbs`**，或运行：
   ```powershell
   .\Manage-Hud.ps1 -Action Start
   ```
3. **可选 — 安装开机自启与守护任务**（当前用户计划任务，无需管理员权限）：
   ```powershell
   .\Manage-Hud.ps1 -Action Install
   ```
4. **停止或卸载**：
   双击 **`stop_overlay.vbs`**，或运行 `.\Manage-Hud.ps1 -Action Stop` / `.\Manage-Hud.ps1 -Action Uninstall`。

### 打包发布
- 源码归档：`.\scripts\Package.ps1`
- Windows x64 自包含运行包（需先执行 `Build.ps1`）：`.\scripts\Package.ps1 -IncludeRuntime`

---

## 自定义配置

复制 `overlay-config.example.json` 为 `overlay-config.json`（已被 `.gitignore` 忽略）即可按需定制：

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

- **`currencyCode`**：`"auto"` 自动跟随界面语言，也可独立锁定任意支持币种（`USD`、`CNY`、`TWD`、`EUR`、`JPY`、`KRW`）。
- **`rateOverrides`**：支持按需手动覆盖某币种相对美元的汇率（如 `{"CNY": 7.20}`）。

---

## 常见问题与排错

<details>
<summary><b>CodexHUD 会修改 Codex 本体或读取聊天内容吗？</b></summary>

不会。CodexHUD 不改包、不开 CDP 端口、不注入前端 DOM/JS，仅调用官方本地 Codex app-server 的账号只读接口，并只解析本地日志中的数值用量字段。
</details>

<details>
<summary><b>API 等效费用与汇率是如何计算的？</b></summary>

Token 费用按 `src/CodexHUD.Core/Pricing/openai-api-prices.json` 分别核算缓存输入、未缓存输入与输出单价；外币汇率采用 ExchangeRate-API 每日缓存汇率，并内置离线兜底值与 `rateOverrides` 手动覆盖能力。
</details>

<details>
<summary><b>如何彻底卸载 CodexHUD？</b></summary>

执行 `.\Manage-Hud.ps1 -Action Uninstall`（自动停止进程并移除当前用户计划任务），随后直接删除 `CodexHUD` 目录即可，零注册表及宿主残留。
</details>

---

## 版本演进

<details open>
<summary><b>v1.1.1 — 多会话并发运行态选型修复（当前版本）</b></summary>

- **修复长任务运行中被短会话抢占导致提前「结算」的问题**：`BuildRun()` 改为优先锁定仍在运行中（`ended == null`、未被同会话新轮次取代且 30 分钟内有活动）的主活跃任务，不再被中途穿插并已完成的短轮次抢占。
- **回归测试覆盖**：新增多会话并发活跃轮次与 30 分钟僵尸会话过滤 2 条单元测试（`CodexHUD.Tests` 全量通过）。

</details>

<details>
<summary><b>v1.1.0 — 8 套工作模式皮肤、默认面板额度气压计与计费精度全面重构</b></summary>

- **8 套工作模式外观皮肤**（右键 `工作模式外观 ▸` 支持运行态 `0ms` 实时预览、6 语言本地化，配置保存于 `workTheme`）：
  - **2 套智能动态主题**：**成本温度自适应**（`<$0.15` 北极极光 → `$0.15–$0.70` Ultra 紫光 → `≥$0.70` 熔岩超频）与 **曲速引擎**（每逢 Token 步进脉冲星尘拉长并 3.2x 加速疾驰）。
  - **6 套经典皮肤**：**Ultra 紫光星尘**、**北极极光**、**极简液态玻璃**、**赛博示波器**、**熔岩超频**、**深海声呐**。
- **默认面板 · 额度气压计**（右键可自由开关，配置 `quotaPressure`）：在默认待机态按 5h 剩余额度柔和呈现纯净 / 暖琥珀（`20%–50%`）/ 绯红（`≤20%`）微光边框与阴影。
- **界面布局修复**：将 `MainPill` 由固定 `Width="360"` 改为自适应 `MinWidth="360"`，彻底解决运行态长数字遮挡右侧 `5h` 剩余量的问题。
- **计费与日志归属精度重构**：
  - 单调段基线聚类（`SplitMonotonicSegments` + `IsCompatibleSingleStream`），彻底根除跨基线交错虚增、分叉日志吞数、隐藏重置错算与零增量尾段重复计数。
  - 统一 `MatchesRun` 本轮筛选口径并支持晚到 `turn_context` `root_turn_id` 回填与去重元数据合并，保证本轮 Token 与金额 100% 同源、旧轮子任务不串入新一轮。
  - 完整解析 `thread_settings_applied`（`thread_id` 隔离、运行中切档延迟到下轮生效、省略档位自动清空），显式提示「速度未知，按 Standard 估算」，并内置 `2027-03-01 PST` 起 Ultrafast `3x → 6x` 自动切换规则。
</details>

<details>
<summary><b>v1.0.0 — 首次公开发布</b></summary>

- 原生 Win32 标题栏吸附（`GWL_HWNDPARENT` + `WS_EX_NOACTIVATE`），采用 C# `.NET` 核心（`CodexHUD.Core` + `CodexHUD.Host`）与适配自 GravityHUD 的 WPF 交互壳。
- 支持本地 Codex app-server RPC 实时 `5h` / `周` 额度、本地数值日志账本核对、OpenAI API 单价目录、ExchangeRate-API 实时汇率、Ultra 紫光星尘运行态、可点击双波形、结算小票与 6 语言本地化。
</details>

---

## 零侵入边界与隐私安全

- **零改包 · 零注入**：绝不改动 Codex 安装文件，纯 Win32 窗口归属外挂显示。
- **本地优先与隐私隔离**：`.gitignore` 默认排除 `overlay-config.json`、`local-state/`、`provider-cache.json`、`token-ledger.json`、`panel-state.json`、`auth.json` 及全部编译输出，防止个人数据误提交。
- **上游致谢**：界面与交互层基于 MIT 协议适配自 [GravityHUD](https://github.com/yihe-csu/GravityHUD)，完整归属与授权声明保存在 [NOTICE.md](NOTICE.md)、[LICENSE](LICENSE) 与 `vendor/GravityHUD/`。

## 免责声明

CodexHUD 为独立开源社区工具，**并非 OpenAI 官方产品，与 OpenAI 无任何隶属或背书关系**。界面中展示的 API 等效费用均为参考估算值，不代表官方账单。

## 开源协议

基于 [MIT License](./LICENSE) 开源。
