# Codex Usage

原生 macOS 菜单栏额度监控：SwiftUI + AppKit + Swift Charts，macOS 14 或更新版本。界面依照提供的两张 Demo，保留顶部额度、周期曲线、青色 Token 柱状图、日期模型明细、重置卡和底部状态栏。

## 编译运行

直接用 Xcode 打开 `CodexUsage.xcodeproj`，选择 **CodexUsage → My Mac** 运行。Xcode 应用通过 Swift Package Manager 集成 Sparkle。应用设置 `LSUIElement`，不显示 Dock 图标。

```sh
./script/build_and_run.sh --verify
swift test
```

默认脚本停止旧应用、编译、启动；`--show` 启动后打开 Popover；`--debug` 使用 LLDB；`--logs` / `--telemetry` 查看系统运行日志。Codex 的 Run 按钮已绑定此脚本。

需要本机已有登录状态的官方 Codex CLI。依次查找 `CODEX_USAGE_CLI`、`~/.local/bin/codex`、Homebrew 路径和 Codex.app 内的 CLI。`CODEX_HOME` 默认为 `~/.codex`。Finder 启动的 GUI 不继承交互式 shell 环境；使用自定义路径时从配置了这些环境变量的终端启动构建脚本或 Xcode。

## 发布 macOS 版本

在 GitHub 仓库的 **Settings → Secrets and variables → Actions → Repository secrets** 中配置以下签名和公证凭据。

| Secret | 值 |
| --- | --- |
| `APPLE_DEVELOPER_CERTIFICATE_P12_BASE64` | 从钥匙串导出的 Developer ID Application 签名身份（含私钥）的加密 `.p12` 文件，经 Base64 编码后的内容 |
| `APPLE_DEVELOPER_CERTIFICATE_PASSWORD` | 导出该 `.p12` 时设置的密码 |
| `APPLE_DEVELOPER_APP_USERNAME` | 用于 Apple 公证的 Apple 账户邮箱 |
| `APPLE_DEVELOPER_APP_PASSWORD` | 在 Apple 账户中生成的 App 专用密码，用于公证 |
| `SPARKLE_PRIVATE_KEY` | Codex Usage 专用 Sparkle EdDSA 私钥，由发布维护者从本机钥匙串配置 |

签名身份和公证账户使用项目的 Apple Developer Team `84GS944T65`。上传 Release 使用 GitHub Actions 自动提供的 `GITHUB_TOKEN`。

推送到 `master` 或推送版本标签都会运行测试，构建 Intel 和 Apple Silicon 通用 App，并完成 Developer ID 签名、公证和票据装订。

