# Nimble UI 与图标在 Knot 中的复用方案

> 目标：把 `docs/Nimble界面规格-资源反解.md` 里的布局与图标体系落到 Knot，而不是停留在“参考截图”。
> 原则：**复用结构、复用命名与规格、复用交互语义；不复制 Nimble 的美术资源与源码。**
> 范围：主窗口、侧栏、Changes/Diff/Commit、History、Settings、Startup、Command Palette、Quick Commit/Menu Bar，以及全部 sheet。

## 0. 一句话结论

Knot 已经完成了 Nimble 的“骨架对齐”（`RepoView` 240/350/100 三块、History 30pt 行、Diff 17pt 行、12 个 Settings 面板），**目前缺的是三层东西**：

1. **资产层**：Knot 没有 `Assets.xcassets`，图标仍是 SF Symbols + `ToolbarGlyphs.swift` 自绘；
2. **组件层**：侧栏只有分支树，没有 Pinned/Tags/Stashes/Worktrees；Diff 没有 mode switch / 图片 diff；Settings 图标是系统符号；
3. **表面层**：没有 Startup 三栏、Quick Commit 浮窗、Menu Bar Extra、分组编辑器、PR/Tag/Worktree/Remotes sheet。

复用路径：**DesignSystem 托管图标资产 → IconToken 强类型引用 → 现有视图逐块替换 → 新表面按 Nimble 结构补齐**。

## 1. 现状盘点（代码级）

| 文件 / 区域 | 现状 | 与 Nimble 的差距 | 复用动作 |
|---|---|---|---|
| `Package.swift` | 无 `resources` 声明 | 无资产目录，图标只能靠 SF Symbols | 给 `DesignSystem` 加 `Resources/Assets.xcassets` |
| `DesignSystem/Theme.swift` | `sidebarWidth=228`、`changesWidth=330`、`rowHeight=26`、`historyRowHeight=46` | 与实际视图硬编码的 240/350/32/30 不一致 | 统一为 Nimble 度量表（见 §4.1） |
| `Views/RepoView.swift` | 已是 240 侧栏 + 350 变更列 + 100 提交条；工具栏用 SF Symbols + `ToolbarGlyphs` | 工具栏没有 `tb.*` 图标；Branch/Merge 是手绘 glyph | 新建 `RepositoryToolbar.swift`，全部换 `IconToken` |
| `Views/SidebarView.swift` | 只有本地分支树 | 缺 Pinned/Tags/Stashes/Worktrees 分区；缺行图标 | 拆成 `SidebarSection` + `SidebarRow` 组件 |
| `Views/BranchTreeView.swift` | 行高 32，chevron/folder/branch 用 SF Symbols | 图标风格与 Nimble 不一致 | 换 `sym.arrow-*` / `sym.folder-01` / `sym.git-branch` / `sym.seal-solid` |
| `Views/ChangesListView.swift` | 分区头 40、行 36、提交条 100；`ellipsis.circle`、`checkmark` 是 SF | 文件/目录图标、勾选框、更多菜单未资产化 | 换 `sym.file-01`、`folder-02`、`check`、`more-horizontal-circle-01` |
| `Views/DiffDetailView.swift` | 统一 diff 17pt 行、hunk 头；side-by-side 已实现但只能走菜单 | 缺可见的 `DiffModeSwitch`（代码/预览/并排）、图片 diff | 新增 `DiffModeSwitch` + `ImageDiffPanel`；复用现有 `SideBySideCell` |
| `Views/HistoryView.swift` | 30pt 行、lane 16pt、ref 胶囊 | 空态用 `clock.arrow.circlepath`，filter 无图标 | 换 `sym.clock-01`、`sym.git-branch`、`sym.search-01` |
| `Views/SettingsView.swift` | 12 个面板；`systemImage` 全是 SF Symbols；frame 800×**520** | Nimble 是 800×**600**；图标应为 `sym.*` | 改高度 + `SettingsPane.icon` |
| `Views/WelcomeView.swift` | 单页欢迎 + 最近仓库 | Nimble 是 Startup 三栏（侧栏/网格/底栏） | 重构成 `StartupView` |
| `Views/CommandPaletteView.swift` | 560 宽，`magnifyingglass` | 缺 scope chips、分支/PR/Issue 分组、图标 | 换 `sym.search-01` + 结果类型图标 |
| `Views/ToolbarGlyphs.swift` | `BranchPlusGlyph` / `BranchArrowGlyph` / `HistoryGraphGlyph` 手绘 | 图标不可复用、风格难统一 | 资产到位后删除 |
| 无 | 分组/PR/Quick Commit/Menu Bar/Onboarding/图片 diff | 整块缺失 | 按 §6 新建 |

