# LarkPredict Windows Design System — **Washi Bauhaus（和纸墨迹）**

> **风格定位**：与 macOS 端的 **Liquid Glass（流体液态玻璃）** 形成鲜明互补，Windows 端采用源自参考图（*むちねこ Concept Design*）的 **「Washi Bauhaus · 日系和纸 × 炭墨包豪斯印刷风」**——克制、静谧、零霓虹刺眼感、高对比易扫读，专为重度飞书办公与低认知负荷（ADHD 友好）打磨。
>
> **适用范围**：`windows-mvp` 全部 4 个原生界面（悬浮预测条 `OverlayWindow`、飞书内嵌小插件 `ChatBadgeWindow`、配置与引导窗 `SetupWindow`、策略自进化中心 `EvolutionCenterWindow`）。Mac 端完全独立不受影响。

---

## 1. 设计哲学与核心原则

1. **纸感基底，墨色秩序（Paper & Ink First）**
   - 放弃传统 Windows 工具的“荧光蓝渐变 + 灰蓝卡片”套路，以**暖米白和纸（`#F6F4EE`）**作画布、**松烟炭黑（`#111111`）**作主墨色，依靠明度与线条而非五彩斑斓建立层级。
2. **极简细线分栏（Editorial Hairline Grid）**
   - 借鉴参考图底部 `SYSTEM | CAT STATE | ITEMS` 与 `WEIGHT GAUGE | KEYWORDS` 的杂志排版：优先使用 **`1px` 暖灰细线**做逻辑分区，少用厚重阴影套娃卡片，呼吸感充足。
3. **墨水反色交互（Tactile Ink Inversion）**
   - 交互胶囊平时是「纸底 + 细墨框」，悬停或激活时干脆利落地反转为「**炭黑实底 `#111111` + 和纸白字 `#F6F4EE`**」，像电子墨水屏或机械按键一样一眼明确、零拖泥带水。
4. **胶囊刻度可视化（Bauhaus Capsule Gauge）**
   - 把参考图最具辨识度的 **`WEIGHT GAUGE`（圆角黑框 + 砂岩槽 + 纯黑墨条）**直接转化为策略进化中心的采纳率、零改率、小作文隔离与自动体检进度条。
5. **无干扰克制（Calm Over Flashy）**
   - 严禁大面积饱和亮蓝/紫渐变、霓虹外发光与持续晃动动效；功能状态色仅作极克制的低饱和印章点缀（苔绿 / 陶红 / 琥珀）。

---

## 2. 色彩系统（Color Tokens）

### 2.1 核心 6 色母版（1:1 提取自参考图 `COLOR PALETTE`）

| Token 名称 | Hex | RGB | 视觉意象 | 核心用途 |
|---|---|---|---|---|
| `ink.primary` | **`#111111`** | `17, 17, 17` | 松烟纯墨 | 主标题、核心正文、主按钮实底、胶囊进度填充、激活态反色底 |
| `ink.secondary` | **`#333333`** | `51, 51, 51` | 炭石墨灰 | 次级正文、胶囊边框、线框图标、小节标题 |
| `ink.muted` | **`#777777`** | `119, 119, 119` | 暖石中灰 | 辅助说明、快捷键提示、时间戳、次级标签 |
| `border.taupe` | **`#BEB8AD`** | `190, 184, 173` | 亚麻灰褐 | 细线分隔符、默认输入框描边、未激活状态点 |
| `surface.sandstone` | **`#E6E1D7`** | `230, 225, 215` | 砂岩宣纸 | 进度条空槽、徽章/键帽底色、次级按钮底、输入框聚焦微底 |
| `surface.washi` | **`#F6F4EE`** | `246, 244, 238` | 暖白和纸 | 主窗口画布、悬浮便签主底色、反色胶囊文字色 |

### 2.2 扩展微阶与低饱和语义色（不破坏和纸调性）

