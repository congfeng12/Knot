# Nimble UI 资源反解规格（无截图版）

> 对象：**Nimble 0.0.49**（build 1346，`com.SwiftLabs.Nimble`，`/Applications/Nimble.app`）
> 方法：只读取 app 包内的 `Info.plist`、`Assets.car`、`Localizable.strings`、`Nimble.icns` 与 Mach-O 的 Swift 类型元数据；**不使用窗口截图**。
> 辅助：菜单栏文本用 Accessibility API 做过一次核对（纯文本，不涉及像素）。
> 产物：`docs/nimble-ui-spec/nimble-icons.csv`（924 个命名图标）、`nimble-colors.csv`（45 条颜色）、`nimble-strings.csv`（1 082 条文案）、`nimble-ui-types.txt`（422 个 UI 类型）、`nimble-assets-raw.json`（`assetutil --info` 原始输出）。

## 0. 结论摘要

1. Nimble 的 UI 是一套**自绘图标体系**，不是 SF Symbols 拼出来的：图标全部在 `Assets.car` 里，按命名空间分族（`tb.` 工具栏、`sym.` 通用、`git.` Git 动作、`grp.` 分组图标、`mb.` 菜单栏、`ob.` 引导、`illo.` 插画等）。
2. 主窗口是「**52pt 工具栏 + 240pt 侧栏 + 双模式主区**」：Changes = 350pt 变更列 + Diff + 100pt 底部提交条；History = 全宽提交图。
3. 除主窗口外还有 **Startup 启动窗、Settings（12 面板）、Quick Commit 浮窗 / Quick Action 面板、菜单栏 Extra**，以及约 20 类 sheet/popover。
4. 图标资产共 **924 个命名资源**（不含颜色），其中 `grp.*` 分组图标 **706 个**、`sym.*` 通用 UI 图标 **149 个**、`tb.*` 工具栏图标 **10 个**。主体按 **24×24pt 网格**（1x/2x + Vector）交付；菜单栏图标单独为 11/14pt 模板图，品牌标识按各自尺寸。
5. 布局结构可由 Swift 类型名 + 本地化键完整还原；**精确像素尺寸不是资源文件能导出的信息**，本规格的尺寸值沿用上次 AX frame 采样，不依赖截图。

## 1. 证据链与反解方法

| 文件 / 数据源 | 提取到的信息 | 用途 |
|---|---|---|
| `Contents/Info.plist` | 版本 0.0.49 / build 1346；最低 macOS 14.0；`public.folder` 文档类型；Sparkle feed；Firebase 采集默认关闭 | 版本与环境基线 |
| `Contents/Resources/Assets.car` | 2 990 条 rendition：1 837 Image、904 Vector、90 PackedImage、81 Vector Glyph、45 Color、12 IconGroup、7 Icon Image、3 IconImageStack、9 Named Gradient | 图标、颜色、App Icon 的唯一事实来源 |
| `Contents/Resources/en.lproj/Localizable.strings` | 1 082 个键值（仅英文，无其他 `.lproj`） | 全部界面文案、面板名、菜单项、提示语 |
| `Contents/Resources/Nimble.icns` | 16–512pt 多尺寸 App 图标 | App 图标规格 |
| Mach-O `__swift5_types` | 1 269 个类型描述符，其中 422 个是 UI 相关类型（View / Window / Sheet / Row / Settings…） | 还原视图树与组件边界 |
| Mach-O 字符串表 | `tb.*`、`sym.*`、`grp.*` 等资产名引用；`grp.*` 706 个里有 705 个出现在二进制中 | 证明图标族是代码枚举/选择器的一部分 |
| Accessibility（仅核对） | 菜单栏文本：File / Edit / View / Changes / Repository / Window / Help | 菜单结构交叉验证 |

反解命令（可复现）：

```bash
xcrun assetutil --info /Applications/Nimble.app/Contents/Resources/Assets.car > nimble-assets-raw.json
plutil -convert xml1 /Applications/Nimble.app/Contents/Resources/en.lproj/Localizable.strings -o strings.xml
iconutil -c iconset /Applications/Nimble.app/Contents/Resources/Nimble.icns -o Nimble.iconset
```

## 2. 界面表面（Surface）总览