## 2. 资产层：DesignSystem 托管

### 2.1 目录结构

图标属于设计系统，不属于某个页面。放在 `DesignSystem` target，Knot 直接 `import DesignSystem` 使用。

```
Sources/DesignSystem/
├─ Theme.swift
├─ IconToken.swift              # 强类型 token（生成 + 手写补充）
├─ KnotIcon.swift               # Image/NSImage 加载 + 尺寸/模板渲染
├─ IconCatalog.generated.swift  # 由脚本从 CSV 生成
└─ Resources/
   └─ Assets.xcassets/
      ├─ Contents.json
      ├─ Icons/
      │  ├─ Toolbar/     tb.*.imageset
      │  ├─ Symbol/      sym.*.imageset
      │  ├─ Git/         git.*.imageset
      │  ├─ Group/       grp.*.imageset
      │  ├─ MenuBar/     mb.*.imageset
      │  ├─ Onboarding/  ob.*.imageset
      │  ├─ Brands/      gh.mark, bitbucket.mark, linear.mark, claude.mark, codex.mark
      │  └─ Providers/   prov.*.imageset
      ├─ Illustrations/   illo.*.imageset
      └─ AppIcons/        ic.*.imageset
```

命名规则：**资产名与 Nimble 叶名一致**（`tb.sidebar`、`sym.file-01`、`grp.ai-brain-01`）。这样 `knot-icon-reuse-plan.csv` 可以直接当构建清单，不需要维护第二套映射表。

### 2.2 Package.swift 与打包

```swift
.target(
    name: "DesignSystem",
    resources: [.process("Resources")]
),
```

SwiftPM 会把 `Assets.xcassets` 编译成 `Knot_DesignSystem.bundle`。`scripts/build-app.sh` 增加一行：

```bash
cp -R "$BIN_DIR/Knot_DesignSystem.bundle" "$APP/Contents/Resources/"
```

`DesignSystem` 内部用 `Bundle.module`；Knot 通过 `KnotIcon` 间接加载，不直接碰 bundle。

### 2.3 Assets.xcassets 条目模板

单色 24pt 图标（推荐 PDF 矢量，1x 一份）：

```json
{
  "images" : [
    { "filename" : "tb.sidebar.pdf", "idiom" : "universal" }
  ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "template"
  }
}
```

多色品牌（PNG 1x/2x，`template` 关闭）：

```json
{
  "images" : [
    { "filename" : "gh.mark@1x.png", "idiom" : "universal", "scale" : "1x" },
    { "filename" : "gh.mark@2x.png", "idiom" : "universal", "scale" : "2x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
```

规则：

| 类别 | 格式 | 渲染 | 尺寸 |
|---|---|---|---|
| `tb.*` / `sym.*` / `git.*` / `grp.*` / `ob.*` | PDF 矢量（1x） | Template | 24×24pt 画板 |
| `mb.*` | PDF/PNG，2x | Template | 11/14pt（22/27px@2x） |
| `gh.mark` / `gh.mark-tab` | PNG 1x/2x | Original | 12/27pt |
| `bitbucket.mark` / `linear.mark` / `claude.mark` / `codex.mark` | PNG 1x/2x | Original | 各自原始尺寸 |
| `prov.*` | PDF 矢量 | Original | 24×24pt |
| `illo.*` | PDF（含 dark 变体） | Original | 82–561pt 宽 |
| `ic.*` | PNG | Original | 22/1024pt |

### 2.4 IconToken + KnotIcon（可直接落库）