| Token 名称 | Hex | 用途 |
|---|---|---|
| `surface.paperPure` | **`#FBF9F5`** | 浮起卡片表面 / 输入框底（比 `#F6F4EE` 亮一微阶，区分输入区与画布） |
| `border.hairline` | **`#DDD7CB`** | 极轻内部网格线、列表行分隔线 |
| `semantic.success` | **`#3F6A4F`** | 苔藓墨绿 — 测试连接通过、白名单已启用状态点、批准按钮 |
| `semantic.successBg` | **`#E6EFE8`** | 苔绿浅纸底 — 成功提示条 / 启用态微底 |
| `semantic.warning` | **`#9C6B21`** | 熟赭琥珀 — 待审批提案提醒点、未填 Key 提示 |
| `semantic.warningBg` | **`#F4ECDC`** | 赭黄浅纸底 — 温和提示横幅 |
| `semantic.danger` | **`#A63D32`** | 朱砂陶红 — 退化告警、连接报错、移出/清空二次确认 |
| `semantic.dangerBg` | **`#F5E6E4`** | 陶红浅纸底 — 报错与告警条 |

### 2.3 伴生「炭墨夜间版 · Warm Sumi Dark」（供深色飞书悬浮层可选适配）

为兼顾深色模式飞书（`#181818`）下的护眼需求，提供同源 6 色倒置的暖炭墨 Token（保持暖调与纸墨秩序，绝不用冷蓝黑）：

| Token 名称 | Hex | 用途 |
|---|---|---|
| `dark.surface.sumi` | **`#1C1B18`** | 悬浮条/小插件主底色（暖炭纸黑，比飞书 `#181818` 微提一阶） |
| `dark.surface.elevated` | **`#272520`** | 药丸默认底色 / 进度空槽 |
| `dark.border.rim` | **`#47433B`** | 悬浮外框 & 胶囊细描边 |
| `dark.ink.primary` | **`#F4F0E6`** | 暖白和纸主文字 / 反色悬停填充底 |
| `dark.ink.secondary` | **`#C4BEB3`** | 次级文字与图标 |
| `dark.ink.muted` | **`#8A847A`** | 辅助提示与分隔符 |
| `dark.invert.text` | **`#111111`** | 悬停反色（`#F4F0E6` 底）时的墨黑文字 |

> **两种浮层策略供选择**：
> - **策略 A（Paper Slip 和纸便签风）**：无论飞书深浅，悬浮条均用 **`#F6F4EE` 和纸底 + `#111111` 粗墨框**，像一张贴在屏幕上的日系纸签，品牌辨识度最高、与深色飞书气泡彻底区分。
> - **策略 B（双态自适应）**：独立大窗（设置窗 / 策略进化中心）始终用**暖白和纸 `#F6F4EE`**；浮在飞书上的悬浮条 & 小插件自动检测飞书背景亮度——浅色飞书用和纸版，深色飞书切**暖炭墨版 `#1C1B18`**（悬停反色为 `#F4F0E6` 纸白 + `#111111` 墨字），夜间最护眼。

---

## 3. 字体与排版韵律（Typography）

基于 Windows 10/11 原生零下载字体栈，还原参考图「大字距英文眉标 + 干净圆润中日文正体 + 等宽数字」的印刷质感：

| 层级 | 字体栈 | 字号 (DIP) | 字重 | 行高 / 字距 | 用途 |
|---|---|---|---|---|---|
| `type.display` | `Microsoft YaHei UI` | `20px` | Bold (700) | `1.3` / `+0.04em` | 窗口大标题（如 `LarkPredict`） |
| `type.microLabel` | `Segoe UI` | `10.5px` | SemiBold (600) | `1.2` / **`+0.14em` 全大写** | 标志性印刷眉标：`MODEL`、`EVOLUTION`、`HIT RATE`、`WHITELIST` |
| `type.section` | `Microsoft YaHei UI` | `13.5px` | Bold (700) | `1.4` | 模块小标题 |
| `type.body` | `Microsoft YaHei UI` | `12.5px` | Regular (400) | `1.55` | 药丸建议正文、配置说明、诊断结论 |
| `type.caption` | `Microsoft YaHei UI` | `11px` | Regular (400) | `1.45` | 辅助解释、历史时间戳 |
| `type.monoMetric` | `Consolas` / `Cascadia Mono` | `22px` / `11px` | Bold / SemiBold | 等宽数字 | `86%`、`420 ms`、`v3`、`Alt+1` 键帽 |

