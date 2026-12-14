# Nimble Branch / Merge 图标与逻辑

来源：`/Applications/Nimble.app`（0.0.49）。以下内容从应用包资源与符号表反解，不使用界面截图。

## 资源

| 用途 | Asset 名称 | 画布 | 描边 | 形态 |
| --- | --- | --- | --- | --- |
| 工具栏 Branch | `git.branch.plus` | 24 × 24 | 1.75 pt | 左侧竖干 + 左下/右上空心节点 + 曲线 + 右下加号 |
| 工具栏 Merge | `git.merge` | 24 × 24 | 1.35 pt | 左列上下节点 + 右侧中间节点 + 竖干/T 形汇入线 |
| 侧栏/分支符号 | `sym.git-branch` | 24 × 24 | 1.75 pt | 三节点 + 向右上弯的箭头 |
| 分支分组 | `grp.git-branch` | 24 × 24 | 1.75 pt | 同 `sym.git-branch` 的分组版本 |
| 菜单栏 | `mb.git-branch` | 24 × 24 | 2.0 pt | 菜单栏简化版本 |

`git.branch.plus` 的精确路径：

```svg
<svg width="24" height="24" viewBox="0 0 24 24" fill="none">
  <path d="M6 3V15" stroke-width="1.75"/>
  <path d="M18 9C18.7956 9 19.5587 8.68393 20.1213 8.12132C20.6839 7.55871 21 6.79565 21 6C21 5.20435 20.6839 4.44129 20.1213 3.87868C19.5587 3.31607 18.7956 3 18 3C17.2044 3 16.4413 3.31607 15.8787 3.87868C15.3161 4.44129 15 5.20435 15 6C15 6.79565 15.3161 7.55871 15.8787 8.12132C16.4413 8.68393 17.2044 9 18 9Z" stroke-width="1.75"/>
  <path d="M6 21C6.79565 21 7.55871 20.6839 8.12132 20.1213C8.68393 19.5587 9 18.7956 9 18C9 17.2044 8.68393 16.4413 8.12132 15.8787C7.55871 15.3161 6.79565 15 6 15C5.20435 15 4.44129 15.3161 3.87868 15.8787C3.31607 16.4413 3 17.2044 3 18C3 18.7956 3.31607 19.5587 3.87868 20.1213C4.44129 20.6839 5.20435 21 6 21Z" stroke-width="1.75"/>
  <path d="M15 6C12.6131 6 10.3239 6.94821 8.63604 8.63604C6.94821 10.3239 6 12.6131 6 15" stroke-width="1.75"/>
  <path d="M18 15V21" stroke-width="1.75"/>
  <path d="M21 18H15" stroke-width="1.75"/>
</svg>
```

`git.merge` 的精确路径：

```svg
<svg width="24" height="24" viewBox="0 0 24 24" fill="none">
  <path d="M7 20C8.10457 20 9 19.1046 9 18C9 16.8954 8.10457 16 7 16C5.89543 16 5 16.8954 5 18C5 19.1046 5.89543 20 7 20Z" stroke-width="1.35"/>
  <path d="M7 8C8.10457 8 9 7.10457 9 6C9 4.89543 8.10457 4 7 4C5.89543 4 5 4.89543 5 6C5 7.10457 5.89543 8 7 8Z" stroke-width="1.35"/>
  <path d="M17 14C18.1046 14 19 13.1046 19 12C19 10.8954 18.1046 10 17 10C15.8954 10 15 10.8954 15 12C15 13.1046 15.8954 14 17 14Z" stroke-width="1.35"/>
  <path d="M7.02116 8.2793V15.4073M14.4113 12.0047L10.0193 12.0048C8.92158 12.0048 6.86182 11.1254 7.01818 8.78001" stroke-width="1.35"/>
</svg>
```

## Nimble 的代码逻辑

- 分支创建视图源码路径：`Nimble/CreateBranchView.swift`；错误文案键 `CREATE_BRANCH_ERROR`。
- 合并视图源码路径：`Nimble/MergeView.swift`；相关状态/动作包括 `branchIntegrationPrompt`、`mergeSnapshots`。
- 合并界面文案：`MERGE_INTO_CURRENT` = "Merge into current branch"、`MERGE_LATEST_MAIN` = "Merge main into branch"。
- 合并被明确标为实验功能：`MERGE_WARNING` = "Experimental feature! Nimble can't handle merge conflicts."
- 合并中断/完成事件：`git.merge.conflict_detected`、`git.merge.resolved`、`git.merge.aborted`。
- 拖拽分支到另一分支时，Nimble 使用 `DROP_INTEGRATE_TITLE_FMT` / `DROP_MERGE_BUTTON` 让用户选择 Merge 或 Rebase；未提交改动会先阻止操作。

## Knot 的对应实现

- `ToolbarGlyphs.swift`
  - `BranchPlusGlyph`：按 `git.branch.plus` 的 24 pt SVG 路径 1:1 缩放到 16 pt，源描边 1.75。
  - `BranchArrowGlyph`：按 `git.merge` 的 24 pt SVG 路径 1:1 缩放到 16 pt，源描边 1.35。
- `RepoView.swift`
  - Branch 按钮打开 `NewBranchSheet`。
  - Merge 按钮打开 `MergeSheet`，没有可合并本地分支时禁用。
- `MergeSheet.swift`
  - 左侧选择本地分支，右侧显示当前分支；保留 Nimble 的实验性/冲突提示。
  - 执行 `git merge --no-edit <branch>`。
- `RepoSession.merge(branch:)`
  - 合并后无论成功或冲突都刷新快照，冲突条目进入 Changes；命令失败时同时抛出错误。