```swift
// Sources/DesignSystem/IconToken.swift
import CoreGraphics
import Foundation

public struct IconToken: Hashable, Sendable {
    public enum Family: String, Sendable {
        case toolbar, symbol, git, group, menuBar, brand, provider, onboarding
    }

    public let name: String          // 资产名，如 "tb.sidebar"
    public let family: Family
    public let pointSize: CGFloat    // 设计尺寸：24 / 11 / 14 / 12
    public let isTemplate: Bool

    public init(_ name: String, family: Family, pointSize: CGFloat, isTemplate: Bool = true) {
        self.name = name
        self.family = family
        self.pointSize = pointSize
        self.isTemplate = isTemplate
    }
}

public enum Icons {
    public enum Toolbar {
        public static let sidebar   = IconToken("tb.sidebar", family: .toolbar, pointSize: 24)
        public static let staging   = IconToken("tb.staging", family: .toolbar, pointSize: 24)
        public static let history   = IconToken("tb.history", family: .toolbar, pointSize: 24)
        public static let fetch     = IconToken("tb.fetch", family: .toolbar, pointSize: 24)
        public static let pull      = IconToken("tb.pull", family: .toolbar, pointSize: 24)
        public static let pullBadge = IconToken("tb.pull.badge", family: .toolbar, pointSize: 24)
        public static let push      = IconToken("tb.push", family: .toolbar, pointSize: 24)
        public static let pushBadge = IconToken("tb.push.badge", family: .toolbar, pointSize: 24)
        public static let graph     = IconToken("tb.git-graph", family: .toolbar, pointSize: 24)
        public static let pullRequest = IconToken("tb.git-pull-request", family: .toolbar, pointSize: 24)
    }

    public enum Git {
        public static let branchPlus    = IconToken("git.branch.plus", family: .git, pointSize: 24)
        public static let merge         = IconToken("git.merge", family: .git, pointSize: 24)
        public static let checkpoint    = IconToken("git.checkpoint-flag", family: .git, pointSize: 24)
    }

    public enum Sidebar {
        public static let folder   = IconToken("sym.folder-01", family: .symbol, pointSize: 24)
        public static let branch   = IconToken("sym.git-branch", family: .symbol, pointSize: 24)
        public static let current  = IconToken("sym.seal-solid", family: .symbol, pointSize: 24)
        public static let tag      = IconToken("sym.tag-01", family: .symbol, pointSize: 24)
        public static let stash    = IconToken("sym.inbox", family: .symbol, pointSize: 24)
        public static let worktree = IconToken("sym.app-window", family: .symbol, pointSize: 24)
        public static let pin      = IconToken("sym.pin-02", family: .symbol, pointSize: 24)
        public static let collapsed = IconToken("sym.arrow-right-01", family: .symbol, pointSize: 24)
        public static let expanded  = IconToken("sym.arrow-down-01", family: .symbol, pointSize: 24)
    }

    public enum File {
        public static let file   = IconToken("sym.file-01", family: .symbol, pointSize: 24)
        public static let folder = IconToken("sym.folder-02", family: .symbol, pointSize: 24)
    }

    public enum MenuBar {
        public static let branch = IconToken("mb.git-branch", family: .menuBar, pointSize: 11)
        public static let mark   = IconToken("mb.nimble-mark", family: .menuBar, pointSize: 14)
        public static let settings = IconToken("mb.settings", family: .menuBar, pointSize: 24)
    }
}
```

```swift
// Sources/DesignSystem/KnotIcon.swift
import AppKit
import SwiftUI

public struct KnotIcon: View {
    public let token: IconToken
    public let size: CGFloat?
    public let tint: Color?

    public init(_ token: IconToken, size: CGFloat? = nil, tint: Color? = nil) {
        self.token = token
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        Image(token.name, bundle: .module)
            .resizable()
            .renderingMode(token.isTemplate ? .template : .original)
            .interpolation(.high)
            .frame(width: size ?? token.pointSize, height: size ?? token.pointSize)
            .foregroundStyle(tint ?? Color.primary)
    }
}

public enum KnotIconLoader {
    public static func image(_ token: IconToken) -> NSImage? {
        Bundle.module.image(forResource: NSImage.Name(token.name))
    }
}
```

> 关键点：`Image(name, bundle: .module)` 与 `Bundle.module.image(forResource:)` 都指向 `DesignSystem` 的资源包；不要在 Knot 里用 `NSImage(named:)`（它只查主 bundle，会返回 nil）。

### 2.5 图标清单与生成

- 全量 924 个图标 → `docs/nimble-ui-spec/knot-icon-reuse-plan.csv`（family / Nimble 资产 / Knot 资产路径 / 用途 / 优先级）。
- 建议生成脚本 `scripts/generate-icon-catalog.py`：
  1. 读 `knot-icon-reuse-plan.csv`，筛 `priority in P0/P1/P2`；
  2. 校验 `Sources/DesignSystem/Resources/Assets.xcassets/<path>.imageset` 存在；
  3. 输出 `IconCatalog.generated.swift`，并为缺失资产报错；
  4. CI 里跑一次，防止改名漏改。