---

## 4. 间距、圆角与边框规范（Spacing, Radius & Stroke）

- **基础栅格**：`4px` 基准（`4 / 8 / 12 / 16 / 20 / 24`）。
- **圆角阶梯**：
  - 全胶囊（药丸、状态标签、进度条、小插件外框）：`999px`（WPF 取 `Height / 2`，如 `14`–`18`）
  - 卡片 / 输入框 / 按钮：`8px`（偏克制包豪斯几何感，不做过软的 `20px` 大果冻窗）
  - 键帽徽章（`Alt+1`）：`4px`
- **边框与阴影**：
  - 窗口内分区：**首选 `1px solid #DDD7CB` 直线分割**，不用厚边框 + 重阴影叠罗汉；
  - 交互胶囊边框：**`1px solid #333333`**（关键主胶囊/进度条可用 **`1.25px solid #111111`** 强化印刷感）；
  - 阴影：窗口内部卡片 **`0` 阴影**；仅贴在飞书上的悬浮窗口（`OverlayWindow`、`ChatBadgeWindow`）保留极轻纸张抬起阴影（`BlurRadius=10, ShadowDepth=2, Opacity=0.18`）。
- **WPF 像素锐利红线**：所有容器统一开启 `SnapsToDevicePixels="True"` 与 `UseLayoutRounding="True"`，保证在 Windows 125% / 150% DPI 缩放下 `1px` 细线绝不发虚。

---

## 5. 核心标志组件规范（Signature Components）

### 5.1 包豪斯胶囊药丸（映射参考图 `KEYWORDS`）
- **默认态**：底色 `#F6F4EE`（纸白），边框 `1px solid #333333`，正文 `#111111`；左侧键帽 `Alt+1` 用 `#E6E1D7` 砂岩底 + `#333333` 等宽字；意图标签（如 `确认`）用 `#777777` 小号字 + 竖细线分隔。
- **悬停态（Ink Inversion）**：底色瞬间切换为 **`#111111`**，正文翻转为 **`#F6F4EE`**，意图标签为 `#BEB8AD`，键帽为 `#333333` 底 + `#F6F4EE` 字。
- **按下态**：微缩 `0.98` 或底色加深至 `#000000`，触感利落。

### 5.2 胶囊刻度条（映射参考图 `WEIGHT GAUGE`）
- **结构**：高度 `10px`，全胶囊圆角 `5px`，外框 `1.25px solid #111111`，空槽 `#E6E1D7`，填充实色 `#111111`（退化告警时填充改为陶红 `#A63D32`）。
- **数值搭配**：左上方放宽字距英文眉标（如 `HIT RATE`），下方放等宽百分比（如 `78%`），完全复刻参考图左上角 `WEIGHT` + `42%` 的高级排版。

### 5.3 按钮层级（Button Hierarchy）
- **主操作（Primary Ink）**：`#111111` 实底 + `#F6F4EE` 文字，圆角 `8px`（如 `保存并生效`、`批准并热更新`、`立即运行体检`）。悬停 `#333333`。
- **次操作（Paper Outlined）**：`#FBF9F5` 底 + `1px solid #333333` 边框 + `#111111` 文字（如 `测试连接`、`一键回滚`）。悬停底色变 `#E6E1D7`。
- **轻操作（Ghost）**：透明底 + `#777777` 文字；悬停 `#E6E1D7` 底 + `#111111` 文字（如 `关闭`、`忽略`）。
- **图标小圆钮（Refresh / Close / Settings）**：`26×26` 圆形，默认 `1px solid #BEB8AD`（或无框），悬停反转 `#111111` 底 + `#F6F4EE` 图标。

### 5.4 三态极简线描状态标识（灵感源自 `CAT STATE`）
- **休眠 / 未加白名单**：空心细圆圈 `○`（`#BEB8AD`）
- **思考 / 生成中**：3 颗顺序填墨的小黑点 `● ○ ○`（类似加载刻度，克制不花哨）
- **已就绪 / 已启用**：实心墨点或苔绿印章点 `●`（`#3F6A4F`）

