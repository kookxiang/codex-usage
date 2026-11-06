# Codex Usage

原生 macOS 菜单栏额度监控：SwiftUI + AppKit + Swift Charts，macOS 14 或更新版本。界面依照提供的两张 Demo，保留顶部额度、周期曲线、青色 Token 柱状图、日期模型明细、重置卡和底部状态栏。

## 编译运行

直接用 Xcode 打开 `CodexUsage.xcodeproj`，选择 **CodexUsage → My Mac** 运行。项目只使用本地 Swift Package，没有第三方 Swift 依赖。应用设置 `LSUIElement`，不显示 Dock 图标。

```sh
./script/build_and_run.sh --verify
swift test
```

默认脚本停止旧应用、编译、启动；`--show` 启动后打开 Popover；`--debug` 使用 LLDB；`--logs` / `--telemetry` 查看系统运行日志。Codex 的 Run 按钮已绑定此脚本。

需要本机已有登录状态的官方 Codex CLI。依次查找 `CODEX_USAGE_CLI`、`~/.local/bin/codex`、Homebrew 路径和 Codex.app 内的 CLI。`CODEX_HOME` 默认为 `~/.codex`。Finder 启动的 GUI 不继承交互式 shell 环境；使用自定义路径时从配置了这些环境变量的终端启动构建脚本或 Xcode。

## 界面交互

- 菜单栏显示主要额度，点击打开面板。多个额度窗口通过顶部菜单切换，默认优先展示较长周期。
- 实际曲线只包含采集到的点；按窗口时长和重置时间隔离周期。灰色虚线是匀速参考，红色点是最新记录。精确重置日期位于图下，也可悬停查看。
- 全周期线性预测在消耗至少 1%、周期经过至少 1% 且不少于 5 分钟、至少两个样本相隔 1 分钟后展示。它是趋势估计，不是服务端承诺。
- 默认 Token 图优先展示**账户汇总**，服务端没有每日数据时自动回退**本机会话、本机时区**。悬停时仅在标题右侧显示日期与总量，不遮挡柱子；点击选中，再点击同一天取消；聚焦图表后左右键切换日期、Escape 取消。模型按用量降序排列，不再重复日期标题。
- 图表下方没有来源切换行。账户汇总覆盖其他设备且未说明日期时区，不能与本地数据相加；模型明细始终来自本机，具体统计口径移至底栏状态详情按需查看。
- 重置卡总数采用 `availableCount`。未来 7 天内过期的可用卡始终展示，箭头只控制其他卡。未知日期不推测；数量和详情不齐全时说明缺失信息。
- 底栏可刷新（⌘R）、退出（⌘Q）；点击左侧状态可查看完整错误或重新扫描本地 Token 用量。内容自动增高，超出屏幕时内容区滚动，底栏保持可见。

## 数据路径与采集

全部数据保存在 `~/Library/Application Support/CodexUsage/`：

| 文件 | 内容 |
| --- | --- |
| `quota-history.jsonl` | 归一化额度快照、观测及接收时间、来源、可信度、周期、限制状态 |
| `token-history.jsonl` | 去重后的事件增量、账户/会话、时间、模型、Token 分类及覆盖范围 |
| `session-cursors.json` | 文件 inode、已完成行偏移、模型与累计计数检查点 |
| `server-summary.json` | 官方账户每日汇总和重置卡缓存 |

只保存用量元数据，不保存消息正文、密钥或认证 Token。认证由官方 app-server 处理，应用不读取认证文件，不使用私有 HTTP API，不启用遥测，不自动消耗重置卡。

采集在独立 utility 队列执行。FSEvents 监听 `sessions` 和 `archived_sessions` 的文件变化，合并事件后增量读取；不完整尾行留待下一次追加。首次扫描、手动重建、唤醒和每 30 分钟的目录核对负责发现遗漏文件，打开 Popover 不重新扫描。最近 31 天修改的会话参与发现，事件按实际时间归日，缓存保留 35 天以涵盖时区边界。`.jsonl.zst` 归档可使用已安装的 `zstd` 只读解压；缺少该工具时显示覆盖范围警告，普通 JSONL 不受影响。

启动先尝试已存在的官方 daemon 控制 socket：`codex app-server proxy --sock …`。初始化 4 秒超时后回退到应用自己管理的 `codex app-server --stdio`。不启动、停止或重启用户的 daemon，也不尝试接入其他客户端的私有 stdio。独立 app-server 不能保证收到其他客户端的更新，故始终结合本地事件和每 5 分钟主动读取。

手动刷新不受轮询周期限制；超时后指数退避 10–300 秒；活跃本地会话不会延后服务端轮询。唤醒检查陈旧状态。倒计时每分钟只更新视图。

## 正确性约定

- 优先按 `accountId + limitId + window` 独立仲裁。会话 `creator_account_id` 与服务端 `accountId` 匹配后才合并。缺少账户 ID 的旧会话标记为 `local-unattributed`；本机 Token 统计包含它们并在口径提示中说明，不冒充服务端账户确认的数据。
- 会话事件有真实观测时间。官方额度响应没有观测时间，主动读取以请求开始时间作为保守下界，无法覆盖请求期间出现的较新会话事件；无时间戳的通知触发补读。后收到的旧快照不能覆盖新快照。
- 稀疏字段不清空已有字段，也不把旧百分比重新标记为新观测。重置时间 60 秒内的协议舍入误差视为同一周期；新周期不能继承旧百分比。同周期中，本地会话重复的陈旧额度不能提高剩余额度，只有明确的服务端读取可修正回升。明确的服务端限制必须由相应的明确服务端恢复状态清除。
- `total_token_usage` 只计算差分；重复累计值跳过。累计值降低时只接受该事件明确给出的 `last_token_usage`。第一条累计数据若含无法归日/归模型的旧用量，不把整段历史计入当前日。
- 按会话、原始时间和用量指纹去重，归档副本和重新扫描不会翻倍。模型跟随事件之前的 `turn_context`；未知模型不猜测。输入/缓存输入、输出/推理输出存在包含关系，不重复加进总数。
- 额度变化立即追加；相同值按小时降采样。每日整理保留 400 天额度历史和 35 天 Token 事件。历史写入失败保留实时显示并报告状态；检查点不会越过持久化失败。
- 重建清空可再生 Token 缓存并从现有会话重新统计；无法恢复已被用户删除的原始会话。账户服务端总量与本地明细可能不同，这是统计范围差异，不能用加法补齐。

## 验证

`swift test` 覆盖额度乱序、接收时间仲裁、稀疏更新、周期切换、限制状态恢复、预测阈值、重置卡 null/空数组/未知时间、累计计数及模型切换、归档去重、文件截断和不完整行、夏令时归日。

可运行只读官方接口探测，不输出账户 ID、邮箱或凭据：

```sh
python3 script/probe_app_server.py
python3 script/probe_app_server.py --proxy
```

真实采样、UI 验证与性能边界见 [docs/validation.md](docs/validation.md)，协议研究见 [docs/protocol.md](docs/protocol.md)。长时间休眠与连续多日运行仍需要实际时间观察；测试不会声称替代这些实机条件。当前构建是本机开发签名，没有进行 Developer ID 公证或发布。

菜单栏 OpenAI 矢量标志取自 [CodexBar](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBar/Resources/ProviderIcon-codex.svg)，裁去外侧留白后作为 macOS 模板图像使用；许可见 [CodexBar-LICENSE.txt](docs/CodexBar-LICENSE.txt)。