| 表面 | 根类型（Swift） | 主要产物 |
|---|---|---|
| 仓库主窗口 | `ContentView` / `SidebarNavigationSplitView` / `DetailView` | 本次运行中的窗口（`dingteam-apps-perf – bug/cf_bug_20261211`） |
| 启动窗口 | `StartupView` / `StartupSidebarView` / `StartupContentView` / `StartupSectionDetailView` | 最近仓库、分组、仓库选择器 |
| 设置窗口 | `SettingsView` / `SettingsTab` / `SettingsCard` / `SettingsGroupHeader` | 12 个设置面板 |
| 快捷提交浮窗 | `QuickCommitView` / `QuickCommitResizeOverlay` / `FloatingPanel` | 全局 Quick Commit |
| 快捷动作面板 | `QuickActionPalette` / `QuickOpenPalette` / `QuickOpenTextField` | ⌘K 命令面板 / 快速打开 |
| 菜单栏 Extra | `MenuBarOptionsMenu` / `MenuBarCommandSection` / `MenuBarContextMenu` | 常驻菜单栏入口 |
| Sheet / Popover 族 | 见第 6 节 | 分组编辑、克隆、建 PR、Tag、Worktree 等 |

## 3. 仓库主窗口（运行中窗口）

### 3.1 结构树

```
RepoWindow（标题为「仓库名 – 分支名」）
└─ SidebarNavigationSplitView
   ├─ Sidebar（240pt）
   │  ├─ PinnedSideBarSection      → PinnedSidebarRow / SidebarPin
   │  ├─ BranchesSideBarSection    → BranchTreeRows / BranchTreeRow / SidebarRow
   │  ├─ TagsSideBarSection        → TagRow
   │  ├─ StashesSideBarSection     → StashRow
   │  └─ WorktreesSideBarSection   → WorktreeRow / WorktreeRow
   └─ DetailView（ViewMode = Changes | History）
      ├─ Changes
      │  ├─ StagingView（变更列 350pt）
      │  │  ├─ DiffSectionHeaderView（Unstaged / Staged + 数量 + All 复选框）
      │  │  ├─ DiffListRowView / DiffFileCellView / DiffFolderCellView
      │  │  └─ DiffStatLabel（+n / -n）
      │  ├─ DiffsView（Diff 列）
      │  │  ├─ DiffNSTableView / DiffSection / HunkHeaderView
      │  │  ├─ DiffHunkLinesView / SplitDiffRow / SplitHunkLinesView
      │  │  └─ ImageDiffPanel（图片 diff）
      │  └─ CommitView（底部提交条 100pt）
      │     ├─ CommitTextField（占位「Commit message」）
      │     ├─ Push changes 复选框
      │     └─ CommitButton / GlobalCommitButton
      └─ History
         ├─ HistoryBranchFilterBar
         ├─ CommitGraphView（全宽，30pt 行高）
         │  ├─ CommitGraphRow（lane 线 + 节点）
         │  ├─ RefBadgePill / RefBadge / RefBadgeRow（分支/标签胶囊）
         │  └─ CommitRowView（标题 + 右侧日期）
         └─ LogDiffsListView / LogHunksView（选中提交的 diff）
```

### 3.2 工具栏（52pt）

| 位置 | 控件 | 图标资产 | 行为 / 文案键 |
|---|---|---|---|
| 最左 | 侧栏开关 | `tb.sidebar` | Hide/Show Sidebar |
| 左 | 仓库名 | —（13pt semibold） | `RepoToolbarTitle` |
| 左 | 分支名按钮 | —（10.5pt） | 点击复制；`TOOLBAR_COPY_BRANCH` / `TOOLBAR_BRANCH_COPIED` |
| 右 | View 分段：Changes | `tb.staging` | 变更数角标；`MENU_CHANGES` |
| 右 | View 分段：History | `tb.history` | 提交历史 |
| 右 | Branch | `sym.git-branch`（菜单）/ `git.branch.plus`（新建） | `BRANCH` / `CREATE_BRANCH` |
| 右 | Merge | `git.merge` / `sym.git-merge` | `MERGE` |
| 右 | Fetch | `tb.fetch` | `FETCH` |
| 右 | Pull | `tb.pull` / `tb.pull.badge` | `PULL`；badge 表示有待拉取提交 |
| 右 | Push | `tb.push` / `tb.push.badge` | `PUSH`；badge 表示有待推送提交 |
| 可选 | Pull Request | `tb.git-pull-request` | `NEW_PULL_REQUEST` / `PR_CREATE` |
| 可选 | 提交图 | `tb.git-graph` / `sym.git-graph` | `tb.git-graph` 为图形态按钮 |

