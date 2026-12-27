# 动作后等待策略（自适应 + 保守回退）

（已验证：实现与单测；真机等待缩短后的截图时机尚未复测，见「真机验证步骤」）

## 背景

旧实现对所有动作使用固定等待：`click 320ms`（后接 `type` 时 300ms）、`type 240ms`（后接提交 160ms）、`drag/scroll/press 420ms`、`open_app/open_url 1300ms`、partial 试探动作后 250ms。真机实测 click 后等待 328–358ms，而 iCTRL 的 `tap` 自身已经等待画面稳定并在返回值里带 `settle:{stable, screen_changed, waited_ms}`。

现在 `ICTRLExecutorBridge` 把 `settle` / `page_check` / `hint` / `touch_may_be_dropped` / `app_switched_to` 透传到 `ActionOutcome` 结构化字段，闭环层 `SkydiveBrain` 通过纯策略 `ActionWaitPolicy` 决定等待时长。

**顺序不变**：动作 RPC 返回 → 按策略 sleep → 下一轮循环开头再发起新的 `screenshot` RPC。不会把截图与动作并行，也不会在动作返回前抓帧。

## 等待表（毫秒）

| 动作场景 | 旧固定等待 | 新自适应等待（生效条件命中时） | 保守回退 |
|---|---:|---:|---:|
| click / double_click / right_click | 320 | 120 | 320（`screen_changed == false` 时 520） |
| click 后同轮紧跟 `type` | 300 | 120 | 300（无变化 500） |
| type | 240 | 100 | 240（无变化 440） |
| type 后同轮紧跟提交型 `press enter/return/search` | 160 | 80 | 160（无变化 360） |
| drag / scroll / press | 420 | 130 | 420（无变化 620） |
| open_app / open_url | 1300 | 250 | 1300（无变化 1500） |
| partial 试探动作后 | 250 | 120 | 250（无变化仍 250） |
| wait | 0 | 0 | 0 |

## 生效与回退条件

只有同时满足以下条件才走短等待（`ActionWaitPolicy.Decision.reason == .settledFast`）：

1. 动作状态是 `.executed`（正常成功）；
2. `ActionOutcome.settle` 存在且非空（旧 runner / mock / 未返回 settle 的动作**不缩短**）；
3. `settle.stable == true`；
4. `settle.screen_changed != false`；
5. `touch_may_be_dropped != true`。

以下任一情况保守回退到旧等待（绝不比旧值更短）：

- 没有 `settle` 字段 / 旧 runner / 测试 mock / 动作未返回 settle；
- `settle.stable == false`（画面仍在变化/加载）→ 旧值；
- `settle` 只有 `skipped`（例如 `launch_app` 因截图过慢未观察，`stable == nil`）→ 旧值；
- `touch_may_be_dropped == true` → 旧值；
- `screen_changed == false` → 旧值 + 200ms 宽限（给晚响应页面机会；partial 保持 250ms）；
- 执行未成功/异常（`didSucceed == false` 或 `outcome == nil`）→ 旧值；闭环层对抛错失败沿用原有「不加等待，下一轮重新截图」路径，不缩短任何既有等待；
- `ActionWaitPolicy.adaptiveEnabled == false` → 全部走旧值。

实现位置：

- 策略纯类型：`ios/MiniSkydiveIOS/Domain/Engine/ActionWaitPolicy.swift`
- 接入：`ios/MiniSkydiveIOS/Domain/Engine/SkydiveBrain.swift`（click/type/press/drag/scroll/open_app/open_url 与 `speculativePartialStep`）
- 反馈来源：`ios/MiniSkydiveIOS/Infrastructure/Executors/ICTRLExecutorBridge.swift`

## 成本与收益估算（基于 2026-12-27 真机样本）

- click 固定等待实测中位 338ms × 37 次，缩短到 120ms 后约省 7.5–8 s/批（报告口径约 2.8% 总时长）；若 `screen_changed == false` 的点击（样本 3/40）回退 520ms，每次多 200ms，总计 < 1 s。
- open_app 13 次中 3 次走模型闭环，每次 1338ms → 250ms，约省 1–3 s；无 `settle` 或 `skipped` 的启动保持 1300ms。
- 风险：若某些第三方 App 在 `settle.stable=true` 之后仍晚于 120ms 追加内容（如网络数据晚到），可能多花一轮确认；保守回退条件与下方真机复测用于校验。

## 真机验证步骤（参照截图时机报告）

