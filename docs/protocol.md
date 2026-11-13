# 官方协议核对

2026-11-06 在本机核对 `codex-cli 0.166.0` 的 `app-server --help`、`generate-ts` 输出和真实 JSON-RPC 响应。已运行的 daemon 自报 `0.167.0`。生成文件仅用于研究，不作为运行时或依赖提交。

官方参考：[Codex App Server](https://learn.chatgpt.com/docs/app-server#auth-endpoints)。应用使用 `initialize` → `initialized` 握手，之后只发送账户额度及用量读取，不创建线程、不发送推理请求。

## 已确认的差异

- daemon 提供 `app-server-control/app-server-control.sock`，CLI 有 `app-server proxy`。本机 probe 未在超时内收到初始化响应；自管 stdio 连接成功。不能因此断言其他安装上的 daemon 也不可用，应用每次启动仍进行一次有界尝试。
- 实际 `account/rateLimits/read` 返回 `accountId` 和 `ordinaryUsageAllowed`，当前生成的部分 TS 定义未完整覆盖这些字段。解析器接受可选新字段，不依赖严格的完整响应解码。
- 本账号的每周额度位于 `primary`，而非必须是 `secondary`，时长为 `10080` 分钟。UI 按实际时长命名；没有返回 5 小时窗口时不造一个。
- `rateLimitsByLimitId` 是多 bucket 权威视图，`rateLimits` 是兼容视图。同一 bucket 不能记录两遍。
- 额度百分比是 `usedPercent`，显示值为 `100 - usedPercent`；`resetsAt` 为 Unix 秒。
- 服务端响应和稀疏通知没有明确观测时间。读取使用请求开始时间作为保守界限；通知不靠接收顺序覆盖可信事件，触发受 in-flight 保护的主动补读。
- `rateLimitReachedType`、`spendControlReached`、`ordinaryUsageAllowed` 的限制状态独立于剩余百分比。未知的 spend-control 状态不能自动解除之前的限制。
- `rateLimitResetCredits.availableCount` 权威；`credits` 可以为 null、空数组或少于总数。`expiresAt` 也可为 null。
- `account/usage/read` 的 `dailyUsageBuckets` 只含 `startDate`、`tokens`，不含每日模型/输入输出细分，也未指明日期时区。因此将其保留为独立账户级汇总，不拿它与本机模型明细相加。
- 实际本机会话 `session_meta` 含 `creator_account_id`；`turn_context.model` 给出当时模型。`event_msg.token_count.info` 包含累计用量、单次用量、缓存输入、cache-write input、输出、推理输出等；额度字段使用 snake_case。

旧版 CLI 缺少每日用量接口时，本地统计仍可工作。CLI 或账户异常保留最近数据，底栏显示错误/陈旧状态。应用不读取任何私钥、认证 Token 或 cookie，不通过非官方接口采集账户数据。

## 第三方额外重置预测

2026-11-12 核对 `https://codex-reset.com/api/forecast`，本机 URLSession 请求 HTTP 200。该公共接口与官方账户采集独立，不需要账户凭据。

- 顶层 `probabilities.raw_24h/raw_48h` 为直接全局重置的历史模型估计（0–1）；顶层 `rounded_*` 可能包含发卡暗示带来的展示下限，不能用于直接重置。
- `reset_outlook.scope == global_or_new_banked` 是直接重置或新增重置卡的综合展望，`rounded_*`（0–100）在发卡或未分类消息卡右侧按 24h、48h 分两行显示，悬停和无障碍提示说明统计范围。没有单独的发卡概率，不反推或拆分综合数值。
- `reset_outlook.tease_signal.reset_type == banked` 为发卡暗示。嵌套 `tease_signal` / `display_signal` 字段存在时具有权威性，包含明确的 `null`（消息已撤下）；只有字段缺失时才回退到顶层兼容字段。只根据显式 `reset_type/reset_kind` 分类，不依据全局 scope 或推文关键词猜测。
- 已宣布消息仍不等于账户到账。`last_reset_at` 仅撤下已落地的直接重置暗示；`last_opportunity.types` 包含 banked 时才用其时间撤下发卡暗示。第三方数据不会改写额度历史或增加本账户重置卡数。
- 消息使用 `expires_at` 或宣布窗口的 `end_at`，缺失时最多保留发帖后 60 小时。接口数据超过 30 分钟时不继续展示概率和信号。字段变化、离线和 403 不影响官方用量采集。

消息卡仅展示有效且带原始消息链接的信号；纯模型概率不会单独生成卡片。没有可点击消息时隐藏整个模块。卡片整行通过 Link 打开经校验的原始 URL，不再展开详情。

2026-11-13 发卡后的实际响应仍保留顶层旧暗示，但 `reset_outlook.tease_signal` 和 `display_signal` 已为 null，`last_opportunity` 记录 2026-11-12 22:28:26 UTC 的 banked 落地。回归测试覆盖此形状，防止已撤下的消息退化为「类型未明」后继续展示。已解析预测缓存带解析版本号；旧版无版本缓存不再使用，启动重新获取，避免缓存恢复旧提示。