> 工具栏按钮没有胶囊底色，只有 View 分段控件带浅灰胶囊背景；这是 `ToolbarAppear` 控制的紧凑形态。

### 3.3 侧栏（240pt，行高 32pt）

- 分区顺序：Pinned → Branches → Tags → Stashes → Worktrees（单 worktree 时 Worktrees 分区隐藏）。
- 文件夹行：`sym.arrow-right-01`（收起）/ `sym.arrow-down-01`（展开）+ `sym.folder-01`（或 `folder-01-heavy/light` 表层级）+ 名称；子级缩进 14pt。
- 分支行：`sym.git-branch`；当前分支用 `sym.seal-solid` 类徽章图标；本地+远程 / 仅远程 / 在 worktree 用 `BRANCH_LOCAL_AND_REMOTE`、`BRANCH_REMOTE_ONLY`、`BRANCH_IN_WORKTREE` 描述。
- Tag 行：`sym.tag-01`（实心变体 `tag-01-solid`）。
- Stash 行：`sym.inbox`（`inbox-heavy` / `inbox-download` / `inbox-upload` 表状态）。
- Worktree 行：`sym.app-window` / `sym.app-window-tab` / `sym.tree-06`。
- Pin：`sym.pin-02` / `sym.pin-02-solid`；`PINNED_BRANCH_HINT`、`PIN_A_REPO`。
- 状态：`sym.circle-arrow-up-01` / `sym.circle-arrow-down-01`（ahead/behind）、`sym.arrow-data-transfer-horizontal`（同步）、`SidebarStatusIcon`。
- 行选中：整行浅灰圆角（`listHighlight`），当前分支加粗。

### 3.4 Changes 模式

- 变更列 350pt：`Unstaged` 在上、`Staged` 在下；分区头 40pt，文件行 36pt，勾选框 16×16 圆角 5。
- 状态徽标是**文字**（M/U/A/D）+ 颜色 token（`modified` / `untracked` / `positive` / `negative`），不是图标。
- 文件行图标：`sym.file-01`（文件）/ `sym.folder-02`（文件夹）/ `sym.folder-solid`（整目录）。
- Diff 列：`DiffModeSwitch`（`DIFF_MODE_CODE` / `DIFF_MODE_PREVIEW`）；Chunk 头 `Chunk N: Lines a - b`；行级动作 `Stage line` / `Unstage line` / `Discard line`。
- Diff 工具：`sym.view` / `sym.view-off-slash`（预览/代码）、`sym.fold-vertical` / `sym.unfold-vertical`（side-by-side 折叠）、`sym.zoom-in` / `zoom-out` / `zoom-reset`、`sym.copy-01`（复制）。
- 提交条 100pt：`CommitTextField` + `Push changes` + `Commit` 胶囊按钮；`CommitButtonStyle` / `GlobalCommitButtonStyle`。

### 3.5 History 模式

- 全宽 `CommitGraphView`；行高 30pt，lane 间距 16pt，节点 r=4、线宽 1.5pt。
- 每行：lane gutter → `RefBadgePill`（18pt 高、圆角 7、10pt semibold、lane 色/橙色 tag）→ 12pt 提交标题 → 右侧 12pt 相对日期（`HISTORY_TODAY` / `HISTORY_YESTERDAY`）。
- 顶部 `HistoryBranchFilterBar`（`FILTER_HISTORY_TO_BRANCH` / `HISTORY_FILTERED_TO_BRANCH`）。
- 空态：`EMPTY_LOGS_TITLE` / `EMPTY_LOGS_SUBTITLE` / `NO_HISTORY_RESULTS_TITLE`。

### 3.6 菜单结构（AX 文本核对）

