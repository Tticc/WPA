# WPA 前端视觉自动体检与多视口截图指南

本参考文档配合 [SKILL.md](../SKILL.md) 与根目录 [DESIGN.md](../../../../DESIGN.md) 使用，提供 `ego-browser` 多视口渲染截图与 DOM 几何自动体检的标准脚本模板。

---

## 一、一键启动隔离预览服务

[start_preview_server.py](../scripts/start_preview_server.py) 会在系统临时目录创建一次性 SQLite 库并注入代表性书籍、多段落章节、四六级词条及 Userscript 模拟宿主页：

```powershell
py -3 -B .agents/skills/wpa-frontend-design/scripts/start_preview_server.py --ready-file "$env:TEMP\wpa_preview_ready.json" --max-seconds 180
```

`wpa_preview_ready.json` 输出字段示例：
```json
{
  "pid": 12345,
  "port": 54321,
  "base_url": "http://127.0.0.1:54321",
  "routes": {
    "bookshelf": "http://127.0.0.1:54321/",
    "toc": "http://127.0.0.1:54321/book?key=...",
    "reader": "http://127.0.0.1:54321/cache?url=...",
    "vocab": "http://127.0.0.1:54321/vocab",
    "not_found": "http://127.0.0.1:54321/nonexistent-route",
    "userscript": "http://127.0.0.1:54321/__design_preview__/userscript"
  }
}
```

---

## 二、`ego-browser` 多视口截图与几何体检脚本模板（PowerShell `.mjs`）

> 在 PowerShell 下请先将脚本写入 UTF-8 `.mjs` 文件，再通过 `ego-browser nodejs -e "await import('file:///C:/.../round-01.mjs')"` 执行。

```js
const BASE = "http://127.0.0.1:<PORT>";
const OUT_DIR = "C:/Users/<USER>/.gemini/antigravity/brain/<CONV_ID>/scratch/visual-qa";

const task = await createTaskSpace("wpa frontend visual qa");
const page = task.page("p1");

async function setViewport(width, height, mobile, colorScheme = "light") {
  await page.cdp("Emulation.setDeviceMetricsOverride", {
    width,
    height,
    deviceScaleFactor: mobile ? 3 : 2,
    mobile,
  });
  await page.cdp("Emulation.setEmulatedMedia", {
    features: [{ name: "prefers-color-scheme", value: colorScheme }],
  });
}

async function runDomAudit(label) {
  return await page.evaluate(({ auditLabel }) => {
    const docEl = document.documentElement;
    const vw = window.innerWidth;
    const horizontalOverflow = docEl.scrollWidth > vw + 1;

    // 检查所有可见按钮与输入框的触控高度（>= 36px，小徽章除外）
    const interactive = [
      ...document.querySelectorAll("button, a.btn, a.nav-btn, a.tb-btn, a.toc-link, input[type='search'], input[type='text'], input[type='url'], select"),
    ];
    const undersizedControls = [];
    for (const el of interactive) {
      const style = window.getComputedStyle(el);
      if (style.display === "none" || style.visibility === "hidden" || parseFloat(style.opacity) === 0) continue;
      const r = el.getBoundingClientRect();
      if (r.width === 0 || r.height === 0) continue;
      if (r.height < 35.5) {
        undersizedControls.push({
          tag: el.tagName,
          id: el.id || "",
          cls: el.className || "",
          text: (el.innerText || "").trim().slice(0, 24),
          height: Math.round(r.height * 10) / 10,
        });
      }
    }

    // 检查主容器内主要区块左边缘垂直对齐基准线
    const blocks = [...document.querySelectorAll(".wrap > header, .wrap > .search-bar, .wrap > #bookshelf-list > .book-card, .wrap > .word-card, .wrap > .panel, .wrap > .head-card, .wrap > .toc-list")]
      .filter((el) => {
        const s = window.getComputedStyle(el);
        return s.display !== "none" && el.getBoundingClientRect().height > 0;
      });
    const leftEdges = blocks.map((el) => Math.round(el.getBoundingClientRect().left * 10) / 10);
    const maxLeftDrift = leftEdges.length > 1 ? Math.max(...leftEdges) - Math.min(...leftEdges) : 0;

    return {
      label: auditLabel,
      viewport: `${vw}x${window.innerHeight}`,
      scrollWidth: docEl.scrollWidth,
      horizontalOverflow,
      maxLeftDrift: Math.round(maxLeftDrift * 10) / 10,
      undersizedControls,
    };
  }, { auditLabel: label });
}

// 示例：巡检书架页（iPhone Light / Dark / 320px 窄屏 / 820px Regular 宽屏）
await setViewport(390, 844, true, "light");
await page.goto(`${BASE}/`);
console.log(await runDomAudit("bookshelf-390-light"));
await page.screenshot({ path: `${OUT_DIR}/bookshelf-390-light.png` });
```

验收完成后，务必新建 `round-finish.mjs` 关闭 TaskSpace：

```js
const task = await useTaskSpace("wpa frontend visual qa");
await task.finish({ keep: [] });
```

---

## 三、四维视觉缺陷速查表（发现即自动修复）

| 维度 | 合格标准 | 常见缺陷与自动修复方式 |
| :--- | :--- | :--- |
| **1. 对齐** | `maxLeftDrift <= 1px`；同行控件等高且垂直居中；嵌套圆角同心 | 搜索框与按钮高度不一致 → 统一设为 `var(--ctrl-md)`（`40px`）；内外圆角打架 → 外卡 `var(--radius-lg)`（`16px`）配内盒 `var(--radius-sm)`（`10px`） |
| **2. 留白** | 左右边距移动端 `16px`（阅读 `20px`）、宽屏 `24px`；浮层不挡首尾操作 | 底部悬浮坞遮挡最后一行按钮 → 增加流式底部 `padding-bottom` 或悬浮坞 `.lifted` 偏移 |
| **3. 视觉层级** | 单组最多 1 个 `.primary` 实心按钮；主/次/徽章三级对比鲜明；深色模式清晰 | 多个实心高亮按钮抢夺视线 → 仅保留核心主路径为 `.primary`，其余降级为默认 `.btn` 或 `.ghost` |
| **4. 移动端适配** | `390px` 与 `320px` 下 `horizontalOverflow === false`；`undersizedControls` 为空 | 窄屏按钮挤出屏幕 → 容器补充 `flex-wrap: wrap` 或输入框补充 `min-width: 0; flex: 1`；按钮低于 `36px` → 升级至 `--ctrl-sm` / `--ctrl-md` |
