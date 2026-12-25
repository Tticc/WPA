---
name: wpa-frontend-design
description: >-
  WPA 前端统一设计规范与自动化视觉验收技能。每当新建、修改、重构或审查本项目任何前端界面或组件（包括 iOS SwiftUI Views、Web/PWA HTML/CSS/JS 与 Safari Userscript 净读界面）时，必须激活本技能：先读取根目录 DESIGN.md 对齐 Design Tokens，编码后通过 ego-browser 实际渲染多视口截图，逐项检查对齐、留白、视觉层级与移动端适配，发现问题自动闭环修正。
---

# WPA 前端设计与视觉验收闭环技能（wpa-frontend-design）

本技能将 Apple HIG 布局准则、WPA 双场域统一 Design Tokens 与真实浏览器多视口截图走查固化为标准工程流水线，杜绝随意设置间距/圆角/字号/组件尺寸及跨设计体系冲突。

## 适用范围

- **iOS 原生端**：`ios/WPA/Models/AppTheme.swift`、`ios/WPA/Views/*.swift`、`ios/WPA/Agent/Views/*.swift`
- **Web / PWA 端**：`server/pwa/**`、`server/vocab_module.py`
- **Safari 净读脚本端**：`userscript/wpa-reader.user.js`

---

## 标准执行步骤（五步强制闭环）

### 第 1 步：编码前必读规范与场域锁定（Pre-Read Spec）

1. **必须先完整读取**根目录 [DESIGN.md](../../../DESIGN.md)。
2. 明确目标界面所属场域，严禁跨场域混色：
   - **工作台场域（Workspace Surface）**：采用 **3+A 海盐青柠淡底 + 极简深墨黑字 + Liquid Glass 磨砂浮层**。
   - **沉浸阅读场域（Reader Surface）**：采用 **4 套护眼阅读主题**（羊皮纸 / 豆沙绿 / 纯净白 / OLED 黑）。
3. **只允许引用单一事实 Design Tokens**：
   - SwiftUI：[AppTheme.swift](../../../ios/WPA/Models/AppTheme.swift)（`AppTheme.Spacing`、`AppTheme.Radius`、`AppTheme.ControlSize`、`AppTheme.Layout` 及语义色）
   - Web/PWA：[base_theme.css](../../../server/pwa/assets/base_theme.css)（`var(--space-*)`、`var(--radius-*)`、`var(--fs-*)`、`var(--ctrl-*)`）
   - Userscript：[wpa-reader.user.js](../../../userscript/wpa-reader.user.js)（`DESIGN_TOKENS`）
4. **编码禁令**：禁止在业务 CSS 或 HTML `style="..."` 中裸写硬编码 `font-size: <N>px`、`border-radius: <N>px`、固定像素按钮高度或非 Token 魔术间距；单个卡片组内最多只能有 **1 个** 主强调按钮（`.btn.primary`）。

---

### 第 2 步：运行静态架构与 Design Tokens 守卫

每次修改保存后，立即执行静态守卫校验：

```powershell
py -3 -B scripts/check_guards.py
```

- [check_guards.py](../../../scripts/check_guards.py) 会自动拦截：缺失 Token、裸写的 `font-size` / `border-radius` / 控件像素高度、HTML 内联排版 `style`、工作台残留的旧版棕黄底色（`#f6f1e7` / `#9a5b13`）以及 Swift 文件有效行数预算超限。
- 必须在 `GUARD OK` 后方可进入视觉渲染验收。

---

### 第 3 步：启动无污染本地隔离预览服务

运行本技能自带的临时种子预览脚本 [start_preview_server.py](./scripts/start_preview_server.py)（使用临时 SQLite 目录，零污染真实数据，超时自动退出）：

```powershell
py -3 -B .agents/skills/wpa-frontend-design/scripts/start_preview_server.py --ready-file "$env:TEMP\wpa_preview_ready.json" --max-seconds 180
```

后台启动后读取 `wpa_preview_ready.json` 获取 `base_url` 及预置测试路由：
- `${base_url}/`：书架首页（含置顶书、已完结书、未缓存书、搜索栏、折叠推送面板与手动添书面板）
- `${base_url}/book?key=...`：离线章节目录页（含当前进度高亮与分页）
- `${base_url}/cache?url=...`：PWA 沉浸离线阅读页（含顶底磨砂工具栏、听书悬浮坞与阅读设置抽屉）
- `${base_url}/vocab`：四六级每日单词页（含主词卡、复习遮罩、分页手风琴列表与定时推送面板）
- `${base_url}/__design_preview__/userscript`：Safari `wpa-reader.user.js` Shadow DOM 净读器实装预览页