- **Nimble**：About / Settings… / Quick commit / Quit
- **File**：Open… / Open recent / Switch repository… / Open in Finder / Open in Visual Studio Code / Open in terminal / Close / Close All
- **Edit**：Undo / Cut / Copy / Paste / Delete / Select All
- **View**：Show Tab Bar / Show All Tabs / Enter full screen / Show Sidebar / **Staging** / **History** / Zoom in / Zoom out / Actual size / Show whole file / Toggle side by side diff / Quick action / Refresh repository
- **Changes**：Stage all changes / Unstage all changes / Commit / Commit and push / Discard all changes
- **Repository**：Fetch / Pull / Push / Branch / Merge / Merge main into branch / Rebase branch onto main / Filter History to this branch / Fast-forward branch / Stash / Pop stash / New tag… / Push tags / Edit remote…
- **Window**：系统项 + Startup / Welcome to Nimble / Settings / Quick commit
- **Help**：Send feedback

## 4. Settings 窗口

窗口 800×600；左侧 144pt 设置栏；内容区 `SettingsCard`（约 10pt 圆角，白底）+ `SettingsGroupHeader` + `SettingsDivider`。

| # | 面板 | 键前缀 | 关键内容（来自 strings） |
|---|---|---|---|
| 1 | Appearance | `SETTINGS_APPEARANCE` / `SETTINGS_GROUP_*` | Window（Show app icons in top bar / Hide commit box / High density / Tooltips / Confetti）、Sidebar and changes（Sidebar order / Show branch icon / Show folders in changes / Hide file paths）、Diff and History（Diff zoom / Syntax highlighting / Wrap long lines / Show whole file / Side by side diffs / Hide commit author / Show checkpoints） |
| 2 | Behaviour | `SETTINGS_BEHAVIOUR` | 单点 checkout、自动刷新、auto stage、PR 按钮、通知、退出后继续运行等 |
| 3 | Shortcuts | `SETTINGS_SHORTCUTS` | `ShortcutChips` 录制；Reset to defaults |
| 4 | Quick commit | `SETTINGS_GLOBAL_COMMIT` | Quick commit 窗口开关、窗口尺寸/助手 |
| 5 | Author | `SETTINGS_AUTHOR` | 全局 Git 身份 + 单仓库覆盖 |
| 6 | Nimble AI | `SETTINGS_NIMBLE_AI` / `SETTINGS_AI` | 托管 AI、Provider、API Key、模型、用量 |
| 7 | iCloud | `SETTINGS_ICLOUD` | 设置与 sidebar pins 同步；状态机 10 种 |
| 8 | Integrations | `SETTINGS_INTEGRATIONS` / GitHub / Bitbucket / Linear | 账号、PR、Issue |
| 9 | Diagnostics | `SETTINGS_DIAGNOSTICS` | 崩溃与匿名统计开关 |
| 10 | License key | `SETTINGS_LICENSE_KEY` | 激活/停用/实例状态 |
| 11 | Feedback | `SETTINGS_FEEDBACK` | 反馈表单 |
| 12 | About | `SETTINGS_ABOUT` | 版本与作者 |

## 5. 其他界面

| 界面 | 结构要点 |
|---|---|
| Startup | `StartupSidebarView`（分组/最近）+ `StartupSectionDetailView`（`RepoTile` / `RepoRow` / `GroupRow` / `StartupRecentRow`）+ `RepoPickerFooter`；`STARTUP_TITLE` = "Welcome to Nimble"；`LIST_GRID_TOGGLE` 控制列表/网格 |
| Quick Commit | `FloatingPanel` + `NotchPanelSurfaceKey` + `QuickCommitResizeOverlay`；`QUICK_COMMIT_BUG/UI/WIP` 预设；`NIMBLE_COMMIT` = "Stage, commit and push all changes" |
| Quick Action / ⌘K | `QuickActionPalette` / `QuickOpenPalette` + `QuickOpenTextField`；`QUICK_ACTION_DESCRIPTION` = "Search commands, branches, or enter a commit message..."；`PALETTE_SCOPE_BRANCHES`、`PALETTE_SEARCH_PRS`、`PALETTE_SEARCH_ISSUES` |
| 菜单栏 Extra | `MenuBarOptionsMenu` / `MenuBarCommandSection`；`mb.git-branch`（11/22px 模板）+ `mb.nimble-mark`（14/27px） |
| Sheet 族 | `GroupEditorSheet`（分组：名称/颜色/图标/封面样式/App 图标）、`RepoEditorSheet`（单仓库外观）、`CloneFromURLSheet` / `NewRepoSheet` / `NewBitbucketRepoSheet`、`GitHubSignInSheet` / `AccessTokenSheet`、`CreateBranchView` / `BranchFromCommitSheet` / `SwitchBranchSheet`、`CreateTagSheet`、`RewordCommitSheet`、`AddWorktreeSheet`、`RemotesSheet`、`CreatePullRequestView`、`LinearBranchRepoSheet`、`MergeView`、`ImageDiffPanel`、`FeedbackView`、`ActivationView`、`OnboardingView`、`CheckForUpdatesView`、`MenuViewSelectRepositoryView` |

