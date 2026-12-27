# iOS 模型快决策 A/B 调参验证方案

（事实状态：方案为待执行；埋点/缓存代码已在本分支实现，默认参数未改。）

## 1. 背景与已确认事实

- 2026-12-27 真机 24 条任务中，**模型快决策占 45.6%**（124.4 / 272.5 s，63 轮，中位 1.84 s、P90 2.95 s、最大 3.76 s）。
- 现有数据**无法拆分**网络上传、排队、TTFT（首 token）、生成三个阶段；尚未证明“上下文/图片数拖慢模型”（按图数分桶无单调趋势：首图 1.65 s、≥6 图 1.92 s）。
- 每轮携带 ≤6 张图，约 0.5–1.3 MB base64，且原先每轮在 `ConversationMemory.buildOpenAIMessages` 对同一帧重复 `base64EncodedString()`。
- 系统提示词约 7.4 KB（`MobilePrompts.swift`）；快决策 `max_tokens=768`、`temperature=0.1`，慢校验 `max_tokens=6144`、`temperature=0.2`。
- 本次（W2）默认只上线低风险项：**单帧 base64 惰性缓存**（同一帧只编码一次，旧帧释放）；其余调参项只做方案，不改默认值。

## 2. 指标口径与数据来源（已实现）

- LLM 客户端：`OpenAICompatibleClient.streamFastActionMeasured` / `streamFastAction(onMetrics:)` / `reflectMeasured` 产出 `LlmCallMetrics`：
  - `requestStartAt`、`firstTokenAt`（首个非空 `delta.content`，TTFT 基准）、`firstLineAt`（累计内容首次出现换行；流结束仍无换行时等于 `streamEndAt`）、`streamEndAt`；
  - 派生毫秒：`totalMs`、`timeToFirstTokenMs`、`timeToFirstLineMs`、`generationMs`；
  - `payloadBytes`（实际 HTTP body 字节数）、`imageCount`（messages 带图消息数）、`messageCount`、`maxTokens`、`temperature`；
  - `usagePromptTokens` / `usageCompletionTokens` / `usageTotalTokens`（SSE 末尾 `usage` chunk 或非流式 `usage`；代理不返回则为 nil）；
  - `rescueUsed` / `requestCount`（reflect 补救请求）、`error`（失败/取消时）。
- 历史落盘（W3 接入后）：`TaskHistoryRecord.turns: [TaskTurnMetric]?`、`auditEvents: [TaskAuditEvent]?`、`configSnapshot: TaskConfigSnapshot?`；截图元数据含 `originalPixelWidth/Height`、`storedPixelWidth/Height`、`role`、`originalReference`。
- 外部采集：真机 `history.json`（UTC `secondsSince1970`）+ `screenshots/` + `originals/` + iCTRL runner 日志。
- 每个 A/B 单元至少统计以下指标：
  - 耗时：`timeToFirstTokenMs`、`timeToFirstLineMs`、`totalMs`、`generationMs`、`payloadBytes`；
  - 质量：任务完成率、首次有效指令率、无效/畸形输出率（`invalidTurnStreak`、`<system>...` 被误当完成等）、误动作率（重复点击/无变化点击/错 App）、慢校验触发率与耗时、用户打断/停止率；
  - 代价：`usagePromptTokens` / `usageCompletionTokens`、历史存储体积（`screenshots/`、`originals/`）。

## 3. A/B 实验项

> 统一要求：单变量实验；使用固定真机 + 固定网络（同一 Wi‑Fi/蜂窝）；每臂≥60 轮模型调用（24 条任务/日约 63 轮 → 约 1–2 天真机数据）；交替开关（奇数日 A/偶数日 B）以抵消日期漂移；实验期间 `configSnapshot` 必须能区分两臂配置。

### 实验 1：历史图片数量（3 vs 6）

- 假设：减少带图轮数可降低 `payloadBytes` / 上传耗时 / TTFT，且不显著降低长任务的上下文正确率。
- 改动点：`ConversationMemory.init(keepRecentImages:)` 由 6 调为 3（或经 `AppSettings`/功能开关注入）；`TaskConfigSnapshot.keepRecentImages` 记录实际值。
- 所需指标：上述全部耗时与质量指标，重点 `payloadBytes`、`timeToFirstTokenMs`、`timeToFirstLineMs`、任务完成率、重复点击/误动作率。
- 判定阈值：若 P50 `totalMs` 下降 ≥10%（或 TTFT 下降 ≥15%）且任务完成率下降 ≤2pp、误动作率不升高 → 采用 3；若完成率下降 >5pp 或慢校验触发率上升 >5pp → 回滚 6。
- 护栏/回滚：保留监控“需要看上一张图定位坐标”的失败样本；回滚只需恢复 `keepRecentImages = 6`（无数据结构变更）。