- `KnotSelfTests` 增加 `DesignSystem` 依赖，遍历 `IconCatalog.all` 断言 `KnotIconLoader.image(token) != nil`。

### 2.6 `grp.*`（706 个）的取舍

不要一次把 706 个全搬进资产目录：每个 imageset 都会增加编译与包体成本，而且其中大量语义与 Git 客户端无关。

建议：

- 第一期只做 **120–200 个**：业务/技术、文件/文件夹、人物/团队、设备、云/网络、标签/收藏、箭头/编辑、AI/魔法、货币/图表、安全/钥匙。
- 数据模型存 `groupIconName: String` + `groupStyle: .icon/.cover` + `useAppIcon: Bool`，不要为每个图标写 enum case。
- 选择器 `SymbolPickerView` 用 `LazyVGrid`（6–8 列）+ 搜索框，按名称过滤；后续按需增量补图。

## 3. 组件层：逐块复用矩阵

### 3.1 已有组件的改造

| Nimble 组件 | Knot 目标文件/组件 | 改造内容 | 图标 |
|---|---|---|---|
| `RepositoryToolbarTitle` / `ToolbarAppear` | `Views/RepoView.swift` → 新建 `RepositoryToolbar.swift` | 左侧侧栏开关 + 仓库名/分支；右侧 View 分段 + Branch/Merge/Fetch/Pull/Push | `tb.sidebar`、`tb.staging`、`tb.history`、`git.branch.plus`、`git.merge`、`tb.fetch`、`tb.pull(.badge)`、`tb.push(.badge)` |
| `SidebarNavigationSplitView` | `RepoView` 的 `NavigationSplitView` | 保持 240 ideal；侧栏材质/分隔线对齐 | — |
| `Sidebar` + 5 个 Section | `SidebarView.swift` → 拆 `SidebarSections.swift` | 增加 Pinned / Tags / Stashes / Worktrees；统一 `SidebarRow` | `sym.pin-02`、`sym.tag-01`、`sym.inbox`、`sym.app-window` |
| `BranchTreeRows` | `BranchTreeView.swift` | chevron/folder/branch/当前分支全部换资产 | `sym.arrow-right-01`、`sym.arrow-down-01`、`sym.folder-01`、`sym.git-branch`、`sym.seal-solid` |
| `SidebarIconCluster` / `SidebarStatusIcon` | 新建 `SidebarStatusCluster.swift` | 仓库图标 + ahead/behind + 同步状态 | `sym.circle-arrow-up-01`、`sym.circle-arrow-down-01`、`sym.arrow-data-transfer-horizontal` |
| `StagingView` / `DiffListRowView` | `ChangesListView.swift` | 文件/目录图标、更多菜单、勾选框 | `sym.file-01`、`sym.folder-02`、`sym.check`、`sym.more-horizontal-circle-01` |
| `DiffSectionHeaderView` | `ChangesListView` 分区头 | 分区 chevron + All 复选框 | `sym.arrow-down-01`、`sym.check` |
| `HunkHeaderView` / `HunkStageButton` | `DiffDetailView.swift` | Stage/Discard 图标化 | `sym.checkmark-square-01`、`sym.undo-02` |
| `DiffModeSwitch` | 新建 `DiffModeSwitch.swift` | 代码/预览切换 | `sym.view`、`sym.view-off-slash` |
| `SplitDiffRow` / `SideBySideCell`（已有） | `DiffDetailView.swift` | 增加可见分栏切换 | `sym.fold-vertical`、`sym.unfold-vertical` |
| `ImageDiffPanel` | 新建 `ImageDiffPanel.swift` | 图片 diff 前后对照 + 缩放重置 | `sym.zoom-reset`、`sym.zoom-in`、`sym.zoom-out` |
| `CommitView` / `CommitTextField` / `CommitButton` | `CommitBar` | 保持 100pt；勾选框换资产 | `sym.check` |
| `CommitGraphView` / `RefBadgePill` | `HistoryView.swift` | 空态/筛选/胶囊图标化 | `sym.clock-01`、`sym.git-branch`、`sym.search-01` |
| `HistoryBranchFilterBar` | `HistoryView` 顶部 | 增加过滤条 | `sym.git-branch`、`sym.search-01` |
| `SettingsView` / `SettingsTab` / `SettingsCard` | `SettingsView.swift` | 12 面板图标换 `sym.*`；高度 520 → 600 | 见 §3.3 |
| `QuickActionPalette` / `QuickOpenTextField` | `CommandPaletteView.swift` | 放大镜/命令/结果类型图标；scope chips | `sym.search-01`、`sym.command`、`sym.git-branch`、`tb.git-pull-request`、`sym.bug-01` |
| `StartupView` | 新建 `StartupView.swift`（替换 `WelcomeView`） | 三栏：侧栏 + 网格/列表 + 底栏 | `sym.folder-add`、`sym.app-window`、`ic.nimble` |
| `MenuBarOptionsMenu` | 新建 `MenuBarExtra`（`KnotApp`） | 菜单栏常驻入口 | `mb.git-branch`、`mb.nimble-mark`、`mb.settings` |

