# Nimble 界面规格（反向解析基线）

> 基准：本机安装的 **Nimble 0.0.49**（macOS，浅色外观）。
> 采样方式：Accessibility API 遍历控件树（角色/描述/frame）+ 窗口截图（2x）+ `Assets.car` 色板读取。
> 采样仓库：`/tmp/knot-ui/repo`（自建 fixture：main + ai/summary + feature/alpha + feature/beta + merge 提交 + 暂存/未暂存/未跟踪文件）。
> 参考截图：`docs/nimble-ui-spec/history-1200x700.png`、`docs/nimble-ui-spec/changes-1200x700.png`。

## 1. 全局

| 项 | 值 |
|---|---|
| 默认窗口 | 1200 × 700（Nimble 首次打开仓库的默认尺寸） |
| 标题栏 | 透明、无居中标题；窗口标题为 `仓库名 – 分支名`（不显示） |
| 工具栏高度 | **52pt** |
| 侧边栏宽度 | **240pt** |
| 内容区起始 | 窗口顶部 + 52（工具栏下缘） |
| 圆角/分隔 | 分隔线为黑色 8% 透明；卡片/边框同样 8% |
| 外观 | 浅色；侧栏使用材质（实测 #EDEDEB 附近，随壁纸略有变化） |

## 2. 工具栏（宽度 1200 时实测 x 坐标）

| 元素 | x / 宽度 | 说明 |
|---|---|---|
| 侧栏开关 | x=203，40×52 | 位于侧栏顶部右缘，圆角方形图标 |
| 仓库名 | x=259，29×16 | 13pt semibold，textPrimary |
| 分支名按钮 | x=259，120×13（2048 窗口） | 10.5pt，点击复制分支名 |
| View 分段控件 | 右侧，82×36；两段各 41×36 | 左段=Changes（带变更数角标），右段=History（图形图标） |
| Branch 按钮 | x=1850，36×52（2048 窗口） | 分支图标，点击弹分支菜单 |
| Merge 按钮 | 39×52 | merge 图标 |
| Fetch | 38×52 | 双下箭头 |
| Pull | 37×52 | 下箭头 |
| Push | 43×52 | 上箭头 |
| 右侧按钮组 | 紧贴窗口右缘，间距约 2–4pt | 无胶囊背景；View 控件有浅灰胶囊背景 |

## 3. 侧边栏

- 只有分支树（单 worktree 时不显示 Worktrees/Branches 分区标题；多 worktree 才出现分区）。
- 行高：**32pt**；行宽 224（左右各 8pt 边距）；文本距行首 21pt。
- 文件夹行：`chevron.right/down` + `folder` 图标 + 名称；展开后子级缩进 14pt。
- 分支行：`arrow.triangle.branch` 图标（当前分支为徽章类图标）；选中行整行浅灰圆角背景（#D9D9D8 附近），当前分支加粗。
- 分支描述（AX）：`Default branch, master, 85`（含落后数）、`Local and remote branch, x`、`Remote branch only, x`。
- 交互：单击选中、双击切换（与用户要求一致）。

## 4. History 模式（主区全宽）

- 主区为一个全宽列表（无列分割），列表顶部内边距 **8pt**。
- 行高：**30pt**；顶部内边距 8pt；行宽 = 内容区宽 - 17（滚动条）。lane 间距 **16pt**，节点半径 4、线宽 1.5；lane 颜色按 `#005CFF`/`#009E66`/`#D84848` 循环。
- 行结构（左→右）：
  1. 提交图 gutter：lane 竖线/曲线，节点彩色圆点，宽度随 lane 数变化（约 14pt/lane + 边距）；
  2. 分支/标签胶囊：**高 18pt、圆角 7（capsule）**、左右内边距 7，10pt semibold 白字，可多个；颜色跟随该提交的 lane 节点色（蓝/绿/红循环），tag 用橙色 #FF8E00；
  3. 提交标题：**12pt** regular #272A2F，单行，胶囊后间距 5pt；
  4. 右侧日期：**12pt**，textTertiary，格式 `Today, 9:47` / `Yesterday, 19:45` / `Nov 27 at 15:15`。
- 无头像、无第二行元信息。
- 无提交框（History 模式不显示 commit bar）。

## 5. Changes 模式（主区分两列 + 底部提交条）

