# WPA 端侧个人 Agent（独立模块规划）

本文档记录 **WPA (Wenc's Personal Agent)** iOS 客户端 **Agent 模块** 的架构设计、模块边界、系统提示词规范与分阶段演进路线。设计灵感借鉴 [`ryzqi/learn-agent`](https://github.com/ryzqi/learn-agent/tree/master) 的 Harness 工程实践，并结合 iOS 端侧环境与海盐青柠视觉体系做了原生裁剪。

---

## 一、核心原则与模块独立性

1. **严格模块独立**：`ios/WPA/Agent/` 与 [AgentView.swift](../ios/WPA/Views/AgentView.swift) 构成完全自包含的子模块。
   - **零业务依赖**：不引用、不依赖 `ReaderSettings`、`LocalStore`、`APIClient`、`LocalDictionary`、`NotificationManager`、`SpeechManager`、`DebugLogStore`、`SettingsView` 或 `ContentView` 的内部实现。
   - **仅依赖基础层**：使用系统框架（`SwiftUI`、`Foundation`、`Security`、`UIKit`、`Speech`、`AVFoundation`、`AlarmKit`）、系统库 `libxml2` 以及公共视觉规范 [AppTheme.swift](../ios/WPA/Models/AppTheme.swift)。
2. **独立存储与凭证**：
   - API Key 使用 iOS `Security` Keychain 加密存储（服务名 `com.tticc.wpa.agent`），不写入 `UserDefaults`、会话 JSON 或日志。
   - 非敏感配置存储在独立的 `UserDefaults` Key（`wpa_agent_config_v1`）。
   - 会话历史存储在沙盒独立目录 `Application Support/WPA/agent/sessions/`（`index.json` + `<uuid>.json`）。
3. **按需注册工具**：
   - 默认关闭联网工具。没有可用工具时，发往模型的请求自动省略 `tools` 字段。
   - 底层完整保留 Tool Registry、四态权限审批、Hook 管道、动态系统提示词、上下文预算裁剪及多步循环机制，未来接入任何工具只需实现 `AgentTool` 协议并调用 `register(...)` 即可。

---

## 二、与 `learn-agent` 教程的机制对照

| 教程章节 | 核心机制 | WPA iOS 对应实现 | 当前状态 |
| :--- | :--- | :--- | :--- |
| Ch 1 | Agent Loop | `AgentRunner`：请求模型 → 解析 `tool_calls` → 执行工具 → 回传结果 → 直到结束或达到轮次上限 | 已实现完整循环骨架 |
| Ch 2 | Tool Registry & Snapshot | `AgentTool` 协议、`AgentToolRegistry`、每轮不可变 `AgentToolRegistrySnapshot` | 已实现接口与快照，默认空集 |
| Ch 3 | 四态权限策略 | `AgentPermissionPolicy`：`allow` / `ask` / `deny` / `sessionAllow`，搜索自动放行，网页读取逐次审批，写操作支持会话授权 | 已实现策略与 UI 审批卡 |
| Ch 4 | Hook 生命周期解耦 | `AgentHookPipeline`：`beforeUserPrompt` / `beforeToolUse` / `afterToolUse` / `onRunStop` | 已实现管道与超长输出截断 Hook |
| Ch 7 / 9 | Skill 与跨会话记忆 | `AgentPromptSectionProvider` 扩展槽位 | 预留 Provider 注册接口（Phase 2 接入） |
| Ch 8 | 上下文压缩与预算控制 | `AgentContextCompactor` 按 128K tokens 预算保留最近完整回合，支持自动、手动压缩及超限后压缩重试 | 已实现 |
| Ch 10 | 动态系统提示词 | `AgentPromptBuilder`：按优先级有序拼装各层提示词，空层自动跳过 | 已实现 4 层组装与实时预览 |
| Ch 11 | API 韧性 | `AgentLLMClient`：SSE 流式解析、`reasoning_content` 提取、超时重置、429/5xx 退避重试、`Retry-After`、Fallback 模型、任务取消 | 已实现 |

---

## 三、系统提示词（System Prompt）规范

系统提示词由 `AgentPromptBuilder` 按以下固定优先级顺序动态拼装：

1. **基础人设与规则（Order 100 · 用户可在设置页修改或恢复默认）**
2. **运行环境元信息（Order 200 · 可开关）**：自动注入当前本地时间（精确到分钟）、星期与时区。
3. **工具使用与权限约束（Order 300 · 仅当注册表非空时注入）**：提示模型优先使用只读工具、尊重审批拒绝结果、不编造未执行的结果。
4. **历史压缩摘要（Order 400 · 仅当发生上下文裁剪时注入）**：衔接早期对话上下文。
5. **未来扩展槽位（Order 500+）**：预留给独立记忆（Memory）与按需技能索引（Skills）。

输入栏圆环显示估算值，含系统提示、工具定义、有效历史和草稿。在同一会话中仅复用模型、配置、提示词、工具及历史前缀均匹配的实测值，重启后重新校准。WPA 预算为 128K（131,072 tokens），为输出预留 8K，模型的实际限制可能更小。发送时达到 80% 尝试压至总预算的 25%（32K），手动压缩目标为当前用量的 20%（不含草稿）。始终保留最近一轮及工具调用与结果，目标允许超出。

摘要请求不开放工具，优先一次生成结构化摘要，超限时分块归并，单次操作最多 12 次请求。只有完整校验通过、估算占用下降且不超过 120K 才原子保存摘要、覆盖边界与次数。失败保留原上下文并提示，不自动截取历史。旧版无边界会话从完整记录重算，旧版带边界的纯文本摘要仍可读。编辑历史重置摘要。超限后「压缩并重试」沿用本轮工具结果，临时网页内容失效时需重新审批。

详见 [上下文压缩可靠性方案（第一阶段）](agent-context-reliability.md)。

### 默认基础系统提示词

```text
你是一个运行在 iOS 个人端侧的通用 AI 助手，要完全按照我的意愿行事。

工作原则：
1. 回答直接、准确、结构清晰；遇到不确定的事实或超出当前信息范围的问题时，如实说明，不要编造。
2. 尊重用户的意图与隐私，不进行说教；复杂问题先给结论，再分点展开。
3. 当需要执行外部操作或调用工具时，严格依据已提供的工具能力行事；若当前未挂载对应工具，直接说明限制并给出可行替代建议。
```

---

## 四、代码目录与核心接口

```text
ios/WPA/
├── Agent/
│   ├── Models/
│   │   ├── AgentJSONValue.swift          # Sendable 任意 JSON 值编解码
│   │   ├── AgentConfig.swift             # Provider 预设、BaseURL、模型、参数与默认提示词
│   │   ├── AgentMessage.swift            # 消息模型（含 reasoning、toolCalls、toolTraces、usage）
│   │   ├── AgentMessageQueue.swift       # 待发送内容、发送范围与历史替换
│   │   └── AgentSession.swift            # 会话摘要与完整会话持久化结构
│   ├── Runtime/
│   │   ├── AgentKeychainStore.swift      # Security Keychain 凭证存取
│   │   ├── AgentTool.swift               # AgentTool 协议、Registry 与 Snapshot
│   │   ├── AgentPermissionPolicy.swift   # 四态权限评估与审批挂起选项
│   │   ├── AgentHookPipeline.swift       # 生命周期 Hook 管道与输出截断 Hook
│   │   ├── AgentPromptBuilder.swift      # 动态系统提示词组装器
│   │   ├── AgentContextCompactor.swift   # 输入预算、用量校准与完整回合切分
│   │   ├── AgentHistorySummary.swift     # 结构化摘要、分块和合并校验
│   │   ├── AgentRunner+Context.swift     # 会话压缩与保存
│   │   ├── AgentRunner+Title.swift       # 会话标题后台生成与竞态取消
│   │   ├── AgentTitleGenerator.swift     # 标题路由、输入裁剪、Prompt 与输出清洗
│   │   ├── AgentLLMClient.swift          # OpenAI Chat Completions 兼容客户端（SSE + 重试 + Fallback）
│   │   ├── AgentRunner.swift             # 核心循环状态机（@MainActor）
│   │   ├── AgentModernSpeechSession.swift # iOS 26+ SpeechAnalyzer + SpeechTranscriber 封装（含资产预热）
│   │   ├── AgentVoiceAudioCapture.swift  # AVAudioEngine 采集、电平计算、可选重采样与缓冲深拷贝
│   │   ├── AgentVoiceInputController.swift # 双引擎语音听写编排控制器（@MainActor）
│   │   └── AgentVoiceTranscriptAccumulator.swift # 纯 Swift 分段累加与防覆写合并器（含单测）
│   ├── Storage/
│   │   ├── AgentConfigStore.swift        # 配置与 Keychain 同步管理
│   │   └── AgentSessionStore.swift       # 多会话原子写盘与索引管理
│   ├── Tools/
│   │   ├── AgentAlarmBackend.swift       # AlarmKit 系统驱动（iOS 26+，传统闹钟调度）
│   │   ├── AgentAlarmSpec.swift          # 闹钟参数解析、星期映射与元信息持久化
│   │   ├── AgentAlarmTools.swift         # list_alarms / set_alarm / cancel_alarm 工具
│   │   ├── AgentFetchHTTP.swift          # web_fetch 静态 HTTP GET 传输
│   │   ├── AgentHTML.h                   # libxml2 桥接头文件
│   │   ├── AgentWebContent.swift         # HTML/Markdown/纯文本正文提取
│   │   ├── AgentWebFetchTool.swift       # 静态网页读取工具与地址校验
│   │   ├── AgentWebSearchTool.swift      # Tavily 联网搜索工具
│   │   └── AgentZLibraryTools.swift       # 搜书、下载工具及宿主协议
│   └── Views/
│       ├── AgentComposerBar.swift        # 输入、语音听写按钮、编辑与重新提问确认
│       ├── AgentVoiceInputBanner.swift   # 录音波形状态条、权限引导条与错误提示条
│       ├── AgentLatexFormatter.swift     # 轻量 LaTeX 数学公式转译与盒装答案提取
│       ├── AgentMarkdownParser.swift     # GFM 表格、列表、围栏代码块与行内公式解析器
│       ├── AgentMarkdownView.swift       # SwiftUI 原生 Markdown、表格与公式块渲染视图
│       ├── AgentMessageQueueView.swift    # 待发送面板与单条、整批插入
│       ├── AgentMessageBubble.swift      # 用户气泡、助手卡片壳层、代码块复制、思考折叠、预留工具与审批卡
│       ├── AgentSessionListView.swift    # 历史会话列表（切换、重命名、删除、新建）
│       ├── AgentSettingsToolsSection.swift # 设置页可用工具折叠面板与开关卡片
│       └── AgentSettingsView.swift       # Agent 独立配置页（4 套预设、连通测试、提示词编辑与预览）
└── Views/
    └── AgentView.swift                   # 主对话视图（未配置引导、欢迎空态、对话流、输入栏）
```

---

## 五、UI 状态设计

遵循 `AppTheme`（海盐青柠淡底 + 极简黑字）：
- **未配置引导态**：未完成 Base URL / 模型 / API Key 配置且会话为空时，引导打开设置页。本地模型可不填 Key，此时不发送 Authorization。
- **模型选择**：CPA、本地模型继续使用 `openai`、`openrouter` 的配置和 Keychain 账号。首次点「选择」请求 Chat Completions 同目录下的 `GET /models`；缓存模型 ID 和可选的 `effort.supported_levels`，刷新失败保留上次列表，换地址或 Key 后失效。手填与列表独立，不自动替换原模型。
- **思考强度**：每套预设默认中。主备模型分别适配 `reasoning_effort`，优先采用接口声明的档位，通常为 low / medium / high；[DeepSeek 思考模式](https://api-docs.deepseek.com/zh-cn/guides/thinking_mode/) 使用 low / high / max，省略温度并在携带工具时回传历史 `reasoning_content`。已知非推理模型不传强度，其他兼容接口明确拒绝参数（400/422）时移除对应字段再试；已输出的流不重放。代理静默忽略参数时客户端不能验证实际强度。
- **欢迎空态**：展示「端侧独立 Agent · 已就绪」淡柠黄徽章与 3 个快捷提问胶囊。
- **对话主态**：用户深色/浅青右侧气泡 + 助手透亮白卡（支持 Markdown 标题/引用/缩进与任务列表/GFM 原生 `Grid` 表格、轻量 LaTeX 行内/块级公式与 `\boxed{}` 徽章高亮、推理过程折叠区、代码块复制、流式光标、重试与复制）；工具列表非空时自动展示工具执行轨迹与权限审批卡片。
- **语音听写态**：输入栏提供麦克风按钮，采用双引擎架构：iOS 26+ 在本地模型就绪时优先走 `SpeechAnalyzer` + `SpeechTranscriber`（未就绪则后台预热下载并无感回退），iOS 17–25 及回退路径使用分段累加加固的 `SFSpeechRecognizer`（`taskHint = .dictation` + 空串拦截 + 停顿重置固化，防止长语音仅剩最后一句）；录音期间展开海盐青柠呼吸状态条、实时音量波形、计时与「取消 / 完成」控制，支持录音中直接发送，并在权限被拒时引导一键前往系统设置；切 Tab、切会话、打开弹窗或退后台时自动停止采集并释放 `AVAudioSession`。
- **历史会话抽屉 & 独立设置 Sheet**：均通过导航栏进入，完全自包含。
- **新对话**：两个「+」入口复用同一个置顶空会话，保留其提示词模板，仅选中时标为「当前」。新建即保存，可删除或重命名。启动时核验旧文件，只对默认标题且无消息、待发队列和压缩记录的空会话去重，保留最近更新的一条。清空历史后创建一个新对话。首条消息发送后先做本地 18 字截断占位（`titleSource = .fallback`）；首轮完整交互结束后后台异步调用轻量非思考参数生成标题（`deepseek-reasoner` 等重推理主模型优先切换非推理备用模型），结果经清洗校验后按 `sessionId` 安全落盘且不改 `updatedAt`，绝不覆盖用户手动重命名（`.user`）。
- **聊天滚动**：通过同步拖动手势识别用户上翻，暂停流式跟随，回到底部后恢复。

### 联网搜索与网页读取

两个开关互相独立。模型根据工具描述、参数和系统提示词自行选择（`tool_choice: auto`），客户端验证请求并决定是否执行。

| 任务 | 预期选择 |
| --- | --- |
| 查今天的深圳天气 | `web_search(query)` 通过 Tavily 找资料，摘要足够时直接回答 |
| 总结用户给出的文章链接 | `web_fetch(url)` 直接读取指定页面 |
| 查到公告后核对原文 | 先搜索，再按需读取搜索结果中的链接 |

`web_fetch` 默认关闭，旧配置升级也保持关闭。参考 [OpenCode 的 WebFetch](https://github.com/anomalyco/opencode/blob/dev/packages/core/src/tool/plugin/webfetch.ts)，使用一次 HTTP(S) GET，支持 UTF-8 HTML、Markdown 和纯文本。系统 libxml2 提取静态文本，忽略脚本等节点。响应最多 2 MiB，返回前 10,000 个 Unicode 标量并标记截断。页面被拦截、重定向或无正文时报告失败，无浏览器或其他抓取服务兜底。

- 每个网址单次授权。手机和目标站点直接通信，站点能看到访问者 IP。请勿提交带令牌或隐私参数的链接，网址会进入对话记录。HTTP 明文传输，优先使用 HTTPS。
- 限制为标准端口、无身份凭据的域名网址。拒绝 IP 字面量，解析预检使用 `AF_UNSPEC` + `SOCK_STREAM` hints，放行公网地址、常见代理 Fake-IP 基准网段（`198.18.0.0/15`、`2001:2::/48`），并解包校验 DNS64/NAT64（`64:ff9b::/96`）与 IPv4-mapped IPv6（`::ffff:0:0/96`）中的 IPv4 地址；发现内网等非公开地址时终止并在错误中附带脱敏网段标签。不跟随重定向，不携带 App 的 Cookie 或登录凭据。预检和系统建连的 DNS 解析相互独立，无法完全排除 DNS 重绑定。
- 外部文字可能含有间接提示注入。同批工具按原有流程逐一处理并配对结果。下一次模型请求只负责回答，移除全部工具，程序拒绝额外调用。原文仅在本次生成中以工具结果提供给模型，历史保留读取状态、工具参数和模型回答。插入、停止或下次追问时不复用网页原文。
- 上述限制不能保证模型判断正确。搜索摘要和模型回答也可能含误导内容，后续新提问恢复正常工具权限。

### Z-Library 搜书和入库

Agent 设置中的两个开关相互独立，默认关闭。`ContentView` 持有书架与 Agent 共用的 WebView 服务和验证弹窗，`ZLibraryAgentBridge` 实现 `AgentBookProvider`，隔离书架类型和网络细节。手动操作和 Agent 任务互斥，遇到验证可直接在当前页完成；关闭验证会取消等待中的 Agent 操作。

- `zlibrary_search(query, language?, format?, limit?)` 只读自动执行。关键词提交给已配置站点，语言和格式仅影响排序，默认 10 条、上限 20。书目、基于本地快照的书架标记和随机 `result_id` 会进入模型上下文和会话记录；不传详情地址、下载链接或 Cookie。书目是不可信数据。
- `zlibrary_download(result_id)` 仅接受本会话搜索结果，内存保留最近 100 项；重启、淘汰或更换地址后需重新搜索。默认展示真实版本信息，支持拒绝、允许一次、本会话允许和始终允许。开启免确认后模型可直接消耗下载额度并上传文件，可在工具设置撤销全局授权。
- 仅导入 EPUB/TXT。下载前和上传前通过 `/api/books` 按书籍键查重，已有或查询失败则停止；客户端检查不能排除其他设备在最后一次检查与写入之间抢先导入。上传发出后停止对话不会撤销上传。入库成功刷新书架，不自动缓存全本到手机。
- 书架手动上传期间重新搜索会保留当前任务，可在进度条旁取消上传。取消不回滚 VPS 写入，重试上传会先查书架，查询失败则保留文件。此操作不改变 Agent 停止对话的行为。
- 设置页「清理下载残留」仅在点击时扫描临时目录顶层的 `zlib_<UUID>` 普通文件，与书架及 Agent 的下载、上传互斥，不影响搜索。

### 系统闹钟（AlarmKit）

设置页「可用工具」提供单一开关（默认关闭，旧配置升级保持关闭）。开启后同时注册三个工具，关闭时全部卸载：

| 工具 | 权限类型 | 行为 |
| --- | --- | --- |
| `list_alarms` | 只读（自动放行） | 列出当前 WPA 创建并管理的系统闹钟及当前本地时间 |
| `set_alarm` | 变更（支持「始终允许」跨会话免确认） | 支持相对延时（`after_minutes` / `after_seconds`）、指定日期一次性闹钟与本地时间单次/每日/每周重复闹钟 |
| `cancel_alarm` | 变更（支持「始终允许」跨会话免确认） | 按 `alarm_id`（UUID）取消并删除 WPA 闹钟（响铃中自动尝试 `stop`） |

- 依赖 iOS 26.0+ 的原生 `AlarmKit`（无需付费 Entitlement，仅声明 `NSAlarmKitUsageDescription` 并走运行时授权）；低于 iOS 26 时工具返回明确提示。
- 严守 SideStore 单 App ID 红线（无 Widget Extension）：**不使用** `AlarmConfiguration.timer(...)` / `countdownDuration` 等 Live Activity 倒计时模式；相对延时统一按当前时刻换算为 `Alarm.Schedule.fixed(targetDate)` 后以传统闹钟方式调度。
- 仅可管理 WPA 自身创建的闹钟，无法读取或修改苹果「时钟」App 中原有的闹钟；标题等轻量元信息独立保存在沙盒 `Application Support/WPA/agent/alarms_meta.json`。

### 编辑、排队和插入消息

长按任意用户消息可在空闲时编辑。输入框保留原草稿，取消不改历史。提交后从该条用户消息起替换，移除原回答及关联工具记录，清空旧压缩摘要并按保留的历史重新计算。若还有后续用户提问，先确认截断。已执行的工具操作无法撤销。

输入框有非空内容就显示发送箭头，生成中清空输入则显示红色停止键。手动停止后，空输入框显示蓝色「继续执行」，输入新内容后可直接发送，清空草稿可重新看到继续按钮。消息卡片的「重试」从原问题重跑。待发送面板在输入框上方，可折叠，各条消息可独立修改或删除。队列随会话保存，不计入上下文和 Token。旧会话缺少队列字段时按空队列读取。

| 操作 | 处理规则 |
| --- | --- |
| 普通发送 | 空闲时立即请求。运行中按输入顺序入队，整轮成功结束后将待发送内容用两个换行符拼成一条用户消息，只启动一次新回答 |
| 单条插入 | 点击行内箭头只插入该项，剩余消息维持原顺序，等新回答完成再合并 |
| 全部插入 | 只合并点击时选中的整批消息。等待工具期间新加入的内容留到下一批 |
| 请求失败或收尾轮违规调用工具 | 保留未发送项，取消自动发送，用户可主动发送单条或全部 |
| 手动停止 | 保存当前任务及其自动发送的消息 ID，暂停发送。直接提交新问题会结束旧任务的续跑资格，旧队列保持手动发送 |
| 继续执行 | 复用本轮已保存的工具结果，部分回答接着写。原本自动发送的消息继续等待，成功后与新增排队消息按当前顺序合并发送，已删除项跳过 |
| 切换会话、重启或编辑历史 | 待发送项留在原会话，恢复后不自动提交 |

编辑待发送项时若本轮回答结束，保留整批供用户主动发送。已暂停的条目不会随新问题自动发出，运行中用暂停图标标记。

单次生成默认最多 8 轮（可设 1～20），每轮可返回多个工具调用。最后一轮不提供工具，要求模型根据已有结果回答并说明未完成的部分。设为 1 时直接回答。正常收尾后继续自动发送队列，模型仍请求工具时拦截并提示。

同一批或相邻两轮按工具名和解析后的 JSON 参数去重，忽略调用 ID 和对象键顺序。重复项跳过审批和执行，按原调用 ID 回填跳过原因，其余项照常执行。整批都重复时下一轮提前收尾。新一次生成重新计数。继续执行时首批额外对照本轮已成功的调用去重，已取消的调用可重新审批。网页正文仍不复用，已读取网页的续跑只允许根据现有信息回答。

沿用 [learn-agent](https://github.com/ryzqi/learn-agent/tree/master) 的统一循环与取消机制。插入时可取消正在生成的模型请求，保留部分正文，丢弃未完成的工具参数。已进入执行阶段的整批工具必须完成审批和执行，每个调用都有对应结果后才可追加用户消息。手动停止时未执行的调用记录取消结果。同一会话的消息由 Runner 串行调度。

切换会话时同步解除旧任务对界面与队列的控制，新会话可直接发送。每次运行都有独立 ID，即使快速切回原会话，旧回调也不能修改新任务的流式内容、审批、队列或后台保活状态。

验收示例：A 调用两个工具时排队 B、C、D，修改 B 后点击 C 的箭头。应先看到两个工具结果，再出现 C。C 回答完成后仅出现一个包含新版 B 和 D 的气泡。若在工具执行时按停止，B、C、D 都应留在面板，切换会话或重启后不自行启动。点「继续执行」后，先完成 A，再自动发送 B、C、D。

---

## 六、分阶段演进路线

- **Phase 1（当前阶段）**：独立纯净对话底座 + 完整 Harness 预留接口 + 海盐青柠对话 UI + Keychain/会话持久化。
- **Phase 2（后续扩展）**：在 `Agent/` 内新增独立 `AgentMemoryStore` 与 `AgentSkillStore`，以 `AgentPromptSectionProvider` 和内部 `AgentTool` 形式接入，仍不耦合其他业务 Tab。
- **Phase 3（按需扩展）**：按需编写独立工具桥接层（如远程 HTTP/SSE 工具或受控的跨模块只读能力），通过 `AgentToolRegistry.register(_:)` 挂载。
