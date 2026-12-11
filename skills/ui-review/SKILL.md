---
name: ui-review
description: 读取 UIBoard 导出的 UI Review 目录（形如 ~/UIReview/YYYY-MM-DD/HH-mm-ss，含 review.md 且 format 为 uiboard-review/1 或 /2），把每个 #N 问题关联到当前仓库的模块文件（Android：Activity / Fragment / layout / view id；iOS：SwiftUI View / UIKit 控制器 / xib / 本地化 key），先产出关联表与修复 plan，确认后再改代码。可在路径后附定位提示（文件 / 类名 / 目录 / 一句话，可用 `#N:` 限定到单个问题）。触发：/ui-review <path> [提示]、$ui-review <path> [提示]，或用户贴出 UIReview 目录路径要求修 UI。
---

# UI Review → 模块文件关联与修复

## 输入

- 一个或多个 review 目录路径（可带引号）。review 目录是只读输入，禁止在里面写任何文件。
- 可选的定位提示：参数里凡是「存在且含 `review.md` 的目录」都是 review 路径，其余内容一律是提示。提示可以是文件路径、类名、目录 / 模块、页面描述；以 `#N:` 开头的只作用于第 N 个问题，否则作用于全部。
- 先读 `review.md` frontmatter：`format` 是 `uiboard-review/1`（单张截图）或 `uiboard-review/2`（一个画板里横排多帧），其他版本停下报告。
- 字段含义见 `references/review-format.md`。

## 读取顺序（控制视觉 token）

1. `review.md` 全文。
2. `annotated.png` 看一次，建立各 #N 的整体位置感（v2 是整板拼图，帧 A、B… 从左到右）。
3. 每个 #N 看 `crops/N.png`（原分辨率），细节判断以 crop 为准。
4. `ref-*.png` 只作为正确结果参考。
5. `runtime.png` 只在 crop 不够时看。
6. `hierarchy.xml` 只在需要邻近节点时用 `rg` 按 bounds 或 id 查，不整篇读入。

## 坐标

- `rect: x,y,w,h` 是 runtime.png 像素，原点左上；`w=h=0` 是点。
- 有 `dp` 行（`source: adb`）时直接拿它和 layout / Figma 的 dp 值比较。
- 有 `pt` 行（`source: ios`）时直接拿它和 SwiftUI `.frame` / `.padding` / `.font(size:)`、UIKit AutoLayout 常量或 Figma 的 pt 值比较。
- `dp`、`pt` 都没有：截图不是设备来源，或是 iOS 但机型不在倍率表里，不要假设 density / scale。
- `crop: 路径 @ ox,oy` 中 `ox,oy` 是 crop 左上角在 runtime 中的坐标。
- Pin 的引线只是连接线，不代表移动方向。
- v2：每个问题有 `frame` 行，`rect` / `crop` / `views` 都是该帧的帧内坐标；在拼图里的位置 = frontmatter 里该帧的 `offset` + 帧内坐标。`dp`、`activity`、视图树（`hierarchy-X.xml`）都按问题所属的帧取，不要混用其他帧的。多帧通常是同一页面的不同状态，对比帧之间的差异本身就是线索。
- `views` 的 bounds 是**可见区域**：越出父容器（translation、负 margin）的部分会被裁掉。拿它和 layout 尺寸比较时，以 layout 声明为准，被裁的差值本身就是线索。

## 关联模块文件（每个 #N，按证据强度依次尝试，命中即停）

按问题所属帧的 `source` 选分支：`source: adb` 走下面的 Android 顺序，`source: ios` 走「iOS」小节，没有 `source` 按页面语义和可见文案找（置信度最高到「高」）。

有提示时，先从提示指向的文件 / 类 / 目录开始找，但结论必须用下面的运行时证据核对：

- 提示与 `views` / `activity` 一致：来源记「一致」，置信度按证据取。
- 提示与运行时证据冲突（例如命中的 id 不在提示的文件里）：**以运行时证据为准**，来源记「冲突」，在根因假设里写明提示指向哪里、证据指向哪里，不要悄悄只采纳一方。
- 没有 `views` 时（Compose、全屏画布、目标无 id、通用容器 activity），提示成为首选入口：能被 activity 或 crop 文案佐证记「高」，否则记「推测」。
- 提示只决定从哪开始找，不限制修改范围；根因在共享组件时按「修复原则」处理。

### Android（`source: adb`）

