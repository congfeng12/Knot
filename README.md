# Knot

<img src="knot-icon.png" width="96" alt="Knot app icon">

**A fast, native, open-source Git client for macOS.**<br>
一个用 Swift + SwiftUI/AppKit 打造的开源 macOS Git 客户端，界面与交互对标 [Nimble](https://nimble.gitclear.com)。

> 状态：**0.2.0 预览版** — 日常查看仓库、分支、历史、提交、同步已可用；冲突处理、撤销栈与性能基准仍在开发。

## 为什么做 Knot

现有 macOS Git 客户端要么依赖 Electron（内存占用高、启动慢），要么闭源；开源的原生方案（GitUp、GitX 等）交互与功能多年未更新。Knot 想补上这个空档：

- **100% 原生**：Swift 6 + SwiftUI/AppKit，不内嵌浏览器引擎；
- **键盘优先**：⌘K 命令面板覆盖全部 Git 动作；
- **多仓库标签页**：左侧项目标签页保留多个仓库会话，随时回到首页或切换到另一个项目；
- **本地优先**：无账号、无云端代理，仓库永远在本机，凭据交给系统 credential helper / ssh-agent；
- **开源可审计**：Apache-2.0，可自行构建、可企业内部分发；
- **中文友好**：内置简体中文与英文界面，可随时切换。

## 功能

### 分支

- 本地与远端分支树，按 `/` 折叠分组；分支搜索同时匹配本地未检出分支、远端分支与标签。
- 当前分支使用加粗绿色分支图标，其余分支保持灰色；新打开仓库时自动展开到当前分支。
- 分支右侧显示与上游的 **ahead / behind 角标**，定时刷新与手动 Fetch 后更新。
- 右键新建、切换、合并、删除分支；删除远端分支前必须手动输入分支名确认。
- **分支详情**：以当前分支追踪的远端分支为基准，展示「从哪个远端分支、哪个提交节点切出」，并列出被合并过 / 合并到过哪些分支；结论由远端合并历史推断时标注「推断」。

### 历史

- 单行提交列表 + 彩色泳道提交图，内联分支 / 标签胶囊与相对时间。
- 「只看当前分支」交给 `git log HEAD` 过滤，切换即重读第一页。
- 分页加载：默认每页 300 条，顶部与「继续加载」都显示 `已加载 / 总数`；每页条数可在设置中调整。
- 每条提交显示作者胶囊，可按提交作者筛选历史；筛选状态随仓库标签页保留。
- 提交详情抽屉可上下拖动改变高度，展示改动文件与差异。

### 变更与提交

- 未暂存 / 已暂存两段列表，逐文件勾选后可「暂存 / 取消暂存」；未勾选时按钮禁用。
- 支持按 hunk 暂存、丢弃（丢弃前确认）、并排 diff、整文件上下文。
- Diff 语法高亮覆盖 Swift / Java / Kotlin / JS / TS / Python / Ruby / Go / Rust / C 系 / Shell。
- 底部提交条：提交信息、Push changes、Commit；⌘↩ 直接提交。

### 同步

- Fetch / Pull / Push 工具栏按钮，操作过程显示圆环进度弹窗。
- 复制分支名、拉取、推送等提示浮窗 2 秒后自动关闭，也可手动关闭。
- 分支详情在窗口内以浮层呈现：先显示读取进度，读取完成后动画展开；当前分支会同时展示其追踪的远端分支，以及远端分支的切出分支和节点。
- 打开仓库时可选后台 Fetch；失败只在横幅提示，不弹模态框。

### 标签与其它

- 标签默认只取最新 10 个，底部「继续加载」；搜索时按需加载全部标签。
- 多语言界面（简体中文 / English），设置内即时切换，主窗口、设置与菜单一起刷新。
- 启动行为可选「恢复上次项目」或「进入首页」；项目页和标签栏都提供回首页入口。
- 设置 > 关于支持自动检查 GitHub Releases，也可手动检查并打开下载页面。
- 设置窗口与主窗口同一套视觉：整高侧栏、灰色选中态、胶囊按钮与输入框；可按毫秒调整界面悬浮提示延迟（默认 2000 ms）。
- 应用图标为白色圆角底 + 深灰绳结。

## 技术路线

| 层 | 选型 |
|---|---|
| 语言 / UI | Swift 6，SwiftUI 搭壳 + AppKit 承载高密度视图 |
| Git 引擎 | 系统 `git` CLI 子进程（唯一读写引擎），天然继承 hooks / LFS / 签名配置 |
| 文件监听 | FSEvents + DispatchSource |
| 凭据 | 系统 credential helper / ssh-agent；AI Key 存 Keychain |
| 分发 | 本地 ad-hoc 签名打包，后续接 Developer ID 公证 |
| 许可证 | Apache-2.0 |

## 开发

### 环境要求

- macOS 14 Sonoma 及以上
- Xcode 15+ 或 Xcode Command Line Tools（只依赖系统 Swift 工具链与 SwiftUI/AppKit）
- 系统 `git`

### 构建与运行

```bash
make build     # swift build --build-system native
make test      # 运行自研 self-check（无需 XCTest）
make app       # 组装 build/Knot.app
make run       # 构建并打开 App
```

> SwiftPM 默认构建后端在只有 CLT 的机器上可能报 "Unknown error parsing property list"，
> 因此仓库统一使用 `--build-system native`（`Makefile` / `scripts/build-app.sh` 内已固化）。

### 验证

```bash
make test   # 528 项自检：解析器 / 读写命令 / 会话 / 提交图 / 分支详情 / 脱敏 / prompt
```

真实仓库冒烟：

```bash
KNOT_OPEN_REPO=/path/to/repo ./build/Knot.app/Contents/MacOS/Knot
```

`KNOT_DEBUG=1` 输出跟踪日志；`KNOT_SIMULATE_NO_GIT=1` 可模拟系统缺少 git。

### 项目结构

```
Sources/
├── GitKit/          # git 子进程、porcelain/diff/log 解析、读写命令、分支详情推断
├── RepoKit/         # RepoSession（actor）、快照、文件监听、提交图布局、分页
├── PlatformKit/     # Keychain、脱敏、AI prompt
├── DesignSystem/    # 颜色 / 字号 / 度量 / 胶囊按钮
├── Knot/            # SwiftUI + AppKit 客户端（工具栏、侧栏、History、Changes、设置、弹窗）
└── KnotSelfTests/   # 无 XCTest 依赖的 self-check 可执行测试
docs/                # Nimble 界面规格、资源反解与图标复用说明
scripts/             # 打包与 UI 像素比对脚本
```

### 设计基线

- 规格：`docs/Nimble界面规格.md`（AX 实测几何 + Assets.car 色板 + 像素比对），资源反解见 `docs/Nimble界面规格-资源反解.md`，图标复用见 `docs/Nimble-UI与图标复用方案.md`，参考截图在 `docs/nimble-ui-spec/`。
- 像素比对：`python3 scripts/ui-compare.py <nimble.png> <knot.png> <out-prefix>` 输出 side-by-side、差异热力图与区域 MAE。

### 设计要点

- **Git 只走子进程**：所有写操作调用系统 `git`，与终端行为一致（hooks、LFS filter、submodule、签名提交都自动生效）。
- **写操作串行化**：每个仓库一个 `RepoSession` actor，读操作可并行，写操作经 `AsyncGate` 串行化，避免 `index.lock` 竞争与 actor 重入交错。
- **加载有上限**：历史、标签、分支详情探测都设分页或候选上限，大仓库（4 万+ 提交）也能在数秒内出结果。
- **本地优先**：无账号、无云端；凭据交给系统管理，Knot 不保存 Git 密码。

## Roadmap

- [x] M0 技术验证：git 子进程、输出解析、hunk patch、FSEvents 监听
- [x] M1 骨架：打开仓库、变更、Diff、提交、分支与同步、提交图、克隆/初始化、⌘K
- [x] M2 界面重做：按 Nimble 0.0.49 重做侧栏 / 工具栏 / History / Changes / 设置，多语言
- [ ] M3 稳定性：冲突处理、撤销栈、大仓库性能基准、同步边界情况
- [x] 多仓库标签页、启动行为、历史作者筛选、应用内更新检查
- [ ] M4 1.0：Worktree、菜单栏 Quick Commit、Developer ID 签名与公证分发

## 参与贡献

项目处于预览阶段，欢迎通过 Issue 讨论需求与实现。提交前请确保 `make build` 与 `make test` 均通过。

## 许可证

[Apache-2.0](LICENSE)