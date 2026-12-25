---
description: WPA 前端设计与自动化视觉验收强制规范（每次新建或修改前端界面时必须触发）
---

# 前端设计与视觉验收强制规则

1. **前置必读设计规范**：每当新建或修改任何前端界面（包括 `ios/WPA/**` 视图、`server/pwa/**`、`server/vocab_module.py`、`userscript/wpa-reader.user.js`）时，**必须先读取根目录 [DESIGN.md](../../DESIGN.md)** 并激活 [wpa-frontend-design](../skills/wpa-frontend-design/SKILL.md) 技能。
2. **统一 Design Tokens**：严格复用 `AppTheme` / `base_theme.css` / `DESIGN_TOKENS` 中的间距刻度、同心圆角、语义字阶与控件尺寸，严禁随意硬编码像素字号、圆角、按钮尺寸或跨设计体系混色（工作台统一采用海盐青柠体系，长文阅读态统一采用四色护眼体系），修改后必须通过 `py -3 -B scripts/check_guards.py`。
3. **真实渲染截图与自动修正闭环**：前端代码编写完成后，必须使用 `ego-browser`（严禁调用内置 `browser` 子 Agent）启动本地预览并实际渲染页面截图，逐项检查**对齐、留白、视觉层级与移动端适配**（`390×844` / `320×568` / `820×1080` 及深浅色）；发现任何视觉或布局问题必须立即自动修改代码并重新截图复核，直至全部通过。