1. `views`：取 resource-id 的 name → `rg -n '@\+id/<name>\b' --glob '**/res/layout*/**'` → layout 文件:行 → 找引用该 layout 的类（`R.layout.<layout>` 或 `<LayoutCamel>Binding`）→ 在类中找该 view 的使用（`binding.<nameCamel>` / `R.id.<name>`）。同一个 id 出现在多个 layout 时，选同时包含该 #N 其他命中 id（父容器）的那个 layout；仍有多个时再用 activity 所承载的页面链路（Activity → Fragment / ViewPager）排除。
2. `activity`（v2 取问题所属帧的 activity）：定位 Activity 类文件，结合 crop 可见内容锁定其 Fragment / Adapter / 子布局。
3. crop 中的可见文案：`rg` 字符串资源的 value → `@string/<name>` / `R.string.<name>` 的使用处。
4. 以上都没有：按视觉结构与页面语义搜索，置信度标「推测」。

resource-id 或 activity 属于第三方包（广告 SDK 等）时标注「非本仓代码」，不改。

### iOS（`source: ios`）

iOS 截图没有视图树和页面信息，证据只有画面本身，所以可见文案是主线索：

1. crop 中的可见文案 → `rg -F` 搜 `*.lproj/Localizable.strings` / `*.xcstrings` 的 value 拿到 key → 再搜 key 的使用处（`"key".localizedString`、`NSLocalizedString("key"`、`String(localized: "key"`、`Text("key")`）；同时直接搜字面量 `Text("文案")` / `Label("文案"` / `.text = "文案"`（很多页面不走本地化）。文案来自配置或服务端（tab 名、卡片标题）时，命中的是配置默认值，顺着它的使用处找渲染它的 View。
2. 先锁定页面：crop 里没有可搜文案的问题（数字、服务端下发的标题、纯图标），用同一截图里**其他**可搜的文案（tab 名、导航标题、底部导航文字，或别的 #N 已定位的 View）先找到页面 View，再在它的子视图里按视觉结构找：截图里元素的排列顺序（谁在左谁在右、有无某个图标）用来判断走的是哪个 `if` 分支、哪个子组件。来源记「页面语义」，能用排列核对分支时记「高」。
3. 图片资源、SF Symbol：截图看不出资源名，只在已锁定的 View 里读 `Image("…")` / `Image(systemName:)`，再到 `Assets.xcassets` 核对。不要凭画面猜资源名全局搜。
4. 以上都没有：按模块目录（如 `View/<模块>/`、`Widget/`）、`.xib` / `.storyboard` 与页面语义搜索，置信度标「推测」。

`device` 里的机型代号（如 `iPhone12,1`）只说明屏幕尺寸，不对应代码。同一文案命中多处时，用 crop 里相邻的其他文案、图标排除。定位到的是多处复用的共享组件（如 `CommonView.xxx`）时，在根因假设里写明有几处在用。

## 产出

先输出关联表：

| # | 问题摘要 | 来源（views / activity / 文案 / 页面语义 / 提示 / 一致 / 冲突 / 推测） | 证据 | 文件:行 | 置信度（确定/高/推测） | 根因假设 |
|---|---|---|---|---|---|---|

一次传入多个 review 目录时，`#` 列写成 `<目录名>#N`（例如 `10-33-49#1`），避免不同目录的编号混淆。

然后：

- 当前仓库的 AGENTS.md / CLAUDE.md 要求先出 plan：按该仓库的文档路由写 plan，标题下一行固定为 `**UI Review**: file://<review 目录绝对路径>`，写完停下等确认。
- 否则：按 #N 顺序直接修改。

## 修复原则

- 用户只指出哪里不对，描述里不包含解法；精确值来自 ref、Figma 与现有代码。
- frontmatter 有 `figma` 且 Figma MCP 可用时，按 node 读取精确尺寸；大帧先 get_metadata + get_screenshot，不要直接对整帧取 design context。
- 修布局 / 组件的根因，不加任意 offset；共享组件确实是根因时才改共享组件。
- 图片尺寸类问题：先比较位图原始尺寸（px ÷ 所在密度桶倍率）与 layout 的 dp。两者相等时只改 View 尺寸会留白或拉伸，需要更大的资源或调整 scaleType。
- 只改与各 #N 相关的代码。

## 验证与收尾

- 按当前仓库规则执行编译验证（Android 项目的 assemble 命令；iOS 项目跑仓库 AGENTS.md / CLAUDE.md 指定的 `xcodebuild` 命令，没写就问用户）。
- 按 #N 汇总：文件:行、改了什么、为什么；列出需要用户真机复验的点。
- 复验方式：用户重新截图并导出新的 review；不回写旧目录。
