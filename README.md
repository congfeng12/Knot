<p align="center">
  <img src="knot-icon.png" width="120" alt="Knot app icon">
</p>

<h1 align="center">Knot</h1>

<p align="center">
  <strong>A fast, native, open-source Git client for macOS.</strong><br>
  一个用 Swift + SwiftUI / AppKit 打造的原生 macOS Git 客户端，界面与交互对标 <a href="https://gitnimble.com/">Nimble</a>。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <img src="https://img.shields.io/badge/license-Apache--2.0-green" alt="Apache-2.0">
  <img src="https://img.shields.io/badge/version-0.4.2--beta-purple" alt="0.4.2-beta">
</p>

<p align="center">
  <a href="https://github.com/congfeng12/Knot/releases"><strong>下载最新版本</strong></a> ·
  <a href="https://github.com/congfeng12/Knot/releases/tag/v0.4.2-beta">0.4.2 Beta 发布页</a> ·
  <a href="https://github.com/congfeng12/Knot/issues">问题反馈</a>
</p>

> 状态：**0.4.2 Beta** — 多选分支支持“更新主分支并依次合并到所选分支”与批量删除，弹窗逐分支展示合并进度；暂存文件/代码块后自动根据变更内容推断提交说明；历史记录以橙色/蓝色文字与行底色标出未推送/未拉取提交，分支搜索按项目隔离并支持多层文件夹记忆。

---

## 界面预览

| 变更列表与 Diff | 提交历史与分支图 |
|---|---|
| ![Changes](docs/screenshots/changes.png) | ![History](docs/screenshots/history.png) |
| **提交详情与文件列表** | **项目详情（贡献者 / 语言占比 / 远端类型）** |
| ![Commit details](docs/screenshots/commit.png) | ![Project details](docs/screenshots/project.png) |

---

## 为什么做 Knot

现有 macOS Git 客户端要么依赖 Electron（内存占用高、启动慢），要么闭源；开源的原生方案（GitUp、GitX 等）交互与功能多年未更新。Knot 希望补上这个空档：

- **100% 原生**：Swift 6 + SwiftUI/AppKit，不内嵌浏览器引擎，启动快、占用低；
- **键盘优先**：命令面板覆盖常用 Git 动作，操作快捷键可在设置中按需自定义；
- **多项目工作流**：左侧项目标签页保留多个仓库会话，重启后恢复上次打开的全部标签与活动项目；
- **本地优先**：无账号、无云端代理，仓库与凭据都留在本机（系统 credential helper / ssh-agent / Keychain）；
- **开源可审计**：Apache-2.0，可自行构建、修改与分发；
- **中文友好**：内置简体中文与 English 界面，可随时切换。

---

## 功能特性

### 变更与提交
- 未暂存 / 已暂存两栏列表，按文件后缀展示文件类型图标，并用「新增 / 修改 / 删除 / 重命名 / 冲突」标签标记状态。
- 勾选文件后可批量「暂存 / 取消暂存」；勾选任意未暂存文件即可「放弃更改」（带确认）。
- Markdown 文件在未暂存、已暂存与提交详情中支持切换 Diff / 渲染预览。
- 支持按 hunk 暂存、丢弃（丢弃前确认）、统一 Diff 与并排 Diff、整文件上下文；大 Diff 支持截断提示与后台预计算展示数据。
- 冲突文件在差异窗口内左右并排展示两侧版本，仅显示存在差异的位置；支持继续 / 中止合并、变基等操作。
- 放弃更改与 Hard Reset 支持撤销栈（含文件备份与 bundle 恢复保护）。
- Diff 语法高亮覆盖 Swift、Java、Kotlin、JS/TS、Python、Ruby、Go、Rust、C 系、Shell 等语言。
- 底部提交条：提交信息、Push changes、Commit；暂存文件/代码块后根据暂存变更自动推断提交说明草稿并填入提交框（不覆盖手动编辑的内容）；操作快捷键可在设置中自定义（默认不设置）。