### 实验 2：截图分辨率 / JPEG 质量降采样

- 假设：模型输入像素减少可降低 `payloadBytes` 与模型视觉编码耗时（TTFT）；但要保留坐标精度。
- 改动点（二选一，先做低风险方案）：
  - 方案 A：仅调 JPEG 质量（如 0.78→0.65，分辨率不变，坐标空间不变）；
  - 方案 B：长边降采样（如 1206→900 或 720），**必须同步改写坐标映射**（模型输出坐标空间 → iCTRL 点坐标的缩放系数），否则会系统性点偏。当前桥接按截图 `pixelWidth/pixelHeight` 与 `scale` 换算，需在 `SkydiveBrain`/`ICTRLExecutorBridge` 侧确认并回归。
- 所需指标：`payloadBytes`、`timeToFirstTokenMs`、`totalMs`、坐标命中率/无变化点击率（`settleChanged == false`）、误点率、任务完成率。
- 判定阈值：方案 A 若 `payloadBytes` 降 ≥15%、`totalMs` 降 ≥8%，且无变化点击率上升 ≤1pp → 采用；方案 B 需坐标命中率不下降、无变化点击率不上升，否则不采用。
- 护栏/回滚：方案 B 必须用“已知坐标按钮”回归（如购物车按钮、结算按钮）验证坐标换算；任一误点率上升 >2pp 或出现支付区误触 → 立即回滚。任务历史保留 900px 存档与原图证据用于复核。

### 实验 3：`max_tokens` 768 调整（如 512 / 1024）

- 假设：快决策通常只输出 1–3 条指令，512 可能已足够并缩短尾部生成；或某些多指令回合需要 1024 才能避免截断。
- 改动点：`OpenAICompatibleClient.fastActionMaxTokens` 改为可配置值；`TaskTurnMetric.maxTokens` 与 `configSnapshot.fastMaxTokens` 记录实际值。
- 所需指标：`usageCompletionTokens`、`generationMs`、`totalMs`、截断/解析失败率（`error`、空回复、半截指令）、无效输出重试率、任务完成率。
- 判定阈值：512 vs 768——若 `totalMs` 下降 ≥5% 且截断/解析失败率上升 <0.5pp、完成率持平 → 采用 512；若截断/解析失败率上升 ≥1pp → 回滚 768。1024 仅在 768 下仍有 >1% 截断时验证。
- 护栏/回滚：只改常量/配置；回归 `LlmClientStreamTests` 中请求体 `max_tokens` 断言，回滚即恢复 768。

### 实验 4：系统提示词瘦身

- 假设：7.4 KB 系统提示词增加 `usagePromptTokens` 与上传字节；压缩冗余示例/重复规则可降低 TTFT 与 token 成本，同时保持指令遵循率。
- 改动点：精简 `MobilePrompts.systemPrompt`（保留 `[MODE: FAST_ACTION]`/`[MODE: SLOW_REFLECT]` 协议头、iOS 支持指令白名单、支付确认与畸形输出约束）；`TaskConfigSnapshot.systemPromptByteCount/systemPromptHash` 自动记录版本。
- 所需指标：`usagePromptTokens`、`payloadBytes`、`timeToFirstTokenMs`、`timeToFirstLineMs`、指令格式错误率、`say/noop/done` 误用率、任务完成率、误动作率。
- 判定阈值：提示词体积降 ≥25% 且 `usagePromptTokens` 降 ≥20% 时，若完成率降 ≤2pp、格式错误率不升高、无支付/畸形输出回归 → 采用；若任何安全约束相关失败（未确认支付、畸形输出当完成）出现 → 回滚。
- 护栏/回滚：提示词与代码同仓库版本化；回滚恢复旧提示词即可，历史记录可通过 `systemPromptHash` 区分实验期数据。

### 实验 5：图片 base64 编码缓存（已实现，低风险；验证收益）