### 3.2 新建组件（现有代码里没有）

| Nimble 组件 | Knot 新文件 | 结构要点 |
|---|---|---|
| `GroupEditorSheet` / `GroupDetailView` / `GroupFolderTile` / `GroupAppIconCover` | `GroupEditorSheet.swift` | 名称、颜色、图标（`grp.*`）、样式（Icon/Cover）、Use app icons、包含仓库列表 |
| `SymbolPickerView` | `SymbolPickerView.swift` | 搜索 + LazyVGrid + 当前选中态；支持 120–200 子集 |
| `RepoEditorSheet` / `RepoCustomization` | `RepoEditorSheet.swift` | 单仓库图标/颜色/Use app icon |
| `CreatePullRequestView` | `CreatePullRequestView.swift` | Title/Body/Base/Head/Draft；`gh.mark`/`bitbucket.mark` |
| `CreateTagSheet` | `CreateTagSheet.swift` | Tag 名/消息/Push after create |
| `RewordCommitSheet` | `RewordCommitSheet.swift` | Subject/Body + 重写警告 |
| `AddWorktreeSheet` | `AddWorktreeSheet.swift` | 路径 + 分支 |
| `RemotesSheet` | `RemotesSheet.swift` | remote URL 编辑/切换 SSH |
| `SwitchBranchSheet` | `SwitchBranchSheet.swift` | 切换分支/带入本地修改提示 |
| `BranchFromCommitSheet` | `BranchFromCommitSheet.swift` | 从提交建分支 |
| `MergeView` | `MergeView.swift` | 合并方向、merge/rebase |
| `FeedbackView` | `FeedbackView.swift` | 反馈表单 |
| `ActivationView` | `ActivationView.swift` | License 激活 |
| `OnboardingView` | `OnboardingView.swift` | `ob.*` 12 个步骤 + `illo.native` 主视觉 |
| `CheckForUpdatesView` | `CheckForUpdatesView.swift` | Sparkle 更新 |
| `MenuViewSelectRepositoryView` | `MenuViewSelectRepositoryView.swift` | 菜单栏切换仓库 |

### 3.3 Settings 面板图标映射

`SettingsPane` 的 `systemImage: String` 改为 `icon: IconToken`：

| 面板 | Knot token | 资产 |
|---|---|---|
| Appearance | `.appearance` | `sym.palette` |
| Behaviour | `.behaviour` | `sym.sliders-horizontal` |
| Shortcuts | `.shortcuts` | `sym.command` |
| Quick commit | `.quickCommit` | `sym.sparkles` |
| Author | `.author` | `sym.user` |
| Knot AI | `.ai` | `sym.magic-wand-03` |
| iCloud | `.icloud` | `sym.cloud` |
| Integrations | `.integrations` | `sym.puzzle-tab` |
| Diagnostics | `.diagnostics` | `sym.dashboard-speed-01` |
| License key | `.license` | `sym.key-01` |
| Feedback | `.feedback` | `sym.bubble-chat` |
| About | `.about` | `sym.information-diamond` |

示例：

