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

旧版 CLI 缺少每日用量接口时，本地统计仍可工作。CLI 或账户异常保留最近数据，底栏显示错误/陈旧状态。应用不读取任何私钥、认证 Token 或 cookie，不进行非官方 HTTP 抓取。