### 历史与提交详情
- 单行提交列表 + 彩色泳道提交图，内联分支 / 标签胶囊与相对时间；本地尚未推送的提交显示橙色说明文字、浅橙行底色与“未推送”标签，当前分支上游尚未拉取的提交显示蓝色说明文字、浅蓝行底色与“未拉取”标签（只看当前分支时同样可见）。
- 「只看当前分支」按当前分支及上游远端筛选，支持显示未拉取提交；支持分页加载、提交作者筛选与提交说明搜索（默认展示最近 200 条提交），搜索匹配内容高亮显示。
- 提交详情抽屉支持上下 / 左右拖动调整尺寸；展示完整 SHA（可复制）、父提交、作者邮箱、精确提交时间与提交说明。
- 提交详情摘要展示提交实际所属分支（支持一键复制，自动换行完整显示），新增 / 删除 / 修改数量统计支持点击弹窗查看对应文件列表。
- 文件列表按类型显示图标与状态标签，点击可查看只读差异。

### 分支与分支详情
- 本地 / 远端分支树，按 `/` 折叠分组；默认仅展开当前分支所在文件夹，按项目记忆文件夹展开状态，并在分支标题行提供「全部关闭 / 全部打开」按钮；展开文件夹使用蓝色打开图标与过渡动效；支持搜索本地分支、远端分支与标签，搜索无结果时可直接新建分支。
- 当前分支高亮并显示与上游的 ahead / behind 角标；支持新建、切换、合并、删除分支；多选分支后支持“更新主分支并合并到所选分支”（逐分支展示合并进度）与批量删除本地分支；分支文件夹支持多层展开记忆，切换项目后搜索条件与文件夹状态互不串扰。
- 当前分支右键支持「更新主分支并合并到当前分支」分步弹窗：先更新主分支，再确认合并来源与目标分支。
- **分支详情**：解析 reflog 与远端历史，展示「从何分支切出」、切出提交、切出时间与操作人（优先使用创建 reflog 操作人），以及被合并过 / 合并到过的分支列表；切出分支与关联分支名支持一键复制。
- **远端分支统计**：展示自切出点以来的提交与文件变更；新增 / 删除 / 修改文件数量可展开查看对应文件列表。
- **标签详情**：标签右键可查看打标签人、打标签时间、标签说明与推断所属分支，并支持复制分支名。
- 删除本地分支仅需弹窗确认；删除远端分支前需手动输入分支名确认；主分支默认受保护。

### 项目详情
- 点击工具栏左上角项目名称打开项目详情浮层：
  - **贡献者**：基于 `git shortlog` 统计，展示头像、名称与提交数；
  - **语言占比**：基于 HEAD 跟踪文件大小统计，展示彩色占比条、语言列表与百分比；
  - **远端仓库**：展示远端名称、地址与公共 / 私有类型（GitHub REST API 不可用时自动回退受限网页探测，其他主机使用受限网页探测）。

### 多项目、最近项目与同步
- 项目标签页与启动恢复：开启项目列表时，重启会恢复全部项目标签并选中关闭前活动项目；拖动项目时显示清晰的插入位置指示线。
- 首页最近项目默认展示最近 10 个，按最近打开时间排序；支持卡片 / 列表模式与悬浮反馈。
- Fetch / Pull / Push 工具栏按钮，带圆环进度浮窗；支持后台自动刷新与外部文件变更快速感知。
- 拉取支持 Merge / Rebase / Fast-forward only 策略设置；非当前分支拉取先更新远端跟踪引用，安全快进或明确提示分叉，不再出现原始 non-fast-forward 失败。
- 受管外部修改：工作区文件变化快速刷新未暂存列表；`.git` 元数据变化自动升级为全量刷新。
- **应用内更新**：自动或手动检查 GitHub Releases，存在新版本时弹窗提示；确认后按进度条下载更新包、自动解压校验并重启完成更新，失败时支持重试或打开下载页。

### 外观、设置与安全
- 浅色 / 深色 / 跟随系统外观；设置窗口与主窗口统一视觉（整高侧栏、胶囊按钮、卡片式分组）。
- 项目列与分支列默认同宽（240pt），分支列支持拖动调整宽度；项目/分支列、未暂存/差异列采用统一浅蓝灰配色并去除多余分割线。
- 界面语言即时切换；操作快捷键可在设置中自定义（默认不设置，支持录制与清除）；工具栏悬浮提示延迟可配置。所有详情弹窗统一提供加载进度条并仅保留下方文字关闭按钮。
- 支持全局与项目级 Git 身份覆盖、GitHub 账号令牌验证与连接检查、本地诊断日志。
- 无账号体系、无遥测；凭据保存在系统 Keychain / credential helper / ssh-agent。

