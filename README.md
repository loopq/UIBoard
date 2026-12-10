# UIBoard — Agent Guide

UIBoard 是一个 macOS 小工具：把 App 运行截图上的 UI 问题标成 #1 #2 #3，导出目录交给 Claude / Codex 的 `ui-review` skill 去定位代码并修复。

- 实施计划、review、视觉稿都在 `docs/` 下，只存本地、不进 git；开发规则见 [AGENTS.md](AGENTS.md)。
- 所有回复与文档使用简体中文；代码标识保持英文。

## 下载安装

仅支持 Apple Silicon、macOS 14+。先退出正在运行的 UIBoard，再在终端执行：

```bash
curl -fL https://github.com/loopq/UIBoard/releases/latest/download/UIBoard.zip -o /tmp/UIBoard.zip && rm -rf /Applications/UIBoard.app && ditto -x -k /tmp/UIBoard.zip /Applications && open /Applications/UIBoard.app
```

更新：0.1.0 起，App 每天自动检查一次 GitHub 上的新版本，也可以手动点「UIBoard → Check for Updates…」，一键安装并重新打开。0.1.0 之前的版本（包括 1.0.0）没有这个功能，需要用上面的命令手动重装一次。

App 没有经过 Apple 公证。用终端 `curl` 下载不会被 Gatekeeper 拦截。如果是从 [Releases](https://github.com/loopq/UIBoard/releases) 页面用浏览器下载的，第一次打开会提示「Apple 无法验证」，下面两种方式任选一种：

- 打开「系统设置 → 隐私与安全性」，在页面底部点「仍要打开」；
- 或者执行 `xattr -dr com.apple.quarantine /Applications/UIBoard.app`。

配套的 `ui-review` skill（Claude 用 `/ui-review`，Codex 用 `$ui-review`）这样安装：

```bash
git clone https://github.com/loopq/UIBoard.git && UIBoard/scripts/install-skill.sh
```

安装的 skill 是指向仓库目录的 symlink，之后在仓库里 `git pull` 即可更新。

## 从任何 App 拉起 UIBoard

装好并打开过一次 UIBoard 后，系统里会多出下面几个入口，不用再装别的东西：

- **任何 App 里的图片**（Multica、ChatGPT、浏览器、微信等）：右键 → 拷贝图像，然后按 **⇧⌘Y**。UIBoard 没开也会被拉起，图片进入一个新标签。
- **Finder 里的图片文件**：右键 → 服务 → Annotate in UIBoard，或者右键 → 打开方式 → UIBoard。多选的图片进同一个标签，按文件名排序。
- **终端里输出的图片路径**：选中路径 → 右键 → 服务 → Annotate Image Path in UIBoard。

标完按 **⇧⌘C**（toolbar 的 Copy）：截图、编号标注和每条描述会合成一张图放进剪贴板，回到聊天框 ⌘V 就行。要交给 `ui-review` 定位代码时，仍然用 Export（⌘E）导出目录。

快捷键在「系统设置 → 键盘 → 键盘快捷键 → 服务」里改，UIBoard 设置页有跳转按钮。飞书、cmux、iTerm2 自己占用了 ⇧⌘Y（飞书里会打开头像菜单），在这几个 App 里按不会触发：飞书里改用菜单「飞书 → 服务 → Annotate Clipboard Image in UIBoard」，其他的先切到别的 App 再按，或者用右键服务。

## 构建与验证

每个任务完成后必须全部通过：

```bash
swift build
swift test
scripts/bundle.sh        # 产出 build/UIBoard.app
```

调试运行：`swift run UIBoard`，或直接打开 `build/UIBoard.app`。

安装 / 更新到「应用程序」：`scripts/install-app.sh`（先退出正在运行的 UIBoard；脚本会重新打包并覆盖 `/Applications/UIBoard.app`）。

发布 GitHub Release：`scripts/release.sh 1.2.0`（需先 `gh auth login`，且 HEAD 已推送到 origin/main；产物是 `UIBoard.zip`）。改图标：编辑 `assets/AppIcon.svg`，然后运行 `scripts/make-icon.sh`。

## 目录归属（并行 lane）

| 目录 | 归属 |
|---|---|
| `Sources/UIBoardCore/**`、`Tests/**` | Lane Core |
| `Sources/UIBoard/**` | Lane UI |
| `skills/**`、`scripts/install-skill.sh` | Lane Skill |
| `Package.swift`、`Sources/UIBoardCore/Model.swift` | 契约：只在主 checkout 修改，改动前先更新 plan 第 5 节 |
| `Sources/UIBoardCore/API.swift` | 签名是契约，冻结；函数体由 Lane Core 填 |

各 lane 只改自己的目录，只勾 plan 里自己小节的 checkbox。

## 规则

- 不新增第三方依赖。
- `UIBoardCore` 禁止 `import SwiftUI` / `import AppKit`，只用 Foundation / CoreGraphics / CoreText / ImageIO / UniformTypeIdentifiers。
- 不修改 `API.swift` 里的公开签名；Lane Core 只填函数体，可以新增 internal 文件。
- UI 系统控件优先：toolbar、Menu、sheet、alert、Settings Form 都用 SwiftUI 自带控件，图标用 SF Symbols；自定义色用 `NSColor(name:dynamicProvider:)`，禁止 asset catalog（`swift build` 不跑 actool）。
- 测试测行为，禁止读源码文本做断言。
- 未经用户要求不 `git commit`，禁止 `git push`。