```swift
private enum SettingsPane: String, CaseIterable, Identifiable {
    case appearance, behaviour, shortcuts, quickCommit, author, ai, iCloud, integrations, diagnostics, license, feedback, about

    var icon: IconToken {
        switch self {
        case .appearance:   return IconToken("sym.palette", family: .symbol, pointSize: 24)
        case .behaviour:    return IconToken("sym.sliders-horizontal", family: .symbol, pointSize: 24)
        case .shortcuts:    return IconToken("sym.command", family: .symbol, pointSize: 24)
        case .quickCommit:  return IconToken("sym.sparkles", family: .symbol, pointSize: 24)
        case .author:       return IconToken("sym.user", family: .symbol, pointSize: 24)
        case .ai:           return IconToken("sym.magic-wand-03", family: .symbol, pointSize: 24)
        case .iCloud:       return IconToken("sym.cloud", family: .symbol, pointSize: 24)
        case .integrations: return IconToken("sym.puzzle-tab", family: .symbol, pointSize: 24)
        case .diagnostics:  return IconToken("sym.dashboard-speed-01", family: .symbol, pointSize: 24)
        case .license:      return IconToken("sym.key-01", family: .symbol, pointSize: 24)
        case .feedback:     return IconToken("sym.bubble-chat", family: .symbol, pointSize: 24)
        case .about:        return IconToken("sym.information-diamond", family: .symbol, pointSize: 24)
        }
    }
}
```

## 4. 完整 UI 表面的复用目标

### 4.1 主窗口度量表（统一到 `KnotTheme.Metrics`）

| Token | Nimble 目标 | Knot 现状 | 动作 |
|---|---|---|---|
| 默认窗口 | 1200×700 | min 1080×680 | 保持 min，默认可用 1200×700 |
| 工具栏 | 52pt | 系统 toolbar | 不改高度，只换图标 |
| 侧栏 | 240pt | ideal 240（min 220 / max 280） | 保持 |
| 变更列 | 350pt | 350（硬编码） | 收进 Metrics |
| 提交条 | 100pt | 100 | 保持 |
| 侧栏行高 | 32pt | 32 | 收进 Metrics |
| 变更分区头 | 40pt | 40 | 收进 Metrics |
| 变更文件行 | 36pt | 36 | 收进 Metrics |
| History 行高 | 30pt | 30 | 收进 Metrics |
| Diff 行高 | 17pt | 17 | 收进 Metrics |
| History lane | 16pt | 16 | 保持 |

现有 `Theme.swift` 的 `sidebarWidth=228 / changesWidth=330 / rowHeight=26 / historyRowHeight=46` 已过时，建议：

```swift
public enum Metrics {
    public static let windowMin = CGSize(width: 1080, height: 680)
    public static let windowDefault = CGSize(width: 1200, height: 700)
    public static let toolbarHeight: CGFloat = 52
    public static let sidebarWidth: CGFloat = 240
    public static let changesWidth: CGFloat = 350
    public static let commitBarHeight: CGFloat = 100
    public static let sidebarRowHeight: CGFloat = 32
    public static let sectionHeaderHeight: CGFloat = 40
    public static let changeRowHeight: CGFloat = 36
    public static let historyRowHeight: CGFloat = 30
    public static let diffRowHeight: CGFloat = 17
    public static let graphLaneWidth: CGFloat = 16
}
```

### 4.2 主窗口

```
RootView
├─ RepoView
│  ├─ SidebarView（240）
│  │  ├─ SidebarSection(.pinned)
│  │  ├─ SidebarSection(.branches)
│  │  ├─ SidebarSection(.tags)
│  │  ├─ SidebarSection(.stashes)
│  │  └─ SidebarSection(.worktrees)
│  └─ MainAreaView
│     ├─ RepositoryToolbar（52）
│     ├─ Changes（ChangesListView 350 + DiffDetailView + CommitBar 100）
│     └─ History（HistoryView 全宽）
└─ StartupView（无仓库时）
```

工具栏改造要点：

- `ToolbarItemGroup(placement: .navigation)` 保留仓库名/分支；
- `ToolbarIconButton` 删除 `systemName`，改 `IconToken`；
- `ToolbarGlyphs.swift` 删除；
- Badge：Pull/Push 使用 `tb.pull.badge` / `tb.push.badge`，或在图标右下角叠数字 `Text`（Nimble 的 badge 是独立变体，不一定要数字）。

### 4.3 Startup（替换 WelcomeView）

```
StartupView
├─ StartupSidebarView（220）
│  ├─ "Repositories"（Recents）
│  └─ "Groups"（Pinned Groups）
├─ StartupSectionDetailView
│  ├─ LazyVGrid / List 切换（LIST_GRID_TOGGLE）
│  ├─ RepoTile（App 图标 + 名称 + 状态）
│  └─ RepoRow / GroupRow / StartupRecentRow
└─ RepoPickerFooter（Open… / Clone… / Add group）
```

