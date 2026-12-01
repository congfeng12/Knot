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

- **信息架构**：侧栏 240pt + 单主区；主区在 **History**（全宽提交图）与 **Changes**（变更 350pt + Diff + 底部提交条）两种模式间切换，与 Nimble 0.0.49 一致。
- **工具栏**：侧边栏开关 · 仓库名/当前分支 · 两段式模式切换（Changes 角标 / History）· Branch / Merge / Fetch / Pull / Push。
- **侧边栏**：仅本地分支树，按 `/` 分组为可折叠文件夹；**单击选中、双击切换分支**，远程独有分支不展示。
- **History**：单行提交列表（30pt），彩色泳道连线 + 内联分支/tag 胶囊 + 右侧相对时间（Today/Yesterday/Nov 27 at 15:15）。
- **Changes**：Unstaged 在上 / Staged 在下，16pt 勾选框与状态徽标、虚线分隔；Diff 支持 `Chunk N: Lines a - b` 分块与按块暂存/丢弃、并排模式；底部 100pt 提交条（Commit message + Push changes + Commit）。
- **设置**：Nimble 式 800×600 双栏设置窗口（Appearance 卡片、语法高亮/隐藏提交框/默认 Diff 布局已接线）。
- **代码高亮**：Diff 支持 Swift/Java/Kotlin/JS/TS/Python/Ruby/Go/Rust/C 系/Shell 的关键字、数字、字符串、类型与注释着色。
- **菜单**：File / Edit / View / Changes / Repository / Window / Help，条目与 Nimble 对齐（Open recent、Open in Finder/VS Code/terminal、Staging/History、Show whole file、Toggle side by side diff、Stage/Unstage/Commit/Discard all、Fetch/Pull/Push/Branch/Merge/Rebase/Stash 等）。
- **规格基线**：`docs/Nimble界面规格.md`（AX 实测几何 + Assets.car 精确色板 + 设置窗口规格 + P5 像素比对结果）与参考截图 `docs/nimble-ui-spec/`。
- **像素比对**：`python3 scripts/ui-compare.py <nimble.png> <knot.png> <out-prefix>` 输出 side-by-side、差异热力图与区域 MAE。

### 设计要点

- **Git 只走子进程**：所有写操作调用系统 `git`，保证与终端行为一致（hooks、LFS filter、submodule、签名提交都自动生效）。
- **UI 分层**：SwiftUI 搭壳；高密度列表/Diff/提交图使用 AppKit 思路实现（NSTableView 级性能目标）。
- **单写者**：每个仓库一个 `RepoSession` actor 串行化命令，避免 `index.lock` 竞争。
- **本地优先**：无账号、无云端；凭据交给系统 credential helper / ssh-agent，Knot 自己只把 API token 存 Keychain。

## 参与贡献

项目处于早期阶段，欢迎通过 Issue 讨论需求与技术方案。贡献指南与开发环境说明将在 M0 之后补充。

## 许可证

[Apache-2.0](LICENSE)
