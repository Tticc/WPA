# WPA (Wenc's Personal Agent)

> 集 **AI Agent 对话联网**、**私人云端书架与听书**、**四六级背单词与翻译**、**VPS 流量与硬件监控**于一体的个人随身工作台（iOS 原生端 + Python 私有服务端 + Safari 抓源脚本），支持通过 **SideStore** 免电脑侧载与 OTA 覆盖更新。

---

## 一、仓库结构

- [`ios/`](ios/project.yml)：SwiftUI 原生 iOS 客户端源码（`ios/WPA/`）与 XcodeGen 工程配置。
- [`server/`](server/wpa_server.py)：纯 Python 标准库 + SQLite 轻量后端（核心 API 入口 `wpa_server.py`、书架存储 [`bookshelf_store.py`](server/bookshelf_store.py)、独立 Web/PWA 层 [`pwa/`](server/pwa/__init__.py)、WebPush [`web_push.py`](server/web_push.py)、EPUB/TXT 拆章导入、词库调度、Bark 通知、VPS 监控），部署单元见 [`wpa-server.service`](server/deploy/wpa-server.service)（同步 VPS `/opt/wpa/` 时需包含同目录模块与 `pwa/` 目录）。
- [`userscript/`](userscript/wpa-reader.user.js)：iPhone Safari Userscripts 网文抓源与净读用户脚本。
- [`scripts/`](scripts/check_guards.py)：跨端静态架构守卫与 iOS 模型测试。
- [`docs/`](docs/agent-plan.md)：[Agent 架构与交互规则](docs/agent-plan.md)、[Bark 通知接入指南](docs/bark_push_guide.md)。
- [`DESIGN.md`](DESIGN.md)：基于 Apple HIG 的三端统一设计规范、Design Tokens 与 [.agents/skills/wpa-frontend-design](.agents/skills/wpa-frontend-design/SKILL.md) 视觉走查闭环技能。

---

## 二、核心特性

- **Agent 新对话**：全局最多保留一个默认空会话，置顶显示「尚未发送消息」。切换会话或重启后点「+」可回到它，发送首条消息先以本地截断作为占位标题，首轮完整回复完成后在后台异步精炼标题（失败静默保留占位，用户手动重命名始终优先）。

