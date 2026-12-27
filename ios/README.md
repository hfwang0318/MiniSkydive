# MiniSkydive iOS 自控端（iCTRL 路线，MVP）

> 版本：`0.1.0`（MVP，实验性） · 最低系统：iOS 17.4 · Bundle ID：`ai.miniskydive.ios`
> 许可证：Apache-2.0（随 MiniSkydive 仓库发布）

MiniSkydive 的 iOS 自控端由两部分组成：

- **MiniSkydive App（本目录，自建 SwiftUI 工程）**：负责“脑”与界面——极简语音球主页（只支持语音交互，无文字输入框）、侧边栏（历史 / 设置 / 关于，历史在第一个 tab）、任务历史持久化与详情页、OpenAI 兼容视觉大模型调用、动作 DSL 解析与闭环状态机、对话记忆、持续语音监听、iCTRL 自动检测拉起与语音联动启停、配对管理、灵动岛 / 锁屏实时状态、静音音频后台保活。
- **iCTRL runner（侧载的独立自动化引擎，不在本仓库）**：以常驻 XCUITest 进程的形式在手机上运行，默认只监听本机回环 `http://127.0.0.1:8200`，提供截图与点击/滑动/输入/启动 App 等 JSON-RPC 动作。

App 与 runner 之间走 iCTRL 协议 v1：首次在本机回环上 `plain:true` 配对拿到 32 字节密钥，之后所有 `/rpc` 请求与响应都封装在加密信封（HMAC-SHA256 派生密钥 + PRF-CTR 流密码 + 时间戳窗口 + 请求/响应 tag 校验）中。

## 1. 概述与当前完成范围

**当前状态（已验证，2026-12-28）**：分支 `hfwang0318/ios-voice-ui` 已 rebase 到最新主干 `origin/main`（`d85c166`，含 PR #4：即时快路径、partial 抢先执行、快慢请求模式、微信别名归并与冷启动自动监听重试），并合入本轮 iOS 优化接线（partial 稳定窗口、可观测指标/审计落盘、iCTRL 启动前就绪与在途动作串行化、ASR 置信度与支付确认守卫、慢校验帧原图保留与跨任务记忆边界），双方能力均保留。工程可在 Xcode 27.2 / iOS 27.2 模拟器上干净构建，**全量 628 个单元测试（50 个测试类）全部通过，0 失败**（详见 [第 5 节](#5-构建与测试) 与 [2.10 本轮优化接线](#210-本轮优化接线已验证)）。本轮 UI 优化与交互调整（极简语音球主页 + 侧边栏 + 任务详情页、纯色背景 + 液态玻璃 + **Metal 渲染的天蓝液态玻璃语音球（天蓝主体 + 白色高光，实时音量驱动形变 / 波形 / 声波）**、只支持语音交互无输入框、iCTRL 自动检测拉起与语音球启停联动、任务历史本地持久化与详情页、灵动岛新展示条件与**聆听动态语音波形（低频分档音量）**、侧边栏「历史」置于第一个 tab、左滑关闭手势仅识别水平拖动避免下滑误触）已在模拟器构建/单测/截图中验证（截图见 `ios/docs/screenshots/`）。

**此前真机链路（2026-12-27，iPhone 17 Pro / iOS 27.3，旧版界面）已验证**：Xcode 27.2 + 免费个人团队签名安装 App、经 `xcodebuild build-for-testing` / `test-without-building` 启动 iCTRL runner、完成 `plain:true` 配对、跑通一条真实任务（“Open the Settings app”）；iOS 自带语音识别实时监听（持续监听、说完一句自动续听）、后台与锁屏继续识别；语音说一句后自动开始任务；灵动岛 / 锁屏实时状态（聆听 → 思考 → 执行 → 完成 → 约 1.2 s 回到聆听）、展开态「停止任务」按钮、任务执行中语音新指令（barge-in）均已验证。**2026-12-27 真机新增验证（main PR #4）**：语音“打开备忘录/相机/设置/微信”均走零模型即时快路径（4 条步骤、约 1–3 s 完成、未进入模型与慢校验，部分在语音未说完时即由 partial 抢先执行），“打开安居客”（未命中离线目录、回退 App Store 解析）同样即时打开；修复微信被误选为企业微信的问题；实测揭示的冷启动自动监听偶发 `CoreAudio 2003329396` 已改为自动重试一次；barge-in、灵动岛状态/停止按钮与即时路径联动再次实测通过。**2026-12-27 真机补测（hfwangdeiPhone / iPhone 17 Pro / iOS 27.3）**：新版极简语音球主页、任务历史与详情页（含步骤与截图）正常显示；连续「开语音 → 停语音停止 iCTRL → 再开语音自动拉起 iCTRL」在补注册 runner 的 `ictrl://` URL scheme 且 DDI 保持挂载后通过（DDI 由 Mac 挂载，重启需重挂，详见 [第 7 节](#7-已知限制与未验证项) 真机运行环境限制）。真实麦克风音量形变动效、灵动岛新展示条件、失败引导文案真机表现、iOS 17.4–18 回退玻璃仍以模拟器/单测为准。

### MVP 必须项对应情况

| # | 范围 | 实现情况 | 关键文件 |
|---|---|---|---|
| 1 | XcodeGen 工程脚手架、Info.plist（后台音频/麦克风/语音识别/ATS 回环例外/竖屏）、零第三方依赖 | 已完成 | `project.yml`、`Config/Info.plist`、`Scripts/` |
| 2 | Domain 层动作 DSL 解析、提示词、对话记忆 | 已完成（移植自 Android 端；系统提示词按 iOS/iCTRL 能力重写） | `Domain/Parsing/ActionParser.swift`、`Domain/Memory/{MobilePrompts,ConversationMemory}.swift` |
| 3 | `SkydiveBrain` 闭环：FAST_ACTION 流式 → 执行 → 慢校验 → 终态；停止/取消/最大步数 | 已完成 | `Domain/Engine/SkydiveBrain.swift` |
| 4 | iCTRL 客户端：`/whoami`、`/pair {plain:true}`、v1 加密信封、`/rpc` 错误映射、Keychain 密钥存储 | 已完成 | `Infrastructure/ICTRL/*` |
| 5 | iCTRL 执行桥：截图（`scale=2`）、像素→point 坐标换算、动作映射、不支持指令优雅降级 | 已完成 | `Infrastructure/Executors/ICTRLExecutorBridge.swift` |
| 6 | OpenAI 兼容 LLM 客户端：SSE 流式 FAST_ACTION、非流式 SLOW_REFLECT、错误中文可读 | 已完成 | `Infrastructure/LLM/OpenAICompatibleClient.swift` |
| 7 | 设置持久化（Keychain）：iCTRL 地址、模型、ASR、保活开关 | 已完成 | `Infrastructure/Storage/KeychainSettingsStore.swift` |
| 8 | SwiftUI 极简语音球主页 + 侧边栏（历史 / 设置 / 关于）+ 全屏任务详情页 + 液态玻璃设计系统（iOS 26+ 原生 / 旧系统回退）+ 纯色深浅背景 + Metal 渲染天蓝液态玻璃语音球（天蓝主体 + 白色高光，随实时音量形变/波形/声波）+ 灵动岛聆听动态语音波形 | 已完成 | `Presentation/**`、`Presentation/DesignSystem/VoiceOrbView.swift`、`VoiceOrbMetalView.swift`、`MiniSkydiveWidgets/TaskLiveActivityWidget.swift` |
| 9 | 连接检查、配对/解除配对、手动启动/停止/重新连接 iCTRL、自动启停开关、模型/ASR/保活/外观等设置界面与可见错误反馈 | 已完成 | `Presentation/Screens/SettingsPanel.swift`、`Presentation/ViewModels/SettingsEditor.swift`、`Presentation/ViewModels/AppModel.swift` |
| 10 | 静音音频后台保活（`UIBackgroundModes: audio` + `AVAudioEngine` 静音循环）与 App 装配/生命周期 | 已完成 | `Infrastructure/Audio/SilentAudioKeeper.swift`、`App/AppContainer.swift` |
| 11 | 语音球↔iCTRL 启停联动：开启语音前自动检测并拉起 iCTRL（`ictrl://start` + 轮询 `/whoami` 超时）；关闭语音时停止监听、先停运行中任务再 RPC `config{stop_server:true}` 关闭 iCTRL；未安装/超时/未配对/关闭失败可见引导且不阻塞 | 已完成 | `Domain/Services/ICTRLServiceLauncher.swift`、`Domain/Protocols/ICTRLServiceLaunching.swift`、`Infrastructure/Launcher/SystemICTRLURLOpener.swift`、`AppModel.swift` |
| 12 | 任务历史本地持久化（所有终态 + 运行中恢复为已中断）、侧边栏记录页、详情页（指令/每步耗时状态/截图）、运行中查看、删除/清空 | 已完成 | `Domain/Models/TaskHistory.swift`、`Infrastructure/Storage/FileTaskHistoryStore.swift`、`Presentation/Screens/RecordsPanel.swift`、`Presentation/Screens/TaskHistoryDetailScreen.swift` |
| 13 | 只支持语音交互：主页与侧边栏均无文字输入框 / 发送任务入口，任务指令只来自持续语音监听 | 已完成 | `Presentation/Screens/HomeScreen.swift`、`Presentation/Screens/SettingsPanel.swift`、`Presentation/Screens/RecordsPanel.swift` |

### P1

- **语音输入（已完成，App 仅支持语音交互、无文字输入框；iOS 自带实时监听为默认）**：
  - **交互入口只有主页语音球**：轻点语音球开启语音（先检测并拉起 iCTRL，见下方「iCTRL 自动拉起与语音联动」），再轻点停止语音并关闭 iCTRL；主页与侧边栏都不再提供文本输入框、发送按钮或「开始任务」文字入口。识别文本只作为字幕实时显示在语音球下方（内部 `taskInput` 仅用于累积当前语音指令，不暴露输入界面）。
  - **实时监听（`ASRSettings.provider == .system`）**：`LiveSpeechRecognizer`（`AVAudioEngine` + `SFSpeechAudioBufferRecognitionRequest`，设备端可用时离线识别，否则系统回退 Apple 服务器）持续监听——中间结果实时显示在语音球下方，检测到人声后连续静音 1.5 s 自动收尾为一句（`final`）并自动开始听下一句（单句 50 s 上限自动轮换）。**说到一半提前执行**：设置「说到一半提前执行」（`ASRSettings.earlyActionOnPartial`，默认开启）打开时，实时中间句命中零模型即时匹配（如“打开备忘录”）立即以 partial 文本抢先启动任务（`partialInstant` 来源，后续同意图 `final` 不重复启动，不同意图取代），未命中即时匹配的中间句满足阈值时发快模型安全试探（`speculativePartialStep`），详见 2.2 节；关闭后只按完整句开始。**识别到一句后立即开始任务**：设置「识别到后立即开始任务」（`ASRSettings.autoStartTask`，默认开启）打开时，收尾出的文本直接作为任务目标自动开始（模型未配置时只提示错误并继续监听）；关闭时只累积并显示识别文本、不自动执行任务（因无文字发送入口，需重新打开该开关后说出新指令才会开始）。手动暂停监听（`liveAutoPaused`）时不自动开始。**任务期间保持监听，新指令打断当前任务（barge-in）**：开始任务时不暂停、不关闭麦克风会话（任务期间的中间结果不写入字幕与灵动岛，避免打断任务显示）；任务执行中识别到新的一句（`final`）时：默认立即中止当前任务——停止旧循环并取消在途模型请求，旧任务剩余动作与结果全部丢弃——并把新句子作为目标自动开始新任务；若该开关关闭，只累积新句子，等当前任务结束后不自动开始。任务到达终态后无需重新开麦即可继续听下一轮（即使任务把别的 App 调到前台、本 App 在后台）；灵动岛先保留「已完成/失败/已停止」约 1.2 s 再切回「聆听」（语音仍开启时；期间用户继续说话会提前结束停留），语音已关闭且无任务运行时活动结束后不再显示。**App 启动不会自动开始监听**（语音球初始静止待命）；点语音球开启后，回到前台 / 任务结束 / 清空会话时自动恢复聆听（仅当语音开关仍开启且 iCTRL 已就绪）；若监听启动失败（如从其他 App 冷启动/首次进入前台偶发 `CoreAudio 2003329396`），且非权限/取消类错误，自动监听会延迟约 0.5 s 自动重试一次，仍失败才暂停并显示错误横幅；App 退到后台或锁屏后已开始的监听仍继续（依赖 `UIBackgroundModes: audio` + 活跃录音音频会话，状态栏显示麦克风使用指示）；若音频会话被系统打断（如来电）或识别失败/结束导致语音被动停止，会同步关闭语音并通过 RPC 停止 iCTRL（若当时无任务运行），回到前台后需再点语音球重开。
  - **云端录音转写（`provider == .openAICompatible`）**：`VoiceRecorder` 录 AAC/m4a（44.1 kHz 单声道）→ `RoutingASRClient` → `OpenAICompatibleASRClient` 调 `/audio/transcriptions`；仍由语音球开启/停止（开启时先拉起 iCTRL），停止时先结束录音转写再关闭 iCTRL。
  - **实时音量驱动**：`LiveSpeechRecognizing.audioLevel`（默认 0；`LiveSpeechRecognizer` 在音频 tap 每帧按 dB 映射 RMS：约 -52 dB→0、-14 dB→1，两句空档也持续计算，带起音快/释放慢平滑）→ `AppModel.voiceInputLevel`（20 Hz 采样，上升系数 0.60 / 回落 0.28）→ 语音球 `speechLevel` 驱动 Metal 球体边界形变、体积脉动、内部声波高光、外圈白色声波环与中心波形条高度/柔光；后台聆听时另按 4 档量化低频推送到灵动岛。非监听阶段回落为 0。
  - 两种方式都会在录音/监听前暂停静音保活、结束后按开关恢复；失败以顶部横幅 / 语音球失败态可见提示。