1. 解锁真机，确认 iCTRL runner 运行（`~/Library/Application Support/Skydive-iOS-Device/start-ictrl-runner.sh`），安装本分支构建并跑一条多步任务（如「搜索粑粑柑」或在美团选商品到结算页但不支付）。
2. 只读导出证据（与截图时机报告相同）：
   ```bash
   UDID=00008150-00144D6111D8401C
   mkdir -p /tmp/ios_verify && cd /tmp/ios_verify
   xcrun devicectl device copy from --device $UDID --domain-type appDataContainer \
     --domain-identifier ai.miniskydive.ios \
     --source "Library/Application Support/MiniSkydive/TaskHistory/history.json" --destination ./history.json
   xcrun devicectl device copy from --device $UDID --domain-type appDataContainer \
     --domain-identifier ai.miniskydive.ios \
     --source "Library/Application Support/MiniSkydive/TaskHistory/screenshots" --destination ./screenshots
   xcrun devicectl device copy from --device $UDID --domain-type appDataContainer \
     --domain-identifier com.hfwang0318.miniskydive.ictrl.uitests.xctrunner \
     --source "Library/Logs/iCTRL/ictrl-$(date +%Y-%m-%d).log" --destination ./ictrl-runner.log
   ```
3. 逐条比对：
   - `history.json`：每个 `action` 的 `result` 时间戳（动作完成）与下一张 `screenshots[].capturedAt`（UTC epoch 秒；runner 日志行首为设备本地 UTC+8，比较前统一时区）。
   - runner 日志：`⏱ ✓ tap`（动作 RPC 返回）与下一条 `→ screenshot`（下一轮抓帧请求）的差值；预期 click 从 +330–364ms 降到约 +130–170ms（120ms 等待 + 请求开销），出现 `settle stable=false` / `changed=false` / 无 settle 时仍为旧差值（+330–380ms / +520ms / +1330ms）。
   - 确认 **0 次**下一张截图早于动作完成、0 次动作前旧帧（尤其慢转场/弹层/App 启动）。
4. 覆盖慢转场/弹层/App 启动各重复 10 次：
   - 慢转场/弹层：点击后比较前后截图像素差，并对照 runner 日志 `🧘 settle ... stable=... changed=...`；若 `stable=true` 但下一张图仍近似上一张，说明该 App 在稳定后仍晚渲染，记录 App 名并评估是否需要将对应动作改回旧等待。
   - App 启动：确认 launch_app 返回 `settle.stable=true` 时 250ms 后截图已是目标 App 可见画面；出现 `settle.skipped` 或 `stable=false` 时应观察到保持 1300ms。
5. 观察 `settle.screen_changed=false` 的点击：应看到等待变为约 520ms 且模型下一轮收到 `[ACTION FEEDBACK] screen_changed=false ...` 反馈，不再重复同坐标。

## 回滚方式

- 一键回滚（不改逻辑）：把 `ActionWaitPolicy.adaptiveEnabled` 改为 `false`，所有分支立即回到旧固定等待值（`legacyClick` 等常量）；单测 `testSettledOutcomesUseShortWaitsForEachAction` 需相应调整或按开关分支验证。
- 部分回滚：把对应动作的 `fast*` 常量改回旧值（如 `fastClick = 320`、`fastLaunch = 1300`）。
- 本策略不涉及持久化数据/协议字段，回滚只影响动作后等待时长，不影响历史数据兼容。

## 附：支付安全检查的时延影响（同一闭环链路）

- 执行层 `ICTRLExecutorBridge` 在未确认任务的点击类动作前查询一次 `page_source{visible_only:true,max_children:50}`（实测约 250–400ms），按截图内容哈希缓存 30s、最多 8 个画面；同一画面后续点击直接命中缓存。
- 闭环层在模型思考阶段并发预取当前截图的 `page_source`（`prefetchPaymentRisk`），通常完全被 1.8s 左右的模型耗时掩盖；模型返回后若预取尚未完成，只等待剩余时间。
- 已确认支付的任务（目标显式确认/`confirmPaymentOnce()`/`confirmedPayment`）不发 `page_source`，直接点击。
- `page_source` 失败或无带文本节点时：目标带支付/下单风险线索则保守拦截（`payment_check_unavailable`）；普通画面放行，不阻塞正常点击。
- 真机局限：纯图片/无 accessibility 标签的自绘支付按钮只能依赖 runner 附带的 `ocr_items` 回退；tree 与 OCR 都读不到时按上述 unknown 策略处理。真机需抽样确认美团/淘宝等结算页 `page_source` 是否能看到“极速支付/提交订单”等文本。