- **Agent 上下文**：点输入框下方圆环查看估算用量、草稿和可追加输入。128K 预算中预留 8K 输出。发送时达到 80% 会尝试压至 32K，手动压缩目标为当前用量的 20%（不含草稿）。始终保留最近一轮和原始聊天记录。摘要超限时可分块，单次压缩最多发起 12 次模型请求，可能产生额外费用。失败保留原上下文，可点「重新压缩」。详见[压缩策略](docs/agent-context-reliability.md)。
- **Agent 模型设置**：CPA、DeepSeek、本地模型、自定义四套配置独立记忆思考强度（低 / 中 / 高，默认中）。主备模型可从兼容接口搜索选择、刷新或手填。本地模型可免密，填写手机能访问的地址（如 `http://192.168.1.10:11434/v1`），首次连接请允许本地网络访问。原 OpenAI、OpenRouter 配置分别保留在 CPA、本地模型下，改接其他服务前请先核对地址和密钥。
- **Agent 对话与联网**：独立模块封装，支持应用内原生实时语音听写输入、Tavily 关键词搜索、逐次审批的静态网页读取（`web_fetch`，兼容代理 Fake-IP）与 iOS 26+ 原生系统闹钟管理（`AlarmKit`：`list_alarms` / `set_alarm` / `cancel_alarm`），生成期间支持排队、编辑与批量插入消息，手动停止后可跨会话切换或重启 App 继续执行，原队列在续跑成功后自动发送，正文支持 GFM 表格、多级列表与轻量 LaTeX 数学公式渲染，详见 [Agent 规划文档](docs/agent-plan.md)。
- **Agent 循环**：默认最多 8 轮（可设 1～20）。最后一轮只回答，设为 1 时不调用工具。同一批或相邻两轮中，工具名和参数相同的调用会跳过。整批都重复时，下一轮直接回答。
- **Agent 搜书与入库**：在「Agent 设置 → 可用工具」开启 `zlibrary_search` 和 `zlibrary_download`（均默认关闭）。例如先说“搜《呐喊》，中文 EPUB 优先”，再说“下载第一个到书架”。核对版本并授权后，App 查重、上传私人 VPS 并刷新书架；手机离线缓存仍需在书架点「全本」。
- **书架与永久离线阅读/听书**：支持 Z-Library 搜书导入（EPUB/TXT 流式上传 VPS 拆章）与 Safari 抓源；支持整本章节离线持久化到 iOS 沙盒、4 套护眼主题、熄屏后台听书（`AVSpeechSynthesizer` + `MPNowPlayingInfoCenter`）。书架右上角提供「我的阅读」记录页，iOS 端统一统计 TXT / EPUB / 后台听书时长（单次满 200 秒整段计入并记录首次开始时间，120 秒闲置截断，退后台先同步落盘本地队列再补传 VPS `reading_sessions` 幂等去重表），按年展示在读进度与已读完总耗时。手动上传可取消，重试上传会先检查书架并复用本次运行保留的临时文件。若导入中途退出，可在「设置 → 本机永久离线缓存 → 清理下载残留」删除 Z-Library 临时原文件，不影响离线章节或 VPS 书架。
- **学习与 VPS 监控**：四六级背单词（本地早晚定时提醒 + Bark 推送 `wpa://` 直达）、中英翻译，以及通过 `GET /api/vps` 查看 Tailscale 服务端整机流量（vnStat）、实时速率和 CPU/内存/磁盘状态。
- **单一 App ID 占用**：无任何多余 App Extension，SideStore 侧载仅占 **1 个** App ID 名额。

---

## 三、服务端与客户端接入

- **默认服务地址**：`https://dedirock-1027226087.tail4aa29a.ts.net`（Tailscale MagicDNS HTTPS）
- **Tailscale 内网直连**：`http://100.73.31.5:8090`（可在 App「设置」页随时切换并测试 `/health`）
- **VPS 服务管理**（服务名：`wpa-server.service`，目录：`/opt/wpa/`，数据库：`/opt/wpa/wpa.db` 与 `/opt/wpa/vocab.db`）：
  ```bash
  ssh dedirock "systemctl status wpa-server.service"
  ssh dedirock "systemctl restart wpa-server.service"
  ```
- **Safari 油猴脚本下载**：在 iPhone Safari 访问 `http://100.73.31.5:8090/script` 获取最新 `wpa-reader.user.js`。

---

## 四、本地测试与云端打包

### 本地校验（Windows + WSL）
```bash
py -3 -B scripts/check_guards.py
py -3 -B -m unittest discover -s server/tests -p "test_*.py" -v
node --check userscript/wpa-reader.user.js
node userscript/tests/test-parser.mjs
# 在 WSL (Ubuntu-24.04，已通过 swiftly 安装 Swift 6.4.4 与 libxml2-dev) 运行含 Swift 的脚本单测：
wsl -d Ubuntu-24.04 -- bash -lc ". /home/user/.local/share/swiftly/env.sh && CPATH=/usr/include/libxml2 python3 -B -m unittest discover -s scripts -p 'test_*.py' -v"
```

### 云端编译与 SideStore 安装
1. 推送 `ios/**`、`scripts/**` 或 [ios-build.yml](.github/workflows/ios-build.yml) 的改动到 `main` 后，GitHub Actions 自动在 `xcode-27` 上生成未签名 `WPA.ipa` 并发布到 **Releases → `latest`**。
2. 首次安装从 GitHub Releases 下载 `WPA.ipa` 到「文件」App，通过 **SideStore → `My Apps` → `+`** 完成签名安装。
3. 后续更新可直接在 App **「设置 → 应用更新」** 内一键检查、覆盖下载并通过 SideStore 原地覆盖安装。