| 区域 | 尺寸（1200 窗口） | 说明 |
|---|---|---|
| 变更列表列 | **350pt** 宽 | 白底；右侧 1pt 分隔 |
| Diff 列 | 剩余 ~609pt | 底色 #FAFAFA |
| 提交条 | 底部，全宽 960×**100pt** | 与两列同宽，顶部有分隔线 |

**变更列表**

- 顺序：`Unstaged` 在上，`Staged` 在下（与当前实现相反，需调整）。
- 分区头：高 40pt；标题 12pt semibold（Unstaged/Staged），数量 11pt textTertiary；右侧 `All` + 蓝色复选框。
- 文件行：高 36pt；勾选框 16×16 圆角 5；状态徽标 16×16 圆角 5（白字 10pt bold：M=#005CFF、U=#9658F0、A=positive 绿、D=negative 红）；文件名 12.5pt medium；行间虚线分隔；选中行 listHighlight 圆角。
- 首行/分区间距按 40/36 交替（分区头 40、行 36）。

**Diff**

- 文件头（截图未显示明显文件头，直接 Chunk 列表）；Chunk 头：`Chunk N: Lines a - b`，11pt textTertiary；右侧动作文字按钮：`Stage chunk`/`Unstage chunk`/`Discard chunk`（11pt textTertiary，无边框）。
- 行高约 22pt；左侧旧/新行号两列（11pt monospaced，textTertiary）；增删行整行底色：新增 #E1F0E4 附近（`additionHighlight` #00CD83 低透明度）、删除浅红（`deletionHighlight` #FD5555 低透明度），圆角 6。
- 增删标记 `+`/`-` 在行号后、文本前。

**提交条**

- 左：多行文本区，占位文案 `Commit message`（12pt textTertiary），无边框。
- 右：`Push changes` 复选框 + `Commit` 按钮（78×38，**胶囊全圆角**；禁用时浅灰，启用时 #005CFF 蓝底白字）。

## 6. 精确色板（从 Assets.car 读取）

| Token | 值 | 用途 |
|---|---|---|
| background | `#FAFAFA` | 窗口/内容背景 |
| listHighlight | `#ECECEC` | 选中行背景 |
| additionHighlight | `#00CD83` | 新增行（低透明度填充） |
| deletionHighlight | `#FD5555` | 删除行（低透明度填充） |
| positive | `#009E66` | A/新增状态 |
| negative | `#D84848` | D/删除状态 |
| modified | `#005CFF` | M 状态、Accent |
| untracked | `#9658F0` | U/未跟踪状态 |
| textPrimary | `#272A2F` | 主文本 |
| textSecondary | `#494D53` | 次级文本 |
| textTertiary | `#878B91` | 弱化文本/日期 |
| divider / cardBorder | `#000000` @ 8% | 分隔线、边框 |
| pinned | `#E3A800` | 固定标记 |
| groupOrange | `#FF8E00` | 分组/标签色 |
| groupPink | `#FF3A98` | 分组/标签色 |
| groupPurple | `#9848ED` | 分组/标签色 |
| groupTeal | `#00B3BA` | 分组/标签色 |
| 分支图辅助色 | `#58A6F6`、`#1B72FC` | 蓝色系 lane/胶囊 |

## 7. 菜单（AX 实测，Nimble 0.0.49）

- **File**：Open…、Open recent、Switch repository…、Open in Finder、Open in Visual Studio Code、Open in terminal、Close、Close All
- **Edit**：Undo、Cut、Copy、Paste、Delete、Select All（系统项）
- **View**：Show Tab Bar、Show All Tabs、Enter full screen、Show Sidebar、**Staging**、**History**、Zoom in、Zoom out、Actual size、Show whole file、Toggle side by side diff、Quick action、Refresh repository
- **Changes**：Stage all changes、Unstage all changes、Commit、Commit and push、Discard all changes
- **Repository**：Fetch、Pull、Push、Branch、Merge、Merge main into branch、Rebase branch onto main、Filter History to this branch、Fast-forward branch、Stash、Pop stash、New tag…、Push tags、Edit remote…
- **Window**：系统项 + Startup / Welcome to Nimble / Settings / Quick commit 等
- **Help**：Send feedback

菜单栏顺序：Nimble · File · Edit · View · Changes · Repository · Window · Help。

## 7.1 设置窗口（AX + 截图实测）