- 推送到 `master` 时，工作流将 `ci` 标签移到本次构建的提交，更新同一个公开预发布。下载地址固定为 [CodexUsage-ci-macOS.zip](https://github.com/kookxiang/codex-usage/releases/download/ci/CodexUsage-ci-macOS.zip)。
- 推送版本标签（如 `v1.2.3`）时，工作流将 `CodexUsage-1.2.3-macOS.zip` 上传到对应版本的草稿 Release。在 GitHub Releases 页面检查附件后，点击 **Publish release** 公开发布。

### Sparkle 自动更新

首次配置时，在本机解析 Xcode 依赖并生成该项目专用的密钥对。请保留钥匙串里的密钥，后续版本使用同一对密钥签名。

```sh
xcodebuild -resolvePackageDependencies -project CodexUsage.xcodeproj -scheme CodexUsage -derivedDataPath .build/xcode
.build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account com.kookxiang.CodexUsage
```

将输出中 `SUPublicEDKey` 的 Base64 公钥保存为 Actions **Variables** 中的 `SPARKLE_PUBLIC_KEY`。在「钥匙串访问」中找到账号为 `com.kookxiang.CodexUsage` 的「Private key for signing Sparkle updates」，将该条目的密码直接保存到这个仓库的 `SPARKLE_PRIVATE_KEY` Secret。发布工作流会把公钥写入 App，用对应私钥签署公证后的 ZIP，并将包含签名的 `appcast.xml` 与 ZIP 一起上传。

首次从 GitHub 安装含 Sparkle 的版本后，点击面板底部的更新时间可手动检查软件更新或开关自动检查。CI 安装包跟随 `ci` 预发布，正式安装包跟随 GitHub 的 Latest Release。每次 Actions 构建使用递增的运行编号，CI 用户也能收到同一营销版本的新构建。

## 界面交互

- 弹窗外观跟随系统，使用浅色或深色半透明材质；文字、图表和进度条同步适配，系统切换外观时自动更新。
- 菜单栏显示主要额度，点击打开面板。多个额度窗口通过顶部菜单切换，默认优先展示较长周期。
- 周期曲线按窗口时长和重置时间隔离。周期开始时缺少记录，则补一个 100% 的参考起点并连接首个真实记录；参考起点只用于绘图，不写入历史，也不计入预测样本。灰色虚线是匀速参考，红色点是最新记录（没有真实记录时显示参考起点）。图上方的重置提示可点击切换剩余时间与重置时间，精确重置日期也可悬停图表查看。
- 全周期线性预测在消耗至少 1%、周期经过至少 1% 且不少于 5 分钟、至少两个样本相隔 1 分钟后展示。它是趋势估计，不是服务端承诺。
- 若有可用重置卡早于所选周期结束到期，额度面板按同一消耗速度估算最近一张卡到期时的剩余或超出百分比。图中蓝色长虚线从周期起点的 100% 连到该卡到期时的 0%，可与灰色周期参考线对照。
- 默认 Token 图优先展示**账户汇总**，服务端没有每日数据时自动回退**本机会话、本机时区**。悬停时仅在标题右侧显示日期与总量，不遮挡柱子；点击选中，再点击同一天取消；聚焦图表后左右键切换日期、Escape 取消。模型按用量降序排列，不再重复日期标题。
- 图表下方没有来源切换行。账户汇总覆盖其他设备且未说明日期时区，不能与本地数据相加；模型明细始终来自本机，具体统计口径移至底栏状态详情按需查看。
- 点击图表右上角总量可切换 **Token / API 等价金额（USD）**，切换状态会保留。金额模式的柱状图、总量与模型明细均按本机数据计算，金额显示为 `US$ 4.19`。`codex-auto-review` 固定按 0 计价，其他未知模型显示「未计价」。
- 重置卡总数采用 `availableCount`，数量为 0 时隐藏整个分组。收起时展示未来 7 天内过期的可用卡；没有临期卡时展示最近到期的一张，展开时展示全部可用卡。未知日期不推测；数量和详情不齐全时说明缺失信息。
- 额外重置消息位于「重置卡」分组下方，仅在存在有效、未过期且附有原始链接的消息时展示；没有消息时整个模块隐藏。每条消息是一整行可点击的浅色背景卡，使用单色循环箭头或票券区分直接重置与发卡，悬停和按下有背景反馈，点击直接打开原始消息。
- 概率位于消息卡右侧，24h 与 48h 分两行，状态灯、时间标签、百分比按固定列宽上下对齐，数字采用系统正常文字色。两行各自按对应概率低于 30%、30–59%、60% 及以上分别显示红、黄、绿色灯，并提供无障碍概率等级描述。卡面只显示时间和概率；直接重置使用顶层 `raw_24h/raw_48h`，发卡或未分类消息使用综合概率，悬停和无障碍提示说明它包含直接重置或发卡，不能当成独立发卡概率。缺失概率显示「概率未提供」。账户周期重置时间与已持有卡数继续以官方接口为准。
- 底栏可刷新（⌘R）、退出（⌘Q）；点击左侧状态可查看完整错误或重新扫描本地 Token 用量。内容自动增高，超出屏幕时内容区滚动，底栏保持可见。

## 数据路径与采集

全部数据保存在 `~/Library/Application Support/CodexUsage/`：

| 文件 | 内容 |
| --- | --- |
| `quota-history.jsonl` | 归一化额度快照、观测及接收时间、来源、可信度、周期、限制状态 |
| `token-history.jsonl` | 去重后的事件增量、账户/会话、时间、模型、Token 分类及覆盖范围 |
| `session-cursors.json` | 文件 inode、已完成行偏移、模型与累计计数检查点 |
| `server-summary.json` | 官方账户每日汇总和重置卡缓存 |
| `model-pricing.json` | models.dev 的 OpenAI 价格、ETag、下载及检查时间 |
| `reset-forecast.json` | 第三方重置模型概率、消息类型、公开原文与来源、检查时间 |

用量采集只保存元数据，不保存会话消息正文、密钥或认证 Token；重置动态单独缓存公开消息。认证由官方 app-server 处理，应用不读取认证文件，不使用私有 HTTP API，不启用遥测，不自动消耗重置卡。

第三方重置动态每 10 分钟更新，手动刷新同步更新；请求超时 20 秒、并发请求合并、失败退避并保留缓存，错误在底栏详情中查看。源数据超过 30 分钟时撤下概率与消息，信号到期或同类型事件已落地时撤下暗示。仅下载公共 JSON，不向该站发送账户或用量数据。

采集在独立 utility 队列执行。FSEvents 监听 `sessions` 和 `archived_sessions` 的文件变化，合并事件后增量读取；不完整尾行留待下一次追加。首次扫描、手动重建、唤醒和每 30 分钟的目录核对负责发现遗漏文件，打开 Popover 不重新扫描。最近 31 天修改的会话参与发现，事件按实际时间归日，缓存保留 35 天以涵盖时区边界。目录核对会直接跳过 inode、大小与高精度修改时间均未变化的文件，不进入补录队列、不重写检查点。旧版检查点首次升级时会重新核对一次，此后重启复用检查点。`.jsonl.zst` 归档可使用已安装的 `zstd` 只读解压；缺少该工具时显示覆盖范围警告，普通 JSONL 不受影响。

启动先尝试已存在的官方 daemon 控制 socket：`codex app-server proxy --sock …`。初始化 4 秒超时后回退到应用自己管理的 `codex app-server --stdio`。不启动、停止或重启用户的 daemon，也不尝试接入其他客户端的私有 stdio。独立 app-server 不能保证收到其他客户端的更新，故始终结合本地事件和每 5 分钟主动读取。

手动刷新不受轮询周期限制；超时后指数退避 10–300 秒；活跃本地会话不会延后服务端轮询。唤醒检查陈旧状态。倒计时每分钟只更新视图。

## API 等价估算

价格来自 [models.dev](https://models.dev/api.json?type=all) 的 `openai.models.*.cost`，单位为美元 / 百万 Token。采用提供商接口 `api.json`，因为它包含价格字段；`models.json` 的模型元数据不能替代该价格表。

后台每 24 小时检查价格，支持 ETag / 304；失败保留最后一次有效缓存并指数退避，首次离线使用内置快照。底栏状态详情提供价格检查时间、错误信息及「更新价格」按钮。只下载公共价格表，不发送会话、模型用量或账户数据。常规价格更新不需要发布新版应用。

估算使用当前 Standard 基础档价格：普通输入、缓存读取、缓存写入、输出分别计价。缓存输入从输入总量扣除，推理输出已包含在输出中，不重复计费。`codex-auto-review` 在应用内固定为 0，优先于下载价格表；其余只精确匹配模型 ID（允许 `openai/` 前缀）。未公开模型、缺少对应类别价格或分类计数不完整时，相关用量保持未计价，总额仅汇总可计价部分。

这是**按当前价格重算的本机 API 等价估算**，不是 ChatGPT 订阅扣费，也不是账户 API 账单。历史图会随价格更新重新估算；目前不追溯历史成交价格、不套用长上下文阶梯或 Fast/地区等修正，也不含工具费用。账户每日汇总缺少逐模型分类，不能拿本机模型比例反推账户金额。

## 正确性约定

- 优先按 `accountId + limitId + window` 独立仲裁。会话 `creator_account_id` 与服务端 `accountId` 匹配后才合并。缺少账户 ID 的旧会话标记为 `local-unattributed`；本机 Token 统计包含它们并在口径提示中说明，不冒充服务端账户确认的数据。
- 会话事件有真实观测时间。官方额度响应没有观测时间，主动读取以请求开始时间作为保守下界，无法覆盖请求期间出现的较新会话事件；无时间戳的通知触发补读。后收到的旧快照不能覆盖新快照。
- 稀疏字段不清空已有字段，也不把旧百分比重新标记为新观测。重置时间 60 秒内的协议舍入误差视为同一周期；新周期不能继承旧百分比。同周期中，本地会话重复的陈旧额度不能提高剩余额度，只有明确的服务端读取可修正回升。明确的服务端限制必须由相应的明确服务端恢复状态清除。
- `total_token_usage` 只计算差分；重复累计值跳过。累计值降低时只接受该事件明确给出的 `last_token_usage`。第一条累计数据若含无法归日/归模型的旧用量，不把整段历史计入当前日。
- 按会话、原始时间和用量指纹去重，归档副本和重新扫描不会翻倍。模型跟随事件之前的 `turn_context`；未知模型不猜测。输入/缓存输入、输出/推理输出存在包含关系，不重复加进总数。
- 额度变化立即追加；相同值按小时降采样。每日整理保留 400 天额度历史和 35 天 Token 事件。历史写入失败保留实时显示并报告状态；检查点不会越过持久化失败。
- 重建清空可再生 Token 缓存并从现有会话重新统计；无法恢复已被用户删除的原始会话。账户服务端总量与本地明细可能不同，这是统计范围差异，不能用加法补齐。

## 验证

`swift test` 覆盖额度乱序、接收时间仲裁、稀疏更新、周期切换、限制状态恢复、预测阈值、重置卡 null/空数组/未知时间、累计计数及模型切换、归档去重、文件截断和不完整行、夏令时归日，以及缓存 Token 计价去重、未知模型、价格响应校验、条件请求、离线缓存和失败保留。

可运行只读官方接口探测，不输出账户 ID、邮箱或凭据：

```sh
python3 script/probe_app_server.py
python3 script/probe_app_server.py --proxy
```

真实采样、UI 验证与性能边界见 [docs/validation.md](docs/validation.md)，协议研究见 [docs/protocol.md](docs/protocol.md)。长时间休眠与连续多日运行仍需要实际时间观察；测试不会声称替代这些实机条件。本机开发脚本使用临时签名，Developer ID 签名和公证由 GitHub Actions 发布工作流完成。

菜单栏 OpenAI 矢量标志直接使用 [CodexBar 原始文件](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBar/Resources/ProviderIcon-codex.svg)，保留原有留白，作为 macOS 模板图像使用；许可见 [CodexBar-LICENSE.txt](docs/CodexBar-LICENSE.txt)。