## 6. 图标体系（核心）

### 6.1 命名空间与规格

| 前缀 | 角色 | 数量 | 格式 | 设计尺寸 | 备注 |
|---|---|---:|---|---|---|
| `tb.` | 工具栏 | 10 | SVG（1x/2x + Vector） | 24×24pt | 含 `pull.badge` / `push.badge` 角标变体 |
| `sym.` | 通用 UI 图标 | 149 | SVG（1x/2x + Vector） | 24×24pt | 覆盖文件、Git、状态、视图、设置、AI |
| `git.` | Git 动作 | 3 | SVG | 24×24pt | `git.branch.plus` / `git.checkpoint-flag` / `git.merge` |
| `grp.` | 仓库分组图标 | 706 | SVG（1x/2x + Vector） | 24×24pt | 图标选择器用；705 个出现在二进制中 |
| `mb.` | 菜单栏 | 3 | SVG（模板） | 11/14pt（22/27px@2x） | `mb.git-branch` / `mb.nimble-mark` / `mb.settings` |
| `ob.` | Onboarding | 12 | SVG | 24×24pt | accessibility / bolt / check / code / folder / key / mail / paste / settings / tap |
| `illo.` | 引导与空态插画 | 5 | PDF（含 dark 变体） | 82–561pt 宽 | menubar / minimal / native / quickaction / selectfolder |
| `ic.` | App 图标 / 标识 | 3 | PNG/PDF | 1024、22pt | `ic.app.icon` / `ic.nimble` / `ic.nimble.logo` |
| `prov.` | AI Provider | 4 | SVG | 24×24pt | OpenAI / Gemini / Claude / OpenRouter |
| 品牌 | 平台标识 | 6 | SVG/PNG | 12–200pt | GitHub、GitHub tab、Bitbucket、Linear、Claude、Codex |
| `Nimble_Assets/` | 装饰件 | 14 | Vector | — | 渐变、diff 连线圆点/线段、system-dark |

### 6.2 工具栏图标（`tb.*`，全部 24pt）

| 资产 | 语义 | 说明 |
|---|---|---|
| `tb.sidebar` | 侧栏开关 | 工具栏最左 |
| `tb.staging` | Changes 模式 | View 分段左段 |
| `tb.history` | History 模式 | View 分段右段 |
| `tb.fetch` | Fetch | 抓取远程 |
| `tb.pull` / `tb.pull.badge` | Pull | badge 表示有可拉取提交 |
| `tb.push` / `tb.push.badge` | Push | badge 表示有可推送提交 |
| `tb.git-graph` | 提交图 | 图形态 |
| `tb.git-pull-request` | Pull Request | 打开/创建 PR |

### 6.3 通用图标（`sym.*`，149 个，按语义分组）