- 窗口 **800×600**；左侧设置栏 **144pt**，12 个面板：
  `Appearance / Behaviour / Shortcuts / Quick co… / Author / Nimble AI / iCloud / Integrations / Diagnostics / License key / Feedback / About`
- 选中项为蓝色胶囊（#005CFF）+ 白字；未选中为黑字。
- 内容区背景 #F5F5F5，设置项为白色圆角卡片（约 10pt 圆角，内边距 14），左侧 16×16 勾选框、标题 12.5pt semibold、说明 11.5pt 次级。
- Appearance 面板分区：`Window`（Show app icons in the top bar / Hide commit box / High density / Tooltips / Confetti）、`Sidebar and changes`（Sidebar order / Show branch icon / Show folders in changes / Hide file paths）、`Diff and History`（Diff zoom / Syntax highlighting / Wrap long lines / Show whole file / Side by side diffs / Hide commit author / Show checkpoints）。

## 8. 与当前 Knot 实现的主要差距（P1 需改）

1. 主区结构：当前是「侧栏 + 变更列 + Diff 三栏」，Nimble 是「侧栏 + 单主区（History 全宽 / Changes 两列）」。
2. History 行：当前带头像 + 两行元信息，Nimble 是单行 + 内联分支胶囊 + 右侧日期。
3. 变更列表：当前 Staged 在上，Nimble Unstaged 在上；行高 36/40、状态徽标与勾选框尺寸需对齐。
4. 提交框：当前是独立卡片式编辑框，Nimble 是底部通栏提交条（占位 Commit message + Push changes + Commit 按钮）。
5. 工具栏：当前是「新建分支/分支菜单 + Diff 模式 + 同步组」；Nimble 是「侧栏开关 + 仓库名/分支 + View 分段 + Branch/Merge/Fetch/Pull/Push」。
6. 侧栏：当前带 Worktrees/Branches/Tags/Stashes/Remotes 多分区，Nimble 单 worktree 时只有分支树。
7. 菜单：当前自定义菜单与 Nimble 条目不一致，需按第 7 节重排。

## 8.1 像素实测补充（实现过程中校准）

| 项 | 实测值 |
|---|---|
| History 行高 / 顶部内边距 | 30pt / 8pt |
| History lane 间距 / 节点 / 线宽 | 16pt / r=4 实心 / 1.5pt |
| History 标题 / 日期字号 | 12pt / 12pt |
| ref 胶囊 | 18pt 高、圆角 7、10pt semibold、左右 padding 7 |
| 变更行 / 分区头 / 提交条 | 36pt / 40pt / 100pt |
| 勾选框 / 状态徽标 | 16×16 |
| Commit 按钮 | 78×38 胶囊 |
| Diff 行高 | 17pt |
| 窗口工具栏 | 52pt；侧栏 240pt；Changes 列 350pt |

## 9. 实施阶段

- **P0**：本规格 + 参考截图 ✅
- **P1**：主窗口信息架构重构（侧栏 240 + History/Changes 双模式 + 工具栏 + 菜单）✅
- **P2**：History 提交图与行样式精修（30pt 行、16pt lane、胶囊、相对时间）✅
- **P3**：Changes 模式（350/剩余两列、36pt 行、17pt Diff 行、100pt 提交条）✅
- **P4**：工具栏三胶囊 + 自绘图标、菜单结构、设置窗口（800×600 / 144pt 侧栏 / 卡片式开关、语法高亮/隐藏提交框/默认 Diff 布局已接线）✅
- **P5**：像素比对脚本 `scripts/ui-compare.py`，产物 `docs/nimble-ui-spec/compare-*.png` ✅

## 10. P5 像素比对结果（1200×700，参考 vs 实现）

| 区域 | History 模式 MAE | Changes 模式 MAE |
|---|---|---|
| 工具栏（顶部 52pt） | 14.81 | 14.78 |
| 侧边栏（左侧 20%） | 4.37 | 4.36 |
| 主区域 | 3.61 | 3.46 |
| 整窗 | **4.64**（≈1.8%） | **4.53**（≈1.8%） |

MAE 为 0–255 绝对误差均值；工具栏偏高主要来自窗口激活态交通灯颜色、图标字形与 1–2px 抗锯齿差异。残余已知差异：Nimble Diff 使用更完整的语法高亮器（我们覆盖关键字/数字/字符串/类型/注释）、侧栏分支图标为 SF Symbols/自绘近似。