---

## 下载与安装

### 直接下载（推荐）

前往 [GitHub Releases](https://github.com/congfeng12/Knot/releases) 下载最新 Beta 版本：

- `Knot-0.4.2-beta-macOS.zip`：解压后直接运行 `Knot.app`；
- `Knot-0.4.2-beta.dmg`：打开磁盘映像，将 Knot 直接拖入窗口内的 Applications 文件夹即可安装；
- `SHA256SUMS.txt`：发布包校验和。

> 当前发布包为本地 ad-hoc 签名版本；若首次打开被 Gatekeeper 阻止，请在「系统设置 → 隐私与安全性」中允许，或右键选择「打开」。

### 系统要求

- macOS 14 Sonoma 及以上
- 系统已安装 `git` 命令行工具（可通过 Xcode Command Line Tools 安装）

---

## 从源码构建

```bash
# 构建调试产物
make build

# 运行 740 项自检（无 XCTest 依赖）
make test

# 组装 build/Knot.app
make app

# 构建并打开应用
make run
```

> 项目统一使用 `--build-system native`（`Makefile` 与 `scripts/build-app.sh` 内已固化），避免部分仅安装 Command Line Tools 的环境解析 SwiftPM 配置异常。

### 常用环境变量（Debug）

```bash
KNOT_OPEN_REPO=/path/to/repo ./build/Knot.app/Contents/MacOS/Knot  # 启动时直接打开仓库
KNOT_DEBUG=1 ./build/Knot.app/Contents/MacOS/Knot                  # 输出跟踪日志
KNOT_SIMULATE_NO_GIT=1 ./build/Knot.app/Contents/MacOS/Knot        # 模拟系统缺少 git
```

---

## 项目结构

```text
Knot/
├── Sources/
│   ├── GitKit/            # git 子进程执行、状态/日志/Diff/Ref 解析、写操作、分支与仓库摘要
│   ├── RepoKit/           # RepoSession actor、快照、FSEvents 文件监听、提交图布局与分页
│   ├── PlatformKit/       # Keychain、敏感信息脱敏与底层平台能力
│   ├── DesignSystem/      # 颜色、字体、度量与胶囊按钮等设计令牌
│   ├── Knot/
│   │   ├── State/         # AppModel、RepoViewModel、最近项目、Git 身份、更新检查
│   │   └── Views/         # 工具栏、侧栏、History、Changes、详情浮层、设置与各类弹窗
│   └── KnotSelfTests/     # 无 XCTest 依赖的可执行自检套件
├── Resources/             # Info.plist、AppIcon.icns、中英文本地化资源
├── docs/
│   └── screenshots/       # README 使用的软件界面截图
├── scripts/               # 应用打包、本地化检查、样式检查与 UI 像素比对脚本
├── .github/
│   ├── workflows/         # CI 与 Release 发布流水线
│   └── release-notes/     # 版本发布说明
├── Package.swift
├── Makefile
└── LICENSE
```

---

## 技术架构

| 层 | 选型 |
|---|---|
| 语言 / UI | Swift 6，SwiftUI 搭壳 + AppKit 承载高密度视图与原生窗口行为 |
| Git 引擎 | 系统 `git` CLI 子进程（唯一读写引擎），天然继承 hooks / LFS / 签名与 credential helper |
| 会话与并发 | 每个仓库一个 `RepoSession` actor；读操作可并行，写操作通过 `AsyncGate` 串行化 |
| 文件监听 | FSEvents + 路径分类：工作区轻量 `git status` 刷新，`.git` 变化触发全量刷新 |
| 数据与统计 | `RepositorySummary` 并发读取 `shortlog` / `ls-tree`；分支详情基于 reflog 与图距离推断 |
| 凭据与安全 | 系统 credential helper / ssh-agent；GitHub 令牌存 Keychain；日志统一脱敏 |
| 分发 | `scripts/build-app.sh` 组装 `.app`；`scripts/build-dmg.sh` 生成带 Applications 快捷方式与拖拽安装引导的 DMG；GitHub Actions 自动构建 zip / dmg 并发布 Releases |

### 设计要点

- **Git 只走子进程**：所有写操作调用系统 `git`，与终端行为一致（hooks、LFS filter、submodule、签名提交均自动生效）。
- **写操作串行化**：同一仓库的写操作通过策略门串行化，避免 `index.lock` 竞争与 actor 重入交错。
- **加载有上限**：历史、标签、分支详情探测均设分页或候选上限，大仓库也能快速响应。
- **本地优先**：无账号、无云端；凭据交给系统管理，Knot 不保存 Git 密码。

---

## 测试与质量

```bash
make test                              # 740 项自测：解析器 / 读写命令 / 会话 / 提交图 / 分支详情 / 摘要与刷新
python3 scripts/check-localization.py  # 检查 566 个用户文案键的中英文覆盖
python3 scripts/check-style.py         # 空白字符、冲突标记与高风险 Swift 构造检查
```

CI（`.github/workflows/ci.yml`）在每次 push / PR 时执行构建、自测、样式检查与本地化检查；打 `v*` 标签会触发 `release.yml` 自动构建 `.zip` / `.dmg` 并创建 GitHub Release。

---

## Roadmap

- [x] **M0** 技术验证：git 子进程、输出解析、hunk patch、FSEvents 监听
- [x] **M1** 骨架：打开仓库、变更、Diff、提交、分支与同步、提交图、克隆/初始化、⌘K
- [x] **M2** 界面重做：对标 Nimble 重做侧栏 / 工具栏 / History / Changes / 设置，多语言
- [x] **0.3.0 Beta**：项目详情（贡献者 / 语言 / 可见性）、提交详情增强、多选放弃更改、多标签恢复、弹窗与刷新性能优化
- [x] **0.3.1 Beta**：Markdown 预览切换、分支切出推断与复制、提交所属分支修正、本地分支删除确认简化
- [x] **0.3.2 Beta**：优化大提交解析性能、修复预发布版本更新检查与语义化版本比较
- [x] **0.3.3 Beta**：DMG 拖拽安装界面与 Applications 快捷方式、分支详情与语言统计修正、项目拖拽排序与首页多选删除
- [x] **0.3.4 Beta**：冲突文件左右差异对比、可配置操作快捷键（默认不设）、分支文件夹状态记忆与全部展开/关闭、侧栏配色与分割线优化、恢复语言占比原始统计逻辑
- [x] **0.3.5 Beta**：应用内更新弹窗与进度条自动下载重启、History 提交说明搜索（默认 200 条）、标签详情与详情文件列表、仓库可见性与切出人修复、弹窗进度条与侧栏文件夹动效
- [x] **0.3.6 Beta**：首页欢迎标题改用 Knot 应用图标
- [x] **0.4.0 Beta**：M3 稳定性与性能优化第一阶段（冲突继续/中止、撤销栈、并发刷新与取消、提交图索引、Presentation 缓存、未推送标记、拖动插入指示、分叉拉取修复与拉取策略）
- [x] **0.4.1 Beta**：性能优化第二批与稳定性收尾（mergeRecords 图化、CommitOrigin 缓存、status/refs 合并、RepositorySummary 磁盘缓存、Presentation 缓存、未拉取标记、分支搜索隔离与多层文件夹记忆）
- [x] **0.4.2 Beta**：多选分支更新主分支并逐分支合并（进度展示）、批量删除本地分支、暂存后自动推断提交说明、历史未推送/未拉取视觉强化
- [x] **M3** 稳定性：冲突处理、撤销栈、大仓库性能基准、同步边界情况
- [ ] **1.0**：Worktree、菜单栏 Quick Commit、Developer ID 签名与公证分发

---

## 参与贡献

欢迎通过 GitHub Issues 反馈问题与讨论需求。提交代码前请确保：

```bash
make build
make test
python3 scripts/check-style.py
python3 scripts/check-localization.py
```

均通过后再发起 Pull Request。

---

## 许可证

本项目基于 [Apache-2.0](LICENSE) 许可证开源。
