# WPA (Wenc's Personal Agent) — Agent 开发准则

> 保持本文件精简（< 3 KB）。**凡已写入 `scripts/check_guards.py` 或单元测试的硬约束，无需在此重复赘述；如实报错即可。**

## 1. 仓库结构与环境
- **Monorepo 三端**：`ios/`（SwiftUI 客户端）、`server/`（Python 标准库 + SQLite 服务端，部署于 VPS `/opt/wpa/`，服务名 `wpa-server.service`）、`userscript/`（iPhone Safari 抓源脚本）。
- **本地环境**：Windows 11（无 `xcodebuild` / iOS SDK，不能编译 iOS App）；WSL `Ubuntu-24.04` 已通过 `swiftly` 安装 Swift 6.4.4 与 `libxml2-dev`，可本地运行 `scripts` 中的 Swift 解释器单测。
- **目标真机**：用户真机系统为 **iOS 27.3**（涉及 iOS 版本特性、API 可用性或兼容适配时以此为参考基准）。
- **CI/CD**：
  - 改动 `ios/**`、`scripts/**` 或 [ios-build.yml](.github/workflows/ios-build.yml) 推 `main` 触发构建，先在 `ubuntu-latest` 跑静态守卫，再在 `xcode-27` 编译未签名 `WPA.ipa` 并覆盖更新 GitHub Release `latest`。
  - 改动 `server/**` 或 `userscript/**` 推 `main` 触发 [server-ci.yml](.github/workflows/server-ci.yml) —— 运行 Python 服务端单测与 Node.js 脚本解析单测。

## 2. 架构与兼容性红线
- **SideStore 单 App ID 与覆盖安装兼容**：保持单一 `application` target（禁用任何 `*extension*`），禁止未经迁移私自改动已锁定的 Keychain / `@AppStorage` / 沙盒文件名（由 [check_guards.py](scripts/check_guards.py) 强制校验）。
- **模块解耦与单点事实**：`ios/WPA/Agent/` 与 `AgentView.swift` 不得依赖阅读器/书架/翻译业务类型；重复 URL、Tab 索引等必须收敛到单一常量/枚举。
- **代码体积棘轮**：大文件上限只减不增；触及预算时拆分子视图/子模块，不通过删注释或调高上限绕过。
- **Swift 修改审慎度**：在 Windows 无法本地编译的前提下，修改 Swift 前必须核对全库调用点、类型签名与 `@MainActor` / `Sendable` 隔离；涉及 `Info.plist` / `ios/project.yml` 修改时同步核对 [check_guards.py](scripts/check_guards.py)。
- **前端设计与视觉验收铁律**：每次新建或修改前端页面（`ios/WPA/**` 视图、`server/pwa/**`、`server/vocab_module.py`、`userscript/**`）前，**必须先读取 [DESIGN.md](DESIGN.md) 与 [wpa-frontend-design](.agents/skills/wpa-frontend-design/SKILL.md)**，只准使用统一 Design Tokens；完成后必须通过 `ego-browser` 实际渲染多视口截图，检查对齐、留白、视觉层级与移动端适配，发现问题自动修正。

## 3. 验证与诚实交付纪律
1. **推送/汇报前必跑本地全量校验**（Windows + WSL）：
   ```bash
   py -3 -B scripts/check_guards.py
   py -3 -B -m unittest discover -s server/tests -p "test_*.py" -v
   node --check userscript/wpa-reader.user.js
   node userscript/tests/test-parser.mjs
   wsl -d Ubuntu-24.04 -- bash -lc ". /home/user/.local/share/swiftly/env.sh && CPATH=/usr/include/libxml2 python3 -B -m unittest discover -s scripts -p 'test_*.py' -v"
   ```
2. **禁止吞报错**：不得直接用 `| tail` 等管道截断测试输出；必须保留退出码与失败明细。
3. **先证伪再通过（Break it on purpose）**：新增守卫规则或修 bug 单测时，先确认旧代码/违规样本能触发真实 `FAIL`，再验证修复后 `PASS`。
4. **显式声明未验证项**：每次完成汇报与提交说明都必须如实列出 `Not tried:`（在 Windows 改 Swift 时固定注明 `Not tried: macOS xcodebuild / iOS 真机`）。
5. **跨机与提交卫生**：提交前核对 `git status` 与 `git show --stat HEAD`，确认只包含本次意图改动，无残留缓存或误删文件。

## 4. 文档防膨胀原则
- **禁止建立全量自动注入的长篇 `LESSONS.md`**。
- 新踩的坑若能写成自动化检查，直接沉淀进 [check_guards.py](scripts/check_guards.py) 或单元测试；改动核心行为或状态流转时，同步更新 [README.md](README.md) 与 [agent-plan.md](docs/agent-plan.md)。