| 语义组 | 代表资产 |
|---|---|
| 文件 / 目录 | `file-01`、`file-cog`、`file-key`、`file-search`、`folder-01(-heavy/-light)`、`folder-02(-heavy)`、`folder-03`、`folder-add`、`folder-search`、`folder-solid` |
| Git | `git-branch`、`git-compare`、`git-graph(-light)`、`git-merge`、`git-pull-request(-solid/-create-arrow)` |
| 变更 / 行级操作 | `check`、`checkmark-square-01`、`remove-square`、`circle-x-solid`、`undo-02`、`circle-arrow-up-01`、`circle-arrow-down-01`、`arrow-up/down-01`、`arrow-big-up-dash` |
| 侧栏条目 | `pin-02(-solid)`、`tag-01(-solid)`、`inbox(-download/-upload/-heavy)`、`star`、`favourite-solid`、`user`、`app-window(-tab)`、`tree-06`、`clock-01`、`calendar-01(-04-solid)` |
| 状态 / 反馈 | `loading-01`、`progress-01(-solid)`、`progress-03-solid`、`refresh(-04)`、`alert-02`、`alert-square-solid`、`information-diamond`、`checkmark-badge-01/02-solid`、`seal-solid`、`full/medium/low/no-signal-solid` |
| 视图 / 缩放 | `view`、`view-off-slash`、`zoom-in`、`zoom-out`、`zoom-reset`、`fold-vertical`、`unfold-vertical`、`collapse`、`grid`、`grid-view` |
| 设置 / 工具 | `settings-01(-tab)`、`sliders-horizontal`、`palette`、`command`、`key-01(-tab)`、`dashboard-speed-01(-tab)`、`puzzle-tab`、`bubble-chat(-question/-tab)`、`account-setting-02`、`signature` |
| AI | `sparkles(-solid/-tab)`、`magic-wand-01/02/03(-solid/-tab)`、`bubble-chat-spark-01(-solid)` |
| 其他 | `copy-01`、`edit-03`、`pencil-edit-02`、`pencil-ruler`、`plus-sign-square(-solid/-tab)`、`more-horizontal-circle-01(-solid)`、`search-01(-light)`、`thumbs-up/down`、`logout-01`、`cloud(-solid)`、`link-square-01`、`apple-finder`、`source-code`、`view` |

> 完整 149 个名称见 `nimble-icons.csv` 的 `category=ui-icon` 行。

### 6.4 品牌 / AI / 菜单栏 / App 图标

| 资产 | 尺寸 | 用途 |
|---|---|---|
| `gh.mark` | 12/23px | GitHub 内联标记（仓库行、工具栏状态） |
| `gh.mark-tab` | 27/54px | GitHub 标签页/大标识 |
| `bitbucket.mark` | 128/256px | Bitbucket 集成 |
| `linear.mark` | 200/400px | Linear 集成 |
| `claude.mark` / `codex.mark` | 100/250px | AI 提供方品牌 |
| `prov.openai` / `prov.gemini` / `prov.claude` / `prov.openrouter` | 24/48px | Settings AI Provider 选择 |
| `mb.git-branch` | 11/22px | 菜单栏分支图标（模板） |
| `mb.nimble-mark` | 14/27px | 菜单栏 Nimble 标识（模板） |
| `mb.settings` | 24/48px | 菜单栏设置入口 |
| `ic.app.icon` | 1024px | App 图标（Assets.car） |
| `ic.nimble` / `ic.nimble.logo` | 22pt / 1024px | 窗口/关于页标识 |
| `Nimble.icns` | 16–512pt@1x/2x | Finder / Dock 图标 |

### 6.5 分组图标（`grp.*`，706 个）

- 24×24pt，1x/2x + Vector，全部为线性图标；由 `SymbolPickerView` + `GROUP_ICON` / `GROUP_STYLE_ICON` / `GROUP_STYLE_COVER` / `GROUP_USE_APP_ICONS` 驱动。
- 覆盖业务、设备、文件、人物、天气、运动、交通、医疗、货币、箭头、编辑等通用语义；例如：`grp.ai-brain-01`、`grp.folder-01`、`grp.git-branch`、`grp.tag-01`、`grp.user`、`grp.wallet-01`、`grp.web-programming`。
- 706 个全量名称见 `nimble-icons.csv` 的 `category=group-icon` 行；Knot 若复刻分组选择器，建议先裁到 120–200 个常用语义，避免选择器过重。

### 6.6 图标与界面位置映射（落地用）

> 确定性：`tb.*`、`mb.*`、`ob.*`、`prov.*`、`git.*` 与品牌标识的用途由资源名和代码引用直接确定；`sym.*` 的落位是按命名语义 + 对应功能文案推断，实施时以实际视觉复核。