图标：`sym.folder-add`、`sym.app-window`、`ic.nimble`；空态用 `illo.minimal` / `illo.selectfolder`。

### 4.4 Settings

- 窗口 800×600（当前 520，需改）。
- 侧栏 144pt，12 面板，面板图标按 §3.3。
- 内容区 `SettingsCard`、`SettingsGroupHeader`、`SettingsDivider` 已有，补齐 `SettingsDropdown` / `ChoiceRow` / `ShortcutChips` 的资产化。

### 4.5 Quick Commit / Menu Bar

```swift
@main
struct KnotApp: App {
    @AppStorage("settings.menuBarEnabled") private var menuBarEnabled = true

    var body: some Scene {
        WindowGroup { RootView() }
        MenuBarExtra("Knot", isInserted: $menuBarEnabled) {
            MenuBarCommandSection()
        }
        .menuBarExtraStyle(.menu)
    }
}
```

菜单栏图标：

```swift
MenuBarExtra {
    ...
} label: {
    KnotIcon(.init("mb.git-branch", family: .menuBar, pointSize: 11))
}
```

Quick Commit 浮窗：`NSPanel`/`FloatingPanel` + `QuickCommitView`（提交信息 + Stage all + Commit/Push + `QUICK_COMMIT_WIP/UI/BUG` 预设）；入口放菜单栏与全局快捷键。

### 4.6 Command Palette

`CommandPaletteView` 改造：

- 搜索图标 `sym.search-01`；
- scope chips：Branches / PRs / Issues（`PALETTE_SCOPE_BRANCHES`、`PALETTE_SEARCH_PRS`、`PALETTE_SEARCH_ISSUES`）；
- 结果行图标：`sym.git-branch`、`tb.git-pull-request`、`sym.bug-01`、`sym.sparkles`；
- 快捷键提示用 `sym.command` + 键帽样式。

### 4.7 Sheet 族

按 §3.2 建文件；统一 `.sheet` 尺寸与 `SettingsCard` 风格。分组编辑器是重点：它是 `grp.*` 图标体系的唯一入口，必须先有 `SymbolPickerView`。

## 5. 分阶段落地

| 阶段 | 内容 | 主要文件 | 验收 |
|---|---|---|---|
| **P0 资产底座**（0.5–1 天） | DesignSystem 资源目录、Package/build script、IconToken/KnotIcon、度量统一、生成脚本 | `Package.swift`、`scripts/build-app.sh`、`DesignSystem/*` | `make build` 通过；`KnotIconLoader.image(.init("tb.sidebar",...)) != nil` |
| **P1 主窗口**（1–2 天） | 工具栏、侧栏分区/图标、Changes/Diff/History 图标化、删除 ToolbarGlyphs | `RepoView`、`SidebarView`、`BranchTreeView`、`ChangesListView`、`DiffDetailView`、`HistoryView` | 主窗口无 `Image(systemName:)`（系统控件除外）；240/350/100/32/36/30/17 全部对齐 |
| **P2 设置 + 启动 + 面板**（2–3 天） | Settings 12 图标 + 600 高；StartupView；Command Palette scope/图标 | `SettingsView`、`StartupView`、`CommandPaletteView` | 12 面板图标全部资产化；Startup 三栏可用 |
| **P3 扩展表面**（3–5 天） | Quick Commit + MenuBarExtra；GroupEditor + SymbolPicker；PR/Tag/Worktree/Remotes/Reword/Onboarding | 新 sheet 文件 | 每个表面有对应 Nimble 结构，不出现 SF 拼装 |
| **P4 回归**（1 天） | 资产完整性测试、无截图布局断言、包体检查 | `KnotSelfTests`、CI | 全部 P0/P1 token 可加载；包体增量 < 10MB |

## 6. 代码骨架（P0 可直接照做）

### 6.1 工具栏替换示例