> **iOS SwiftUI 说明**：Windows 环境无 `xcodebuild` / iOS Simulator，修改 SwiftUI 代码时除跑通 `check_guards.py` 与 WSL Swift 单测外，若涉及跨端共享视觉比例可在上述 Web 同构页面核验，并在交付汇报中如实注明 `Not tried: macOS xcodebuild / iOS 真机`。

---

### 第 4 步：使用 `ego-browser` 实际渲染多视口截图与 DOM 体检

> **红线提醒**：**绝对禁止**调用内置 `browser` 子 Agent；必须先运行 `ego-browser skill`，再通过 `ego-browser nodejs` 执行 UTF-8 `.mjs` 脚本。

按照 [visual-audit-checklist.md](./references/visual-audit-checklist.md) 中的标准脚本模板，对本次新建或修改的所有页面及关键交互弹层（如展开面板、底部抽屉、空状态/遮罩态）覆盖以下视口并保存截图：

1. **移动端基准视口（iPhone Compact Standard）**：`390×844`（`deviceScaleFactor: 3, mobile: true`），分别验证 **Light** 与 **Dark** 模式（阅读器额外验证护眼主题与设置抽屉展开态）。
2. **移动端极限窄屏（Compact Narrow）**：`320×568`（`deviceScaleFactor: 2, mobile: true`），验证按钮自动折行与零横向滚动溢出。
3. **平板/桌面宽屏（Regular Width）**：`820×1080`（`deviceScaleFactor: 2, mobile: false`），验证 `720px` 可读行宽居中与两侧对称呼吸留白。

截图生成后，**必须使用 `read_file` 工具逐张读取并肉眼检查渲染结果**，同时核对脚本输出的 DOM 几何指标。

---

### 第 5 步：四维视觉检查与自动闭环修正（Auto-Remediate）

对照截图与 DOM 检测输出逐一核验以下四项：

1. **对齐（Alignment & Concentricity）**
   - 顶栏、搜索栏、各卡片容器左缘是否严格对齐在同一条垂直扫描线上（左坐标误差 `<= 1px`）？
   - 同行按钮、输入框、胶囊徽章的高度与文字垂直居中是否整齐一致？
   - 卡片与内嵌子盒/按钮的圆角是否符合同心关系（外 `16px/20px` → 内 `10px/12px`）？
2. **留白（Whitespace & Safe Area）**
   - 页面边缘、卡片内距（`16px/20px`）、卡片间距（`12px/16px`）与跨区块间距（`24px`）是否舒展清晰、无文字贴边？
   - 固定顶栏、固定底栏、听书悬浮坞与底部抽屉是否妥善留出安全区，未遮挡正文首尾或核心按钮？
3. **视觉层级（Visual Hierarchy & Liquid Glass）**
   - 页面一级标题、卡片核心标题、主操作按钮（单卡唯一 `.primary`）与次级灰色元数据是否一眼可辨？
   - 深浅色与护眼主题下文字对比度是否清晰可读（无浅底白字或深底暗字）？
   - 悬浮工具栏/抽屉是否具备磨砂分层质感且与底层正文明显区分？
4. **移动端适配（Mobile Adaptivity）**
   - `390px` 与 `320px` 下是否 `scrollWidth <= innerWidth`（零横向溢出）？
   - 所有可见交互按钮与输入框实际渲染高度是否均 `>= 36px`（主操作与输入框 `>= 40px–44px`）？
   - 超长书名、长章节名、长英文单词与例句是否自然换行或优雅省略，无重叠或撑破卡片？

**闭环修正规则**：
- 若发现**任何一项**视觉缺陷或指标告警，**严禁只汇报问题而不修**——必须立即修改 CSS / HTML / JS / Swift 源码 → 重新运行 `check_guards.py` → 刷新页面重新截图复查，直到四维检查 100% 通过。
- 验收完毕后，必须在独立一轮脚本中调用 `await task.finish({ keep: [] })` 关闭 `ego-browser` TaskSpace，并终止本地临时预览服务进程。