- 假设：同一帧只编码一次、旧帧释放，可减少主线程/CPU 编码耗时与内存抖动；不改变模型输入语义。
- 改动点：已实现 `ConversationMemory.ImageBase64Cache`（`Turn` 级惰性缓存、`buildOpenAIMessages` 复用、出窗/跨任务 `release()`）；默认开启，无开关。
- 验证方式：对比“缓存 vs 关闭缓存”的本机耗时（可在测试中用 `base64EncodingCount` 验证编码次数；真机以 Instruments/日志观察每轮就绪到请求发出的间隔）。默认保持不变，若发现异常再回退到直接编码。
- 所需指标：每轮 `requestStartAt` 前准备耗时（W3 打点 `screenshotDecodeMs` 旁可加 `promptBuildMs`）、内存占用、模型输入字节一致性。

### 实验顺序（推荐）

1. 先上线/验证埋点（本次 W2 已提供）与编码缓存（实验 5），确认 `history.json` 能稳定读出 `turns`/`usage`/`payloadBytes`。
2. 实验 1（3 vs 6 图）与实验 3（`max_tokens`）互不干扰，可串行进行，各 1–2 天。
3. 再做实验 2A（JPEG 质量），最后视坐标回归结果决定是否做 2B（降采样）。
4. 实验 4（提示词瘦身）最后做，单独一臂并重点盯安全/格式指标。

## 4. 真机采集与导出步骤

1. 解锁真机（iPhone 17 Pro，iOS 27.3），确认 iCTRL runner 正在运行、App 为当前分支 Debug/Release 构建。
2. 按固定脚本执行任务（建议：打开 App ×5、搜索“粑粑柑”、在美团选商品到结算页、连续点击回归、设置页导航），每次实验臂至少完成 10 条以上多步任务，记录开始/结束 UTC 时间与臂标识。
3. 只读导出（示例 UDID 用占位符，按实际替换）：

```bash
UDID=<device-udid>
OUT=/tmp/ios-ab-$(date +%Y%m%d-%H%M)
mkdir -p "$OUT"
xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer \
  --domain-identifier ai.miniskydive.ios \
  --source "Library/Application Support/MiniSkydive/TaskHistory/history.json" --destination "$OUT/history.json"
xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer \
  --domain-identifier ai.miniskydive.ios \
  --source "Library/Application Support/MiniSkydive/TaskHistory/screenshots" --destination "$OUT/screenshots"
xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer \
  --domain-identifier ai.miniskydive.ios \
  --source "Library/Application Support/MiniSkydive/TaskHistory/originals" --destination "$OUT/originals"
xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer \
  --domain-identifier com.hfwang0318.miniskydive.ictrl.uitests.xctrunner \
  --source "Library/Logs/iCTRL/ictrl-$(date +%Y-%m-%d).log" --destination "$OUT/ictrl-runner.log"
```

4. 汇总字段（`history.json`，时间均为 UTC `secondsSince1970`）：
   - 每条任务：`goal`、`startedAt`、`endedAt`、`outcome`、`configSnapshot`（模型/参数/图片数/提示词 hash）；
   - `turns[]`：`step`、`screenshotSequence`、`requestStartAt/firstTokenAt/firstLineAt/streamEndAt/totalMs`、`payloadBytes`、`imageCount`、`messageCount`、`usage*`、`actionRpcStartAt/actionRpcEndAt/settle*`、`reflectMs/reflectDecision`、`speculation*`；
   - `auditEvents[]`：`task.start/stop/barge_in`、`asr.partial/final`、`speculative.partial`、`ictrl.ready/stop`、`payment.guard`；
   - `screenshots[]`：`storedPixelWidth/Height` 与 `originalPixelWidth/Height` 核对是否与文件一致，`role=verification` 帧是否保留。
5. 统计口径：按臂分组计算中位数/P90（轮级）+ 任务级完成率/停止率/误动作率；剔除明显非模型原因（iCTRL 不可达、ASR 明显残缺前缀）的样本并单独报告数量。样本量不足或置信区间重叠时延长采集而非提前下结论。

## 5. 护栏与回滚总则

- 任何实验若出现以下任一情况立即停止并回滚：支付/转账类未确认动作、`<system>...` 等畸形输出被当作完成落盘、任务完成率下降 >5pp、误动作/无变化点击率上升 >2pp、用户打断/停止率显著上升（>5pp）。
- 所有参数改动必须保持旧 `history.json` 可读（新字段全部可选）；回滚不得删除历史数据。
- 实验期数据必须能通过 `configSnapshot` 与 `turns` 回溯到具体配置；无法区分配置的数据不纳入结论。