| 界面位置 | 资产 |
|---|---|
| 工具栏侧栏开关 / 模式切换 | `tb.sidebar` / `tb.staging` / `tb.history` |
| 工具栏同步 | `tb.fetch` / `tb.pull(.badge)` / `tb.push(.badge)` |
| 分支 / 合并 / PR | `sym.git-branch` / `git.branch.plus` / `git.merge` / `tb.git-pull-request` |
| 侧栏树 | `sym.arrow-right-01` / `arrow-down-01` + `sym.folder-01` + `sym.git-branch` + `sym.seal-solid` |
| 侧栏 Pins / Tags / Stashes / Worktrees | `sym.pin-02` / `sym.tag-01` / `sym.inbox` / `sym.app-window` |
| 变更文件 | `sym.file-01` / `sym.folder-02`；状态用文字徽标 M/U/A/D |
| Diff 工具 | `sym.view` / `view-off-slash` / `fold-vertical` / `unfold-vertical` / `zoom-*` / `copy-01` |
| 提交条 | 无图标；`CommitButton` 胶囊按钮 |
| Settings 面板 | `sym.settings-01` / `sliders-horizontal` / `palette` / `command` / `key-01` / `cloud` / `puzzle-tab` / `dashboard-speed-01` / `bubble-chat` / `information-diamond` |
| Onboarding | `ob.*` 12 个 + `illo.*` 5 张 |
| 分组编辑器 | `grp.*`（706 选 1）+ `GroupAppIconCover`（App 图标封面） |
| 菜单栏 | `mb.git-branch` / `mb.nimble-mark` / `mb.settings` |

## 7. 与 SF Symbols 的关系

- 二进制里能匹配到 151 个 SF Symbols 名称字符串，但绝大多数是短词噪声（`a`、`at`、`k`、`left`…）或系统控件文案，**不能据此认为 Nimble 主 UI 用 SF Symbols 绘制**。
- 资源证据一致：工具栏/侧栏/设置/引导的图标均有同名 `tb.*` / `sym.*` / `ob.*` 资产，24pt 网格、1x/2x + Vector，属于自绘体系。
- 结论：Knot 若要对齐 Nimble，**不要混用 SF Symbols 与自绘图标**；工具栏与侧栏用 `tb.*` / `sym.*` 资产，系统级控件（标题栏按钮、菜单、警告框）仍由 AppKit 绘制。

## 8. 对 Knot 的落地建议

1. **建立同名资产命名空间**：`knot.tb.*`、`knot.sym.*`、`knot.git.*`、`knot.grp.*`、`knot.mb.*`、`knot.ob.*`。按 24pt 网格出 SVG，1x/2x + Preserve Vector Data。
2. **工具栏只使用 `tb.*`**：侧栏开关、Changes/History、Fetch/Pull/Push（含 badge 变体）、PR/Graph；不要用 SF Symbols 拼。
3. **分组图标选择器**：Nimble 用 706 个 `grp.*` + `SymbolPickerView`；Knot 先做 120–200 个常用语义，存储 `groupIconName` 字符串 + `groupStyle`（icon/cover）+ `useAppIcon`。
4. **菜单栏模板图**：`mb.git-branch` 11pt、`mb.nimble-mark` 14pt，必须 `isTemplate = true`，随浅/深色自动反色。
5. **布局对齐**：Knot 目前是「侧栏 + 变更列 + Diff」三栏，Nimble 是「侧栏 + 单主区双模式」；需要把 History 变成全宽提交图，Changes 才是 350pt + Diff + 100pt 提交条。
6. **版权**：Nimble 的图标与插画是 SwiftLab 的专有资产，**只能作为视觉参考**；Knot 应重绘同语义图标，不要直接拷贝 `Assets.car` 内的资源。

## 9. 附件

| 文件 | 内容 |
|---|---|
| `nimble-icons.csv` | 924 个命名图标：类别、名称、资源类型、倍率、点尺寸、像素尺寸、原始文件名 |
| `nimble-colors.csv` | 45 条颜色：名称、色彩空间、RGBA |
| `nimble-strings.csv` | 1 082 条本地化键值（全部界面文案/面板/菜单/提示） |
| `nimble-ui-types.txt` | 422 个 UI 相关 Swift 类型名（视图树反解依据） |
| `nimble-assets-raw.json` | `assetutil --info` 原始输出（2 990 条 rendition） |
