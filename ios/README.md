# MiniSkydive iOS 自控端（iCTRL 路线，MVP）

> 版本：`0.1.0`（MVP，实验性） · 最低系统：iOS 17.4 · Bundle ID：`ai.miniskydive.ios`
> 许可证：Apache-2.0（随 MiniSkydive 仓库发布）

MiniSkydive 的 iOS 自控端由两部分组成：

- **MiniSkydive App（本目录，自建 SwiftUI 工程）**：负责“脑”与界面——OpenAI 兼容视觉大模型调用、动作 DSL 解析与闭环状态机、对话记忆、步骤日志/字幕/截图预览、语音输入、设置与配对管理、静音音频后台保活。
- **iCTRL runner（侧载的独立自动化引擎，不在本仓库）**：以常驻 XCUITest 进程的形式在手机上运行，默认只监听本机回环 `http://127.0.0.1:8200`，提供截图与点击/滑动/输入/启动 App 等 JSON-RPC 动作。

App 与 runner 之间走 iCTRL 协议 v1：首次在本机回环上 `plain:true` 配对拿到 32 字节密钥，之后所有 `/rpc` 请求与响应都封装在加密信封（HMAC-SHA256 派生密钥 + PRF-CTR 流密码 + 时间戳窗口 + 请求/响应 tag 校验）中。

## 1. 概述与当前完成范围