```swift
private struct RepositoryToolbar: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        HStack(spacing: 8) {
            KnotIcon(Icons.Toolbar.sidebar, size: 16)
                .onTapGesture { NotificationCenter.default.post(name: .knotToggleSidebar, object: nil) }

            VStack(alignment: .leading, spacing: 0) {
                Text(model.repositoryName).font(.system(size: 13, weight: .semibold))
                Button(model.branch.displayName) { copyBranchName() }
                    .font(.system(size: 10.5))
                    .buttonStyle(.plain)
            }

            Spacer()

            ViewModeControl(model: model) // tb.staging + tb.history

            HStack(spacing: 6) {
                toolbarButton(Icons.Git.branchPlus, help: "New Branch") { appModel.showNewBranchSheet = true }
                toolbarButton(Icons.Git.merge, help: "Merge") { }
                toolbarButton(Icons.Toolbar.fetch, help: "Fetch") { Task { await model.fetch() } }
                toolbarButton(Icons.Toolbar.pull, help: "Pull") { Task { await model.pull() } }
                toolbarButton(Icons.Toolbar.push, help: "Push") { Task { await model.push() } }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: KnotTheme.Metrics.toolbarHeight)
    }

    private func toolbarButton(_ token: IconToken, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            KnotIcon(token, size: 16)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
```

### 6.2 侧栏行

```swift
struct SidebarRow: View {
    let icon: IconToken
    let title: String
    var subtitle: String? = nil
    var trailing: AnyView? = nil
    var isSelected: Bool = false
    var isCurrent: Bool = false
    var depth: Int = 0

    var body: some View {
        HStack(spacing: 6) {
            KnotIcon(icon, size: 16)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.leading, CGFloat(depth) * 14 + 8)
        .padding(.trailing, 8)
        .frame(height: KnotTheme.Metrics.sidebarRowHeight)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? KnotTheme.Colors.nimbleListHighlight : .clear)
                .padding(.horizontal, 5)
        }
        .contentShape(Rectangle())
    }
}
```

### 6.3 资产存在性自检

```swift
// KnotSelfTests/IconAssetChecks.swift
import DesignSystem

func checkIcons() {
    for token in IconCatalog.all {
        if KnotIconLoader.image(token) == nil {
            failures.append("missing icon asset: \(token.name)")
        }
    }
}
```

## 7. 验收（无截图）

1. `make build && make test && make app` 全绿。
2. `grep -R "Image(systemName" Sources/Knot/Views` 只允许系统级控件（标题栏、警告框、菜单、窗口按钮），主窗口 chrome 不得命中。
3. `IconCatalog.all` 每个 token 都能加载；P0/P1 无缺失。
4. 布局常量断言：240/350/100/52/32/40/36/30/17 与 `KnotTheme.Metrics` 一致。
5. Settings 12 个面板图标全部为 `sym.*`；高度 600。
6. 资产包体积增量 < 10MB（706 全量未导入时）。

## 8. 风险与边界

| 风险 | 说明 | 处理 |
|---|---|---|
| **版权** | Nimble 图标/插画是 SwiftLab 专有资产 | 只复用命名/尺寸/语义；Knot 重绘，禁止从 `Assets.car` 抽图 |
| 资产膨胀 | 706 个 `grp.*` 每个都是 imageset | 首期 120–200 个，按需增补 |
| SwiftPM 资源 | `NSImage(named:)` 查主 bundle 会失败 | 统一走 `Bundle.module` + `KnotIconLoader` |
| 模板渲染 | 品牌多色图被 template 渲染会变单色 | `isTemplate=false`，仅单色 UI 图标开 template |
| 深浅色 | 自绘图标需要透明背景、单色描边 | PDF 矢量 + template，避免位图 |
| SF Symbols 混用 | 同一工具栏出现两种线条风格 | 主窗口 chrome 全部资产化；系统控件保留 AppKit |
| 文案 | Nimble 英文键值不能直接当 Knot 文案 | 只复用结构与语义，文案走 Knot 自己的中文/英文表 |
| 资产命名 | 带点号/斜杠的名字在 xcassets 中需扁平存放 | 使用 `provides-namespace: false`，资产名保持叶名 |

## 9. 附件

| 文件 | 用途 |
|---|---|
| `docs/nimble-ui-spec/knot-icon-reuse-plan.csv` | 924 个图标的 Knot 资产路径、用途、优先级（P0=18 / P1=97 / P2=60 / P3=749） |
| `docs/nimble-ui-spec/nimble-icons.csv` | Nimble 原始图标元数据（尺寸/倍率/类型） |
| `docs/Nimble界面规格-资源反解.md` | 布局与图标体系的基线规格 |
| `docs/nimble-ui-spec/nimble-strings.csv` | 1082 条文案，用于对齐面板/菜单/提示结构 |
