# Knot

**A fast, native, open-source Git client for macOS.**<br>
一个用 Swift + SwiftUI/AppKit 打造的开源 macOS Git 客户端。

> 状态：**M1 骨架开发中** — 已实现 Git 引擎、仓库会话与三栏界面；功能与稳定性仍在快速迭代。

## 为什么做 Knot

现有 macOS Git 客户端要么依赖 Electron（内存占用高、启动慢），要么闭源；开源的原生方案（GitUp、GitX 等）交互与功能多年未更新。

Knot 想补上这个空档：

- **100% 原生**：Swift 6 + SwiftUI/AppKit，不内嵌浏览器引擎；
- **键盘优先**：⌘K 命令面板覆盖全部 Git 动作，支持 hunk / 行级暂存；
- **本地优先**：无账号、无云端代理，仓库永远在本机，凭据只进 Keychain；
- **开源可审计**：Apache-2.0，可自行构建、可企业内部分发；
- **中文友好**：从第一天就做中文界面与文档。

## 技术路线（拟）

| 层 | 选型 |
|---|---|
| 语言 / UI | Swift 6，SwiftUI 搭壳 + AppKit 承载高密度视图（NSTableView / NSOutlineView / NSTextView） |
| Git 引擎 | 系统 `git` CLI 子进程（唯一写入引擎），预留 libgit2 只读加速层 |
| 文件监听 | FSEvents + DispatchSource |
| 凭据 | Keychain + 系统 credential helper / ssh-agent |
| 更新 / 分发 | Sparkle 2（EdDSA）+ Developer ID 公证直发（不上 Mac App Store） |
| 许可证 | Apache-2.0 |

完整的对标拆解、引擎选型、性能实测、风险矩阵与 PoC 计划见 **[docs/技术可行性分析.md](docs/技术可行性分析.md)**。

## 进度

- [x] 技术可行性分析 — [docs/技术可行性分析.md](docs/技术可行性分析.md)
- [x] M0 技术验证：git 子进程执行、输出解析、hunk patch 构造、FSEvents 监听
- [x] **M1 骨架**：打开仓库、变更列表、Diff、hunk 暂存、提交、分支/同步、提交图、克隆/初始化、⌘K 命令面板、可运行 App
- [ ] **M2 MVP（进行中）**：冲突处理、行级暂存、撤销栈、性能基准与打磨
- [ ] M3 Beta：撤销栈、AI 提交信息、GitHub/Bitbucket/Linear 集成
- [ ] M4 1.0：Worktree、菜单栏与 Quick Commit、签名与公证分发

## 开发

### 环境要求

- macOS 14 Sonoma 及以上
- Xcode 15+ 或 Xcode Command Line Tools（本仓库只依赖系统 Swift 工具链与 SwiftUI/AppKit）
- 系统 `git`（Knot 通过子进程调用它，因此天然继承你的 credential helper / ssh-agent / hooks 配置）

### 构建与运行

```bash
make build     # swift build --build-system native
make test      # 运行自研 self-check（无需 XCTest）
make app       # 组装 build/Knot.app
make run       # 构建并打开 App
```

> 说明：SwiftPM 默认的 Swift Build 后端在部分只有 CLT 的机器上会报 "Unknown error parsing property list"，
> 因此仓库统一使用 `--build-system native`（`Makefile` / CI / 脚本内已固化）。

### 项目结构

```
Sources/
├── GitKit/          # 进程执行、porcelain/diff/log 解析、读写命令封装
├── RepoKit/         # RepoSession（actor）、快照、FSEvents 监听、提交图布局
├── PlatformKit/     # Keychain、密钥脱敏、AI 提交信息 prompt
├── DesignSystem/    # 颜色 / 字号 / 度量
├── Knot/            # SwiftUI + AppKit 客户端（三栏界面、命令面板、Diff、历史）
└── KnotSelfTests/   # 无 XCTest 依赖的 self-check 可执行测试
docs/技术可行性分析.md  # 对标拆解、引擎选型、性能实测、风险矩阵、PoC 计划
```

### 验证

```bash
make test   # 469 项自检：解析器 / 读写命令 / 会话 / 提交图（含连线泳道） / 脱敏 / prompt
```

另含一次真实冒烟：`KNOT_OPEN_REPO=/path/to/repo ./build/Knot.app/Contents/MacOS/Knot`
会在启动时直接打开仓库（`KNOT_DEBUG=1` 时输出跟踪日志）。

### 界面（对标 Nimble）

- **工具栏**：侧边栏开关 · 新建分支/分支菜单 · 仓库名 + 当前分支 · Diff 模式（完整文件 / 并排）· 抓取 / 拉取 / 推送（胶囊按钮组）。
- **侧边栏**：Worktrees / Branches / Tags / Stashes / Remotes；分支按 `/` 分组为文件夹树，只展示本地分支（隐藏未检出的远程分支）；**单击选中、双击切换分支**。
- **变更列表**：勾选框暂存/取消暂存、彩色状态徽标、虚线分隔、整行选中高亮，支持全部暂存。
- **Diff**：`Chunk N: Lines a – b` 分块、按块暂存/取消暂存/丢弃、绿色/红色整行高亮，可切换并排模式或显示完整文件。
- **历史**：多泳道提交图（真实连线、merge 空心节点）、作者头像、分支/tag 徽标、重置/复制 SHA 右键菜单。
- **菜单**：文件 / 编辑 / 显示 / 仓库 / 变更 / 窗口 / 帮助，快捷键对齐 Nimble 常用操作（⌘O 打开、⇧⌘O 克隆、⌘K 命令面板、⌘1/⌘2 切换变更与历史、⇧⌘F/L/P 抓取/拉取/推送、⌘↩ 提交）。

### 设计要点

- **Git 只走子进程**：所有写操作调用系统 `git`，保证与终端行为一致（hooks、LFS filter、submodule、签名提交都自动生效）。
- **UI 分层**：SwiftUI 搭壳；高密度列表/Diff/提交图使用 AppKit 思路实现（NSTableView 级性能目标）。
- **单写者**：每个仓库一个 `RepoSession` actor 串行化命令，避免 `index.lock` 竞争。
- **本地优先**：无账号、无云端；凭据交给系统 credential helper / ssh-agent，Knot 自己只把 API token 存 Keychain。

## 参与贡献

项目处于早期阶段，欢迎通过 Issue 讨论需求与技术方案。贡献指南与开发环境说明将在 M0 之后补充。

## 许可证

[Apache-2.0](LICENSE)
