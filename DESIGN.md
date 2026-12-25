# WPA 设计规范与统一 Design Tokens（DESIGN.md）

> **强制前置声明**：新建或修改本项目任何前端界面（`ios/WPA/**` 视图、`server/pwa/**`、`server/vocab_module.py`、`userscript/wpa-reader.user.js`）前，**必须先完整读取本文档**，并严格遵循 [.agents/skills/wpa-frontend-design/SKILL.md](.agents/skills/wpa-frontend-design/SKILL.md) 执行编码后实际渲染截图、四维视觉走查与自动修正闭环。

---

## 一、设计体系选型与定位依据

### 1.1 项目定位、目标用户与技术栈
- **项目定位**：**WPA (Wenc's Personal Agent)** 是集「端侧 AI Agent 对话联网」、「私人云端书架与永久离线听书」、「四六级背单词与翻译」、「VPS 流量与硬件监控」于一体的个人随身工作台。
- **目标用户与核心场景**：以 **iPhone（基准系统 iOS 27.3）高频单手移动操作** 为第一优先级，兼顾通过 Tailscale 在移动端 Safari PWA / iPad / 桌面浏览器访问书架与单词页，以及在 iPhone Safari 使用油猴脚本净读抓源。
- **三端前端技术栈**：
  1. **iOS 原生端**：SwiftUI（[ios/WPA/Models/AppTheme.swift](ios/WPA/Models/AppTheme.swift)、[ios/WPA/Models/Models.swift](ios/WPA/Models/Models.swift) 及 `Views/`）。
  2. **Web / PWA 端**：Python 标准库零构建 SSR + 原生 CSS Custom Properties（[server/pwa/assets/base_theme.css](server/pwa/assets/base_theme.css)、[server/pwa/assets/bookshelf.css](server/pwa/assets/bookshelf.css)、[server/pwa/assets/reader.css](server/pwa/assets/reader.css)、[server/pwa/pages.py](server/pwa/pages.py)、[server/vocab_module.py](server/vocab_module.py)）。
  3. **Safari 净读脚本端**：Shadow DOM 隔离重排版器（[userscript/wpa-reader.user.js](userscript/wpa-reader.user.js)）。

### 1.2 选定设计体系：Apple HIG Adaptive Layout + WPA Dual-Surface System
基于官方 [Apple Human Interface Guidelines — Layout](https://developer.apple.com/design/human-interface-guidelines/layout)（含 Liquid Glass 控件分层、Size Classes、Dynamic Type、Layout Guides & Safe Areas 最新规范），确立 **「Apple HIG 移动优先自适应架构 × 双场域色彩解耦体系」** 为全仓库唯一设计体系：

| 场域 | 覆盖页面 | 视觉气质与色彩体系 | 设计理由 |
| :--- | :--- | :--- | :--- |
| **工作台场域**<br>*(Workspace Surface)* | iOS（Agent / 书架 / 目录 / 单词 / 翻译 / VPS 监控 / 设置）<br>Web/PWA（`/` 书架、`/book` 目录、`/vocab` 单词、404 与同步反馈页） | **3+A 海盐青柠淡底 + 极简深墨黑字 + Liquid Glass 磨砂浮层** | 清爽通透、长时间高频检索与对话不压抑；彻底消除原先 Web 书架棕黄底与 iOS 海盐底之间的跨端视觉割裂。 |
| **沉浸阅读场域**<br>*(Reader Surface)* | iOS `ReaderView`<br>Web/PWA `body.ncr-reader-active`<br>Safari `wpa-reader.user.js` 净读态 | **4 套护眼阅读主题**（羊皮纸 / 豆沙绿 / 纯净白 / OLED 黑） | 长文连续阅读数小时需低眩光暖色或纯黑环境，隔离工作台冷青色干扰；但**间距、圆角、字阶与触控尺寸完全共享同一套 HIG Tokens**。 |

---

## 二、单一事实来源：三端统一 Design Tokens

**核心红线**：严禁在业务视图或页面局部 CSS 中随意硬编码非 Token 的间距、圆角、字号、组件高度与裸色值（由 [scripts/check_guards.py](scripts/check_guards.py) 静态守卫强制校验）。

### 2.1 工作台色彩 Tokens（Workspace Palette — 3+A Sea-Salt & Lime）

| 语义角色 | CSS Token (`base_theme.css`) | SwiftUI Token (`AppTheme`) | Light 值 | Dark 值 | 用途规范 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 页面底色 | `--bg` | `AppTheme.pageBackground` | `#F4FBFC` | `#0F171A` | 全出血页面主背景（配合极淡海盐青/奶油柠弥散光晕） |
| 卡片表面 | `--card` | `AppTheme.cardBackground` | `rgba(255,255,255,0.88)` | `rgba(30,40,44,0.90)` | 书籍卡、单词卡、助手消息卡、折叠面板 |
| 次级填充/按钮底 | `--surface-muted` / `--btn` | `AppTheme.unselectedFill` | `#F1F9FA` | `rgba(255,255,255,0.07)` | 次级默认按钮、卡片内嵌代码块/例句盒/思考折叠底 |
| 磨砂浮层底 | `--bar-bg` | `AppTheme.barGlassBackground` | `rgba(250,254,254,0.90)` | `rgba(20,29,33,0.92)` | 顶栏、底栏、输入栏、听书悬浮坞（搭配 `blur(16px)`） |
| 容器弱描边 | `--border` | `AppTheme.cardBorder` | `#DDF0F2` | `rgba(255,255,255,0.10)` | 1px 卡片描边、弱分割线、次级按钮边框 |
| 主文字/高对比主色 | `--text` | `AppTheme.primaryText` | `#111827` | `#F3F4F6` | 标题、正文、核心链接 |
| 次级辅助文字 | `--muted` | `AppTheme.secondaryText` | `#6B7280` | `#9CA3AF` | 时间戳、章节进度、辅助提示、空状态说明 |
| 徽章文字 | `--badge-text` | `AppTheme.badgeText` | `#374151` | `#E5E7EB` | 胶囊标签与非高亮徽章文字 |
| 主操作强调色 | `--accent` | `AppTheme.positiveText` / `primaryText` | `#177E89` | `#4ECDC4` | Web 主按钮、置顶/序号主徽章、选中态焦点边 |
| 柔化选中胶囊底 | `--accent-soft` | `AppTheme.softPillBackground` | `#E4F5F7` | `#1C3E44` | 频道选中胶囊、柔和主操作浅底 |
| 柔化选中胶囊边 | `--accent-border` | `AppTheme.softPillBorder` | `rgba(31,150,166,0.24)` | `rgba(76,199,209,0.32)` | 选中胶囊描边 |
| 在线/开关点缀青 | `--tint-teal` | `AppTheme.toggleTint` | `#5CBBC5` | `#5CC2CC` | 开关激活色、在线圆点、流式呼吸点 |
| 淡柠黄辅助徽章底 | `--lemon-bg` | `AppTheme.lemonBadgeBackground` | `#FEF6D8` | `#3E3720` | 完结标记、流量估算标签、欢迎状态微章 |
| 成功语义色 | `--success` / `--success-bg` | `AppTheme.positiveText` | `#1C7C76` / `rgba(28,124,118,0.13)` | `#6EE7B7` / `rgba(66,185,131,0.18)` | 已离线、已掌握、连通测试通过 |
| 警示语义色 | `--warning` / `--warning-bg` | `Color.orange` | `#B45309` / `rgba(217,119,6,0.14)` | `#FCD34D` / `rgba(251,191,36,0.20)` | 离线横幅、完结高亮、推送环境提示 |
| 危险语义色 | `--danger` | `Color.red` | `#C94A4A` | `#F87171` | 删除书籍、清空缓存、停止生成 |

### 2.2 沉浸阅读色彩 Tokens（Reader Surface — 4 Eye-Care Themes）

三端阅读态严格锁定以下 4 套护眼配色，不混用工作台海盐青色：
- **羊皮纸 (`paper` / `.parchment`)**：`--bg: #F6F1E7` · `--card: #EFE7D8` · `--text: #2B241D` · `--muted: #7C6F5E` · `--accent: #9A5B13`
- **豆沙绿 (`green` / `.green`)**：`--bg: #CCE8CF` · `--card: #BFE0C3` · `--text: #1E3322` · `--muted: #4D6B53` · `--accent: #1B6B3A`
- **纯净白 (`light` / `.white`)**：`--bg: #FFFFFF` · `--card: #F2F2F7` · `--text: #1C1C1E` · `--muted: #6E6E73` · `--accent: #0066CC`
- **OLED 黑 (`oled` / `.oledBlack`)**：`--bg: #000000` · `--card: #161618` · `--text: #B8B8BE` · `--muted: #73737A` · `--accent: #5EA1FF`

### 2.3 间距刻度 Tokens（4pt/8pt Spacing Scale）

遵循 Apple HIG 4pt 原子网格与 8pt 主节奏网格，全项目锁定 8 档间距：

| 档位 | 数值 | CSS Token | SwiftUI Token | Userscript Token | 标准适用场景 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **2XS** | `4` | `--space-2xs` (`4px`) | `AppTheme.Spacing.xxs` (`4`) | `space.xxs` (`4`) | 图标与文字紧凑间距、标题与副标题微距 |
| **XS** | `8` | `--space-xs` (`8px`) | `AppTheme.Spacing.xs` (`8`) | `space.xs` (`8`) | 同组按钮间距、徽章流间距、工具栏按钮组间距 |
| **SM** | `12` | `--space-sm` (`12px`) | `AppTheme.Spacing.sm` (`12`) | `space.sm` (`12`) | 列表卡片垂直间距、表单项间距、紧凑内嵌盒内距 |
| **MD** | `16` | `--space-md` (`16px`) | `AppTheme.Spacing.md` (`16`) | `space.md` (`16`) | **移动端页面标准水平边距**、标准卡片内边距 |
| **LG** | `20` | `--space-lg` (`20px`) | `AppTheme.Spacing.lg` (`20`) | `space.lg` (`20`) | **阅读器默认左右页边距**、核心主卡片（如单词大卡）内边距 |
| **XL** | `24` | `--space-xl` (`24px`) | `AppTheme.Spacing.xl` (`24`) | `space.xl` (`24`) | 跨功能区块间距、宽屏水平边距、聚焦弹窗内边距 |
| **2XL** | `32` | `--space-2xl` (`32px`) | `AppTheme.Spacing.xxl` (`32`) | `space.xxl` (`32`) | 空状态上下呼吸留白、阅读页正文与底部翻页区间距 |
| **3XL** | `48` | `--space-3xl` (`48px`) | `AppTheme.Spacing.xxxl` (`48`) | `space.xxxl` (`48`) | 独立状态页（404 / 引导空态）顶部视觉锚点留白 |

### 2.4 同心圆角 Tokens（Concentric Corner Radius）

遵循 Apple HIG 几何同心原则（外层容器圆角 $R_{\text{outer}} \approx R_{\text{inner}} + \text{Padding}$）：

| 档位 | 数值 | CSS Token | SwiftUI Token | 同心嵌套关系与适用组件 |
| :--- | :---: | :--- | :--- | :--- |
| **XS** | `6` | `--radius-xs` (`6px`) | `AppTheme.Radius.xs` (`6`) | 行内徽章（Badge）、阅读进度微标、正文插图微圆角 |
| **SM** | `10` | `--radius-sm` (`10px`) | `AppTheme.Radius.sm` (`10`) | 卡片内嵌子盒（例句框、日志框、思考折叠区）、紧凑分段按钮 |
| **MD** | `12` | `--radius-md` (`12px`) | `AppTheme.Radius.md` (`12`) | 标准操作按钮、搜索/表单输入框、章节翻页按钮 |
| **LG** | `16` | `--radius-lg` (`16px`) | `AppTheme.Radius.lg` (`16`) | 标准业务卡片（书籍卡、功能面板、对话消息卡、目录组） |
| **XL** | `20` | `--radius-xl` (`20px`) | `AppTheme.Radius.xl` (`20`) | 底部抽屉顶角（Bottom Sheet）、Agent 输入栏外壳、聚焦状态大卡 |
| **Pill** | `999` | `--radius-pill` (`999px`) | `Capsule()` | 顶部状态胶囊、学习频道切换胶囊、悬浮 Toast |

### 2.5 字阶与排版 Tokens（Typography Scale）

对齐 Apple HIG iOS 默认（Large）Dynamic Type 字阶，中英文混排统一使用系统原生字体栈（`-apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif`）：

| 语义层级 | 字号 | 字重 | 行高 | CSS Token | SwiftUI 语义字号 | 适用场景 |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| **Display** | `32px` | `800` | `1.2` | `--fs-display` | `.largeTitle.bold()` | 单词学习主词头、VPS 流量核心大读数 |
| **Title 1** | `22px` | `700` | `1.3` | `--fs-title1` | `.title2.bold()` | 页面顶部一级主标题（`h1`） |
| **Title 2** | `18px` | `700` | `1.35` | `--fs-title2` | `.title3.bold()` | 独立反馈卡标题、空态引导主标题 |
| **Headline** | `16px` | `600–700` | `1.4` | `--fs-headline` | `.headline` | 书架卡片书名（`h2`）、抽屉标题、列表单词主词 |
| **Body** | `15px` | `400–600` | `1.55` | `--fs-body` | `.subheadline` | 工作台标准正文、输入框文本、章节目录标题、翻页主按钮 |
| **Callout** | `14px` | `400–600` | `1.5` | `--fs-callout` | `.footnote` | 标准按钮文字、阅读进度摘要、表单说明、空态文案 |
| **Caption** | `12px` | `500–600` | `1.4` | `--fs-caption` | `.caption` | 徽章标签、时间戳、字数统计、辅助状态日志 |
| **Micro** | `11px` | `600` | `1.3` | `--fs-micro` | `.caption2` | 紧凑角标、TabBar 标签（**全项目严禁出现 `< 10pt / 11px` 字号**） |
| **Reader Body** | `19px`*(默认)* | `400` | `1.85` | `--reader-fs` | `settings.fontSize` | 长文沉浸阅读正文（用户可在 `14px–30px` 动态调节，章节标题为 `calc(var(--reader-fs) + 4px)`） |

### 2.6 组件尺寸与触控热区 Tokens（Control Sizing & Touch Targets）

遵循 Apple HIG 触控可及性要求，严禁制作手指难以点按的微型交互按钮：

| 档位 | 最小高度 | CSS Token | SwiftUI Token | 适用组件 |
| :--- | :---: | :--- | :--- | :--- |
| **Compact** | `36px` | `--ctrl-sm` (`36px`) | `AppTheme.ControlSize.compact` (`36`) | 顶栏辅助按钮、抽屉分段按钮、卡片右上角置顶/删除紧凑动作 |
| **Regular** | `40px` | `--ctrl-md` (`40px`) | `AppTheme.ControlSize.regular` (`40`) | 标准操作按钮（`.btn`）、搜索框与表单输入框、底部工具栏按钮 |
| **Primary Touch** | `44px` | `--ctrl-lg` (`44px`) | `AppTheme.ControlSize.touchTarget` (`44`) | **Apple HIG 核心触控基准**：主翻页按钮、TabBar 项、目录/单词可点击列表行 |

---

## 三、Apple HIG 六大布局准则落地细则

### 3.1 栅格布局与可读行宽（Grid & Readable Content Guides）
1. **可读宽度封顶**：所有页面主容器（`.wrap` / 阅读正文区）锁定 `max-width: var(--content-max)`（`720px`）并水平居中（`margin: 0 auto`）；独立反馈窄卡锁定 `max-width: var(--card-narrow-max)`（`420px`）。避免在 iPad 或桌面浏览器全屏拉伸成超长单行。
2. **单手友好控件密度**：Compact 移动端同一水平行内主操作按钮不超过 3 个；次级工具按钮组必须设置 `gap: var(--space-xs)` 与 `flex-wrap: wrap`，杜绝小屏横向撑破视口。

### 3.2 组件对齐与从属缩进（Alignment & Indentation）
1. **强左对齐垂直扫描线（Leading Scan Line）**：页面标题、搜索框左缘、卡片左缘、卡片内标题与正文的起始位置必须严格对齐在同一垂直基准线上，提升快速扫视效率。
2. **主次两端分布**：标题/核心信息居 `leading`，低频管理动作（如置顶/删除、收起、折叠箭头）居 `trailing`，中间保留最小 `gap: var(--space-xs)` 防碰撞。
3. **从属层级表达**：展开的子内容（如单词列表展开详情、Agent 推理思考过程、工具调用轨迹）必须置于内嵌次级容器（`--surface-muted` + `--radius-sm`）或缩进层级中，直观传达父子归属。

### 3.3 视觉层级与控件分离（Visual Hierarchy & Liquid Glass）
1. **三级信息对比**：每个卡片内部严格维持「一级焦点（`--text` + 加粗大字号）→ 二级正文/进度（`--text` 或 `--muted` 常规字重）→ 三级元数据徽章（`--caption` + 柔和胶囊底）」的清晰阶梯；单个卡片内高饱和实心主按钮（`.btn.primary`）**最多只允许 1 个**（如「继续阅读」或「抽下一个新词」）。
2. **Liquid Glass 浮层与内容分离**：固定顶栏（`.r-topbar`）、固定底栏（`.r-bottombar` / `flatBottomTabBar`）、听书悬浮坞（`.r-tts-dock`）与底部输入栏（`AgentComposerBar`）必须采用半透明磨砂材质（`backdrop-filter: blur(16px)` + `1px` 细描边），使滚动经过下方的正文产生柔和透景层次，而非生硬纯色遮挡。
3. **渐进式披露（Progressive Disclosure）**：手动添加网址（`<details>`）、Web Push 调试面板、阅读排版设置抽屉、单词复习遮罩、Agent 思考链与低频工具配置默认折叠收纳，确保首屏聚焦核心任务。

### 3.4 留白与安全区域原则（Negative Space & Safe Areas）
1. **全出血背景 + 安全区内缩内容**：背景色与弥散光晕必须延伸至屏幕物理边缘（`ignoresSafeArea()` / `min-height: 100vh`）；但所有可见文字与可点击控件必须叠加安全区内边距：
   - 顶部：`calc(env(safe-area-inset-top, 0px) + var(--space-md))`
   - 左右：`calc(env(safe-area-inset-left/right, 0px) + var(--space-md))`（阅读态正文使用 `--space-lg` 即 `20px`）
   - 底部：页面流式底部留白 `calc(env(safe-area-inset-bottom, 0px) + var(--space-2xl))`；底部悬浮坞与底栏必须加上 `env(safe-area-inset-bottom, 0px)`，避开 iPhone Home 指示条上滑手势区。
2. **留白替代重边框**：优先用 `12px`（同组卡片间）与 `24px`（跨功能区块间）的负空间配合半透明白卡分层，禁止使用高对比黑框或密集粗横线切割页面。

### 3.5 响应式断点与 Size Classes 规则（Adaptivity & Breakpoints）

依据 Apple HIG **"Determine layout based on size classes, not device type or orientation"**，不按具体机型写死宽高，统一按可用空间断点与环境特征响应：

| 空间等级 (HIG Size Class 映射) | 视口宽度范围 | 布局与排版自适应规则 |
| :--- | :---: | :--- |
| **Compact Narrow**<br>*(小屏手机 / 分屏窄窗 / 大字号缩放)* | `≤ 390px` | 单列流式布局；页面水平安全边距 `16px`；顶栏标题与操作组允许自然折行；卡片操作按钮自动折行且保持最小高度 `36px–40px`；绝不允许出现水平滚动条（`scrollWidth <= clientWidth`）。 |
| **Compact Standard**<br>*(主流 iPhone 竖屏 / 常规移动视口)* | `391px – 767px` | 单列流式布局；工作台边距 `16px`、阅读器正文边距 `20px`；底部设置抽屉贴底全宽展开（顶角 `20px`）。 |
| **Regular Width**<br>*(iPad 全屏与分屏 / macOS 窗口 / 桌面端)* | `≥ 768px` | 主内容区居中限宽 `720px`，外围页面边距扩展至 `24px`；底部抽屉居中限宽为优雅的卡片弹层；完整保留移动端全部功能入口（功能等价原则）。 |

**环境特征响应**：
- **深浅色自动跟随**：工作台默认响应 `@media (prefers-color-scheme: dark)` 与 SwiftUI `colorScheme`；阅读器支持用户手动锁定 4 套护眼主题。
- **动态字号与多行伸展（Dynamic Type）**：严禁对包含多字文本的行/卡片设置固定死高度（`height`），一律使用 `min-height` + 垂直内边距，确保系统放大字号或长书名/长例句时容器自然向下伸展、不裁切不重叠。
- **减弱动态效果**：在 `@media (prefers-reduced-motion: reduce)` 下自动缩短或关闭位移动画。

---

## 四、反模式禁令与自动化视觉验收标准

### 4.1 严禁出现的视觉与代码反模式
1. **禁止跨体系混色**：禁止在工作台页面（书架、目录、单词、404、同步页）硬编码羊皮纸棕黄色（`#f6f1e7` / `#9a5b13`），也禁止在护眼阅读正文区混入高饱和海盐青背景。
2. **禁止魔术数值**：禁止在业务 CSS / HTML 内联样式中裸写 `font-size: 13px`、`border-radius: 11px`、`border-radius: 9px`、`padding: 14px 15px` 等脱离 Token 的随意像素值。
3. **禁止同一卡片多个主按钮**：同一视觉分组内只能有一个主强调按钮（Primary CTA），其余操作必须降级为次级按钮（默认浅底）或幽灵/紧凑按钮。
4. **禁止触控热区缩水**：任何独立可点击按钮高度不得低于 `36px`（主路径按钮不得低于 `40px–44px`）。

### 4.2 每次前端改动的强制验收清单（Visual QA Checklist）
每次新建或修改前端页面后，必须通过 [.agents/skills/wpa-frontend-design/SKILL.md](.agents/skills/wpa-frontend-design/SKILL.md) 使用 `ego-browser` 渲染真实页面并截图验证以下 4 项，发现任何一项异常立即自动修复并复测：
1. **对齐（Alignment）**：顶栏、搜索栏、卡片左缘是否形成干净对齐的垂直基准线？同行按钮高度与文字基线是否整齐？嵌套圆角是否同心协调？
2. **留白（Whitespace & Safe Area）**：卡片内距、卡片间距与区块间距是否层次分明、无贴边挤压？顶底浮层是否妥善预留安全区且未遮挡首尾关键操作？
3. **视觉层级（Visual Hierarchy）**：一眼扫过能否立即区分页面主标题、卡片核心焦点、主操作 CTA 与次级辅助信息？磨砂浮层与底层正文是否清晰分离？
4. **移动端适配（Mobile Adaptivity）**：在 `390×844`（标准 iPhone）与 `320×568`（极限窄屏）及深浅色模式下，是否零横向溢出（`scrollWidth <= innerWidth`）、零文字截断重叠、按钮折行优雅且触控高度全部达标？