- **Live Activity / 灵动岛（已完成，本轮更新展示条件）**：新增 Widget 扩展 `MiniSkydiveWidgets`（`project.yml` 中为 app-extension target，由主 App 嵌入 `PlugIns/MiniSkydiveWidgets.appex`）与 ActivityKit 控制器 `TaskLiveActivityController`。App 退到后台 / 锁屏时（`scenePhase == .inactive` 发起请求，`.background` 兜底重试）在灵动岛与锁屏显示实时状态：紧凑态为阶段图标 + 2 字标签（聆听 / 思考 / 执行 / 完成 / 失败 / 停止 / 待命），展开态为图标 + 主文案 + 说明（中间识别文本 / 动作原文 / 摘要 / 错误）+ 目标行与步骤号，最小态为图标；任务运行中展开态底部提供「停止任务」按钮（`StopTaskLiveActivityIntent`，在 App 进程内后台执行，点按直接停止当前任务、不把 App 切到前台）；回到 App 前台立即移除，前台期间不展示。**新条件**：语音关闭且无任务运行时退后台不显示任何活跃内容；任务运行中始终显示（无论语音是否关闭），到达终态短暂停留约 1.2 s 后结束活动；语音开启时终态停留后切回聆听。详见 [2.6 节](#26-灵动岛--锁屏实时状态live-activity)。
- **iCTRL 自动拉起与语音联动（已完成）**：语音球开启语音前先调用 `ICTRLServiceLauncher.ensureRunning`——已就绪直接继续；未运行则在前台打开 `ictrl://start?callback=miniskydive://ictrl`（`Info.plist` 声明 `LSApplicationQueriesSchemes: ["ictrl"]`），立即探测一次并轮询 `/whoami`（间隔 0.5 s、超时 12 s），期间语音球显示「正在启动 iCTRL…」；未安装 / 打开失败 / 超时（未挂载 DDI 等）给出中文引导并保持语音关闭，不开始监听。关闭语音时立即取消监听/录音，若任务仍在运行先按既有停止任务逻辑停止任务，等任务终态后再调用 RPC `config{stop_server:true}` 优雅停止 iCTRL；未配对时忽略、失败时仅非阻塞警告，不切换语音球失败态。任务正常结束回到聆听时 iCTRL 保持运行。App 启动 / 回前台只探测 `/whoami`，不自动拉起、不自动监听。侧边栏保留「随语音球自动启停 iCTRL」开关（默认开，持久化）与手动「启动 iCTRL / 重新连接」「检查连接」「停止 iCTRL」。详见 [2.8 节](#28-ictrl-自动拉起与语音联动)。

### 界面说明

截图随仓库附带于 `ios/docs/screenshots/`（浅色 / 深色待命与聆听、正在启动 iCTRL、iCTRL 拉起失败引导、侧边栏历史 / 设置 / 关于、任务详情）。界面结构：

- **主页（`HomeScreen`）**：只支持语音交互的极简页面，**没有文字输入框、对话框、发送按钮或手动开始任务按钮**。
  - 顶部：左上角液态玻璃菜单按钮（打开侧边栏）+ 中间品牌名。
  - 中央：大号语音球（`VoiceOrbView`：运行时编译的 Metal 着色器绘制天蓝色液态玻璃球体 + 白色高光 / 液态丝带 / 边缘反光；待命缓慢呼吸，聆听自然唤醒并随真实麦克风音量明显形变、脉动、中心 5 根白色波形条增高变亮、外圈白色声波扩散；思考/执行/完成/失败/停止各有对应图标与色系；无 Metal 时回退 SwiftUI 绘制；支持减弱动态效果与 VoiceOver 无障碍标签）。
  - 语音球下方：阶段标题 + 说明/字幕（实时识别文本、错误引导、任务结果等；失败为玫红、完成为翠绿）。
  - 底部：仅在有 iCTRL 启动中等活动状态时显示液态玻璃状态胶囊（如「正在启动 iCTRL…」）与可关闭的错误/提示横幅。
- **侧边栏（`SidebarView`，左侧滑出抽屉 + 遮罩，点左上角菜单或右滑打开）**：顶部品牌 + 关闭按钮 + 三段分段控件：**历史 / 设置 / 关于**（「历史」固定第一个 tab 且默认选中）；向左拖动关闭只在水平向左为主时跟手（垂直位移需小于水平位移的 1/1.8，且松手/预测终点仍以水平为主），在设置或历史列表里上下滑动不会误触收起侧边栏。
  - **设置（`SettingsPanel`）**：iCTRL 引擎（服务地址、「随语音球自动启停 iCTRL」开关、手动「启动 iCTRL / 重新连接」「检查连接」「停止 iCTRL」、连接状态卡、配对/解除配对）、模型（OpenAI 兼容 Base URL / Model / API Key / 最大步数 2–48）、语音识别（启用开关、识别方式、Language、识别到后立即开始任务、说到一半提前执行、OpenAI 兼容 ASR 凭据）、后台保活（开关、状态、测试开启/停止）。修改自动保存。
  - **历史（`RecordsPanel`）**：当前会话（实时画面、阶段/字幕、步骤列表、清空当前会话）+ 历史任务列表（运行中 / 已完成 / 失败 / 已停止 / 已中断，含状态、指令、耗时、步骤数、截图缩略图；可单条删除或清空全部；点按进入详情）。正在运行的任务也在列表中实时更新。
  - **关于（`AboutPanel`）**：应用图标、版本、应用信息与语音交互使用说明。
- **任务详情（`TaskHistoryDetailScreen`，`fullScreenCover` 全屏）**：任务状态徽标、指令、开始时间、耗时、步骤数、完成结果/失败原因/停止说明、步骤时间线（每步序号、类型、时间、内容）、截图证据（点击放大查看）、运行中任务的实时步骤与截图；右上角删除（运行中不可删）。

## 2. 架构

### 2.1 分层与依赖方向

```text
        ┌──────────────────────────────────────────────┐
        │ App/                                         │
        │  MiniSkydiveIOSApp · RootView · AppContainer │  ← 入口 / DI 装配 / 生命周期
        └───────────────┬──────────────────────────────┘
                        │ 注入具体实现（只通过 Domain 协议）
        ┌───────────────▼──────────────────────────────┐
        │ Presentation/                                │  ← SwiftUI 视图、设计系统、AppModel
        │  DesignSystem · Screens · ViewModels         │
        └───────────────┬──────────────────────────────┘
                        │
        ┌───────────────▼──────────────────────────────┐
        │ Domain/  （纯 Swift，只 import Foundation/    │  ← 状态机、DSL、记忆、协议、值类型
        │           CoreGraphics/ImageIO）             │
        └───────────────▲──────────────────────────────┘
                        │ 实现 Domain 协议
        ┌───────────────┴──────────────────────────────┐
        │ Infrastructure/                              │  ← iCTRL 客户端/执行桥、LLM、ASR、
        │  ICTRL · Executors · LLM · ASR · Launcher ·  │     拉起器、历史文件存储、Keychain、
        │  Storage · LiveActivity · Audio              │     实时状态、静音音频保活
        └──────────────────────────────────────────────┘
```

依赖方向为 **App → Presentation → Domain ← Infrastructure**。`Presentation` 不直接构造 `Infrastructure` 具体类型，只在 `AppContainer` 中装配并注入；替换执行器/LLM/ASR/存储只需改 `AppContainer` 的默认参数或测试注入点。工程含 3 个 target：主 App `MiniSkydiveIOS`、Widget 扩展 `MiniSkydiveWidgets`（仅编译 `MiniSkydiveWidgets/` 与 `Shared/LiveActivity/`，不引入 App 其余源码）与单测 `MiniSkydiveIOSTests`；App 侧全部类型为 `internal`，测试通过 `@testable import MiniSkydiveIOS` 访问。

`Domain` 不允许依赖 UIKit/SwiftUI/AVFoundation/Observation，当前实际 import 只有 `Foundation`、`CoreGraphics`、`ImageIO`。

### 2.2 数据流（一次任务）

1. 指令只来自持续语音监听：用户轻点主页语音球开启语音 → `AppModel` 先经 `ICTRLServiceLauncher.ensureRunning` 确认 iCTRL 就绪（未运行则拉起并等待，见 2.8）→ 开始实时监听 → 识别到完整一句（`final`）且「识别到后立即开始任务」开启时，`AppModel.startTask(goal:origin:)` 以该句为目标校验输入与模型配置、清空上一轮状态、按需启动静音保活 → `SkydiveBrain.startTask(goal:)` 返回 `AsyncStream<BrainEvent>`（`startTask()` 仍保留为内部/测试入口，主页与侧边栏均无文字发送入口）。实时中间句（`partial`）在「说到一半提前执行」开启时按 1.5 步规则抢先启动或试探（`TaskOrigin.partialInstant` 等来源）；任务运行中到达的 `final` 按 barge-in 规则取代当前任务（见 P1）。
2. **`SkydiveBrain` 闭环**（`@MainActor`）：
   1. 校验 `settings.llm.isConfigured`；`maxSteps = min(max(settings.maxSteps, 2), 48)`。
   1.5 **零模型即时快路径与说到一半抢先执行（对齐 macOS 的 partial early action）**（`instantCommandsEnabled` 生产默认开启；语音侧受 `ASRSettings.earlyActionOnPartial` 控制，默认开启）：`InstantCommandMatcher.match(goal)` 识别整句单步指令——`打开/启动/open 某 App`（含中文/英文名，设置统一转 `open_url "App-Prefs:root"`）、显式 URL / 域名、回桌面 / 锁屏 / 等待——直接生成 `ActionCommand` 并交给执行桥立即执行（不截图、不调用模型、不进入慢校验），成功即产出 `.caption` + `.completed`（如“已打开备忘录”“已回到桌面”）；执行失败（如应用解析不到、`launch_app` 失败）或返回非 `.executed` 时把原因以可读警告步骤（`即时执行失败：…` / `即时快路径未完成：…（回落到模型流程）`）写入记忆（`[INSTANT ACTION FAILED]` / `[INSTANT ACTION NOT AVAILABLE]`）并回落到下面的模型闭环处理。复合/带后续步骤的指令（如“打开设置并查看 Wi-Fi”“打开微信给张三发消息”）不匹配，仍交给模型。**语音 partial 抢先**：实时识别到未结束的中间句时，若本句命中上述本地即时匹配，立即以 partial 文本启动任务（`partialInstant` 来源），后续 `final` 若与已执行意图一致（忽略标点/大小写/句末语气词，完成或运行中 8 s 内）则不重启、不重复打开；不同意图则用最终句取代。未命中本地即时匹配的非完整句，满足阈值（去标点长度首次 ≥5、后续 ≥3 且增量 ≥4、每句最多 3 次、过滤不完整前缀）时调用快模型做一次安全试探（`SkydiveBrain.speculativePartialStep`，提示词 `[MODE: FAST_ACTION] Trigger: partial_speech`）：只接受第一条 `say/open_app/open_url/click/double_click/scroll/wait`，不执行 `noop/type/press/right_click/drag/done`，成功/播报后才写入记忆并等待 250 ms；最终句到达时若试探仍在飞最多等 0.6 s，超时取消并按最终句正常启动；不同最终句会取代已执行动作并重置记忆。开启「说到一半提前执行」后，误触发/提前动作仍可在灵动岛或 App 内点停止；关闭该开关后仅本地整句即时匹配与正常流程生效（不发起 partial 试探，也不在 partial 阶段抢先启动）。
   2. 每轮：`screenshotSource.captureScreenshot()`（经 iCTRL `screenshot` RPC）→ 产出 `.screenshot` 供界面预览；若上一条执行的是点击类动作，对发给模型的那份副本用 `CrosshairRenderer` 画红色十字（CoreGraphics + ImageIO）。
   3. `ConversationMemory.appendUser(prompt, frame:)` 组装多模态消息（最近 6 张截图保留 base64，更早的降级为纯文本；超过 28 轮会压缩归档旧轮次）→ `buildOpenAIMessages()`。
   4. `OpenAICompatibleClient.streamFastAction` 发起快动作请求（对齐 macOS `src/skydive_agent/llm/client.py`，同一 `LlmSettings` 配置、按请求切换思考模式）：`stream:true, temperature:0.1, max_tokens:768, stream_options.include_usage:true`；一般服务附带 `chat_template_kwargs:{"enable_thinking":false}`，DeepSeek 模型在该 kwargs 内额外加 `thinking_mode:"chat"`（OpenAI 官方 / Gemini / OpenCode 等不支持的 host 两者都不附带），`LineActionParser` 逐行解析 FAST_ACTION 指令。`partial_speech` 安全试探复用同一快请求与 `streamFastAction`。
   5. 流式期间：覆盖层指令（`isOverlay`）只记一条 `.warning` 并忽略（同类去重）；`say` 播报为字幕；每个解析出的指令记一条 `.model` 步骤。
   6. 若整轮没有任何指令 → 把模型原文作为纯文字回答，字幕播报并完成。
   7. 执行循环：`noop/say/done` 不执行；`click/double_click/right_click` 走 `ICTRLExecutorBridge`（像素坐标 ÷ `scale` 换算为 point，并按开关屏点数钳制）→ 调 iCTRL `tap` / `double_tap` / `long_press`；同位置重复点击累计 2 次会升级为慢校验而不是死循环；点击后若紧跟 `type` 会在 300 ms 后同轮继续，否则 320 ms 后结束本轮；`type` 后若紧跟 `press enter/return/search` 160 ms 后同轮继续；`open_app/open_url` 重复调用会等待并升级慢校验；`drag/scroll/press` 执行后 420 ms 结束本轮。每条真实执行产出 `.action` 与 `.result`（失败为 `.error`，不终止任务，继续下一轮让模型看新截图）。执行桥返回 `.unsupported`/`.ignored` 的指令不算有效动作，计入“被忽略指令”；执行器抛错（如 `open_app` 的 `resolve_app`/`launch_app` 失败）**不再**被当成已执行成功，也不写入 `lastExecutedCmd`，而是记录为“执行失败”：把原因写入记忆（`[ACTION FAILED]`）让模型换一种方式，连续 3 次失败（`maxInvalidTurns`）则以 `.failed("连续 3 次动作执行失败（…），任务已停止")` 清晰结束，不进入慢校验。
   8. 收尾判定：`done` 且本轮无 UI 变更 → 完成；本轮成功变更只有 `open_app`/`open_url`/`press home` 且同轮带 `done`（无失败/被忽略指令）→ 直接完成，不做慢校验；本轮无 UI 变更且没有 `escalate` 时：有执行失败 → 按上条反馈模型并继续；仅 `wait` → 计一步后重新截图继续循环；只含被忽略/不支持指令（且无 `say`/`noop`/`done`）→ 视为无效输出，写入 `[INVALID OUTPUT]` 纠错提示并重试，连续 3 轮（`maxInvalidTurns`）则 `.failed("模型连续 3 轮只输出 iOS 不支持的指令（…），任务已停止")`，**不会**误显示为“已完成”；其余（`say`/`noop` 纯回复）→ 完成。
   9. 慢校验 / 慢规划：出现 `escalate` / 带 UI 变更的 `done`（简单启动类动作除外）/ 连续 6 步（`maxFastBurst`）时，重新截图 → `OpenAICompatibleClient.reflect` 发起慢思考请求（对齐 macOS：非流式、`temperature:0.2, max_tokens:6144, response_format:{"type":"json_object"}`；一般服务附带 `chat_template_kwargs:{"enable_thinking":true,"reasoning_effort":"low"}` 与顶层 `reasoning_effort:"low"`，DeepSeek 在 kwargs 内加 `thinking_mode:"thinking"` 且不发顶层 effort，不支持的 host 不发 kwargs/effort）；若返回的 `content` 为空但带 `reasoning_content`/`reasoning`，会追加 `[Completed reasoning excerpt]` + reasoning 末尾 2000 字补发一次关闭思考的 JSON 救援请求（`max_tokens:512`，stream=false）；仍无内容才报空响应 → `ReflectionDecision.parse` 宽松解析 JSON：`task_completed` → 完成；`!should_continue` → 输出计划并完成；否则带着 `next_action_plan`（有序里程碑计划 1–3 步）继续循环。`SLOW_REFLECT` 提示词要求低强度思考并按里程碑规划。
   10. 终止条件：`done`/纯文字回答/慢校验完成/达到最大步数（`.failed("已达到最大步数（N）")`）/连续 3 轮无效指令/连续 3 次执行失败/截图失败（`.failed("无法截取屏幕：…")`，直接使用 `error.localizedDescription` 区分未配对与 runner 未启动）/LLM 报错（`.failed("调用模型出错：…")`）/用户停止（`.stopped`）。
3. `AppModel` 消费事件流：更新 `phase`、`steps`、`caption`、`latestScreenshot`、顶部错误横幅，并把步骤、截图写入当前任务历史记录；终态时收尾历史记录（完成时间、结果摘要/错误/停止）并复位运行状态（开关开启时保持静音保活）。
4. 用户点灵动岛「停止任务」/ 轻点语音球关闭语音（任务运行中先停止任务）/ 语音新指令打断 → `SkydiveBrain.stop()` 取消在途 LLM 请求与任务、写入取消记忆、产出 `.stopped`；消费方取消迭代也会走同等清理；停止事件到达后若关闭语音时排队了 iCTRL 停止请求，再调用 RPC `config{stop_server:true}`。

### 2.3 iCTRL 协议要点

实现位于 `Infrastructure/ICTRL/ICTRLClient.swift` 与 `SecureEnvelope.swift`，时间常量：`/whoami` 5 s、`/pair` 100 s、`/rpc` 35 s；回环会话显式清空 `connectionProxyDictionary`（防止系统代理吞掉 `127.0.0.1` 请求）、不缓存、不可达时快速失败。

- **`GET /whoami`**：返回 `device_id`、`protocol_version`、`server_version`（数字或字符串都接受），用于判断 runner 是否可达与定位该设备的配对密钥。
- **`POST /pair`**：请求体 `{"client_name":"MiniSkydive","plain":true}`；`plain:true` 只被 iCTRL 接受来自 `127.0.0.1` 的请求，服务端会阻塞等待机主在通知中点击允许（最长等待 60 s 以上，客户端超时 100 s）。成功返回 32 字节密钥 `token`（hex）与 `expires`，App 侧计算 `tokenID = SHA256(K)` 前 4 字节 hex，把 `ICTRLTokenRecord` 存入 Keychain（service `ai.miniskydive.ios.ictrl-token`，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）。
- **`POST /rpc` v1 信封**：请求体 `{v:1, tok, ts, nonce, ct, tag}`；响应为 `{v:1, nonce, ct, tag}`（同一 nonce）。
  - 密钥派生：`K_enc_req = HMAC-SHA256(K, "ictrl-v1|enc-req" ‖ nonce)`，`K_enc_resp = HMAC-SHA256(K, "ictrl-v1|enc-resp" ‖ nonce)`，`K_mac = HMAC-SHA256(K, "ictrl-v1|mac" ‖ nonce)`。
  - 加密：PRF-CTR 流密码，密钥流块 `HMAC-SHA256(K_enc, nonce ‖ be32(i))`，`ct = plaintext XOR keystream`。
  - 认证：请求 `tag = HMAC-SHA256(K_mac, "v1" ‖ tok_4B ‖ be64(ts) ‖ nonce ‖ ct)`；响应 `tag = HMAC-SHA256(K_mac, "resp" ‖ nonce ‖ ct)`。先验 tag 再解密（encrypt-then-MAC），常量时间比较。
  - 防重放：服务端接受 `|ts - now| ≤ 120 s`；`ts_skew`、`401` / `auth_failed` / `bad_tag` 等会映射为中文可读错误，`401` 时清除本地设备 ID 缓存并提示重新配对；响应 nonce 必须与请求一致。
  - 错误映射：`404/连接拒绝/超时/网络不可用` → `runnerUnreachable`；`403 pair_denied` → `pairingDenied`；`429 pair_busy/pair_cooldown`（带 `retry_after`）→ `pairingBusy`；密封体内 JSON-RPC 错误码 `-32099` → `unauthorized`，`-32000` 且文案含 timeout/exceeded/queued → `serverTimeout`，含 “has NOT run yet” → `queued`；其他 → `rpcError`。
- **`screenshot`**：`params: {"scale": 2, "format": "jpeg"}`，响应 `data`（JPEG base64）、`pixel_width`、`pixel_height`、`scale`（缺省回退 2）、可选 `point_width/point_height`（按 `pixel / scale` 推导），构造成 `ScreenSnapshot`。
- **动作 RPC 映射**（`Infrastructure/Executors/ICTRLExecutorBridge.swift`）：

| App 动作 DSL（截图像素坐标） | iCTRL RPC（point 坐标） | 说明 |
|---|---|---|
| `click X Y` | `tap {x, y}` | `button=right` 时映射为 `long_press` |
| `double_click X Y` | `double_tap {x, y}` | |
| `right_click X Y` | `long_press {x, y}` | |
| `drag X1 Y1 X2 Y2` | `drag {from_x, from_y, to_x, to_y}` | 无起终点但有 `points` 时发 `drag {points:[{x,y}…]}` |
| `scroll X Y DX DY` | `swipe {direction, distance, x?, y?}` | 方向按 `|dy|≥|dx|` 取 up/down/left/right；距离 = `max(|dx|,|dy|)/scale` 钳制在 30 pt 与屏幕 80% 之间；起始点可选 |
| `type "…"` | `type {text}` | 空文本忽略 |
| `press enter/return/search` | `type {text:"", submit:true}` | 由 iCTRL 追加回车/搜索键 |
| `press home` / `press lock` / `press unlock` | `home` / `lock` / `unlock` | 其他按键 → `.unsupported` |
| `open_app "名称"` | 自带 App：直接 `launch_app {bundle_id}`；其他：`resolve_app {text, distance:3}` → `launch_app {bundle_id}` | 常见 iOS 自带 App（备忘录/相机/日历/地图/Safari 等，中英文别名）绕过 App Store 搜索直接按内置 bundle id 启动；`resolve_app` 结果优先“名称或名称主体（`-`/`(` 前）精确匹配（含中英文等价别名组：如微信 ↔ WeChat/Weixin、企业微信 ↔ WeCom/WorkWeChat、支付宝 ↔ Alipay、小红书 ↔ Xiaohongshu/RedNote、哔哩哔哩 ↔ bilibili、抖音 ↔ douyin 等，避免 iCTRL 目录把“微信”排在企业微信前面时误选）”→ 离线目录（built-in/learned）前缀匹配（如“携程”→“携程旅行”）→ 本机已验证（`installed_here`/`opened_here`）→ 离线目录条目，仅有模糊 App Store 结果时不启动并抛 `app_not_resolved`（“找不到应用：…”）；`launch_app` 返回 `-32000` 时映射为 `app_launch_failed`（“无法启动应用 …”），真人可见警告形如 `即时执行失败：open_app "X" → 执行失败（app_launch_failed）：无法启动应用 X：…，改用模型流程` |
| `open_url "https://…"` | `open_url {url}` | 空地址忽略 |
| `wait MS` | `wait {duration}` | 秒，钳制 0.05–10 s |
| `pen`/`marker`/`stroke`/`circle`/`ellipse`/`caption`/`label`/`move`/`escalate`、覆盖层指令 | 不发 RPC | 返回 `.unsupported`；`clear`、`noop`、`say`、`done` 返回 `.ignored`；步骤日志以 `.warning` 可见提示，不中断任务 |

坐标换算：`point = round(pixel / scale, 1)`，再钳制到 `[0, pointWidth] × [0, pointHeight]`（来自当前或上一张截图的 `scale` 与点尺寸，缺失时用默认 `scale=2`）。

### 2.4 后台保活

- `Config/Info.plist` 声明 `UIBackgroundModes: [audio]`。
- `SilentAudioKeeper`（`@MainActor @Observable`）：`AVAudioSession` 设为 `.playback` + `.mixWithOthers`（不抢占别的 App 音频、不接管 Now Playing），`AVAudioEngine` + `AVAudioPlayerNode` 循环调度 0.75 s 的全零 PCM buffer（单声道、跟随输出采样率、`player.volume = 0`，播完回调自动续播）。
- 生命周期恢复：监听 `interruptionNotification`（打断结束后重新激活并重启）、`routeChangeNotification`（路由变化后重配重启）、`mediaServicesResetNotification`（丢弃旧引擎重建）；失败写入 `lastError` 并自动重试（重试延迟 0.6 s / 1.0 s），`stop()` 后不再重试；幂等。
- 开关：设置页「静音音频后台保活」默认开启（`AppSettings.keepAliveEnabled = true`）；开启时开始任务/切后台自动确保运行，关闭后任务终态停止；语音录音/实时监听期间临时暂停，结束后恢复（实时监听本身依靠录音音频会话在后台继续识别，无需静音保活；任务执行期间监听保持运行，也不启动静音保活）；设置页可手动「测试开启/停止」并查看运行状态与错误。

### 2.5 液态玻璃界面

- `Presentation/DesignSystem/GlassSurface.swift`：统一玻璃表面修饰符 `glassSurface(...)` / `glassCapsule(...)`，全部带 `if #available(iOS 26.0, *)` 守卫。
  - **iOS 26+**：原生 Liquid Glass —— `glassEffect(_:in:)`（可选 `.tint` 与 `.interactive()`），胶囊形用 `Capsule` 形状，玻璃组用原生 `GlassEffectContainer(spacing:)` 包裹。
  - **iOS 17.4–18.x**：回退为 `.ultraThinMaterial` + 自适应半透明 tint 填充 + 发丝描边 + 顶部高光渐变 + 阴影，尽量贴近原生玻璃质感。
- `SkydiveTheme.swift`：浅色/深色自适应色板（珊瑚主强调色 + 靛蓝/琥珀/翡翠/玫红辅助，与 Android 默认墨迹色呼应）、圆角/间距/字号/阴影/动效 token；背景色 `SkydiveTheme.Backdrop.solid` 仅使用系统纯色（浅 `#F2F2F7` / 深 `#000000`）。
- `SkydiveComponents.swift`：`StatusPill`、`GlassCard`、`GlassButtonStyle`、`StepRow`、`CaptionBar`、`ScreenshotPreview`（含加载 shimmer 与空态）、`ErrorBanner`；prominent/destructive 按钮采用纯色强调背景 + 白描边 + 阴影，不再使用渐变。
- `SkydiveBackdrop.swift`：纯色极简背景（仅 `SkydiveTheme.Backdrop.solid`，无渐变、无光斑、无浮动装饰；深浅色跟随系统）。
- `VoiceOrbView.swift`：主页液态渐变语音球（详见 2.7）。

### 2.6 灵动岛 / 锁屏实时状态（Live Activity）

像 macOS 端底部悬浮窗一样，App 退到后台后在灵动岛（及锁屏横幅）展示当前状态；回到 App 即收起。

- **共享类型**：`Shared/LiveActivity/TaskActivityAttributes.swift` 与 `StopTaskLiveActivityIntent.swift` 同时编译进主 App 与 Widget 扩展。前者定义 `TaskActivityAttributes` 与 `ContentState`（`phase` / `headline` / `detail` / `goal` / `step` / `canStop` / `updatedAt` / `audioLevel`），只依赖 Foundation + ActivityKit；后者提供展开态「停止任务」按钮的 `LiveActivityIntent`（`StopTaskLiveActivityIntent`）与 App 共用的停止信号桥 `LiveActivityStopSignal`。
- **分层**：`Domain/Protocols/LiveActivityControlling.swift` 定义 `LiveActivityStatus`（`idle/listening/thinking/acting/completed/failed/stopped` 快照）与协议；`Infrastructure/LiveActivity/TaskLiveActivityController.swift` 用 ActivityKit 实现：`Activity.request` 创建、`Activity.update` 原地刷新（更新按调用顺序串行排队）、`Activity.end(.immediate)` 结束；启动时清理上次残留的活动；系统关闭「实时活动」或请求失败时静默忽略（只写 `lastError` 与系统日志 `subsystem=ai.miniskydive.ios, category=LiveActivity`），不影响主流程。
- **生命周期**：`AppModel.onScenePhaseChange`——`.inactive`（正切到主屏 / 锁屏 / 任务切到别的 App，仍属前台过渡态，是 ActivityKit 允许发起 Live Activity 的时机）按条件调用 `start`；`.background` 若应展示且尚未创建再兜底尝试一次；`.active` 立即 `end`。前台状态变化只更新已存在的活动，不会在前台开启。
- **展示条件（本轮更新，`AppModel.shouldPresentLiveActivity`）**：
  1. **任务运行中**：始终展示（无论语音是否开启）；到达终态后先停留约 1.2 s 展示「已完成 / 失败 / 已停止」，随后若语音未在监听则结束活动（不再显示灵动岛）；
  2. **语音会话活跃**（实时监听中 / 云端录音 / 启动中 / 转写收尾）：展示；语音开启时终态停留结束或用户继续说话后回到「聆听」；
  3. **语音关闭且无运行中任务**：不展示任何内容（若已有活动立即结束），因此「关闭语音后 App 退到后台不再出现灵动岛」；任务运行中轻点语音球关闭语音时，先停止任务，终态短暂停留后活动结束。
- **任务期间持续监听与完成后的无缝续听**：任务期间实时监听保持运行（见第 1 节 P1 语音输入），不暂停/恢复识别；任务执行中识别到新的一句会中止当前任务并开始新任务（`AppModel.handleLiveInstructionWhileRunning`）。任务到达终态时，若灵动岛正在展示或语音仍在监听，`AppModel` 先记下终态保持（`liveActivityTerminalHold`，默认 1.2 s）。保持期内灵动岛显示「已完成 / 任务失败 / 已停止」，到时自动刷新为「正在聆听…」（语音开启）或结束活动（语音关闭）；若用户在保持期内就开口，`partial` 事件会立即结束保持并切换到聆听文本；若保持期内识别到完整的一句（`final`），按空闲规则直接以该句开始新任务。
- **阶段映射**（`AppModel.liveActivityStatus`）：

| 阶段 | 触发状态 | 主文案 | 灵动岛紧凑态 |
|---|---|---|---|
| `listening` | 实时监听中（说明为实时中间文本 /「已识别：…」/ 自动开始提示）、云端录音中、启动麦克风中 | 正在聆听… / 正在录音… / 正在开启语音监听… | 波形图标 + 聆听（天蓝） |
| `thinking` | 任务运行中且没有待响应的动作（模型思考）、慢校验中、语音转写中、请求停止中 | 正在思考… / 正在验证结果… / 正在识别语音… / 正在停止… | 脑图标 + 思考（靛蓝） |
| `acting` | 最近一轮指令的 `.action` / `.result` 步骤尚未进入下一轮 `.model`（说明为动作原文） | 正在执行动作 | 点按图标 + 执行（珊瑚） |
| `completed` / `failed` / `stopped` | 任务终态；灵动岛先保持约 1.2 s 再切回聆听（说明为摘要 / 错误 / 已停止；未在监听时保留到回到 App 或重新开始监听） | 已完成 / 任务失败 / 已停止 | 勾 / 警告 / 停止图标（绿 / 玫红 / 琥珀） |
| `idle` | 后台待命（ASR 未启用、手动暂停监听且无任务） | 待命中 | 暂停图标 + 待命（灰） |

- **展开态「停止任务」按钮**：`ContentState.canStop` 只在任务运行中（`thinking` / `acting` 等运行分支）为 `true`，`ExpandedFooter` 据此显示「停止任务」按钮，其余阶段显示「点按打开」。按钮触发 `StopTaskLiveActivityIntent`（AppIntents `LiveActivityIntent`）：系统在 **App 进程内**后台执行 `perform()`，不把 App 切到前台；它调用 `LiveActivityStopSignal.requestStop()`（`NSLock` 保护的 `pendingStop` 标记 + `NotificationCenter` 通知 `ai.miniskydive.ios.liveActivity.stopTask`）。`AppModel` 初始化时以主队列 block 观察者监听通知 → `handleLiveActivityStopRequest()`：仅当本实例正在跑任务（`isRunning`）时消费一次待处理标记并调用 `stopTask()`（与 App 内停止按钮相同，写入「已请求停止任务」并产出 `.stopped`）；若请求到达时 App 尚未创建 `AppModel`，待处理标记由初始化时的新实例消费一次；无任务运行时收到信号直接忽略。App 与 `.appex` 的 `Metadata.appintents/extract.actionsdata` 由 Xcode 自动抽取（含 `StopTaskLiveActivityIntent`，`openAppWhenRun=false`）。
- **聆听动态语音波形**：`TaskActivityAttributes.ContentState` 新增 `audioLevel`（0…1，`LiveActivityStatus.audioLevel` 传入）。App 在后台聆听且灵动岛活动存在时，`AppModel.startVoiceLevelMonitor` 把 `voiceInputLevel` 量化为 4 档（0、1/3、2/3、1），以约 2.5 次/秒（有声音）/ 约 1 次/秒（安静时轻微起伏）的低频推送更新活动状态；**不会按 20 Hz 高频刷新**（Live Activity 由系统 Widget 机制渲染、系统会限制刷新频率与动画类型，无法像主页语音球那样 30 fps 跟随音量）。Widget 的 `ListeningWaveform`（4/5/3 根圆角竖条）用音量档位 + `updatedAt` 时间计算各条高度：有声音时波形明显增高、随更新起伏，安静时保持低幅轻晃，类似系统录音的视觉反馈；仅在 `listening` 阶段替换图标显示（灵动岛紧凑态/最小态、展开态左侧与锁屏横幅），其它阶段仍显示阶段图标。
- **界面**：`MiniSkydiveWidgets/TaskLiveActivityWidget.swift` 提供锁屏横幅（深色背景 + 图标/聆听波形 + 主文案 + 徽标 + 说明 + 目标行/步骤号，无按钮）与灵动岛（展开态：图标/聆听波形、主文案、说明、底部目标行 + `第 N 步` + 右侧按钮——任务运行中为「停止任务」，否则为「点按打开」；紧凑态：图标/聆听波形 + 2 字标签；最小态：图标/聆听波形）。点按按钮以外区域通过 `miniskydive://status`（`Config/Info.plist` 注册 `CFBundleURLTypes`，`RootView.onOpenURL` 刷新连接状态）回到 App，回到前台后活动自动结束。
- **配置**：`Config/Info.plist` 增加 `NSSupportsLiveActivities = true`；Widget 扩展 `Config/WidgetsInfo.plist` 声明 `NSExtensionPointIdentifier = com.apple.widgetkit-extension`，Bundle ID `ai.miniskydive.ios.widgets`。

### 2.7 语音球视觉与音量驱动

- **展示模型**：`Domain/Models/VoiceOrbState.swift` 定义 `VoiceOrbPhase`（`standby / starting / listening / thinking / acting / completed / failed / stopped`）与 `VoiceOrbPresentation`（`phase / title / detail`，`isAnimating` 仅进行中阶段为 `true`）；`AppModel.voiceOrbPresentation` 由「正在启动 iCTRL / 任务运行中思考与执行 / 语音开关与聆听 / 云端录音或转写 / 终态与保持期 / 前台待命」派生，主页只渲染这一份展示模型，不再展示连接状态卡、实时画面卡片、步骤列表或输入栏。
- **Metal 渲染（`VoiceOrbView` + `VoiceOrbMetalView`，无第三方依赖）**：
  - **运行时编译 MSL + `MTKView`**：`MetalOrbRenderer` 用 `MTLCreateSystemDefaultDevice()` 创建透明背景的 `MTKView`（30 fps、透明清屏、预乘 alpha 混合），通过 `device.makeLibrary(source:)` **运行时编译**内嵌的 MSL 着色器源码并缓存 `MTLRenderPipelineState`（因此不依赖构建期 Metal Toolchain）；全屏三角带 + 片元着色器按运行参数（时间、实时音量、阶段色板、流动/形变速度、是否活跃/是否有动态）程序化绘制整颗球。若设备无 Metal 或着色器编译失败，`VoiceOrbView` 自动回退到 `FallbackVoiceOrbView`（SwiftUI 渐变 + 高光），不会出现空白。
  - **片元着色器绘制内容**：天蓝色主体（左上亮白蓝 `highlight` → 中间天蓝 `mid` → 右下深蓝 `deep` 的对角渐变）+ 漂移的两团浅色液态光斑（fbm 域扭曲噪声 `orbFBM`）；白色液态丝带 / 焦散高光（沿流动纹理的柔和白色）；左上椭圆镜面高光 + 次级小亮点；底部深色内阴影、左侧柔光与体积感球面光照；左上亮 / 右下柔的玻璃边缘描边与贴边内环；球外光晕与 2 圈缓慢扩散的白色 / 天蓝声波环；聆听 / 启动时随音量增强的内部声波环、中心光晕与球面细密表面波。
  - **阶段色板与深浅色**：待命 / 启动 / 聆听 / 思考 / 执行为不同明度与偏向的天蓝色变体（配合白色高光，主体改为天蓝 + 白色）；完成（翡翠绿）、失败（玫红）、停止（灰紫）保留语义色系。颜色通过 `Color(lightHex:darkHex:)` 跟随系统深浅色，`MetalVoiceOrbView` 用当前 `colorScheme` 解析 `UITraitCollection` 后传给着色器。
  - **中心图形（SwiftUI `Canvas` 叠加 + 图标）**：待命波形图标；聆听 / 启动的中心 5 根白色圆角波形条（高度随实时音量明显抬升、叠加多频波动，外层白色柔光随音量增强）；思考的 3 颗缓慢旋转呼吸点；执行的 `hand.tap`、完成勾、失败感叹号、停止方块（白色带阴影）。
- **动效**：
  - 待命：多频叠加的缓慢呼吸（约 7 秒周期）+ 极慢光斑 / 液态流动；
  - 聆听 / 启动：自然唤醒——呼吸稍快、光斑与边界形变更活跃；真实输入音量（`speechLevel`）放大呼吸幅度、整体追加最多约 2.6% 的体积脉动、液态边界形变（活跃时基础形变随音量 ×(0.78+0.48×音量)）、球面表面波、内部声波高光、外圈白色声波环亮度/扩散，并直接拉高中心波形条与柔光；
  - 状态切换：色板与图形通过 `.animation(SkydiveTheme.Motion.standard, value: phase)` 平滑过渡，按压有轻微 scale 反馈；
  - 终态：静止的单色系液态球与状态图标（MTKView 暂停并只绘制一帧静态图）；
  - 无障碍：开启「减弱动态效果」时 `TimelineView` 暂停、MTKView 切换为按需单帧静态渲染（`motion = 0`、`time = 0`，所有动态与声波关闭）；VoiceOver 标签为「语音球」，value 为阶段与标题，hint 提示轻点开启/停止。
- **实时音量链路**：`LiveSpeechRecognizing.audioLevel`（协议扩展默认 0；`LiveSpeechRecognizer.normalizedAudioLevel(rms:)` 将 RMS 做对数（dB）映射：约 -52 dB→0、-14 dB→1，正常说话 RMS≈0.02 即可落在中段；`BufferRequestBox.append` 在音频线程每帧计算，**换句 / 两句空档也持续更新**，带起音快 / 释放慢平滑，只在整段会话 `teardown` 时归零）→ `AppModel` 监听期间以 20 Hz 采样并二次平滑（上升系数 0.60 / 回落 0.28）写入 `voiceInputLevel` → `HomeScreen` 传给 `VoiceOrbView(speechLevel:)`；后台聆听时 `AppModel.pushVoiceLevelToLiveActivityIfNeeded()` 把音量量化 4 档后约 2.5 次/秒（有声音）/ 约 1 次/秒（安静）低频推送到灵动岛波形；监听停止、失败、取消或重置时停止采样并归零。之前音量不明显的原因与修复：旧实现在换句（`swap` / `endCurrentRequest`）时会清零电平、线性 `rms*9` 映射偏小且缩放/波动幅度过小；现已改为连续对数映射、换句不清零，并放大球体形变、脉动、声波环与波形条的响应。

### 2.8 iCTRL 自动拉起与语音联动

- **协议与实现**：
  - `Domain/Protocols/ICTRLServiceLaunching.swift`：`ICTRLServiceLaunching`（`isLaunching` / `onLaunchingChanged` / `ensureRunning(baseURL:autoLaunch:)`）、`ICTRLServiceProbing`、`ICTRLURLOpening`、`ICTRLLaunchOutcome`（`ready(status, launched)` / `failed(status, failure)` / `notAttempted(status)`）、`ICTRLLaunchFailure`（`notInstalled` / `launchFailed(String)` / `timedOut`）；
  - `Domain/Services/ICTRLServiceLauncher.swift`：纯逻辑服务，注入 `probe`、`opener`、`Configuration(launchURL: ictrl://start?callback=miniskydive://ictrl, pollInterval: 0.5, readyTimeout: 12)`、时钟与睡眠器；同一时刻仅一个进行中拉起（`ensureInFlight`），支持 Task 取消；
  - `Infrastructure/Launcher/SystemICTRLURLOpener.swift`：`SystemICTRLURLOpener`（`UIApplication.shared.canOpenURL/open`）与 `ICTRLClientProbeAdapter`（复用 `ICTRLClient` 探测 `/whoami`，已配对时校验 token）。
- **拉起流程（`ensureRunning`）**：探测 `/whoami` → 非 `runnerNotRunning` 直接 `.ready(launched: false)`；`autoLaunch == false` 返回 `.notAttempted`；`canOpen(launchURL)` 为 false → `.notInstalled`；打开 URL 失败 → `.launchFailed`；成功后立即探测一次并每 0.5 s 轮询，直到就绪（`.ready(launched: true)`）或 12 s 超时（`.timedOut`）；取消返回 `.notAttempted`。`Info.plist` 的 `LSApplicationQueriesSchemes` 包含 `ictrl`。
- **语音球开启（`startVoiceFromOrb` → `beginVoiceICTRLPreparation`）**：仅在「随语音球自动启停 iCTRL」开启、App 前台时先置 `isStartingVoice`（语音球显示「正在启动 iCTRL…」/「正在拉起 iCTRL 服务，请稍候」，底部状态胶囊同步显示），`ensureRunning(autoLaunch: true)` 就绪后才开始监听/录音；若语音识别尚未启用则自动启用并保存。失败时语音保持关闭并写入可见引导：
  - 未安装 / 无法打开 `ictrl://`：提示安装并打开 iCTRL、挂载 DDI 后重试，或侧边栏手动启动；
  - 打开失败：显示系统错误详情并提示手动打开；
  - 超时：提示打开 iCTRL 挂载开发者镜像（DDI）、确认服务已启动、设备保持解锁后重试；
  - 拉起期间再次点击语音球：取消拉起任务与等待，语音回到关闭待命。
- **语音球关闭（`stopVoiceFromOrb`）**：立即取消拉起/监听/录音并关闭语音；若任务正在运行，置 `pendingICTRLStopAfterTask` 并调用既有 `stopTask()`，等任务 `.stopped` 事件收尾后由 `flushPendingICTRLStopIfNeeded()` 触发停止 iCTRL；无运行任务时立即触发。`scheduleStopICTRLAfterVoiceStop()`：仅当已配对时发 RPC `config{stop_server: true}`，成功后本地标记 `runnerNotRunning` 并结束灵动岛；未配对忽略；失败仅给出非阻塞 warning「已关闭语音，但停止 iCTRL 服务失败…」，不切换语音球失败态。任务正常完成/终止回到聆听时 iCTRL 保持运行。
- **App 生命周期**：启动与回前台只调用 `refreshStatus()` 探测 `/whoami`（不自动拉起、不自动开启监听，主页初始为静止待命）；`onOpenURL` 同样只刷新连接状态。
- **侧边栏手动控制（`SettingsPanel`）**：保留「随语音球自动启停 iCTRL」开关（绑定 `AppSettings.autoLaunchICTRLEnabled`，默认 `true`，旧设置 JSON 缺字段时默认 `true`；关闭后语音开关不再拉起/停止 iCTRL）、「启动 iCTRL / 重新连接 iCTRL」（`startOrReconnectICTRL`：强制 `autoLaunch: true`，期间显示「正在启动 iCTRL…」）、「检查连接」（`refreshStatus`）、「停止 iCTRL」（`stopICTRLManually`：未配对/未运行给出提示；已配对发 `config{stop_server:true}` 并在服务卡显示启动中/停止中状态）。

### 2.9 任务历史持久化与详情页

- **模型（`Domain/Models/TaskHistory.swift`）**：`TaskHistoryRecord`（id、goal、startedAt、endedAt、outcome、finalMessage、steps、screenshots）、`TaskHistoryStep`（序号、类型 user/model/action/result/warning/error/info、文本、时间戳）、`TaskHistoryScreenshot`（序号、相对文件名、像素尺寸、时间戳）、`TaskOutcome`（`running` / `completed(summary)` / `failed(message)` / `stopped` / `interrupted`，含状态标题、图标、颜色）。
- **存储（`Infrastructure/Storage/FileTaskHistoryStore.swift`）**：
  - 目录：`Library/Application Support/MiniSkydive/TaskHistory/`，索引 `history.json`（JSON 数组，按开始时间倒序，最多保留 40 条，原子写入），截图存 `screenshots/<taskID>/<sequence>-<随机>.jpg`；
  - 每任务最多保留最近 6 张截图（淘汰最早文件），截图按最长边 ≤ 900 px 缩放后 JPEG 压缩写入（串行后台队列，不阻塞主线程）；记录淘汰/删除/清空同步清理截图目录；
  - `TaskHistoryStoring` 协议注入（`AppContainer` 默认 `FileTaskHistoryStore()`；测试用 `InMemoryTaskHistoryStore`）。
- **写入时机**：任务开始时创建 `running` 记录；每条步骤/结果/错误实时追加并持久化；新截图保存为证据；到达 `completed/failed/stopped` 时写入结束时间、结果与最终说明；barge-in、清空会话、停止任务等路径都走统一收尾，保证所有终态都落盘。App 启动时把上次残留的 `running` 记录恢复为 `interrupted`（「已中断」）。
- **删除 / 清空**：侧边栏记录页支持单条删除与清空全部历史；详情页右上角可删除非运行中记录。
- **界面**：侧边栏「历史」页展示当前会话（实时画面、阶段、步骤、清空当前会话）与历史任务列表（运行中置顶并随任务实时更新）；点按进入全屏详情页（`TaskHistoryDetailScreen`），展示状态、指令、开始时间、耗时、步骤数、完成结果 / 失败原因 / 停止说明、步骤时间线、截图证据（点击放大）与运行中任务的实时步骤/截图；返回回到侧边栏。

### 2.10 本轮优化接线（已验证）

- **partial 即时抢先稳定窗口**：`AppModel.partialInstantStabilityWindow = 0.4 s`（同候选不重置计时）；残缺 App 名（「打开美/备/浏」等）不触发，候选增长/变化时取消旧排期并按新候选重新计时；`final` 立即取消排期并执行且只启动一次，同一意图最终句去重不重复打开；即时执行失败回落到模型流程且不产生完成假象，最终句仍可重试。相关审计：`speculative.partial` 的 `partial_instant_scheduled` / `partial_instant_cancelled` / `partial_instant_triggered` / `preempt_deduped_by_final`。
- **可观测指标与审计落盘**：`SkydiveBrain` 改用 `LlmService` 协议要求上的 `streamFastActionMeasured` / `reflectMeasured` / `lastCallMetrics`（具体客户端与测试替身实现可被存在类型动态分派）；每轮模型指标（TTFT / 首行 / payload / 图片数 / token 用量 / 错误）、截图 RPC 与解码耗时、动作 RPC 耗时与 `settle` / `page_check`、慢校验决策/trigger/plan/耗时经 `BrainEvent.turnMetric` 写入 `TaskHistoryRecord.turns`，并派发 `model.call` / `reflect.decision` 审计；任务开始写入 `configSnapshot`（模型、max_tokens、温度、图片/保留策略、提示词哈希等），**不含 API key**。旧版 `history.json` 缺少新字段时解码为 nil 并兼容读回。
- **iCTRL 就绪、防抖与在途动作串行化**：`startTask` 前异步 `ensureRunning`，准备期间显示「正在启动 iCTRL…」，就绪后才启动 brain；未安装/打开失败/超时给出清晰引导并把历史收尾为 `.failed`（不再进入 0.04 s 截图失败）；`stop` / 新任务 / barge-in 可取消准备。`ICTRLServiceLauncher.ensureRunning` 为 single-flight（并发共享一次拉起与结果，单个调用方取消不影响其它等待者，全部取消才中止）。关闭语音后停服延迟 0.45 s 合并，重新开语音/新任务取消待停服，运行中不 `stop_server`。`ICTRLExecutorBridge` 保证同一时刻仅一个动作 RPC 在途：截图/新动作等待上一动作（默认上限 2.5 s / 4 s，超时 `action_busy` 提示「等待上一动作结束」），动作 RPC 在非结构化 Task 中跑完以准确释放门锁；`stopTask` / barge-in 记录 `action.cancelled` / `task.barge_in`（含 `in_flight_action`）并丢弃迟到结果；手动/语音停服前等待在途动作（默认上限 `AppModel.ictrlStopWaitActionTimeoutMs = 4000 ms`）并写 `ictrl.wait_action` / `ictrl.stop` 审计。
- **语音审计、置信度与支付确认守卫**：`LiveSpeechRecognizing` 的置信度 / 诊断事件 / `contextualStrings` 提升为协议要求（真实识别器与假识别器均动态生效）；partial/final 写入 `asr.partial` / `asr.final`（脱敏前 24 字摘要、字数、置信度、耗时、来源、trigger），解析文本不落原文。partial 快模型试探记录 `attempt` / `outcome`（候选摘要、决策、耗时、截图/动作耗时、模型指标、错误、提交/取消），noop/无动作/失败不写记忆；final 到达在途试探最多等 0.6 s 后取消并记录 `final_wait` / `timeout_cancelled`。低置信度支付词、裸确认且上一轮助手在询问支付时，不直接启动任务而先复述确认（`payment.guard` 审计），清空被拦文本避免与下一句拼接；高置信度明确「确认支付」才记录 `payment.confirm` 并把一次性 `confirmedPayment` 传给 Brain/W1 支付闸门；高置信度普通指令不误拦。
- **慢校验帧、跨任务记忆与旧结算页防护**：`BrainEvent.verificationScreenshot` 以 `role=verification` 落盘慢校验帧，默认保留原分辨率证据到 `originals/`，独立于 6 张决策帧上限保留（最多 12 张，可配置），不替换 `latestScreenshot`；反思轮与 `reflect.decision` 审计记录 `verifyScreenshotRef` / `verifyScreenshotSeq`。普通截图走新存储接口记录实际存档/原图尺寸。`startTask` 调用 `brain.memory.beginNewTask(goal:)` 插入 `[NEW TASK]` 边界并降级上一任务截图为文本占位，保留跨任务文本；旧结算页场景结合 `PaymentGuard` 的旧任务提示与界面敏感按钮拦截生效。
- **验证与文档**：全量 `Executed 628 tests, with 0 failures`、`** TEST SUCCEEDED **`、`** BUILD SUCCEEDED **`；动作等待与自适应策略及**真机验证步骤**见 [docs/action-wait-policy.md](docs/action-wait-policy.md)，模型快决策指标口径与 A/B 调参方案见 [docs/llm-tuning-ab-plan.md](docs/llm-tuning-ab-plan.md)；本轮尚未在真机复测的项目与步骤见 [第 7 节](#7-已知限制与未验证项) 中的「本轮优化接线真机验证步骤」。

## 3. 目录结构

```text
ios/
├── project.yml                         XcodeGen 工程定义（App target + Widget 扩展 target + 单测 target + scheme，syncedFolder 同步源码）
├── Config/Info.plist                   真实 Info.plist（后台音频、麦克风/语音识别说明、实时活动开关、URL scheme、ATS 回环例外、竖屏、显示名）
├── Config/WidgetsInfo.plist            Widget 扩展 Info.plist（widgetkit-extension 扩展点）
├── Shared/LiveActivity/
│   ├── TaskActivityAttributes.swift    主 App 与 Widget 扩展共享的 Live Activity 属性/内容状态
│   └── StopTaskLiveActivityIntent.swift 展开态「停止任务」按钮（LiveActivityIntent）与停止信号桥
├── MiniSkydiveWidgets/
│   ├── MiniSkydiveWidgetsBundle.swift  Widget 扩展入口（WidgetBundle）
│   └── TaskLiveActivityWidget.swift    灵动岛（紧凑/展开/最小）与锁屏横幅视图

├── Scripts/
│   ├── build.sh                        构建脚本（xcodebuild build；支持 DESTINATION / DERIVED_DATA 环境变量）
│   └── test.sh                         测试脚本（xcodebuild test；同上）
├── MiniSkydiveIOS.xcodeproj/           xcodegen 生成并提交的 Xcode 工程（含共享 scheme）
├── MiniSkydiveIOS/
│   ├── App/                            入口（@main）、RootView、AppContainer（依赖装配/DI）
│   ├── Presentation/
│   │   ├── DesignSystem/               设计 token、玻璃表面、通用组件、纯色背景、VoiceOrbView（液态渐变语音球）
│   │   ├── Screens/                    HomeScreen（语音球主页）、SidebarView、SettingsPanel、RecordsPanel、AboutPanel、TaskHistoryDetailScreen
│   │   └── ViewModels/                 AppModel（@Observable 全局状态与动作）、SidebarState、SettingsEditor
│   ├── Domain/
│   │   ├── Models/                     ActionCommand、ScreenSnapshot、ChatMessage、ReflectionDecision、AppSettings、BrainModels、AutomationModels、VoiceOrbState、TaskHistory
│   │   ├── Protocols/                  LlmService、ASRService、LiveSpeechRecognizing（含 audioLevel）、LiveActivityControlling、ScreenshotSource、AutomationExecutor、SettingsRepository、ICTRLClientProtocol、ICTRLServiceLaunching、TaskHistoryStoring
│   │   ├── Services/                   ICTRLServiceLauncher（iCTRL 探测/拉起/轮询/超时/取消状态机）
│   │   ├── Parsing/                    ActionParser / LineActionParser（动作 DSL 词法与流式按行解析）
│   │   ├── Memory/                     MobilePrompts（系统提示词）、ConversationMemory（多模态记忆与压缩）
│   │   ├── Engine/                     SkydiveBrain（FAST_ACTION / SLOW_REFLECT 闭环状态机）
│   │   └── Imaging/                    CrosshairRenderer（CoreGraphics/ImageIO 画十字标记）
│   ├── Infrastructure/
│   │   ├── ICTRL/                      SecureEnvelope（v1 信封）、ICTRLTokenStore（Keychain）、ICTRLClient（whoami/pair/rpc）
│   │   ├── Executors/                  ICTRLExecutorBridge（截图源 + 动作执行器 + 坐标换算）
│   │   ├── LLM/                        OpenAICompatibleClient（SSE 流式 / reflect）、LlmError
│   │   ├── ASR/                        LiveSpeechRecognizer（实时持续监听 + 音量电平）、SystemSpeechASRClient（单次文件转写）、OpenAICompatibleASRClient（multipart 转写）、RoutingASRClient（按 provider 分派）、ASRError
│   │   ├── Launcher/                   SystemICTRLURLOpener、ICTRLClientProbeAdapter
│   │   ├── Storage/                    KeychainSettingsStore、FileTaskHistoryStore（历史与截图文件持久化）
│   │   ├── LiveActivity/               TaskLiveActivityController（ActivityKit 实时状态：请求/更新/结束、残留清理）
│   │   └── Audio/                      SilentAudioKeeper（后台保活）、VoiceRecorder（语音输入录音）
│   ├── Resources/Assets.xcassets/      App 图标与强调色
├── docs/screenshots/                   模拟器产品截图（待命/聆听/iCTRL 启动与失败/侧边栏/详情，深浅色）
└── MiniSkydiveIOSTests/
    ├── DomainTests/                    ActionParser、ConversationMemory、CrosshairRenderer、ReflectionDecision、SkydiveBrain、ASRSettings
    ├── ICTRLTests/                     SecureEnvelopeVector（Python 交叉向量）、ICTRLClient、ICTRLExecutorBridge
    ├── LLMTests/                       LlmClientStream、LlmClientReflect、ASRClient、SystemSpeechASRClient、LiveSpeechRecognizer、URLResolution、SettingsStore、TaskHistoryStore
    └── AppTests/                       AppModelStatus、AppModelTask、AppModelVoice、AppModelLiveVoice、AppModelLiveActivity、SilentAudioKeeper、VoiceOrb、ICTRLAutoLaunch、TaskHistory、SidebarAndSettings
```

## 4. 扩展点

- **新增执行器 / 截图源**：在 `Infrastructure/` 下实现 `ScreenshotSource`（`captureScreenshot() async throws -> ScreenSnapshot`）与/或 `AutomationExecutor`（`execute(_:snapshot:) async throws -> ActionOutcome`），然后在 `AppContainer.init` 传入（或替换默认的 `ICTRLExecutorBridge`）。不支持的动作请返回 `.unsupported`/`.ignored`，只有真实失败才抛错。`AppContainer` 的 `baseURLProvider` 实时读取 `SettingsBox`，设置页改地址无需重建。
- **新增 LLM 服务**：实现 `LlmService`（`streamFastAction` 返回 `AsyncThrowingStream<String, Error>`、`reflect` 返回 `ReflectionDecision`、`cancelActiveCall()` 可取消在途请求），在 `AppContainer` 的 `llm:` 参数替换。
- **新增 ASR 服务**：一次性的文件转写实现 `ASRService`（`transcribe(audio:filename:settings:) async throws -> String`），在 `AppContainer` 的 `asr:` 参数替换（默认 `RoutingASRClient`，按 `ASRSettings.provider` 在 iOS 自带与 OpenAI 兼容之间分派）；实时流式监听实现 `LiveSpeechRecognizing`（`start(language:onEvent:)` / `finish()` / `cancel()`，事件 `partial/final/failed/ended`），在 `AppContainer` 的 `liveSpeech:` 参数替换（默认 `LiveSpeechRecognizer`）。
- **替换实时状态（灵动岛 / 锁屏）实现**：实现 `LiveActivityControlling`（`isActive` / `start(status:)` / `update(status:)` / `end()`），在 `AppContainer` 的 `liveActivity:` 参数替换（默认 `TaskLiveActivityController`）；`AppModel` 只组装 `LiveActivityStatus` 快照，不直接接触 ActivityKit。
- **新增设置项**：在 `Domain/Models/AppSettings.swift` 增加字段（`Codable` 需用 `decodeIfPresent` + 默认值兼容旧数据），在 `AppModel.saveSettings` 做清洗/钳制，在 `Presentation/Screens/SettingsPanel.swift` 增加对应玻璃卡片组，并在 `SettingsEditor` 提供绑定/提交方法；如需在主页展示，在 `AppModel` 增加计算属性（如 `voiceOrbPresentation`）。
- **替换 iCTRL 拉起策略**：实现 `ICTRLServiceLaunching`（`ensureRunning(baseURL:autoLaunch:)` / `isLaunching` / `onLaunchingChanged`），在 `AppContainer` 的 `ictrlLauncher:` 参数替换（默认 `ICTRLServiceLauncher(probe: ICTRLClientProbeAdapter, opener: SystemICTRLURLOpener)`）；深度链接地址、轮询间隔与超时可在 `ICTRLServiceLauncher.Configuration` 调整。
- **替换任务历史存储**：实现 `TaskHistoryStoring`（`load/save/delete/clear/screenshotData/saveScreenshot`），在 `AppContainer` 的 `historyStore:` 参数替换（默认 `FileTaskHistoryStore()`，单测用内存实现）。
- **未来扩展方向**：
  - iOS 26+ 新 Speech API（`SpeechAnalyzer` / `SpeechTranscriber`）：可在 `SystemSpeechASRClient` 内用 `if #available(iOS 26.0, *)` 分支替换 `SFSpeechRecognizer`，其余调用方不变；离线本地 ASR（SenseVoice / sherpa-onnx）同样只需新增 `ASRService` 实现并在路由中接入。
  - 多指手势 / 捏合 / 直接返回键：iCTRL 当前没有对应 RPC，需要 fork iCTRL（Apache-2.0）新增方法后在 `ICTRLExecutorBridge` 补映射。
  - 灵动岛更多交互按钮（如确认/取消）：沿用 `StopTaskLiveActivityIntent` + `Shared/LiveActivity` 信号桥模式新增 `LiveActivityIntent` 即可（在 App 进程内执行，不切前台）；当前已提供「停止任务」。
  - `screen_text` / `page_source` 辅助观察：iCTRL 已提供 OCR 文本与无障碍树 RPC，可在 `ScreenshotSource` 旁新增观察协议，把结构化屏幕文本并入提示词或在找不到坐标时兜底。
  - 多机 / 远程访问：当前仅支持本机回环 `127.0.0.1:8200`，`plain:true` 配对也仅回环可用；远程访问开关在 iCTRL 侧默认关闭，如未来支持需改用 X25519 `pub` 配对并注意网络安全。
  - 语音球视觉扩展：当前已用 `VoiceOrbMetalView` 的运行时编译 MSL + `MTKView` 绘制液态渐变、光斑、形变与声波（无 Metal 时回退 SwiftUI `FallbackVoiceOrbView`）；如需更强的流体折射，可在现有片元着色器上追加多通道/离屏模糊，保持现有 `VoiceOrbPalette` 与 `speechLevel` 驱动接口即可，不影响 `VoiceOrbPresentation` 与测试。

## 5. 构建与测试

### 环境要求

- macOS + Xcode（实测 **Xcode 27.2 / Build 27B52**，iOS 27.2 模拟器运行时）。
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`（实测 2.49.1；`project.yml` 使用 `type: syncedFolder`，要求 Xcode 16+）。
- 零第三方依赖：无 `Package.swift` / `Package.resolved` / SPM 配置，全部使用系统框架（SwiftUI、Observation、Foundation、CryptoKit、Security、AVFoundation、CoreGraphics、ImageIO）。

### 生成工程

```bash
# 在仓库根目录执行
xcodegen generate --spec ios/project.yml --project ios
```

`project.yml` 对 `MiniSkydiveIOS/` 与 `MiniSkydiveIOSTests/` 使用 `syncedFolder`：在 Xcode 16+ 下新增/删除源文件一般无需重新生成工程；若修改 `project.yml`、scheme 或 build settings，再重新执行上面的命令。

### 模拟器

实测使用的模拟器为 `MiniSkydive-iPhone17`（iOS 27.2）。若本机没有，可创建：

```bash
# 查看可用运行时与机型
xcrun simctl list runtimes
xcrun simctl list devicetypes | grep -i iphone

# 创建一个 iPhone 17（iOS 27.2 运行时）模拟器
xcrun simctl create MiniSkydive-iPhone17 com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-27-2
```

### 脚本与直接命令

```bash
# 1) 脚本（默认 DESTINATION=platform=iOS Simulator,name=MiniSkydive-iPhone17，DERIVED_DATA=/tmp/dd-miniskydive-ios）
ios/Scripts/build.sh
ios/Scripts/test.sh

# 2) 自定义模拟器 / 派生数据目录
DESTINATION='platform=iOS Simulator,name=MiniSkydive-iPhone17' DERIVED_DATA=/tmp/dd-final ios/Scripts/build.sh
DESTINATION='platform=iOS Simulator,name=MiniSkydive-iPhone17' DERIVED_DATA=/tmp/dd-final ios/Scripts/test.sh

# 3) 等价的直接 xcodebuild 命令（在仓库根执行）
xcodebuild -project ios/MiniSkydiveIOS.xcodeproj -scheme MiniSkydiveIOS \
  -destination 'platform=iOS Simulator,name=MiniSkydive-iPhone17' \
  -derivedDataPath /tmp/dd-final clean build

xcodebuild -project ios/MiniSkydiveIOS.xcodeproj -scheme MiniSkydiveIOS \
  -destination 'platform=iOS Simulator,name=MiniSkydive-iPhone17' \
  -derivedDataPath /tmp/dd-final test
```

`build.sh` / `test.sh` 会先 `cd` 到仓库根再调用 `xcodebuild`，额外参数原样透传（例如 `ios/Scripts/test.sh -only-testing:MiniSkydiveIOSTests/ICTRLTests/ICTRLClientTests`）。

### 签名说明

- **模拟器**：`project.yml` 使用手动签名 `CODE_SIGN_STYLE: Manual`、`CODE_SIGN_IDENTITY: "-"`（ad-hoc），`DEVELOPMENT_TEAM` 为空。ad-hoc 签名在模拟器上可用，Keychain 读写（设置与 iCTRL 配对密钥）正常，无需开发者账号。
- **真机**：在 Xcode 中打开 `ios/MiniSkydiveIOS.xcodeproj`，为 `MiniSkydiveIOS` target 选择自己的 Development Team 与唯一 Bundle ID（免费账号也可），或命令行覆盖：`xcodebuild ... DEVELOPMENT_TEAM=YOURTEAMID -allowProvisioningUpdates`。免费 Apple 账号的签名 7 天过期，需要在 Xcode / 侧载工具里续签；付费开发者账号按 Apple 证书有效期。

### 实测验证结果（2026-12-27，Xcode 27.2 / iOS 27.2 模拟器 iPhone 17）

> 说明：并行工作期间共享模拟器 `MiniSkydive-iPhone17` 曾被其他任务删除；语音球 UI 的构建、截图与首轮全量单测在临时新建的隔离 iPhone 17 模拟器 `MiniSkydive-VoiceUI-Shots`（`com.apple.CoreSimulator.SimDeviceType.iPhone-17` + iOS 27.2 运行时）上完成，随后重新创建 `MiniSkydive-iPhone17` 并继续用脚本默认 `DESTINATION` 验证。**rebase 到 main（PR #4）之后**：在重建后的共享模拟器 `MiniSkydive-iPhone17`（UDID `37D9572F-5975-4133-997B-5CE884E22459`）上构建成功并执行全量单测：`Executed 442 tests, with 0 failures (0 unexpected)`、`** TEST SUCCEEDED **`，共 33 个测试类（DomainTests 106、ICTRLTests 103、LLMTests 66、AppTests 167），无跳过测试。**本轮（Metal 语音球 / 侧边栏手势与历史 tab / 灵动岛聆听波形 / 音量联动）之后**：同一模拟器全量单测 `Executed 447 tests, with 0 failures (0 unexpected)`、`** TEST SUCCEEDED **`（33 个测试类：DomainTests 106、ICTRLTests 103、LLMTests 76、AppTests 162），无跳过测试。

| 检查项 | 命令 / 方法 | 结果 |
|---|---|---|
| 构建 | `DESTINATION='platform=iOS Simulator,id=…' DERIVED_DATA=/tmp/dd-voice-ui ios/Scripts/build.sh` | `** BUILD SUCCEEDED **` |
| 全量单元测试（本轮优化接线最新，2026-12-28） | `DESTINATION='platform=iOS Simulator,id=9E2F6E18-168A-4359-B2EE-CBAC119FA9F0' DERIVED_DATA=/tmp/dd-opt-w3 ios/Scripts/test.sh` | `Executed 628 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **`，无跳过测试 |
| 全量单元测试（上一基线） | `DESTINATION='platform=iOS Simulator,id=37D9572F-5975-4133-997B-5CE884E22459' DERIVED_DATA=/tmp/dd-voice-ui ios/Scripts/test.sh` | `Executed 447 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **`，无跳过测试 |
| 全量单元测试（rebase 后） | 同上（上一提交） | `Executed 442 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **` |
| 全量单元测试（rebase 前语音球基线） | 同上（旧提交） | `Executed 387 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **` |
| 构建产物 Info.plist | `plutil -p …/MiniSkydiveIOS.app/Info.plist` | `CFBundleIdentifier = ai.miniskydive.ios`、`MinimumOSVersion = 17.4`、`CFBundleDisplayName = MiniSkydive`、`UIBackgroundModes = [audio]`、`NSSupportsLiveActivities = true`、`CFBundleURLTypes` 含 `miniskydive`、`LSApplicationQueriesSchemes = [ictrl]`、`NSMicrophoneUsageDescription` 与 `NSSpeechRecognitionUsageDescription` 存在、`NSAppTransportSecurity` 含 `NSAllowsLocalNetworking = true` 及 `127.0.0.1`/`localhost` 的 `NSExceptionAllowsInsecureHTTPLoads = true` |
| Domain 依赖边界 | `grep -rhn "^import " ios/MiniSkydiveIOS/Domain \| sort -u` | 仅 `CoreGraphics`、`Foundation`、`ImageIO`（`ICTRLServiceLauncher`、`TaskHistory` 等新类型也保持纯 Swift） |
| Liquid Glass 守卫 | `grep -rn "if #available(iOS 26" ios/MiniSkydiveIOS` + `grep -rn "glassEffect" …` | 保留 `if #available(iOS 26.0, *)` 守卫；`glassEffect` 用于卡片/胶囊/按钮/侧边栏分段控件，`GlassEffectContainer` 用于控件组 |
| 无文字输入主页 | `ICTRLAutoLaunchTests` 中的静态源码断言 + 主页渲染检查（无输入框） | `HomeScreen` / `SidebarView` / `RecordsPanel` / `SettingsPanel` 均不含 `TextField`、`SecureField`、`startTask`、`taskInput`、`发送` 等文字任务入口；主页只渲染语音球 + 状态文案 + 必要状态胶囊/横幅 |
| 历史持久化与详情页 | `TaskHistoryTests` (10)、`TaskHistoryStoreTests` (9) | 覆盖所有终态写入、步骤/截图上限淘汰、重启恢复为已中断、清空/删除清理截图、详情页展示与运行中实时更新、侧边栏记录页 |
| 语音球 ↔ iCTRL 联动 | `ICTRLAutoLaunchTests` (27) | 覆盖已运行/拉起成功、未安装、打开失败、超时、取消、未配对关闭忽略、RPC 关闭成功/失败、运行中先停任务再关闭、任务完成保持 iCTRL、自动开关关闭跳过联动、手动启动/重新连接/停止/检查、设置持久化与旧 JSON 兼容 |
| 语音球视觉 / 音量联动 | `VoiceOrbTests` (14) + 模拟器截图 | 覆盖阶段映射、动画标记、语音开关、灵动岛条件、停止任务联动、`voiceInputLevel` 跟随 `audioLevel` 并限流分档推送到灵动岛、`OrbUniforms` 144 字节布局；`LiveSpeechRecognizerTests` (6) 覆盖 dB 归一化映射；模拟器截图确认纯色背景、深浅色、新天蓝 Metal 球体与 0 / 0.5 / 0.95 音量下波形与声波差异 |
| 侧边栏手势与历史 tab | `SidebarAndSettingsTests` (11) | 覆盖 tab 顺序 `[.records, .settings, .about]`、默认选中历史、标题「历史」；`SidebarDrawerDragTracker` 验证垂直下滑 / 斜向 / 向右拖动不触发关闭、水平左拖跟手与阈值/预测终点关闭 |
| 灵动岛聆听波形 | `AppModelLiveActivityTests` + `VoiceOrbTests` + `TaskLiveActivityWidget.swift` 编译 | `LiveActivityStatus.audioLevel` 4 档量化随 `voiceInputLevel` 推送且限制更新次数（不按 20 Hz 刷屏）；Widget 扩展随主 target 编译进 App 与 `.appex` |
| Metal 着色器 | `grep -rn "makeLibrary" ios/MiniSkydiveIOS/Presentation/DesignSystem/VoiceOrbMetalView.swift` | 运行时编译 MSL，无 `.metal` 构建文件；无 Metal 设备/编译失败回退 SwiftUI 球体 |
| 无 poki / fish-pocket 代码 | `grep -rni "poki\|fish-pocket" ios/` | 无匹配 |
| 无第三方依赖 | 查找 `Package.swift` / `Package.resolved` / SPM 配置 | 无 |
| 临时截图注入已移除 | `grep -rn "ScreenshotSupport\|MINISKYDIVE_SHOT" ios/MiniSkydiveIOS ios/MiniSkydiveIOSTests` | 无匹配；`MiniSkydiveIOSApp.swift` 与 `RootView.swift` 已恢复产品初始状态 |
| Widget 扩展嵌入 | `ls …/MiniSkydiveIOS.app/PlugIns` + `plutil -p …/MiniSkydiveWidgets.appex/Info.plist` | `MiniSkydiveWidgets.appex` 存在；`CFBundleIdentifier = ai.miniskydive.ios.widgets`、`CFBundlePackageType = XPC!`、`NSExtensionPointIdentifier = com.apple.widgetkit-extension`、`MinimumOSVersion = 17.4` |
| 灵动岛停止按钮元数据 | 检查 App 与 `.appex` 内 `Metadata.appintents/extract.actionsdata` | 两端均含 `StopTaskLiveActivityIntent`，`title = 停止任务`，`openAppWhenRun = false` |

测试类明细（下表为语音球 UI 阶段基线 33 个测试类 / 447 个用例；合入 W1–W3 优化后当前全量 **50 个测试类 / 628 个用例**，全部通过。本轮新增/扩充：`AppModelPartialStabilityTests` (6)、`AppModelObservabilityTests` (3)、`AppModelVerificationMemoryTests` (4)、`AppModelVoiceGuardTests` (7)、`AppModelICTRLReadinessTests` (11)、`ICTRLActionSerializationTests` (7)，`ICTRLAutoLaunchTests` 扩充至 30，以及 W1/W2 新增的 `ActionWaitPolicyTests`、`ModelOutputValidatorTests`、`PaymentGuardTests`、`SkydiveBrainSafetyTests`、`SlowReflectionPolicyTests`、`ICTRLExecutorBridgeFeedbackTests`、`ICTRLExecutorBridgePaymentTests`、`LiveSpeechDiagnosticsTests`、`LlmCallMetricsTests`、`TaskHistoryAuditTests`、`VoiceIntentGuardTests`）：

| 目录 | 测试类（用例数） | 小计 |
|---|---|---|
| `DomainTests` | `ASRSettingsTests` (5)、`ActionParserTests` (32)、`ActionParserModelOutputTests` (6)、`ConversationMemoryTests` (9)、`CrosshairRendererTests` (3)、`InstantCommandMatcherTests` (8)、`ReflectionDecisionTests` (8)、`SkydiveBrainFastPathTests` (15)、`SkydiveBrainTests` (20) | 106 |
| `ICTRLTests` | `ICTRLClientTests` (43)、`ICTRLExecutorBridgeOpenAppTests` (9)、`ICTRLExecutorBridgeTests` (37)、`SecureEnvelopeVectorTests` (14) | 103 |
| `LLMTests` | `ASRClientTests` (9)、`LiveSpeechRecognizerTests` (6)、`LlmClientReflectTests` (12)、`LlmClientStreamTests` (17)、`SettingsStoreTests` (6)、`SystemSpeechASRClientTests` (6)、`TaskHistoryStoreTests` (9)、`URLResolutionTests` (11) | 76 |
| `AppTests` | `AppModelInstantTaskTests` (2)、`AppModelLiveActivityTests` (16)、`AppModelLiveVoiceTests` (22)、`AppModelPartialPreemptTests` (7)、`AppModelStatusTests` (18)、`AppModelTaskTests` (12)、`AppModelVoiceTests` (13)、`ICTRLAutoLaunchTests` (27)、`SidebarAndSettingsTests` (11)、`SilentAudioKeeperTests` (10)、`TaskHistoryTests` (10)、`VoiceOrbTests` (14) | 162 |

> 单元测试全部在模拟器上以 mock / fake / `URLProtocol` / 内存存储运行，不访问真实网络与真实设备。测试日志里 `CVPixelBufferCreate returned err -6680` 是模拟器上 CoreGraphics/ImageIO 处理测试用小图（如 `CrosshairRendererTests`、`SkydiveBrainTests`）时的系统日志，不影响测试结果。
>
> 截图：`ios/docs/screenshots/` 下共 11 张（`home-standby-light/dark.png`、`home-listening-light/dark.png`、`home-launching-light.png`、`home-ictrl-failed-light.png`、`sidebar-settings-light/dark.png`、`sidebar-records-light.png`、`sidebar-about-dark.png`、`task-detail-light.png`），均为模拟器 `xcrun simctl io screenshot` 实拍；其中 6 张主页截图（待命/聆听浅深色、启动中、iCTRL 拉起失败）已于 2026-12-27 按新版 Metal 天蓝语音球重拍（聆听为固定音量 0.55 的场景渲染），侧边栏/详情页 5 张沿用上一版界面；截图用的临时状态注入代码（`ScreenshotSupport` / 环境变量预览钩子）已在提交前删除（`grep -rn "MINISKYDIVE_ORB_PREVIEW" ios/` 无匹配）。

## 6. 真机安装 iCTRL runner 与配对步骤要点

> 以下流程依据 iCTRL 官方 `README.md` / `SKILL.md`（调研时 v1.98.26，协议 v1）与本次调研报告整理；遇到细节差异请以 iCTRL 上游文档与真机界面为准。
>
> **2026-12-27 真机补充**：已在 iPhone 17 Pro（iOS 27.3）上走通 Xcode 27.2 + 免费个人团队（`DEVELOPMENT_TEAM`）+ USB 的路线：`xcodebuild build-for-testing` 生成 `iCTRL_iphoneos27.2-arm64.xctestrun` → `xcodebuild test-without-building -xctestrun … -destination 'platform=iOS,id=<UDID>'` 启动 runner（保持终端进程运行）；Mac 侧用 `iproxy 18200 8200 -u <UDID>` 把设备回环映射到本机；App 内配对由 runner 环境变量 `ICTRL_ALLOW_AUTH_ONCE=1`（一次性、不落盘）自动批准。SideStore 侧载、DDI 重启后重挂等其它路径仍未验证。

### 6.1 准备

- **设备**：iPhone，iOS 17.4 及以上；在 **设置 → 隐私与安全性 → 开发者模式** 打开开发者模式并重启。
- **安装 runner**：需要侧载 `iCTRLUITests-Runner.ipa`（**必需**，自动化引擎本体）；`iCTRL.ipa` 伴侣 App 可选（用于在手机上挂载/重挂 DDI、启停 runner、查看日志与授权客户端）。
  - **免费 Apple 账号**：用**最新版 SideStore** 签名安装（7 天证书，到期前在 SideStore 刷新；免费账号同时最多 3 个侧载 App：SideStore + runner 已占 2 个，挂 DDI 的 iCTRL App 与 StikDebug 二选一）。注意 runner 的 IPA 内含嵌套 `.xctest`，需要支持单独签名的侧载工具；上游当前有相关开放 issue（#16/#19 等），若报找不到 `iCTRLUITests.xctest`，优先升级 SideStore 或改用付费开发证书路线。
  - **付费开发证书**：用 Xcode 打开 iCTRL 工程对真机跑 Product → Test（⌘U），或使用 iCTRL 仓库的 `Scripts/sign-ipa.sh -i iCTRLUITests-Runner.ipa` 生成已签名 IPA 后用 Xcode / Apple Configurator / `ideviceinstaller` 安装。
- 首次启动需在系统里信任开发证书；首次启动 UI 自动化会话时要求输入锁屏密码；允许通知（长按通知是控制 runner 的主要入口）；允许本地网络。

### 6.2 挂载 Developer Disk Image（DDI）

- XCUITest 依赖 `testmanagerd`，只有在 DDI 挂载期间才存在；**重启后 DDI 会脱落，需要重新挂载再启动 runner**（iCTRL 源码与界面提示称 26.4+ 重启后同样需要重挂；关于是否保持到下次系统更新存在文档冲突，需真机确认）。
- iOS 17.4–26.3 使用 personalized DDI（约 100 MB，首次挂载需联网让 Apple 签发本机票据）；iOS 26.4+ 使用 cryptex DDI（约 17 MB）。
- 挂载方式任选其一：
  - **Mac + Xcode**：连接手机后 Xcode 自动挂载（之后可断开）。
  - **手机内挂载（无需 Mac）**：iCTRL 伴侣 App「设置 → Runtime requirements → Mount without a Mac…」，或 StikDebug（需要 RemotePairing 格式的配对文件，iLoader 可提供）。
  - 手机内挂载需要 Wi‑Fi 与 10.7.0.1 回环隧道：iCTRL 文档仍指向 App Store 的 LocalDevVPN（注意 LocalDevVPN 已被 App Store 下架，曾下载过可重下；StikDebug 最新文档改用 Clash Mi + `loopback.yaml` 之类的代理 App 做 10.7.0.1 反射）。**日常调用 runner 不需要 VPN / 本地隧道**，只需挂 DDI 与 SideStore 刷新时使用。

### 6.3 启动 runner

- 点主屏幕上的 `iCTRLUITests-Runner`（或在 iCTRL App 里点「Start Server」）。runner 启动后转到后台常驻，监听 `http://127.0.0.1:8200`；屏幕顶部出现 **“Automation Running”** 横幅，**同时按两个音量键可随时停止**。
- **自动拉起（`ictrl://start`）前提**：安装的 runner `Info.plist` 必须包含 `CFBundleURLTypes`（scheme `ictrl`）与 `NSBonjourServices`（`_ictrl._tcp`），并用同一开发证书重签（iCTRL `Makefile` 的打包流程会自动完成；直接 `xcodebuild build-for-testing` 不会）。缺少时 App 内关闭语音后再开启会无法拉起 iCTRL（详见第 7 节真机运行环境限制）。
- runner 无界面，控制入口是它的通知（长按展开）：🟢 Server Ready（显示可见性：本机/LAN/附近；可启停远程访问与附近发现、停止服务）、配对请求（✅ Allow / ⛔️ Deny）、停止通知。除 Deny 外都需要手机解锁才能操作。
- **保持解锁**：建议把自动锁定设为「永不」。锁屏后截图为黑屏、点击无效；操作期间这台手机被“共享”，用户不能同时使用手机。熄屏状态下只读调用可能仍可工作。
- 默认只监听本机回环（Remote Access 关闭）；MiniSkydive 与 runner 在同一台手机上，**不需要开启远程访问**。

### 6.4 配对（MiniSkydive App）

1. 构建并安装 MiniSkydive App 到同一台 iPhone。
2. 打开 App → 左上角菜单打开侧边栏 → **设置** →「iCTRL 引擎」→ 服务地址保持默认 `http://127.0.0.1:8200` → 点 **「检查连接」**（也可直接点主页语音球：未运行时自动尝试拉起 iCTRL；拉起失败会给出引导）：
   - 也可在设置页点 **「启动 iCTRL」** / **「重新连接」**（前台打开 `ictrl://start` 并轮询 `/whoami` 等待就绪）或已配对后点 **「停止 iCTRL」**（RPC `config{stop_server:true}`）。
   - runner 未启动 / 地址错误 → 状态显示「未启动」并给出连接失败原因；
   - runner 已启动但尚未配对 → 显示「未配对」；
   - 已配对且校验通过 → 显示「已就绪」。
3. 点 **「配对 iCTRL」**：App 会先 `GET /whoami` 取设备 ID，再 `POST /pair {"client_name":"MiniSkydive","plain":true}`（仅接受来自 `127.0.0.1` 的请求，超时 100 s 等待机主操作）。
4. 在 iPhone 上长按 iCTRL 的**配对请求通知** → 点 **Allow**（需要解锁）。成功后 App 提示「配对成功」，密钥（32 字节）存入 Keychain（service `ai.miniskydive.ios.ictrl-token`）。
5. 配对密钥在 **30 天无调用后过期**；若 runner 返回 `401` / `auth_failed` / `bad_tag`，App 会清缓存并显示未配对，需要重新点「配对 iCTRL」。设置页也可「解除配对」（仅删除本机 Keychain 记录）。

### 6.5 配置模型

设置 →「模型（OpenAI 兼容）」：

- **Base URL**：默认 `https://api.openai.com/v1`。路径自动补全规则与 Android 端一致：留空回退到 OpenAI 官方 `/v1/chat/completions`；已以 `/chat/completions` 结尾则原样使用；只填主机（无路径或 `/`）补 `/v1/chat/completions`；其他路径后追加 `/chat/completions`。例如 `http://localhost:11434/v1` → `…/v1/chat/completions`，`http://localhost:11434` → `…/v1/chat/completions`。
- **Model**：例如 `gpt-4o-mini`、`qwen-vl-max` 等支持图像输入（`image_url`）的模型。
- **API Key**：可留空（本地 Ollama 等无需鉴权的服务）；非空时以 `Authorization: Bearer <key>` 发送。
- **最大步数**：默认 24，界面范围 2–48。
- **HTTPS**：ATS 仅对 `127.0.0.1` / `localhost` 配置明文 HTTP 例外并开启 `NSAllowsLocalNetworking`；**远程端点需使用 `https`**。
- 模型是否已配置只要求 Base URL 与 Model 非空（与 API Key 无关）；未配置时语音识别到一句后会在界面提示模型未配置，不会发起调用。

### 6.6 配置语音输入与 iCTRL 联动（P1，默认可用）

- **仅语音交互**：主页没有文字输入框、对话框、发送或开始任务按钮；任务指令只来自持续语音监听。轻点语音球开启语音，再轻点一次停止语音。
- **首次使用的两个开关/权限**：
  1. 设置 →「语音识别（ASR）」可确认「启用语音识别」已打开（未打开时点语音球也会自动启用并保存）；识别方式默认「iOS 自带（设备端）」，首次使用由系统申请语音识别与麦克风权限；Language 留空默认 `zh-CN`（`zh` 自动补全为 `zh-CN`）。偏好设备端识别（`requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition`），当前语言不支持时由系统回退 Apple 服务器识别。
  2. 设置 →「iCTRL 引擎」→「随语音球自动启停 iCTRL」默认开启：开启语音前自动检测 iCTRL；已运行直接聆听，未运行则在前台打开 `ictrl://start?callback=miniskydive://ictrl` 并轮询 `/whoami`（0.5 s 间隔、12 s 超时），期间语音球与底部状态胶囊显示「正在启动 iCTRL…」。失败时显示中文引导：未安装 iCTRL / 无法打开链接 → 安装并打开 iCTRL、挂载 DDI 后重试；超时 → 打开 iCTRL 挂载开发者镜像（DDI）、确认服务已启动、设备保持解锁后重试；也可在侧边栏手动「启动 iCTRL」。
- **聆听与任务**：说话时中间结果实时显示在语音球下方，停顿约 1.5 秒自动收尾为一句并继续听下一句；「说到一半提前执行」（默认开启）打开时，中间句已命中的单步即时指令（如“打开备忘录”）未等说完就执行，其他中间句按阈值做快模型安全试探；「识别到后立即开始任务」（默认开启）打开时识别到一句后自动以该句为目标开始任务（模型未配置时只提示错误并继续监听）；关闭时只累积显示识别文本、不自动执行。任务运行期间监听保持开启（任务期间中间结果不写入字幕与灵动岛，状态栏麦克风指示持续显示）；任务执行中说出新的一句时：默认开启时立即中止当前任务并以新句子开始新任务（barge-in）；关闭时只累积新句子、等当前任务结束后不自动开始。任务完成后语音仍开启则无需开麦继续聆听下一句，灵动岛先显示约 1.2 秒「已完成/失败/已停止」再切回「聆听」；任务正常结束期间 iCTRL 保持运行。
- **关闭语音**：再轻点语音球 → 立即停止聆听/录音；若任务仍在运行，先按既有停止任务逻辑停止任务（灵动岛终态停留后结束），随后已配对时通过 RPC `config{stop_server:true}` 优雅停止 iCTRL；未配对忽略、停止失败仅显示非阻塞提示。语音关闭后 App 退到后台不再显示灵动岛。
- **后台与打断**：App 启动不会自动开麦（语音球静止待命）；点语音球开启后，回前台/任务结束/清空会话会自动恢复聆听；App 退到后台或锁屏后已开始的监听仍继续（系统状态栏显示麦克风使用指示、耗电增加）；若音频会话被系统打断（如来电）导致识别失败/结束，会关闭语音并尝试停止 iCTRL（无任务运行时），回前台需重新点语音球。
- **手动控制**：侧边栏设置页可「启动 iCTRL / 重新连接 iCTRL」「检查连接」「停止 iCTRL」（均已配对/未配对/未运行等状态给出提示）；关闭自动联动开关后，语音球只开关语音，不自动拉起或停止 iCTRL。
- **云端 ASR**：需要云端服务时切到「OpenAI 兼容服务」，填写 Base URL（同上自动补 `/audio/transcriptions` 规则，默认 `https://api.openai.com/v1`）、Model（默认 `whisper-1`）、API Key、Language（默认 `zh`）；该模式不支持实时流式，仍由语音球开始/停止录音并转写。失败会在顶部横幅 / 语音球失败态显示原因。

### 6.7 灵动岛 / 锁屏实时状态（自动，无需配置）

- 前提：系统「设置 → 灵动岛」未关闭本 App 的「实时活动」；iPhone 需支持灵动岛（无灵动岛机型退化为锁屏横幅 / 顶部实时活动条）。首次在灵动岛出现时系统可能询问是否允许，选择允许即可。
- 用法：无需任何设置。**App 退到后台（回到主屏、锁屏、任务切换到别的 App）时自动在灵动岛显示当前状态**；回到 MiniSkydive 前台后自动移除。点按灵动岛/锁屏横幅回到 App。**任务运行中长按灵动岛展开后，底部右侧有「停止任务」按钮**，点按直接停止当前任务（无需打开 App、不离开当前正在操作的 App）。
- 展示条件（本轮更新）：语音关闭且无任务运行时退后台不显示；任务运行中始终显示（语音关闭也显示，终态短暂停留约 1.2 s 后结束活动）；语音开启时终态停留后回到「聆听」。2026-12-27 真机复验（提交 `2b1da52`）：语音开启后台执行“打开备忘录”由「完成」约 1.2 s 回到「聆听」；语音关闭且无任务时切到系统设置 App 不显示灵动岛。
- 状态：待命（灰）、聆听（天蓝，说明行实时显示正在识别的文本）、思考（靛蓝：模型思考 / 验证结果 / 识别语音 / 停止中）、执行（珊瑚：显示正在执行的动作原文与步骤号）、完成（绿）、失败（玫红）、停止（琥珀）。
- 与语音自动任务配合：后台监听时灵动岛显示「聆听」，说出指令后自动切「思考」→「执行」→「完成」，全程无需打开 App；任务执行中再说出新的指令会立即中止当前任务并开始执行新任务（见 6.6）。
- 真机实测（iPhone 17 Pro / iOS 27.3）：主屏后台待命与聆听的紧凑/展开态、语音识别中间文本刷新、自动任务过程中的「思考」→「执行」→ 打开设置后的「完成」、展开态「停止任务」按钮（后台执行“等待20秒”时点按，任务在等待中立即停止，灵动岛显示「已停止」后回到「聆听」，App 内步骤末尾为「已请求停止任务」）、任务执行中说出新指令（后台执行“等待20秒”至第 3 步时说出“打开备忘录”，旧任务被立即中止，灵动岛切「思考」→「执行」`open_app "备忘录"` →「完成」→「聆听」，系统备忘录被打开）、回到 App 后移除与监听恢复均已验证。

## 7. 已知限制与未验证项

**本轮真机验证记录（2026-12-27，iPhone 17 Pro / iOS 27.3，Debug 真机构建，DeepSeek 官方 `deepseek-flash`，iOS 自带中文实时 ASR，Mac `say -v Tingting` 朗读模拟语音）**：
- **即时快路径语音实测（零模型、4 条步骤、无慢校验）**：说“打开备忘录”→ 约 2 s 内 `launch_app 备忘录 (com.apple.mobilenotes)`；说“打开相机”→ 约 2 s 内 `launch_app 相机 (com.apple.camera)`（打开瞬间 `device_info` 曾短暂报 `com.apple.mobileslideshow`，实际进入相机）；说“打开设置”→ 约 2 s 内 `open_url App-Prefs:root`，TTS 结束前（11.13 s vs 11.47 s）即完成前台切换，验证了 partial 抢先；说“打开微信”→ 修复前误选 `com.tencent.ww`（企业微信）导致 `launch_app` 失败，警告步骤显示 `即时执行失败：open_app "微信" → 执行失败（app_launch_failed）：无法启动应用 微信：Could not open 'com.tencent.ww'. The bundle_id is likely wrong or not installed. …，改用模型流程`，随后模型 17 步回退最终打开微信；修复别名等价后 `launch_app WeChat (com.tencent.xin)` 约 1 s 打开、无模型/无慢校验。
- **iCTRL 目录与解析实测**：`resolve_app` 对备忘录/设置/微信约 0.22–0.24 s 走离线目录（备忘录返回 `Notepad com.katohapps.simplememo(learned)` 等排在前、`com.apple.mobilenotes` 排第三；设置返回 `Settings Companion` 等排在前、`Settings App` 在后；微信返回企业微信第一、WeChat 第二），相机约 1.07 s 走 App Store 搜索（`com.apple.camera` 排第二）。App 内置系统 App 别名表与 `chooseApp` 别名等价规避了这些错配。第三方 App 中支付宝/小红书/飞书/高德地图/爱奇艺/知乎/哔哩哔哩/抖音/网易云音乐/百度网盘离线目录命中；安居客/爱彼迎/阿里云盘/腾讯会议未命中离线目录、回退 App Store 搜索（“打开安居客”实测约 3 s 即时打开 `com.anjuke.anjuke`，应用自身弹登录失效弹窗属被打开 App 行为）。
- **快/慢请求模式**：真机文本任务“现在屏幕上有什么”快请求约 3 s 完成；语音“点一下屏幕中间”（被识别为“演一下屏幕中间”）模型 `click 402 874` + `done` 完成（click+done 触发慢校验，DeepSeek 接受新参数、未报模型错误；未单独截到“正在验证结果”态）。快/慢请求 payload 与 rescue 逻辑由 mock `URLProtocol` 单测覆盖并通过。
- **barge-in / 停止 / 灵动岛联动**：后台执行“先等待20秒”时语音说“打开备忘录”，旧任务被取代，App 步骤重置为新任务并即时打开备忘录（约 4 s、4 条步骤）；后台执行“打开设置然后等待20秒”时展开灵动岛显示动作/第 2 步/「停止任务」，点按后显示「已停止」并回到「正在聆听」，App 内末尾记录“已请求停止任务”；灵动岛紧凑态/展开态在聆听/思考/执行/完成/停止阶段正常。测试工具干扰（外部 iCTRL `home` 与 App 等待 RPC 并发、`long_press` 展开灵动岛耗时导致截图标错）不是 App 逻辑错误。
- **冷启动自动监听修复**：从微信前台用 `devicectl` 冷启动 App，修复前两次复现 `无法开始语音输入：系统语音识别不可用：无法启动麦克风：未能完成操作。(com.apple.coreaudio.avfaudio 错误 2003329396。)` 并暂停监听；加入自动重试一次后，重新安装并从微信前台冷启动，约 2–4 s 后稳定显示「正在聆听，随时说话」，无错误横幅，随后语音“打开设置”成功即时打开。
- **rebase 后真机冒烟（2026-12-27，提交 `2b1da52`，iPhone 17 Pro / iOS 27.3）**：新构建安装启动后主页语音球正常显示（待命）；点语音球进入「正在聆听」（顶部麦克风指示亮起，iCTRL 已配对且在线）；朗读“打开备忘录”时中间句先显示“打开”，随后打开系统备忘录，记录页显示「已打开备忘录」、步骤为「即时快路径：open_app "备忘录"（无需调用模型）」→ `open_app` → `launch_app 备忘录 (com.apple.mobilenotes)`（共 4 条、21:24:49–21:24:51，无模型调用）；后台灵动岛紧凑态先显示绿色勾「完成」，约 1.2 s 后回到蓝色波形「聆听」；点灵动岛回到 App 后活动移除并保持聆听；再点语音球停止语音后回到「待命」，iCTRL runner 进程退出、`/whoami` 不可达；语音关闭且无任务时切到系统设置 App，灵动岛无任何活动（新展示条件已验证）。**未能自动化的一步**：停止语音后 runner 已退出、无外部点击注入通道，因此“停止后再点语音球由 App 自动打开 `ictrl://start` 拉起 runner”未在本次新构建上自动复测（上轮真机已由用户手动验证通过；本轮验证了同一 URL `ictrl://start?callback=miniskydive://ictrl` 经 `devicectl --payload-url` 拉起 runner 约 2 s 内 `/whoami` 可达，且 `ICTRLAutoLaunchTests` 单测覆盖拉起/超时/未安装等分支）。
- **未在真机单独确认**：非即时指令的快模型 partial 安全试探是否在语音中间句实际触发、rescue 请求在真机 6144 token 思考耗尽场景的触发、`earlyActionOnPartial` 开关在设置页的交互（组件与持久化有单测）、长时后台与弱网/超时场景。
- **Metal 天蓝语音球真机渲染（2026-12-27，iPhone 17 Pro / iOS 27.3）**：新构建安装启动后，待命态天蓝 + 白色高光 Metal 语音球在真机正常渲染（深色主题截图确认，无黑底/透明异常）；因当次 Mac 与设备间 usbmux/USB 通道不可用（`iproxy` 无法转发，仅 CoreDevice / 设备本机 `127.0.0.1:8200` 可用），未能在真机上自动化点击语音球/朗读复测聆听态音量形变、灵动岛聆听波形与侧边栏手势；这些由模拟器固定音量渲染截图与新增单测覆盖。

**本轮优化接线真机验证步骤（2026-12-28，模拟器已验证，真机待执行）**：
1. **iCTRL 自动拉起就绪**：杀掉 iCTRL runner / 断开 iCTRL 后直接点语音球或开始任务，确认显示「正在启动 iCTRL…」、就绪后才开始截图/模型调用；再验证未安装（卸载 iCTRL 或清掉 `ictrl://` scheme）与超时（不挂载 DDI）时给出安装/超时引导且历史记录为「失败」，不出现 0.04 s 截图失败；准备中点停止/说新指令应取消旧拉起。
2. **在途动作串行化与停服**：执行一个较慢动作（如打开 App）时立刻说新指令/点停止，确认旧动作结果不会写入新任务、旧历史审计含取消/打断记录；动作执行中关闭语音，确认等待动作结束后才发 `stop_server`；新任务首屏等待旧动作结束（超时提示等待上一动作结束）。
3. **ASR/支付守卫**：用 Mac `say` 低音量/噪声或改识别文本构造低置信度「确认支付」「好」场景，确认复述确认且不启动任务；明确高置信度说「确认支付」才执行一次支付；普通「打开美团」不被拦截；在任务详情/审计中核对脱敏 `asr.*`、`speculative.partial`、`payment.guard` / `payment.confirm` 事件（不出现原始长语音文本/API key）。
4. **慢校验帧与跨任务记忆**：连续点击触发慢校验后查看历史详情：校验帧原图保留且不被 6 张决策帧淘汰，Llm 指标/turns 有 TTFT/payload/action RPC/settle/reflect 字段；完成一单后再说新任务，确认模型上下文含 `[NEW TASK]` 且不沿用上一任务截图/旧结算页支付流程；旧结算页点击「极速支付」应被拦截并提示确认。
5. **partial 稳定窗口**：朗读「打开美……团」/「打开美图秀秀」观察残缺前缀不触发、完整词稳定约 0.4 s 后才打开且最终句不重复；详见 [docs/action-wait-policy.md](docs/action-wait-policy.md) 的真机步骤。

**未验证（截至 2026-12-27，如实列出）**：

0. **本轮 UI 优化与交互变更的真机覆盖范围**：已真机验证新主页/侧边栏/历史详情页渲染、持续语音监听、点语音球停止语音并停止 iCTRL、语音开启后台灵动岛「聆听 → 完成 → 聆听」、语音关闭无任务后台不显示灵动岛；连续开关语音自动停止/拉起 iCTRL 在上一轮由用户手动验证通过；**2026-12-27 用户再次反馈「开始语音后无法直接拉起 iCTRL」**，排查为 `xcodebuild test-without-building` 重装了 `xctestrun` 指向的未注册 `ictrl://` scheme 的 runner，覆盖了手机端已修补版本；已修复本机 `start-ictrl-runner.sh`（每次启动前自检产物、缺 scheme 则补全并重签）、重装修补后的 runner，并经 `ictrl://start?callback=miniskydive://ictrl` 拉起 runner 且回调打开 App（服务进程存活）验证，完整「点语音球自动拉起」待用户点按复测；**尚未真机复验**：新版 Metal 天蓝语音球随真实麦克风音量的形变/脉动强度与中心波形响应、灵动岛聆听动态语音波形（受系统刷新限流，只做 4 档低频反馈）、侧边栏新「历史」首位 tab 与水平方向锁定手势（仅单测/静态验证）、任务运行中语音关闭时灵动岛仍显示、未安装/超时/DDI 引导文案在真机上的实际表现、iOS 17.4–18 回退玻璃与语音球表现、云端 ASR 路径。
1. **SideStore 侧载与免 Mac 重挂 DDI 未验证**：真机 runner 走的是 Xcode `build-for-testing` / `test-without-building` + USB 路线（已跑通）；SideStore 免费签名（含 `.xctest` 相关开放 issue #16/#19）、StikDebug + Clash Mi `loopback.yaml` 在手机内重挂 DDI、LocalDevVPN 路线均未安装/验证。
2. **后台保活长时间稳定性未验证**：`SilentAudioKeeper` 的状态机与恢复逻辑有单元测试、模拟器上真引擎可启动不崩溃，但锁屏/低电量模式/内存压力/长时间后台（数十分钟至数小时）下能否持续保活未在真机验证；被系统挂起或终止属于预期风险。
3. **灵动岛 / 锁屏实时状态未覆盖项**：此前真机已验证（旧版界面/旧条件）灵动岛紧凑态（主屏 / 系统设置 App 前台）、展开态、聆听/思考/执行/完成/停止阶段切换、展开态「停止任务」按钮、任务执行中语音新指令（barge-in）切换任务与回到 App 后移除；**本轮新增的展示条件（语音关闭且无任务不显示、任务运行中无论语音开关均显示、终态后结束活动）未在真机复验**；**锁屏横幅样式与最小态（多活动并存时）未在真机截图确认**（锁屏截图在 iCTRL 下为黑屏），iOS 17.4–18 的表现、用户首次「允许实时活动」弹窗、后台待命超过 8 小时被系统自动清理后的表现未逐一实测。
4. **iOS 自带语音识别细节未完全验证**：此前真机已验证实时持续监听（中间结果实时刷新、约 1.5 s 静音断句收尾、自动续听、多句追加）、App 退到后台（主屏幕）与锁屏状态下继续识别、识别到一句后自动开始任务并跑通（用 Mac 朗读语音测试，识别文本存在误识别）；并在后台串联跑通两轮（“打开设置”与“打开微信”）；**任务执行中语音打断当前任务（barge-in）已验证一次**（后台执行“等待20秒”时说“打开备忘录”，旧任务被中止并改为打开备忘录）；关闭「识别到后立即开始任务」时只累积显示识别文本（不再有输入框/发送入口）、以及任务中环境音误识别触发 barge-in 的行为仅有单测；系统打断（来电/耳机插拔/识别失败）导致语音被动关闭并尝试停止 iCTRL 的路径仅有单测；是否走设备端（`supportsOnDeviceRecognition`）未从日志确认，设备端不支持语言回退 Apple 服务器的路径、新设备首次授权弹窗、通话/Siri 打断与耳机插拔后的自动恢复、以及 iOS 17.4–18 上的表现未逐一实测。
5. **旧系统回退玻璃材质未实测**：iOS 17.4–18.x 的 `.ultraThinMaterial` 回退路径仅经过编译期与代码路径校验；模拟器/真机运行时为 iOS 27.x，实际走的是 iOS 26+ 原生 `glassEffect`。
6. **真机已跑通范围**：配对、截图、动作执行、慢校验与一条真实任务（“Open the Settings app”，模型 `deepseek-flash`）已跑通；锁屏/解锁、多轮复杂任务、中文键盘输入等场景仅做了部分覆盖；语音识别后自动开始任务与灵动岛状态联动已真机跑通一条（后台说“打开设置”→灵动岛 聆听/思考/执行/完成 → 打开设置）。
7. **语音球 Metal 着色器采用运行时编译**：`VoiceOrbMetalView.swift` 内嵌 MSL 源码并用 `MTLDevice.makeLibrary(source:)` 运行时编译（因 Xcode 27.2 缺少 Metal Toolchain，工程不保留 `.metal` 构建文件）；无 Metal 设备或编译失败时自动回退 `FallbackVoiceOrbView`。真机待命态已确认渲染正常，真机聆听态音量形变待复测。

**已知限制**：

- **真机 iCTRL 自动化运行环境限制（2026-12-27 真机实测）**：
  - **runner 必须注册 `ictrl://` URL scheme**：App 的自动拉起通过 `UIApplication.open("ictrl://start?callback=miniskydive://ictrl")` 触发，iOS 只解析已注册的 scheme。iCTRL 的 `Makefile` 会在构建后往 `iCTRLUITests-Runner.app/Info.plist` 写入 `CFBundleURLTypes`（`ictrl`）与 `NSBonjourServices`（`_ictrl._tcp`）并用同一证书重签；若直接用 `xcodebuild build-for-testing`（未跑该步骤），runner 虽能被 `xcodebuild test-without-building` / `devicectl --payload-url` 直接拉起并 Serve，但 App 内停止语音后再点语音球会因 scheme 未注册而失败（提示未安装 iCTRL 或无法打开 `ictrl://`），或 `canOpenURL` 返回 false。**且 `xcodebuild test-without-building` 每次启动都会把 `xctestrun` 指向的 `iCTRLUITests-Runner.app` 原样重装到手机**：若该构建产物没有 scheme，就会把手机上已修补的 runner 覆盖回未注册版本，表现为「之前能自动拉起、某次重启 runner 后又拉不起来」。因此启动脚本必须在拉起前检查并补齐产物 `Info.plist` + 重签（2026-12-27 本机已修复 `~/Library/Application Support/Skydive-iOS-Device/start-ictrl-runner.sh` 自动完成该步骤），或直接对已修补产物重装。排查：确认已安装/产物 runner 的 `Info.plist` 含 `CFBundleURLTypes → ictrl`，缺则补上并重签安装（见第 9 节）。
  - **DDI 挂载依赖 Mac，手机重启后失效**：当前真机的开发者磁盘镜像（DDI）通过 Mac 端 Xcode 测试会话挂载；挂载后在手机不重启期间持续有效，**拔掉 USB / 断开 Mac 后 App 与 runner 仍可在手机本机 `127.0.0.1:8200` 独立工作**，连续开/停语音可正常自动管理 iCTRL。但**手机重启后 DDI 卸载**，runner 无法启动；需重新连接 Mac 挂载（Xcode 重建测试会话，或 `uvx --python 3.12 pymobiledevice3 mounter auto-mount --udid <UDID> --userspace`）后再点语音球。Mac 上的 `iproxy 18200 8200` 仅用于 Mac 侧调试脚本，App 不依赖它。
  - **免 Mac 重挂 DDI 的额外条件**：需在手机装 iCTRL 伴侣 App（已安装并授权本地网络）+ 导入配对文件 + 下载 DDI 镜像 + 本地回环 VPN。**LocalDevVPN 已从 App Store 下架**；**StikDebug 不在 App Store**，需侧载 IPA（如 GitHub `StikDebug/StikDebug` release 3.4.0），且依赖 **Clash Mi**（App Store 可下）配合 `loopback.yaml` 的 `tun.loopback-address: 10.7.0.1`；**Shadowrocket 不具备 `loopback-address` 本地回环映射能力，不适用**。本次真机未安装/验证该免 Mac 方案；重启后仍需 Mac 重挂 DDI。
  - **免费 Apple Development 证书 7 天有效期**：当前签名有效期至 2027-01-03（Team `88D7XD6CNF`），过期后 App、iCTRL runner、iCTRL 伴侣 App 均需重新签名安装；重建 runner 后必须重新确认/补上 `ictrl://` URL scheme 并重签。
  - **`stop_server` 为异步停止**：iCTRL 的 `config{stop_server:true}` 返回 `stopping:true` 后约 1 秒才真正停止监听；关闭语音后若立刻（约 1 秒内）再次点语音球，可能出现 `ictrl://start` 与正在退出的 runner 竞态，建议稍等片刻再开启。App 侧当前直接信任 RPC 成功并更新本地状态，未等待服务真正下线。
- **本轮优化接线（2026-12-28）尚未真机复测**：partial 稳定窗口、LLM/动作/截图指标落盘与审计、iCTRL 就绪前置与 single-flight、停服防抖与在途动作等待、ASR 置信度/支付复述确认、慢校验帧原图保留与跨任务记忆边界均已在模拟器单测覆盖（628 用例全部通过），真机表现与耗时按上方「本轮优化接线真机验证步骤」执行；动作等待策略真机步骤另见 [docs/action-wait-policy.md](docs/action-wait-policy.md)。
- **Live Activity / 灵动岛限制**：只在 App 退到后台/锁屏时出现，回到前台即移除（前台状态以 App 内界面为准）；语音关闭且无运行中任务时不展示任何活跃内容（本轮新增条件）；任务运行中无论语音开关均展示，终态短暂停留约 1.2 s 后结束（语音仍开启则切回聆听）；**聆听动态语音波形受系统限流**：Live Activity 由 Widget 机制渲染，无法像主页语音球那样 30 fps 跟随音量；App 只把音量量化 4 档并约 2.5 次/秒（有声音）/ 约 1 次/秒（安静）低频推送，Widget 用档位 + 更新时间计算竖条高度做类似系统录音的视觉反馈，系统可能进一步合并/延迟更新，不保证逐帧流畅；展开态可在任务运行中点「停止任务」（仅停止当前任务，不提供确认/取消等其他操作；紧凑/最小态与锁屏横幅无按钮，点按回到 App）；系统关闭「实时活动」时静默不显示；活动在后台最多保留约 8 小时（系统限制）；App 被强杀时残留的活动会在下次启动 App 时清理；后台若因系统调度被挂起，灵动岛停留在最后一次状态（App 未加 `staleDate`）。
- **锁屏后 iCTRL 不可操作**：锁屏截图为黑、点击无效；长任务需保持解锁并设自动锁定为「永不」，操作期间用户不能同时使用手机。
- **无多指手势/捏合/直接返回键**：iCTRL 当前无对应 RPC，这些指令会被降级忽略；批注/覆盖层指令（pen/circle/ellipse/caption/label 等）同样只记警告不执行。系统提示词已按 iOS 能力重写、不再列出这些指令；若模型仍只输出这类指令，该轮按无效输出重试，连续 3 轮则明确失败，不会误判为“已完成”。
- **中文输入**：经 iCTRL 输入可能走屏幕键盘（拼音逐字，约 1 s/字），速度较慢。
- **模拟器无法验证真实 runner**：模拟器上连接 `127.0.0.1:8200` 只会得到“未启动”提示，这是预期行为。
- **iCTRL runner 依赖私有 XCTest/DDI 接口**：随 iOS 版本升级或新硬件形态可能失效，修复取决于上游或自行维护 fork。
- **免费账号签名/续签运维风险**：7 天证书需定期刷新，过期后 runner 无法启动；免费账号侧载名额仅 3 个。
- **模型费用与隐私**：任务文本与截图（JPEG）会发送到用户配置的模型服务；ASR 录音默认由 iOS 自带识别处理（设备端可用时离线，不可用时由系统回退到 Apple 服务器），切到 OpenAI 兼容服务时会发送到配置的 ASR 服务。实时监听开启期间麦克风持续处于使用状态（包括退到后台与锁屏），状态栏会显示麦克风使用指示。
- **iOS 自带语音识别限制**：`SFSpeechRecognizer` 单次请求适合短指令（约 1 分钟内，达到 50 s 会自动收尾并续听），依赖系统语音资源与权限；断句基于简单音量阈值（约 −40 dBFS，静音 1.5 s），嘈杂环境可能延迟断句（由 50 s 上限兜底），说话太轻或离麦克风太远可能不被检测；不支持的 locale、被拒绝授权、无语音输入都会以中文错误显示在顶部横幅并暂停自动监听（回前台/重新点语音球或重存设置后重试）。实时监听期间会持续耗电；任务运行时会暂停中间结果写字幕/灵动岛但麦克风会话保持占用（状态栏麦克风指示持续显示），任务结束立即恢复聆听；默认识别到一句后立即自动开始任务（可在设置关闭；关闭后只累积显示识别文本，因无文字发送入口不会执行任务；环境音/误识别也可能触发任务，误触发后点灵动岛「停止任务」或语音球「停止语音」即可；三思谨慎的破坏性操作仍由模型按提示词约束，自动开始尚无二次确认）；iOS 不允许后台新开麦克风会话，因此 App 从其他 App 冷启动/首次进入前台时若监听启动失败（如偶发 `CoreAudio 2003329396`），自动监听会延迟约 0.5 s 自动重试一次（权限被拒/取消类错误不重试）；重试仍失败才暂停自动监听并显示错误横幅，点一下语音球即可恢复；若监听期间音频被打断或识别失败，会关闭语音并尝试停止 iCTRL（无任务运行时），回到前台需重新点语音球；长时间后台监听仍受 iOS 系统调度影响，未做数小时稳定性验证。
- **屏幕截图分辨率**：默认 `scale=2` 的 JPEG 截图，压缩与缩放可能影响小字识别；模型按截图实际像素坐标输出指令，执行桥负责换算。
- **即时快路径（零模型打开 App）限制**：只匹配整句单步的「打开某 App / 显式 URL / 回桌面 / 锁屏 / 等待」；带后续步骤或子目标的复合指令（如“打开设置并查看 Wi-Fi”）仍走模型闭环。自带 App 的 bundle id 别名表内置在 `ICTRLExecutorBridge`（覆盖备忘录、设置、相机、照片、日历、时钟、计算器、提醒事项、地图、Safari、邮件、信息、音乐、文件等常见 App，随 iOS 版本/系统语言变化可能需要维护）；第三方 App 依赖 iCTRL `resolve_app`（离线目录命中很快；未命中时会查 App Store，可能耗时数秒）。即时路径不截图复核，只以 iCTRL RPC 成功作为依据；失败（找不到 App、未安装、RPC 错误）会回落到模型闭环并由模型给出解释/替代方案。以上行为已于 2026-12-27 在真机验证（见本节开头记录）；其中“非即时指令的 partial 快模型安全试探”与去重/超时衔接由单元测试覆盖，本轮未在真机单独确认。

## 8. 第三方声明与许可

- 本目录代码随 MiniSkydive 仓库以 **Apache-2.0** 发布。
- `MiniSkydiveIOS/Infrastructure/ICTRL/SecureEnvelope.swift` 改编自 [iCTRL](https://github.com/OpenMinis/iCTRL)（**Apache-2.0**，Copyright OpenMinis）的协议 v1 信封实现，保留文件头来源署名；信封构造与测试向量与 iCTRL 的 Python 参考客户端交叉验证。
- `Domain/` 中的脑循环、动作 DSL 解析、对话记忆、提示词与 OpenAI 兼容客户端逻辑移植自本仓库 Android 端 `SkydiveMobileBrain.kt`、`ActionParser.kt`、`ConversationMemory.kt`（含 `MobilePrompts`）、`OpenAICompatibleClient.kt`（Apache-2.0），并按 iOS/iCTRL 能力做了适配：系统提示词按 iOS 能力重写（去除 iOS 不支持的画笔/覆盖层与 back/recent 指令，补充返回手势、`App-Prefs:root` 打开设置、输入框聚焦、键盘与 `press home` 等 iOS 规则）；覆盖层指令忽略、坐标换算、慢校验提示、无效指令轮次重试/失败。
- 未复制 **poki**（AGPL-3.0）或 **fish-pocket**（MIT + 商业限制）的任何代码。
- 未引入任何第三方 SPM / CocoaPods / 二进制包依赖，全部使用系统框架（SwiftUI、Observation、Foundation、CryptoKit、Security、AVFoundation、Observable / ActivityKit / WidgetKit / AppIntents、Metal / MetalKit、CoreGraphics、ImageIO）。语音球 Metal 着色器源码内嵌在 `VoiceOrbMetalView.swift` 中运行时编译，无需安装 Xcode Metal Toolchain，也不依赖 `.metal` 构建文件。

## 9. 开发 / 调试提示

- **模拟器安装与启动**：
  ```bash
  xcrun simctl boot MiniSkydive-iPhone17     # 如尚未启动
  xcrun simctl install MiniSkydive-iPhone17 /tmp/dd-final/Build/Products/Debug-iphonesimulator/MiniSkydiveIOS.app
  xcrun simctl launch MiniSkydive-iPhone17 ai.miniskydive.ios
  xcrun simctl io MiniSkydive-iPhone17 screenshot /tmp/home.png
  ```
- **日志**：`xcrun simctl spawn booted log stream --predicate 'process == "MiniSkydiveIOS"'`；Keychain 读写失败会以 `[KeychainSettingsStore]` / `[ICTRLTokenStore]` 前缀打到统一日志。
- **只跑某组测试**：
  ```bash
  xcodebuild -project ios/MiniSkydiveIOS.xcodeproj -scheme MiniSkydiveIOS \
    -destination 'platform=iOS Simulator,name=MiniSkydive-iPhone17' \
    -derivedDataPath /tmp/dd-final \
    -only-testing:MiniSkydiveIOSTests/ICTRLTests test
  ```
- **Mock / Fake 位置**：`MiniSkydiveIOSTests/DomainTests/TestSupport.swift`（假截图源、假执行器、假 LLM）、`MiniSkydiveIOSTests/ICTRLTests/ICTRLTestSupport.swift`（URLProtocol mock、信封向量工具）、`MiniSkydiveIOSTests/LLMTests/W3TestSupport.swift`（mock URLProtocol、假密钥存储）、`MiniSkydiveIOSTests/AppTests/AppTestFakes.swift`（假 iCTRL 客户端、假录音器、假音频驱动）。
- **模拟器卡在 `testmanagerd`**：先 `xcrun simctl shutdown MiniSkydive-iPhone17` 再 `xcrun simctl boot MiniSkydive-iPhone17`，或新建一个干净模拟器（见第 5 节）。
- **并发构建**：多个 `xcodebuild` 并发会争抢模拟器与 CPU，建议串行并为每次任务使用独立的 `-derivedDataPath`。
- **真机自动拉起失败排查（`ictrl://start`）**：
  1. 检查已安装/**xcodebuild 将要重装的构建产物** runner 的 `Info.plist` 是否含 `CFBundleURLTypes → ictrl`：`plutil -p …/iCTRLUITests-Runner.app/Info.plist | grep -A6 CFBundleURLTypes`（`xcodebuild test-without-building` 会用 `xctestrun` 的 `TestHostPath` 原样覆盖安装手机上 runner）。若缺失，按 iCTRL `Makefile` 的「Registering ictrl:// URL scheme」步骤补 `CFBundleURLTypes`（`ictrl`）与 `NSBonjourServices`（`_ictrl._tcp`），再重签并安装：
     ```bash
     APP=…/iCTRLUITests-Runner.app
     /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes array" -c "Add :CFBundleURLTypes:0 dict" \
       -c "Add :CFBundleURLTypes:0:CFBundleURLName string com.openminis.ictrl" \
       -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string ictrl" \
       -c "Add :NSBonjourServices array" -c "Add :NSBonjourServices:0 string _ictrl._tcp" "$APP/Info.plist"
     codesign -d --entitlements :- "$APP" > /tmp/runner-ent.plist 2>/dev/null
     codesign --force --sign <Apple Development SHA> --entitlements /tmp/runner-ent.plist \
       --preserve-metadata=identifier,flags,runtime "$APP"
     codesign --verify --deep --strict "$APP"
     xcrun devicectl device install app --device <UDID> "$APP"
     ```
     （若 `CFBundleURLTypes`/`NSBonjourServices` 已存在先 `Delete` 再 `Add`；`--preserve-metadata` 不接受 `teamIdentifier`。本机 `~/Library/Application Support/Skydive-iOS-Device/start-ictrl-runner.sh` 已内置该检查与重签。）
  2. 检查 DDI 是否挂载：`uvx --python 3.12 pymobiledevice3 mounter list --udid <UDID> --userspace`；手机重启后 DDI 会丢失，可运行 `uvx --python 3.12 pymobiledevice3 mounter auto-mount --udid <UDID> --userspace` 或重连 Mac/Xcode 挂载。挂载后断开 USB/Mac 不影响手机内 `127.0.0.1:8200` 与 `ictrl://start`。
  3. 真机无 iCTRL 连接时可用 `xcrun devicectl device capture screenshot --device <UDID> --destination /tmp/x.png` 截屏，用 `xcrun devicectl device info processes --device <UDID>` 看进程，用 `curl /whoami`（配 `iproxy 18200 8200`）判断服务是否在线。
  4. 停止语音后立即重开若偶发失败，等约 1 秒再点（`stop_server` 异步停止约需 1 秒）。