---

## 6. Windows 四大界面落地蓝图

| 界面 | 布局与视觉改造要点 |
|---|---|
| **1. 底部悬浮预测条 (`OverlayWindow`)** | 去掉当前深蓝灰毛玻璃和荧光蓝悬停；改为**纸墨双胶囊组**（左侧主药丸条 + 右侧圆形 `↻ / ✕` 伴随钮）。3 条建议以清晰细框分隔，悬停干脆反色为纯黑底白字；加载态复刻 `WEIGHT` 风格极简墨条/三点动效。 |
| **2. 飞书内嵌小插件 (`ChatBadgeWindow`)** | 锚定在飞书 `消息 \| 云文档 \| 文件` 右侧空白处：超紧凑印刷胶囊，左侧 `○ ＋ 加白名单` / `● 白名单已开`（点一下即刻墨色翻转），一条 `1px` 细竖线隔开 `⚡` / `🧬` / `⚙` 极简单色线性图标（去掉花哨彩色 Emoji，改用锐利矢量/几何符号，高级感瞬间翻倍！）。 |
| **3. 首次引导与设置窗 (`SetupWindow`)** | 整窗改为 **`#F6F4EE` 暖白和纸画布** + 顶部极简印刷眉标（`LARKPREDICT · CONFIGURATION`）+ 左侧/顶部杂志细线分区（去掉笨重深蓝顶栏）。输入框用 `#FBF9F5` 底 + `1px #BEB8AD` 框（聚焦变 `1.25px #111111` 墨框），「测试连接」亮苔绿印章提示。 |
| **4. 策略自进化中心 (`EvolutionCenterWindow`)** | 成为整套设计系统的**高光门面**：顶部 4 栏用参考图同款**细竖线等分排版**，每栏配 **`WEIGHT GAUGE` 同款胶囊进度条**（`HIT RATE` / `ZERO-EDIT` / `ESSAY SHIELD` / `AUTO-EVOLVE`）；待审批提案做成一张带 `1.25px #111111` 边框的「印刷审阅卡」，批准钮为纯黑实底，一眼干净高级。 |

---

## 7. Do / Don't 视觉红线

- **DO**：用留白和 `1px` 暖灰细线组织信息；用 `#111111` 墨色反白做交互焦点；全部数字指标用等宽字体；替换杂乱彩色 Emoji 为统一线条粗细的单色几何/矢量图标。
- **DON'T**：禁止在 Windows 端硬仿苹果 Liquid Glass 模糊折射（WPF 性能差且违和）；禁止出现默认 WinForms 蓝框、`#3291FF` 荧光蓝或彩虹色块；禁止多层卡片嵌套重阴影。

---

## 8. WPF 复用令牌速查（`WashiTheme.cs` 直接落地）

```json
{
  "themeName": "WashiBauhaus",
  "light": {
    "bgCanvas": "#F6F4EE",
    "bgPaper": "#FBF9F5",
    "bgTrack": "#E6E1D7",
    "borderHairline": "#DDD7CB",
    "borderTaupe": "#BEB8AD",
    "borderInk": "#333333",
    "borderInkStrong": "#111111",
    "inkPrimary": "#111111",
    "inkSecondary": "#333333",
    "inkMuted": "#777777",
    "accentSuccess": "#3F6A4F",
    "accentSuccessBg": "#E6EFE8",
    "accentWarning": "#9C6B21",
    "accentWarningBg": "#F4ECDC",
    "accentDanger": "#A63D32",
    "accentDangerBg": "#F5E6E4"
  },
  "darkOverlay": {
    "bgSurface": "#1C1B18",
    "bgPill": "#272520",
    "borderRim": "#47433B",
    "inkPrimary": "#F4F0E6",
    "inkSecondary": "#C4BEB3",
    "inkMuted": "#8A847A",
    "invertBg": "#F4F0E6",
    "invertText": "#111111"
  },
  "radius": { "pill": 999, "card": 8, "badge": 4, "gauge": 5 },
  "stroke": { "hairline": 1.0, "ink": 1.25 }
}
```