**当前状态（已验证）**：工程可在 Xcode 27.2 / iOS 27.2 模拟器上干净构建，全量 375 个单元测试全部通过（2026-12-27 `MiniSkydive-iPhone17` 模拟器，含本轮新增/修改的 22 个用例），详见 [第 5 节](#5-构建与测试)。**真机链路已于 2026-12-27 在 iPhone 17 Pro（iOS 27.3）上验证**：Xcode 27.2 + 免费个人团队签名安装 App、经 `xcodebuild build-for-testing` / `test-without-building` 启动 iCTRL runner、完成 `plain:true` 配对、跑通一条真实任务（“Open the Settings app”，含步骤日志/字幕/错误显示）；iOS 自带语音识别实时监听（持续监听、说完一句自动续听、实时中间结果填入输入框）已验证，且在 App 退到后台（主屏幕）与锁屏状态下仍能继续识别；**语音说一句后自动开始任务**已验证（说“打开设置”→自动执行 `open_url App-Prefs:root` →打开系统设置→任务完成后回到 App 自动恢复监听）；**灵动岛 / 锁屏实时状态（Live Activity）**已验证（App 退到后台后灵动岛出现「聆听」→ 识别文本实时刷新 → 自动任务切「思考」→「执行」→ 打开设置后显示「完成」→ 约 1.2 s 自动回到「聆听」，无需回到 App；随后在后台连续说出第二条“打开微信”→ 灵动岛「思考」→ 多步「执行」→「完成」→ 再次自动回到「聆听」；**展开态「停止任务」按钮**：后台执行“等待20秒”任务时点按，旧任务在等待中立即停止、无需离开当前 App，灵动岛显示「已停止」后回到「聆听」；**任务执行中的新语音指令（barge-in）**：后台执行“等待20秒”期间说“打开备忘录”，旧任务被立即中止，灵动岛切到「思考」→「执行」`open_app "备忘录"` →「完成」→「聆听」，系统备忘录被打开；回到 App 即移除）。**本轮真机新增验证（2026-12-27）**：语音“打开备忘录/相机/设置/微信”均走零模型即时快路径（4 条步骤、约 1–3 s 完成、未进入模型与慢校验，部分在语音未说完时即由 partial 抢先执行），“打开安居客”（未命中离线目录、回退 App Store 解析）同样即时打开；修复微信被误选为企业微信的问题；实测揭示的冷启动自动监听偶发 `CoreAudio 2003329396` 已改为自动重试一次；barge-in、灵动岛状态/停止按钮与即时路径联动再次实测通过；**SideStore 侧载路线与后台保活长时间稳定性仍未验证**，详见 [第 7 节](#7-已知限制与未验证项)。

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
| 8 | SwiftUI 主界面 + 设置页 + 液态玻璃设计系统（iOS 26+ 原生 / 旧系统回退） | 已完成 | `Presentation/**` |
| 9 | 连接检查、配对/解除配对、模型/ASR/保活设置界面与可见错误反馈 | 已完成 | `Presentation/Screens/SettingsScreen.swift`、`Presentation/ViewModels/AppModel.swift` |
| 10 | 静音音频后台保活（`UIBackgroundModes: audio` + `AVAudioEngine` 静音循环）与 App 装配/生命周期 | 已完成 | `Infrastructure/Audio/SilentAudioKeeper.swift`、`App/AppContainer.swift` |

### P1

- **语音输入（已完成，iOS 自带实时监听为默认）**：
  - **实时监听（`ASRSettings.provider == .system`）**：`LiveSpeechRecognizer`（`AVAudioEngine` + `SFSpeechAudioBufferRecognitionRequest`，设备端可用时离线识别，否则系统回退 Apple 服务器）持续监听——中间结果实时替换填入任务输入框，检测到人声后连续静音 1.5 s 自动收尾为一句（`final`）并自动开始听下一句（单句 50 s 上限自动轮换）。**识别到一句后立即开始任务**：设置「识别到后立即开始任务」（`ASRSettings.autoStartTask`，默认开启）打开时，收尾出的文本会直接作为任务目标自动点「开始任务」；关闭时只填入输入框等待手动确认；手动点麦克风暂停监听（`liveAutoPaused`）时不自动开始；模型未配置时只提示错误并继续监听。**任务期间保持监听，新指令打断当前任务（barge-in）**：开始任务时不暂停、不关闭麦克风会话（`LiveSpeechRecognizer` 持续识别，但任务期间的中间结果不写入输入框、字幕与灵动岛，避免打断任务显示）；任务执行中识别到新的一句（`final`）时：若「识别到后立即开始任务」开启（默认），立即中止当前任务——停止旧循环并取消在途模型请求，旧任务剩余动作与结果全部丢弃——并把新句子作为目标自动开始新任务；若该开关关闭，只把新句子追加到任务输入框，等当前任务结束后手动开始。任务到达终态后无需重新开麦即可继续听下一轮（即使任务把别的 App 调到前台、本 App 在后台）；灵动岛先保留「已完成/失败/已停止」约 1.2 s 再切回「聆听」（期间用户继续说话会提前结束停留）。启用「语音识别」后，App 启动/回前台/任务结束/清空会话时自动开始监听；App 退到后台或锁屏后已开始的监听仍继续（依赖 `UIBackgroundModes: audio` + 活跃录音音频会话，状态栏显示麦克风使用指示）；若任务期间音频会话被系统打断（如来电）导致识别失败，则回到 App 前台后自动重新开始监听；点主界面麦克风可手动暂停/继续（暂停后不自动恢复）。
  - **云端录音转写（`provider == .openAICompatible`）**：`VoiceRecorder` 录 AAC/m4a（44.1 kHz 单声道）→ `RoutingASRClient` → `OpenAICompatibleASRClient` 调 `/audio/transcriptions`，点一下开始、再点一下结束并转写。
  - 两种方式都会在录音/监听前暂停静音保活、结束后按开关恢复；失败以顶部横幅可见提示。
- **Live Activity / 灵动岛（已完成）**：新增 Widget 扩展 `MiniSkydiveWidgets`（`project.yml` 中为 app-extension target，由主 App 嵌入 `PlugIns/MiniSkydiveWidgets.appex`）与 ActivityKit 控制器 `TaskLiveActivityController`。App 退到后台 / 锁屏时（`scenePhase == .inactive` 发起请求，`.background` 兜底重试）在灵动岛与锁屏显示实时状态：紧凑态为阶段图标 + 2 字标签（聆听 / 思考 / 执行 / 完成 / 失败 / 停止 / 待命），展开态为图标 + 主文案 + 说明（中间识别文本 / 动作原文 / 摘要 / 错误）+ 目标行与步骤号，最小态为图标；任务运行中展开态底部提供「停止任务」按钮（`StopTaskLiveActivityIntent`，在 App 进程内后台执行，点按直接停止当前任务、不把 App 切到前台）；回到 App 前台立即移除，前台期间不展示。详见 [2.6 节](#26-灵动岛--锁屏实时状态live-activity)。

### 界面说明

App 只有两个界面（未随仓库附带截图）：

- **主界面（`MainScreen`）**：顶部品牌栏 + 右上角设置齿轮；连接状态卡（iCTRL 状态胶囊：未启动/未配对/已就绪/检查中 + 模型配置胶囊）；「实时画面」卡片（`ScreenshotPreview`，任务中显示最新截图，空态为“等待第一张截图”）；字幕条（阶段标题 + 当前助手回复/状态）；「步骤记录」卡片（模型指令、执行动作、结果/警告/错误按顺序滚动，最多保留 200 条）；底部任务输入框 + 麦克风按钮 + 清空会话/停止任务/开始任务按钮；顶部错误/警告横幅。
- **设置页（`SettingsScreen`，sheet 弹出）**：四组玻璃卡片——iCTRL 引擎（服务地址、检查连接、配对状态、配对/解除配对）、模型（OpenAI 兼容：Base URL / Model / API Key / 最大步数 2–48）、语音识别（ASR：启用开关、识别方式「iOS 自带（设备端）/ OpenAI 兼容服务」、Language、识别到后立即开始任务开关、说到一半提前执行开关；选 OpenAI 兼容时显示 Base URL / Model / API Key）、后台保活（开关、运行状态、测试开启/停止）。修改自动保存（失焦/提交/关闭时写回）。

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
        │  ICTRL · Executors · LLM · ASR · Storage ·   │     Keychain 存储、静音音频保活
        │  Audio                                       │
        └──────────────────────────────────────────────┘
```

依赖方向为 **App → Presentation → Domain ← Infrastructure**。`Presentation` 不直接构造 `Infrastructure` 具体类型，只在 `AppContainer` 中装配并注入；替换执行器/LLM/ASR/存储只需改 `AppContainer` 的默认参数或测试注入点。工程含 3 个 target：主 App `MiniSkydiveIOS`、Widget 扩展 `MiniSkydiveWidgets`（仅编译 `MiniSkydiveWidgets/` 与 `Shared/LiveActivity/`，不引入 App 其余源码）与单测 `MiniSkydiveIOSTests`；App 侧全部类型为 `internal`，测试通过 `@testable import MiniSkydiveIOS` 访问。

`Domain` 不允许依赖 UIKit/SwiftUI/AVFoundation/Observation，当前实际 import 只有 `Foundation`、`CoreGraphics`、`ImageIO`。

### 2.2 数据流（一次任务）

1. 用户在主界面输入任务（或语音输入转写后填入）并点「开始任务」→ `AppModel.startTask()` 校验输入与模型配置、清空上一轮状态、按需启动静音保活 → `SkydiveBrain.startTask(goal:)` 返回 `AsyncStream<BrainEvent>`。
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
3. `AppModel` 消费事件流：更新 `phase`、`steps`、`caption`、`latestScreenshot`、顶部错误横幅；终态时复位运行状态（开关开启时保持静音保活）。
4. 用户点「停止任务」→ `SkydiveBrain.stop()` 取消在途 LLM 请求与任务、写入取消记忆、产出 `.stopped`；消费方取消迭代也会走同等清理。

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
- `SkydiveTheme.swift`：浅色/深色自适应色板（珊瑚主强调色 + 靛蓝/琥珀辅助，与 Android 默认墨迹色呼应）、圆角/间距/字号/阴影/动效 token。
- `SkydiveComponents.swift`：`StatusPill`、`GlassCard`、`GlassButtonStyle`、`StepRow`、`CaptionBar`、`ScreenshotPreview`（含加载 shimmer 与空态）、`ErrorBanner`。
- `SkydiveBackdrop.swift`：全局渐变背景 + 缓慢漂浮的光斑（`TimelineView`/`Canvas` 低频绘制，尊重「减弱动态效果」）。

### 2.6 灵动岛 / 锁屏实时状态（Live Activity）

像 macOS 端底部悬浮窗一样，App 退到后台后在灵动岛（及锁屏横幅）展示当前状态；回到 App 即收起。

- **共享类型**：`Shared/LiveActivity/TaskActivityAttributes.swift` 与 `StopTaskLiveActivityIntent.swift` 同时编译进主 App 与 Widget 扩展。前者定义 `TaskActivityAttributes` 与 `ContentState`（`phase` / `headline` / `detail` / `goal` / `step` / `canStop` / `updatedAt`），只依赖 Foundation + ActivityKit；后者提供展开态「停止任务」按钮的 `LiveActivityIntent`（`StopTaskLiveActivityIntent`）与 App 共用的停止信号桥 `LiveActivityStopSignal`。
- **分层**：`Domain/Protocols/LiveActivityControlling.swift` 定义 `LiveActivityStatus`（`idle/listening/thinking/acting/completed/failed/stopped` 快照）与协议；`Infrastructure/LiveActivity/TaskLiveActivityController.swift` 用 ActivityKit 实现：`Activity.request` 创建、`Activity.update` 原地刷新（更新按调用顺序串行排队）、`Activity.end(.immediate)` 结束；启动时清理上次残留的活动；系统关闭「实时活动」或请求失败时静默忽略（只写 `lastError` 与系统日志 `subsystem=ai.miniskydive.ios, category=LiveActivity`），不影响主流程。
- **生命周期**：`AppModel.onScenePhaseChange`——`.inactive`（正切到主屏 / 锁屏 / 任务切到别的 App，仍属前台过渡态，是 ActivityKit 允许发起 Live Activity 的时机）调用 `start`；`.background` 若尚未创建再兜底尝试一次；`.active` 立即 `end`。前台状态变化只更新已存在的活动，不会在前台开启。
- **任务期间持续监听与完成后的无缝续听**：任务期间实时监听保持运行（见第 1 节 P1 语音输入），不暂停/恢复识别；任务执行中识别到新的一句会中止当前任务并开始新任务（`AppModel.handleLiveInstructionWhileRunning`）。任务到达终态时，若灵动岛正在展示，`AppModel` 先记下终态保持（`liveActivityTerminalHold`，默认 1.2 s）。保持期内灵动岛显示「已完成 / 任务失败 / 已停止」，到时自动刷新为「正在聆听…」；若用户在保持期内就开口，`partial` 事件会立即结束保持并切换到聆听文本；若保持期内识别到完整的一句（`final`），按空闲规则直接以该句开始新任务。未在监听时（例如 ASR 未启用）后台停留在终态，回到前台或重新开始监听后更新。
- **阶段映射**（`AppModel.liveActivityStatus`）：

| 阶段 | 触发状态 | 主文案 | 灵动岛紧凑态 |
|---|---|---|---|
| `listening` | 实时监听中（说明为实时中间文本 /「已识别：…」/ 自动开始提示）、云端录音中、启动麦克风中 | 正在聆听… / 正在录音… / 正在开启语音监听… | 波形图标 + 聆听（天蓝） |
| `thinking` | 任务运行中且没有待响应的动作（模型思考）、慢校验中、语音转写中、请求停止中 | 正在思考… / 正在验证结果… / 正在识别语音… / 正在停止… | 脑图标 + 思考（靛蓝） |
| `acting` | 最近一轮指令的 `.action` / `.result` 步骤尚未进入下一轮 `.model`（说明为动作原文） | 正在执行动作 | 点按图标 + 执行（珊瑚） |
| `completed` / `failed` / `stopped` | 任务终态；灵动岛先保持约 1.2 s 再切回聆听（说明为摘要 / 错误 / 已停止；未在监听时保留到回到 App 或重新开始监听） | 已完成 / 任务失败 / 已停止 | 勾 / 警告 / 停止图标（绿 / 玫红 / 琥珀） |
| `idle` | 后台待命（ASR 未启用、手动暂停监听且无任务） | 待命中 | 暂停图标 + 待命（灰） |

- **展开态「停止任务」按钮**：`ContentState.canStop` 只在任务运行中（`thinking` / `acting` 等运行分支）为 `true`，`ExpandedFooter` 据此显示「停止任务」按钮，其余阶段显示「点按打开」。按钮触发 `StopTaskLiveActivityIntent`（AppIntents `LiveActivityIntent`）：系统在 **App 进程内**后台执行 `perform()`，不把 App 切到前台；它调用 `LiveActivityStopSignal.requestStop()`（`NSLock` 保护的 `pendingStop` 标记 + `NotificationCenter` 通知 `ai.miniskydive.ios.liveActivity.stopTask`）。`AppModel` 初始化时以主队列 block 观察者监听通知 → `handleLiveActivityStopRequest()`：仅当本实例正在跑任务（`isRunning`）时消费一次待处理标记并调用 `stopTask()`（与 App 内停止按钮相同，写入「已请求停止任务」并产出 `.stopped`）；若请求到达时 App 尚未创建 `AppModel`，待处理标记由初始化时的新实例消费一次；无任务运行时收到信号直接忽略。App 与 `.appex` 的 `Metadata.appintents/extract.actionsdata` 由 Xcode 自动抽取（含 `StopTaskLiveActivityIntent`，`openAppWhenRun=false`）。
- **界面**：`MiniSkydiveWidgets/TaskLiveActivityWidget.swift` 提供锁屏横幅（深色背景 + 图标 + 主文案 + 徽标 + 说明 + 目标行/步骤号，无按钮）与灵动岛（展开态：图标、主文案、说明、底部目标行 + `第 N 步` + 右侧按钮——任务运行中为「停止任务」，否则为「点按打开」；紧凑态：图标 + 2 字标签；最小态：图标）。点按按钮以外区域通过 `miniskydive://status`（`Config/Info.plist` 注册 `CFBundleURLTypes`，`RootView.onOpenURL` 刷新连接状态）回到 App，回到前台后活动自动结束。
- **配置**：`Config/Info.plist` 增加 `NSSupportsLiveActivities = true`；Widget 扩展 `Config/WidgetsInfo.plist` 声明 `NSExtensionPointIdentifier = com.apple.widgetkit-extension`，Bundle ID `ai.miniskydive.ios.widgets`。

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
│   │   ├── DesignSystem/               设计 token、玻璃表面、通用组件、背景
│   │   ├── Screens/                    MainScreen（主界面）、SettingsScreen（设置页）
│   │   └── ViewModels/                 AppModel（@Observable 全局状态与动作）
│   ├── Domain/
│   │   ├── Models/                     ActionCommand、ScreenSnapshot、ChatMessage、ReflectionDecision、AppSettings、BrainModels、AutomationModels
│   │   ├── Protocols/                  LlmService、ASRService、LiveSpeechRecognizing、LiveActivityControlling、ScreenshotSource、AutomationExecutor、SettingsRepository、ICTRLClientProtocol
│   │   ├── Parsing/                    ActionParser / LineActionParser（动作 DSL 词法与流式按行解析）
│   │   ├── Memory/                     MobilePrompts（系统提示词）、ConversationMemory（多模态记忆与压缩）
│   │   ├── Engine/                     SkydiveBrain（FAST_ACTION / SLOW_REFLECT 闭环状态机）
│   │   └── Imaging/                    CrosshairRenderer（CoreGraphics/ImageIO 画十字标记）
│   ├── Infrastructure/
│   │   ├── ICTRL/                      SecureEnvelope（v1 信封）、ICTRLTokenStore（Keychain）、ICTRLClient（whoami/pair/rpc）
│   │   ├── Executors/                  ICTRLExecutorBridge（截图源 + 动作执行器 + 坐标换算）
│   │   ├── LLM/                        OpenAICompatibleClient（SSE 流式 / reflect）、LlmError
│   │   ├── ASR/                        LiveSpeechRecognizer（实时持续监听）、SystemSpeechASRClient（单次文件转写）、OpenAICompatibleASRClient（multipart 转写）、RoutingASRClient（按 provider 分派）、ASRError
│   │   ├── Storage/                    KeychainSettingsStore（设置持久化）
│   │   ├── LiveActivity/               TaskLiveActivityController（ActivityKit 实时状态：请求/更新/结束、残留清理）
│   │   └── Audio/                      SilentAudioKeeper（后台保活）、VoiceRecorder（语音输入录音）
│   └── Resources/Assets.xcassets/      App 图标与强调色
└── MiniSkydiveIOSTests/
    ├── DomainTests/                    ActionParser、ConversationMemory、CrosshairRenderer、ReflectionDecision、SkydiveBrain、ASRSettings
    ├── ICTRLTests/                     SecureEnvelopeVector（Python 交叉向量）、ICTRLClient、ICTRLExecutorBridge
    ├── LLMTests/                       LlmClientStream、LlmClientReflect、ASRClient、SystemSpeechASRClient、LiveSpeechRecognizer、URLResolution、SettingsStore
    └── AppTests/                       AppModelStatus、AppModelTask、AppModelVoice、AppModelLiveVoice、AppModelLiveActivity、SilentAudioKeeper
```

## 4. 扩展点

- **新增执行器 / 截图源**：在 `Infrastructure/` 下实现 `ScreenshotSource`（`captureScreenshot() async throws -> ScreenSnapshot`）与/或 `AutomationExecutor`（`execute(_:snapshot:) async throws -> ActionOutcome`），然后在 `AppContainer.init` 传入（或替换默认的 `ICTRLExecutorBridge`）。不支持的动作请返回 `.unsupported`/`.ignored`，只有真实失败才抛错。`AppContainer` 的 `baseURLProvider` 实时读取 `SettingsBox`，设置页改地址无需重建。
- **新增 LLM 服务**：实现 `LlmService`（`streamFastAction` 返回 `AsyncThrowingStream<String, Error>`、`reflect` 返回 `ReflectionDecision`、`cancelActiveCall()` 可取消在途请求），在 `AppContainer` 的 `llm:` 参数替换。
- **新增 ASR 服务**：一次性的文件转写实现 `ASRService`（`transcribe(audio:filename:settings:) async throws -> String`），在 `AppContainer` 的 `asr:` 参数替换（默认 `RoutingASRClient`，按 `ASRSettings.provider` 在 iOS 自带与 OpenAI 兼容之间分派）；实时流式监听实现 `LiveSpeechRecognizing`（`start(language:onEvent:)` / `finish()` / `cancel()`，事件 `partial/final/failed/ended`），在 `AppContainer` 的 `liveSpeech:` 参数替换（默认 `LiveSpeechRecognizer`）。
- **替换实时状态（灵动岛 / 锁屏）实现**：实现 `LiveActivityControlling`（`isActive` / `start(status:)` / `update(status:)` / `end()`），在 `AppContainer` 的 `liveActivity:` 参数替换（默认 `TaskLiveActivityController`）；`AppModel` 只组装 `LiveActivityStatus` 快照，不直接接触 ActivityKit。
- **新增设置项**：在 `Domain/Models/AppSettings.swift` 增加字段（`Codable` 需用 `decodeIfPresent` + 默认值兼容旧数据），在 `AppModel.saveSettings` 做清洗/钳制，在 `SettingsScreen` 增加对应玻璃卡片组；如需在主界面展示，在 `AppModel` 增加计算属性。
- **未来扩展方向**：
  - iOS 26+ 新 Speech API（`SpeechAnalyzer` / `SpeechTranscriber`）：可在 `SystemSpeechASRClient` 内用 `if #available(iOS 26.0, *)` 分支替换 `SFSpeechRecognizer`，其余调用方不变；离线本地 ASR（SenseVoice / sherpa-onnx）同样只需新增 `ASRService` 实现并在路由中接入。
  - 多指手势 / 捏合 / 直接返回键：iCTRL 当前没有对应 RPC，需要 fork iCTRL（Apache-2.0）新增方法后在 `ICTRLExecutorBridge` 补映射。
  - 灵动岛更多交互按钮（如确认/取消）：沿用 `StopTaskLiveActivityIntent` + `Shared/LiveActivity` 信号桥模式新增 `LiveActivityIntent` 即可（在 App 进程内执行，不切前台）；当前已提供「停止任务」。
  - `screen_text` / `page_source` 辅助观察：iCTRL 已提供 OCR 文本与无障碍树 RPC，可在 `ScreenshotSource` 旁新增观察协议，把结构化屏幕文本并入提示词或在找不到坐标时兜底。
  - 多机 / 远程访问：当前仅支持本机回环 `127.0.0.1:8200`，`plain:true` 配对也仅回环可用；远程访问开关在 iCTRL 侧默认关闭，如未来支持需改用 X25519 `pub` 配对并注意网络安全。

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

### 实测验证结果（2026-12-27，Xcode 27.2 / iOS 27.2 模拟器 `MiniSkydive-iPhone17`）

| 检查项 | 命令 / 方法 | 结果 |
|---|---|---|
| 工程可复现 | `xcodegen generate --spec ios/project.yml --project ios` | 成功生成 `ios/MiniSkydiveIOS.xcodeproj`，工程文件内无绝对路径/用户名，无 `xcuserdata`/`DerivedData`/`.xcresult` 产物 |
| 干净构建 | `xcodebuild ... -derivedDataPath /tmp/dd-final clean build` | `** BUILD SUCCEEDED **` |
| 全量单元测试（2026-12-27 最新） | 共享模拟器 `MiniSkydive-iPhone17` 上执行 `ios/Scripts/test.sh` | `Executed 375 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **`，无跳过测试 |
| 全量单元测试（基线，2026-12-27 较早轮次） | `xcodebuild ... -derivedDataPath /tmp/dd-final test` | `Executed 353 tests, with 0 failures (0 unexpected)`，`** TEST SUCCEEDED **`，无跳过测试 |
| 构建产物 Info.plist | `plutil -p …/MiniSkydiveIOS.app/Info.plist` | `CFBundleIdentifier = ai.miniskydive.ios`、`MinimumOSVersion = 17.4`、`CFBundleDisplayName = MiniSkydive`、`UIBackgroundModes = [audio]`、`NSSupportsLiveActivities = true`、`CFBundleURLTypes` 含 `miniskydive`、`NSMicrophoneUsageDescription` 与 `NSSpeechRecognitionUsageDescription` 存在、`NSAppTransportSecurity` 含 `NSAllowsLocalNetworking = true` 及 `127.0.0.1`/`localhost` 的 `NSExceptionAllowsInsecureHTTPLoads = true` |
| Domain 依赖边界 | `grep -rhn "^import " ios/MiniSkydiveIOS/Domain \| sort -u` | 仅 `CoreGraphics`、`Foundation`、`ImageIO` |
| Liquid Glass 守卫 | `grep -rn "if #available(iOS 26" ios/MiniSkydiveIOS` + `grep -rn "glassEffect" …` | 3 处 `if #available(iOS 26.0, *)` 守卫；`glassEffect` 用于卡片/胶囊，`GlassEffectContainer` 用于控件组 |
| iCTRL 来源注释 | `head -3 ios/MiniSkydiveIOS/Infrastructure/ICTRL/SecureEnvelope.swift` | 文件头保留 `Adapted from iCTRL (https://github.com/OpenMinis/iCTRL, Apache-2.0, Copyright OpenMinis)` |
| 无 poki / fish-pocket 代码 | `grep -rni "poki\|fish-pocket" ios/` | 无匹配 |
| 无第三方依赖 | 查找 `Package.swift` / `Package.resolved` / SPM 配置 | 无 |
| 主界面可渲染（可选） | `xcrun simctl install/launch` + `xcrun simctl io … screenshot` | App 正常启动渲染主界面（标题栏、iCTRL「未启动」状态卡、实时画面空态、字幕条、步骤记录空态、底部输入栏与麦克风/开始任务按钮）；模拟器上连接 `127.0.0.1:8200` 显示 runner 未启动 |

| Widget 扩展嵌入 | `ls …/MiniSkydiveIOS.app/PlugIns` + `plutil -p …/MiniSkydiveWidgets.appex/Info.plist` | `MiniSkydiveWidgets.appex` 存在；`CFBundleIdentifier = ai.miniskydive.ios.widgets`、`CFBundlePackageType = XPC!`、`NSExtensionPointIdentifier = com.apple.widgetkit-extension`、`MinimumOSVersion = 17.4` |
| 无 poki / fish-pocket 代码（含扩展） | `grep -rni "poki\|fish-pocket" ios/` | 无匹配（Shared 与 Widget 扩展同样为零第三方依赖） |
| 灵动岛停止按钮元数据 | 检查 App 与 `.appex` 内 `Metadata.appintents/extract.actionsdata` | 两端均含 `StopTaskLiveActivityIntent`，`title = 停止任务`，`openAppWhenRun = false` |

测试类明细（共 28 个测试类 / 375 个用例，全部通过；其中带 * 的为本轮新增/扩充）：

| 目录 | 测试类（用例数） | 小计 |
|---|---|---|
| `DomainTests` | `ASRSettingsTests` (5)、`ActionParserTests` (32)、`ActionParserModelOutputTests` (6)、`ConversationMemoryTests` (9)、`CrosshairRendererTests` (3)、`InstantCommandMatcherTests` (8)、`ReflectionDecisionTests` (8)、`SkydiveBrainFastPathTests` (15*)、`SkydiveBrainTests` (20) | 106 |
| `ICTRLTests` | `ICTRLClientTests` (43)、`ICTRLExecutorBridgeOpenAppTests` (9*)、`ICTRLExecutorBridgeTests` (37)、`SecureEnvelopeVectorTests` (14) | 103 |
| `LLMTests` | `ASRClientTests` (9)、`LiveSpeechRecognizerTests` (5)、`LlmClientReflectTests` (12*)、`LlmClientStreamTests` (17*)、`SettingsStoreTests` (6)、`SystemSpeechASRClientTests` (6)、`URLResolutionTests` (11) | 66 |
| `AppTests` | `AppModelInstantTaskTests` (2)、`AppModelLiveActivityTests` (16)、`AppModelLiveVoiceTests` (22*)、`AppModelPartialPreemptTests` (7*)、`AppModelStatusTests` (18)、`AppModelTaskTests` (12)、`AppModelVoiceTests` (13)、`SilentAudioKeeperTests` (10) | 100 |

> 单元测试全部在模拟器上以 mock / fake / `URLProtocol` / 内存存储运行，不访问真实网络与真实设备。2026-12-27 在重建后的共享模拟器 `MiniSkydive-iPhone17` 上执行 `ios/Scripts/test.sh`，`Executed 375 tests, with 0 failures`；此前首次复跑时 `SkydiveBrainFastPathTests.testSpeculativePartialRejectedOrFailedActionDoesNotCommitMemory` 有 1 处错误文案断言不匹配（实际为 `执行失败（app_not_resolved）：找不到应用：微信`），已修正后全量通过。真机 App target 另经 `** BUILD SUCCEEDED **` 验证，测试 target 以 `-destination 'generic/platform=iOS' build-for-testing` 编译得到 `** TEST BUILD SUCCEEDED **`。测试日志里 `CVPixelBufferCreate returned err -6680` 是模拟器上 CoreGraphics/ImageIO 处理测试用小图（如 `CrosshairRendererTests`、`SkydiveBrainTests`）时的系统日志，不影响测试结果。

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
- runner 无界面，控制入口是它的通知（长按展开）：🟢 Server Ready（显示可见性：本机/LAN/附近；可启停远程访问与附近发现、停止服务）、配对请求（✅ Allow / ⛔️ Deny）、停止通知。除 Deny 外都需要手机解锁才能操作。
- **保持解锁**：建议把自动锁定设为「永不」。锁屏后截图为黑屏、点击无效；操作期间这台手机被“共享”，用户不能同时使用手机。熄屏状态下只读调用可能仍可工作。
- 默认只监听本机回环（Remote Access 关闭）；MiniSkydive 与 runner 在同一台手机上，**不需要开启远程访问**。

### 6.4 配对（MiniSkydive App）

1. 构建并安装 MiniSkydive App 到同一台 iPhone。
2. 打开 App → 右上角齿轮进入 **设置** →「iCTRL 引擎」→ 服务地址保持默认 `http://127.0.0.1:8200` → 点 **「检查连接」**：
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
- 模型是否已配置只要求 Base URL 与 Model 非空（与 API Key 无关）；未配置时点击开始任务会在界面提示，不会发起调用。

### 6.6 配置语音输入（P1，可选）

设置 →「语音识别（ASR）」：打开「启用语音识别」。识别方式默认「iOS 自带（设备端）」，无需 Base URL / API Key：首次使用会由系统申请语音识别与麦克风权限；Language 填 `zh-CN`、`en-US` 等（留空默认 `zh-CN`；`zh` 会自动补全为 `zh-CN`）。偏好设备端识别（`requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition`），当前语言不支持设备端时由系统回退到 Apple 服务器识别。启用后主界面会自动进入**持续实时监听**：说话时中间结果实时填入任务输入框，停顿约 1.5 秒自动收尾为一句并继续听下一句；「识别到后立即开始任务」（默认开启）打开时，识别到一句后自动以该句文本为目标开始任务，关闭时只填入输入框等待点「开始任务」；手动点麦克风暂停监听时不自动开始；模型未配置时只提示错误并继续监听。任务运行期间监听保持开启（麦克风不关闭，任务期间的中间结果不写入输入框，状态栏麦克风指示持续显示）；任务执行中说出新的一句时：默认开启「识别到后立即开始任务」会立即中止当前任务并以新句子开始新任务（barge-in；关闭时只追加到任务输入框，等任务结束后手动开始）；任务完成后无需开麦即可继续聆听下一句（任务把别的 App 调到前台、本 App 在后台时同样适用），灵动岛会先显示约 1.2 秒的「已完成/失败/已停止」再切回「聆听」。App 退到后台或锁屏后已开始的监听仍继续（系统状态栏显示麦克风使用指示、耗电增加）；仅当音频会话被系统打断（如来电）导致识别失败时，才需要回到 App 前台自动重新开始；点主界面麦克风可手动暂停/继续。需要云端服务时切到「OpenAI 兼容服务」，填写 Base URL（同上自动补 `/audio/transcriptions` 规则，默认 `https://api.openai.com/v1`）、Model（默认 `whisper-1`）、API Key、Language（默认 `zh`）；该模式不支持实时流式，点麦克风开始录音、再点一下结束并转写。失败会在顶部横幅显示原因。

### 6.7 灵动岛 / 锁屏实时状态（自动，无需配置）

- 前提：系统「设置 → 灵动岛」未关闭本 App 的「实时活动」；iPhone 需支持灵动岛（无灵动岛机型退化为锁屏横幅 / 顶部实时活动条）。首次在灵动岛出现时系统可能询问是否允许，选择允许即可。
- 用法：无需任何设置。**App 退到后台（回到主屏、锁屏、任务切换到别的 App）时自动在灵动岛显示当前状态**；回到 MiniSkydive 前台后自动移除。点按灵动岛/锁屏横幅回到 App。**任务运行中长按灵动岛展开后，底部右侧有「停止任务」按钮**，点按直接停止当前任务（无需打开 App、不离开当前正在操作的 App）。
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
- **未在真机单独确认**：非即时指令的快模型 partial 安全试探是否在语音中间句实际触发、rescue 请求在真机 6144 token 思考耗尽场景的触发、`earlyActionOnPartial` 开关在设置页的交互（组件与持久化有单测）、长时后台与弱网/超时场景。

**未验证（截至 2026-12-27，如实列出）**：

1. **SideStore 侧载与 DDI 重挂未验证**：真机 runner 走的是 Xcode `build-for-testing` / `test-without-building` + USB 路线（已跑通）；SideStore 免费签名（含 `.xctest` 相关开放 issue #16/#19）、LocalDevVPN/Clash Mi 回环、重启后重挂 DDI 的实际成功率未验证。
2. **后台保活长时间稳定性未验证**：`SilentAudioKeeper` 的状态机与恢复逻辑有单元测试、模拟器上真引擎可启动不崩溃，但锁屏/低电量模式/内存压力/长时间后台（数十分钟至数小时）下能否持续保活未在真机验证；被系统挂起或终止属于预期风险。
3. **灵动岛 / 锁屏实时状态未覆盖项**：真机已验证灵动岛紧凑态（主屏 / 系统设置 App 前台）、展开态（主屏 / 系统设置 App 前台）、聆听/思考/执行/完成/停止阶段切换、展开态「停止任务」按钮（运行中出现，非运行态为「点按打开」；点按后在后台直接停止任务）、任务执行中语音新指令（barge-in）切换任务与回到 App 后移除；**锁屏横幅样式与最小态（多活动并存时）未在真机截图确认**（锁屏截图在 iCTRL 下为黑屏），iOS 17.4–18 的表现、用户首次「允许实时活动」弹窗、后台待命超过 8 小时被系统自动清理后的表现未逐一实测。
4. **iOS 自带语音识别细节未完全验证**：真机已验证实时持续监听（中间结果实时填入、约 1.5 s 静音断句收尾、自动续听、多句追加）、App 退到后台（主屏幕）与锁屏状态下继续识别、识别到一句后自动开始任务并跑通（用 Mac 朗读语音测试，识别文本存在误识别）；并在后台串联跑通两轮：说“打开设置”→任务执行并打开系统设置→灵动岛显示完成后自动回到聆听→在设置页前台、本 App 后台的状态下再说“打开微信”→`open_app`/`wait`/`open_url weixin://` 多步执行→微信打开→完成后再次自动回到聆听（全程未回到本 App）；**任务执行中语音打断当前任务（barge-in）已验证一次**：后台执行“等待20秒”至第 3 步时（系统设置 App 在前台）说“打开备忘录”，旧任务在等待中被中止（未再继续等待步骤），灵动岛切「思考」→「执行」`open_app "备忘录"` →「完成」→「聆听」，系统备忘录被打开；关闭「识别到后立即开始任务」时任务中只填入输入框、以及任务中环境音误识别触发 barge-in 的行为仅有单测；系统打断（来电/耳机插拔）导致识别失败后回到前台自动重试的路径仅有单测，未在真机上实测；是否走设备端（`supportsOnDeviceRecognition`）未从日志确认，设备端不支持语言回退 Apple 服务器的路径、新设备首次授权弹窗、通话/Siri 打断与耳机插拔后的自动恢复、以及 iOS 17.4–18 上的表现未逐一实测。
5. **旧系统回退玻璃材质未实测**：iOS 17.4–18.x 的 `.ultraThinMaterial` 回退路径仅经过编译期与代码路径校验；模拟器/真机运行时为 iOS 27.x，实际走的是 iOS 26+ 原生 `glassEffect`。
6. **真机已跑通范围**：配对、截图、动作执行、慢校验与一条真实任务（“Open the Settings app”，模型 `deepseek-flash`）已跑通；锁屏/解锁、多轮复杂任务、中文键盘输入等场景仅做了部分覆盖；语音识别后自动开始任务与灵动岛状态联动已真机跑通一条（后台说“打开设置”→灵动岛 聆听/思考/执行/完成 → 打开设置）。

**已知限制**：

- **Live Activity / 灵动岛限制**：只在 App 退到后台/锁屏时出现，回到前台即移除（前台状态以 App 内界面为准）；展开态可在任务运行中点「停止任务」（仅停止当前任务，不提供确认/取消等其他操作；紧凑/最小态与锁屏横幅无按钮，点按回到 App）；系统关闭「实时活动」时静默不显示；活动在后台最多保留约 8 小时（系统限制）；App 被强杀时残留的活动会在下次启动 App 时清理；后台若因系统调度被挂起，灵动岛停留在最后一次状态（App 未加 `staleDate`）。
- **锁屏后 iCTRL 不可操作**：锁屏截图为黑、点击无效；长任务需保持解锁并设自动锁定为「永不」，操作期间用户不能同时使用手机。
- **无多指手势/捏合/直接返回键**：iCTRL 当前无对应 RPC，这些指令会被降级忽略；批注/覆盖层指令（pen/circle/ellipse/caption/label 等）同样只记警告不执行。系统提示词已按 iOS 能力重写、不再列出这些指令；若模型仍只输出这类指令，该轮按无效输出重试，连续 3 轮则明确失败，不会误判为“已完成”。
- **中文输入**：经 iCTRL 输入可能走屏幕键盘（拼音逐字，约 1 s/字），速度较慢。
- **模拟器无法验证真实 runner**：模拟器上连接 `127.0.0.1:8200` 只会得到“未启动”提示，这是预期行为。
- **iCTRL runner 依赖私有 XCTest/DDI 接口**：随 iOS 版本升级或新硬件形态可能失效，修复取决于上游或自行维护 fork。
- **免费账号签名/续签运维风险**：7 天证书需定期刷新，过期后 runner 无法启动；免费账号侧载名额仅 3 个。
- **模型费用与隐私**：任务文本与截图（JPEG）会发送到用户配置的模型服务；ASR 录音默认由 iOS 自带识别处理（设备端可用时离线，不可用时由系统回退到 Apple 服务器），切到 OpenAI 兼容服务时会发送到配置的 ASR 服务。实时监听开启期间麦克风持续处于使用状态（包括退到后台与锁屏），状态栏会显示麦克风使用指示。
- **iOS 自带语音识别限制**：`SFSpeechRecognizer` 单次请求适合短指令（约 1 分钟内，达到 50 s 会自动收尾并续听），依赖系统语音资源与权限；断句基于简单音量阈值（约 −40 dBFS，静音 1.5 s），嘈杂环境可能延迟断句（由 50 s 上限兜底），说话太轻或离麦克风太远可能不被检测；不支持的 locale、被拒绝授权、无语音输入都会以中文错误显示在顶部横幅并暂停自动监听（点麦克风或重存设置后重试）。实时监听期间会持续耗电；任务运行时会暂停识别但麦克风会话保持占用（状态栏麦克风指示持续显示），任务结束立即恢复聆听；默认识别到一句后立即自动开始任务（可在设置关闭；环境音/误识别也可能触发任务，误触发后点「停止任务」即可；三思谨慎的破坏性操作仍由模型按提示词约束，自动开始尚无二次确认）；iOS 不允许后台新开麦克风会话，因此 App 从其他 App 冷启动/首次进入前台时若监听启动失败（如实测偶发的 `CoreAudio 2003329396`），自动监听会延迟约 0.5 s 自动重试一次（权限被拒/取消类错误不重试）；重试仍失败才暂停自动监听并显示错误横幅，点一下麦克风即可恢复；若任务期间音频被打断导致无法续听，回到前台自动重试；长时间后台监听仍受 iOS 系统调度影响，未做数小时稳定性验证。
- **屏幕截图分辨率**：默认 `scale=2` 的 JPEG 截图，压缩与缩放可能影响小字识别；模型按截图实际像素坐标输出指令，执行桥负责换算。
- **即时快路径（零模型打开 App）限制**：只匹配整句单步的「打开某 App / 显式 URL / 回桌面 / 锁屏 / 等待」；带后续步骤或子目标的复合指令（如“打开设置并查看 Wi-Fi”）仍走模型闭环。自带 App 的 bundle id 别名表内置在 `ICTRLExecutorBridge`（覆盖备忘录、设置、相机、照片、日历、时钟、计算器、提醒事项、地图、Safari、邮件、信息、音乐、文件等常见 App，随 iOS 版本/系统语言变化可能需要维护）；第三方 App 依赖 iCTRL `resolve_app`（离线目录命中很快；未命中时会查 App Store，可能耗时数秒）。即时路径不截图复核，只以 iCTRL RPC 成功作为依据；失败（找不到 App、未安装、RPC 错误）会回落到模型闭环并由模型给出解释/替代方案。以上行为已于 2026-12-27 在真机验证（见本节开头记录）；其中“非即时指令的 partial 快模型安全试探”与去重/超时衔接由单元测试覆盖，本轮未在真机单独确认。

## 8. 第三方声明与许可

- 本目录代码随 MiniSkydive 仓库以 **Apache-2.0** 发布。
- `MiniSkydiveIOS/Infrastructure/ICTRL/SecureEnvelope.swift` 改编自 [iCTRL](https://github.com/OpenMinis/iCTRL)（**Apache-2.0**，Copyright OpenMinis）的协议 v1 信封实现，保留文件头来源署名；信封构造与测试向量与 iCTRL 的 Python 参考客户端交叉验证。
- `Domain/` 中的脑循环、动作 DSL 解析、对话记忆、提示词与 OpenAI 兼容客户端逻辑移植自本仓库 Android 端 `SkydiveMobileBrain.kt`、`ActionParser.kt`、`ConversationMemory.kt`（含 `MobilePrompts`）、`OpenAICompatibleClient.kt`（Apache-2.0），并按 iOS/iCTRL 能力做了适配：系统提示词按 iOS 能力重写（去除 iOS 不支持的画笔/覆盖层与 back/recent 指令，补充返回手势、`App-Prefs:root` 打开设置、输入框聚焦、键盘与 `press home` 等 iOS 规则）；覆盖层指令忽略、坐标换算、慢校验提示、无效指令轮次重试/失败。
- 未复制 **poki**（AGPL-3.0）或 **fish-pocket**（MIT + 商业限制）的任何代码。
- 未引入任何第三方 SPM / CocoaPods / 二进制包依赖，全部使用系统框架（SwiftUI、Observation、Foundation、CryptoKit、Security、AVFoundation、CoreGraphics、ImageIO）。

## 9. 开发 / 调试提示

- **模拟器安装与启动**：
  ```bash
  xcrun simctl boot MiniSkydive-iPhone17     # 如尚未启动
  xcrun simctl install MiniSkydive-iPhone17 /tmp/dd-final/Build/Products/Debug-iphonesimulator/MiniSkydiveIOS.app
  xcrun simctl launch MiniSkydive-iPhone17 ai.miniskydive.ios
  xcrun simctl io MiniSkydive-iPhone17 screenshot /tmp/main.png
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
